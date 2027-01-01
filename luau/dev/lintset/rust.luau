--!strict
local command = require("@dev/command")
local os = require("@dev/os")
local fs = require("@dev/fs")
local glob = require("@dev/glob")
local lintset = require("@dev/lintset")
local baseline = require("@dev/lintset/baseline")
local project = require("@dev/project")
local prose = require("@dev/prose")
local runtime = require("@dev/runtime")
local vcs = require("@dev/vcs")

type Lint = lintset.Lint

type State = {
    ---the dev lint module that reports findings
    lint: Lint,
    ---absolute path of the checked repo
    root: string,
    ---repo-relative paths of the Rust files the lint set sees
    rs_files: { string },
    ---the Luau files outside hidden folders, listed by the first check that needs them
    luau: { string }?,
    ---the working-copy change, read once when a change check is selected
    change: vcs.Change?,
}

local LINT_LONG = [[
Every step of the run is a check with a word, and each check belongs to a category that has a word
too. `--only WORD` runs the checks that its words name and no others, and `--skip WORD` leaves
checks out, even those that `--only` names. Both flags repeat, and with neither every check runs.
A word that names no check and no category, or a selection that leaves no check, exits 2. A check
that is left out needs no tool. Every failed check is named at the end, and the exit code is
non-zero when any failed.

Each check judges the tree, files or a change. A files check declares the globs it reads. A change
check judges the working-copy change, `@` in jj and `HEAD` in git, which the run reads once. A
project with no history leaves the change checks out and one line names them.

`dev lint PATH...` runs the files checks over the files at or under each path, and leaves the tree
and change checks out with one line that names them. A path is relative to the project root. A tree
or change check that `--only` names by its word beside a path, a path that is no file or folder of
the project, and a selection with no files check left exit 2.

`dev lint --rev REV` judges the change that REV makes, a revset in a jj project and a commit or a
range in a git one, to lint a change already committed. A git range `A..B` reads as `A...B`, the
commits of B that A lacks. The files checks run over the files REV touches and read each one as REV
holds it, from the version control and never from the working tree. The change checks judge the
diff of REV and always run where the caller is (ci holds no history). The tree checks are left
out with one line that names them. A tree check that `--only` names by its word beside `--rev`, a
path beside `--rev` and a REV that cannot be read exit 2. A files check that runs a tool reads the
working tree, so it exits 2 when a touched file differs from REV there. A selection that goes to ci
sends the paths of the touched files and no revision, and it exits 2 as well when a touched file
differs from REV in the working tree, which ci reads as uploaded. Run from a workspace at REV then.

`--list` prints one row per selected check with its word, its category, its weight, light or heavy,
and what it judges, in run order. `--explain WORD` prints the description, the tools and the fix
command of one check, or the checks of one category. Neither flag runs a check, and both run on this
machine, never on ci. A project check may leave its description out, and `--explain` then prints no
description.

A check that runs a tool is named for it: `fmt`, `stylua`, `luau-analyze`, `sort` and `deny`, and
the category `tools` holds those five. The categories `clippy` and `ast-grep` hold the checks of
those tools.

When `.ci` holds a `.luau` pipeline, the `luau-analyze` check first runs `ci project update` in the
project root, to make `require("@ci")` resolve. The command rewrites `.ci/types/ci.luau` and
`.ci/types/.gitignore` and merges `.ci/.luaurc`, and it has no dry run. With no ci on the PATH, the
check prints one line and leaves the pipelines out of the analysis. A repo whose `.ci` holds no
`.luau` file never runs it.

The check `prose`, in the category `docs`, runs the mechanical prose rules over `README.md`, the
Markdown under `docs` and the pages of `.dev/help`. It is baselined, so a file fails only when its
hits rise above its row in `.dev/project/lint-baseline.toml`. A repo with no prose row there passes
with one line that names the hit count and `dev baseline adopt prose`.

The check `comment runs` is baselined the same way: it fails a run of three or more `//` comment
lines unless the run is a numbered list, and a repo whose baseline holds no row for it while old
runs exist passes with one line that names `dev baseline adopt "comment runs"`.

A project adds checks in `.dev/project/lint.luau`, which returns one of two things. A list of
checks, each a table with a `word`, a `category` and a `run(lint, ctx)` function, adds its checks to
the table after the built-in ones. A function runs as one check with the word `hook` in the
category `project`. A word that two checks share, or that a check and a category share, keeps the
command from loading, and the error names the word.]]

local LINT_BASELINE = [[
A check with old hits is baselined. The hook calls `lint:baseline(NAME)` before the check runs, and
`.dev/project/lint-baseline.toml` holds a row of check name, path and count for each file. A file at
or below its row passes. A file above its row, or with hits and no row, fails and prints every hit
of the file with the count its row allows. A file below its row passes and lint prints one line that
names `dev baseline prune`. A step that runs a tool cannot be baselined.]]

local EDITION = "2024"

local ANNOTATION = [[^\s*---\s*@(class|field|alias|enum|type)\b]]

local function read(state: State, file: string): string
    return state.lint:read(file) or ""
end

local function language_mode(state: State, file: string): string?
    -- Walk from the file's directory up to the root, nearest .luaurc first
    local root = state.root
    local dir = file:match("^(.*)/[^/]*$") or ""
    while true do
        local path = if dir == "" then fs.join(root, ".luaurc") else fs.join(root, dir, ".luaurc")
        local text = (fs.read(path) or ""):gsub("\n%s*//[^\n]*", "\n")
        local mode = text:match('"languageMode"%s*:%s*"([^"]*)"')
        if mode then
            return mode
        end
        if dir == "" then
            return nil
        end
        dir = dir:match("^(.*)/[^/]*$") or ""
    end
end

local function directive_problems(text: string, mode: string?): { string }
    -- Split the text into lines
    local lines: { string } = {}
    for line in (`{text}\n`):gmatch("([^\n]*)\n") do
        lines[#lines + 1] = line
    end
    local problems: { string } = {}

    -- Check the directive on line 1 and the reason line under a nonstrict one
    local directive = lines[1] or ""
    if directive == "--!nonstrict" then
        if not (lines[2] or ""):find("^%-%- %S") then
            problems[#problems + 1] =
                "1: --!nonstrict has no reason line under it, write one or use --!strict"
        end
    elseif directive ~= "--!strict" and mode ~= "strict" then
        problems[#problems + 1] =
            "1: no --!strict directive, open the file with --!strict or --!nonstrict and a reason"
    end

    -- Fail every nocheck directive
    for number, line in ipairs(lines) do
        if line:find("^%-%-!nocheck") then
            problems[#problems + 1] = `{number}: --!nocheck is never allowed`
        end
    end
    return problems
end

local function check_strict_directive(state: State, files: { string })
    state.lint:step("strict directive")
    for _, file in ipairs(files) do
        if file:find("%.luau$") then
            local problems = directive_problems(read(state, file), language_mode(state, file))
            for _, problem in ipairs(problems) do
                state.lint:fail("strict directive", `{file}:{problem}`)
            end
        end
    end
end

local function split_lines(text: string): { string }
    local lines: { string } = {}
    for line in (text .. "\n"):gmatch("([^\n]*)\n") do
        lines[#lines + 1] = line
    end
    return lines
end

local function typed_description(description: string): boolean
    ---Builtin type words a description must not open with
    local TYPE_WORDS = {
        "string",
        "number",
        "integer",
        "boolean",
        "table",
        "function",
        "thread",
        "buffer",
        "userdata",
    }
    ---Type words that are a violation only when they are the whole description
    local LONE_WORDS = { "nil", "any", "never", "unknown" }

    -- Flag a description that opens on a builtin type word
    for _, word in ipairs(TYPE_WORDS) do
        if description == word or description:sub(1, #word + 1) == word .. " " then
            return true
        end
    end

    -- Flag a description that is one type word
    for _, word in ipairs(LONE_WORDS) do
        if description == word then
            return true
        end
    end

    -- Flag a typed form
    return description:find("^[%w_.]+%?") ~= nil
        or description:find("^[%w_.]+|[%w_.]+") ~= nil
        or description:find("^[%w_.]+%[%]") ~= nil
        or description:find("^[%w_.]+<") ~= nil
        or description:find("^fun%(") ~= nil
        or description:find("^[%w_.]*%.%u") ~= nil
        or description:find("^{") ~= nil
        or description:find("^%([^)]*%)%s*%->") ~= nil
end

local function param_doc_problems(lines: { string }): { string }
    local problems: { string } = {}
    for number, line in ipairs(lines) do
        local description = line:match("^%s*%-%-%-%s*@param%s+%S+%s+(%S.*)$")
            or line:match("^%s*%-%-%-%s*@return%s+(%S.*)$")
        if description and description:find("^%u[%l%s]") then
            problems[#problems + 1] =
                `{number}: a ---@param or ---@return description must start in lowercase`
        elseif description and description:find("%.%s*$") then
            problems[#problems + 1] =
                `{number}: a ---@param or ---@return description must not end in a period`
        elseif description and typed_description(description) then
            problems[#problems + 1] =
                `{number}: a ---@param or ---@return description must not carry a type (S-L61)`
        end
    end
    return problems
end

local function field_doc_problems(lines: { string }): { string }
    local problems: { string } = {}
    local depth = 0
    for number, line in ipairs(lines) do
        local code = (line:gsub("%s%-%-.*$", ""))
        local from: number? = if depth > 0 then 1 else nil
        if depth == 0 and (code:find("^%s*type%s") or code:find("^%s*export%s+type%s")) then
            from = code:find("=%s*{")
        end
        if from and not code:find("^%s*%-%-") then
            local first = code:find("%S") or 1
            local expect_field = depth == 1
            for index = from, #code do
                local char = code:sub(index, index)
                if char:find("%s") then
                    continue
                end
                if char == "{" or char == "(" then
                    depth += 1
                    expect_field = char == "{" and depth == 1
                elseif char == "}" or char == ")" then
                    depth = math.max(depth - 1, 0)
                    expect_field = false
                elseif char == "," and depth == 1 then
                    expect_field = true
                elseif expect_field and code:find("^[%a_][%w_]*%s*:", index) then
                    local above = lines[number - 1] or ""
                    if index ~= first or not above:find("^%s*%-%-%-") then
                        problems[#problems + 1] =
                            `{number}: a field of a type has no --- description line above it`
                    end
                    expect_field = false
                else
                    expect_field = false
                end
            end
        end
    end
    return problems
end

local function split_params(inner: string): { string }
    local params: { string } = {}
    local depth = 0
    local start = 1
    for index = 1, #inner do
        local char = inner:sub(index, index)
        if char == "(" or char == "{" or char == "[" or char == "<" then
            depth += 1
        elseif
            char == ")"
            or char == "}"
            or char == "]"
            or (char == ">" and inner:sub(index - 1, index - 1) ~= "-")
        then
            depth -= 1
        elseif char == "," and depth == 0 then
            params[#params + 1] = inner:sub(start, index - 1)
            start = index + 1
        end
    end
    params[#params + 1] = inner:sub(start)
    return params
end

local function opts_name_problems(lines: { string }): { string }
    local SIGNATURE_LOOKAHEAD_LINES = 30
    local problems: { string } = {}
    for number, line in ipairs(lines) do
        if not line:find("^%s*%-%-") and line:find("%f[%w_]function[%w_.:%s<>,]*%(") then
            local joined = line
            local next_number = number + 1
            local last = math.min(#lines, number + SIGNATURE_LOOKAHEAD_LINES)
            while not joined:find("%f[%w_]function[%w_.:%s<>,]*%b()") and next_number <= last do
                joined ..= " " .. lines[next_number]
                next_number += 1
            end
            local init = 1
            while true do
                local start, finish, signature =
                    joined:find("%f[%w_]function[%w_.:%s<>,]*(%b())", init)
                if not start or not finish or not signature or start > #line then
                    break
                end
                for _, param in ipairs(split_params(signature:sub(2, -2))) do
                    if param:find("^%s*o%s*$") or param:find("^%s*o%s*:") then
                        problems[#problems + 1] =
                            `{number}: a parameter named o, name an options table opts`
                    end
                end
                init = finish + 1
            end
        end
    end
    return problems
end

local function long_bracket_finish(text: string, index: number): number?
    local level = text:match("^%[(=*)%[", index)
    if not level then
        return nil
    end
    local _, close = text:find(`]{level}]`, index, true)
    return close or #text
end

local function quoted_finish(text: string, index: number): number
    local quote = text:sub(index, index)
    local cursor = index + 1
    while cursor <= #text do
        local char = text:sub(cursor, cursor)
        if char == "\\" then
            cursor += 2
        elseif char == quote then
            return cursor
        elseif char == "\n" and quote ~= "`" then
            return cursor - 1
        else
            cursor += 1
        end
    end
    return #text
end

local function blank_text(text: string): string
    local parts: { string } = {}
    local index = 1
    while index <= #text do
        local char = text:sub(index, index)
        local finish: number? = nil
        if text:find("^%-%-", index) then
            finish = long_bracket_finish(text, index + 2)
                or (text:find("\n", index, true) or #text + 1) - 1
        elseif char == "[" then
            finish = long_bracket_finish(text, index)
        elseif char == '"' or char == "'" or char == "`" then
            finish = quoted_finish(text, index)
        end
        if finish then
            parts[#parts + 1] = (text:sub(index, finish):gsub("[^\n]", " "))
            index = finish + 1
        else
            parts[#parts + 1] = char
            index += 1
        end
    end
    return table.concat(parts)
end

local function callback_type_problems(text: string): { string }
    local problems: { string } = {}
    local blanked = blank_text(text)
    local line = 1
    local counted = 1
    local init = 1
    while true do
        local start, finish = blanked:find("%f[%w_]function%f[^%w_]", init)
        if not start or not finish then
            break
        end
        init = finish + 1
        local _, breaks = blanked:sub(counted, start - 1):gsub("\n", "")
        line += breaks
        counted = start
        local signature = blanked:match("^%s*(%b())", init)
            or blanked:match("^%s*%b<>%s*(%b())", init)
        if signature then
            local names: { string } = {}
            for _, param in ipairs(split_params(signature:sub(2, -2))) do
                local trimmed = param:match("^%s*(.-)%s*$") or ""
                if
                    trimmed ~= ""
                    and not trimmed:find("^[%a_][%w_]*%s*:")
                    and not trimmed:find("^%.%.%.%s*:")
                then
                    names[#names + 1] = trimmed:match("^[%a_][%w_]*") or "..."
                end
            end
            if #names > 0 then
                problems[#problems + 1] =
                    `{line}: an anonymous function has untyped parameters: {table.concat(
                        names,
                        ", "
                    )} (C-L19)`
            end
        end
    end
    return problems
end

local function summary_period_problems(lines: { string }): { string }
    local problems: { string } = {}
    local is_spec = false
    for _, line in ipairs(lines) do
        if line:find("^return.*command%(%{%s*$") then
            is_spec = true
            break
        end
    end
    if not is_spec then
        return problems
    end
    for number, line in ipairs(lines) do
        local text = line:match('^    summary = "(.*)",?%s*$')
            or line:match("^    summary = '(.*)',?%s*$")
        if text and text:find("%.$") then
            problems[#problems + 1] =
                `{number}: a command spec summary must not end in a period (S-L5)`
        end
    end
    return problems
end

local function visible_luau(lint: Lint): { string }
    lint.skip_hidden = true
    local _, files = lintset.split_lua(lint:all_lua())
    lint.skip_hidden = false
    return files
end

local function state_luau(state: State): { string }
    local found = state.luau
    if found then
        return found
    end
    local files = visible_luau(state.lint)
    state.luau = files
    return files
end

type Finder = (source: string, lines: { string }) -> { string }

local function luau_docs(state: State, name: string, find: Finder)
    state.lint:step(name)
    for _, file in ipairs(state_luau(state)) do
        local source = read(state, file)
        for _, problem in ipairs(find(source, split_lines(source))) do
            state.lint:fail(name, `{file}:{problem}`)
        end
    end
end

local function check_luau_param_docs(state: State)
    luau_docs(state, "luau param docs", function(_: string, lines: { string }): { string }
        return param_doc_problems(lines)
    end)
end

local function check_luau_field_docs(state: State)
    luau_docs(state, "luau field docs", function(_: string, lines: { string }): { string }
        return field_doc_problems(lines)
    end)
end

local function check_luau_opts(state: State)
    luau_docs(state, "luau opts", function(_: string, lines: { string }): { string }
        return opts_name_problems(lines)
    end)
end

local function check_luau_callback_types(state: State)
    luau_docs(state, "luau callback types", function(source: string, _: { string }): { string }
        return callback_type_problems(source)
    end)
end

local function check_luau_summary(state: State)
    luau_docs(state, "luau summary", function(_: string, lines: { string }): { string }
        return summary_period_problems(lines)
    end)
end

local function check_luau_summaries(state: State)
    luau_docs(state, "luau summaries", function(source: string, _: { string }): { string }
        local problems: { string } = {}
        for _, number in ipairs(lintset.summaries(source)) do
            problems[#problems + 1] = `{number}: a doc summary must end in a period, add one`
        end
        return problems
    end)
end

---The built-in os functions whose bare call makes the name os taken.
local BUILTIN_OS_CALLS = { "time", "date", "clock", "difftime" }

---The testing functions a test file picks out on one line.
local TESTING_CALLS = { "test", "eq", "ok", "raises" }

type Binding = {
    ---the line of the require
    line: number,
    ---the local the module is bound to
    name: string,
    ---the module path with its alias, such as @dev/os
    module: string,
}

local function require_bindings(lines: { string }): { Binding }
    local found: { Binding } = {}
    for number, line in ipairs(lines) do
        local name, module, alias =
            line:match('^%s*local ([%w_]+) = require%("(@(%a+)/[%w_/]+)"%)%s*$')
        if name and module and (alias == "dev" or alias == "lib") then
            found[#found + 1] = { line = number, name = name, module = module }
        end
    end
    return found
end

local function name_candidates(module: string): { string }
    local segments: { string } = {}
    for segment in module:sub(2):gmatch("[^/]+") do
        segments[#segments + 1] = segment
    end
    local found: { string } = {}
    for start = #segments, 1, -1 do
        found[#found + 1] = table.concat(segments, "_", start)
    end
    return found
end

local function calls_builtin_os(lines: { string }): boolean
    for _, line in ipairs(lines) do
        for _, call in ipairs(BUILTIN_OS_CALLS) do
            if (" " .. line):find(`[^%w_."'@/]os%.{call}%(`) then
                return true
            end
        end
    end
    return false
end

local function expected_name(binding: Binding, all: { Binding }, builtin_os: boolean): string
    local options = name_candidates(binding.module)
    for _, option in ipairs(options) do
        local taken = option == "os" and builtin_os
        for _, other in ipairs(all) do
            if other.module ~= binding.module and other.name == option then
                taken = true
            end
        end
        if not taken then
            return option
        end
    end
    return options[#options]
end

local function require_name_problems(lines: { string }): { string }
    -- Read the requires, and the names a local must not take
    local all = require_bindings(lines)
    local builtin_os = calls_builtin_os(lines)
    local by_line: { [number]: Binding } = {}
    local bound: { [string]: boolean } = {}
    for _, binding in ipairs(all) do
        by_line[binding.line] = binding
        if not binding.name:find("^%u") then
            bound[binding.name] = true
        end
    end

    -- Report a require whose local is not the first free name, and a local that hides one
    local problems: { string } = {}
    for number, line in ipairs(lines) do
        local binding = by_line[number]
        if binding then
            local expected = expected_name(binding, all, builtin_os)
            if bound[binding.name] and expected ~= binding.name then
                problems[#problems + 1] =
                    `{number}: {binding.name} binds {binding.module}, bind {expected}`
            end
        else
            local name = line:match("^local function ([%w_]+)")
                or line:match("^local ([%w_]+)[ ,=:]")
            if name and bound[name] then
                problems[#problems + 1] = `{number}: {name} hides the require bound to it`
            end
        end
    end
    return problems
end

local function testing_line_problems(lines: { string }): { string }
    local problems: { string } = {}
    for number, line in ipairs(lines) do
        for _, call in ipairs(TESTING_CALLS) do
            if line:find(`^%s*testing%.{call}%f[%W]`) then
                problems[#problems + 1] = `{number}: pick {call} from testing on one line`
            end
        end
    end
    return problems
end

local function check_require_names(state: State)
    local lint = state.lint
    lint:step("require names")
    for _, file in ipairs(state_luau(state)) do
        local lines = split_lines(read(state, file))
        for _, problem in ipairs(require_name_problems(lines)) do
            lint:fail("require names", `{file}:{problem}`)
        end
        if file:find("_test%.luau$") and not ("/" .. file):find("/fixtures/", 1, true) then
            for _, problem in ipairs(testing_line_problems(lines)) do
                lint:fail("require names", `{file}:{problem}`)
            end
        end
    end
end

type RuleId = {
    ---the repo-relative path of the YAML file
    file: string,
    ---the rule id the file names
    id: string,
}

local function rule_ids(state: State, dir: string): { RuleId }
    local found: { RuleId } = {}
    local names: { string } = fs.list(fs.join(state.root, dir)) or {}
    table.sort(names)
    for _, name in ipairs(names) do
        local text = if name:find("%.yml$") then fs.read(fs.join(state.root, dir, name)) else nil
        local id = if text then ("\n" .. text):match("\nid:[ \t]*([%w_%-]+)") else nil
        if id then
            table.insert(found, { file = `{dir}/{name}`, id = id })
        end
    end
    return found
end

local function check_rule_test_ids(state: State)
    local RULES_DIR = ".dev/ast-grep/rules"
    local RULE_TEST_DIR = ".dev/ast-grep/rule-test"
    local lint = state.lint
    lint:step("ast-grep rule ids")
    local defined: { [string]: boolean } = {}
    for _, rule in ipairs(rule_ids(state, RULES_DIR)) do
        defined[rule.id] = true
    end
    for _, test in ipairs(rule_ids(state, RULE_TEST_DIR)) do
        if not defined[test.id] then
            lint:fail(
                "ast-grep rule ids",
                `{test.file}: rule test names id {test.id}, which no file under rules/ defines`
            )
        end
    end
end

local function pattern(state: State, name: string, regex: string, message: string)
    if #state.rs_files == 0 then
        return
    end
    state.lint:step(name)
    for _, hit in ipairs(state.lint:grep(regex, state.rs_files)) do
        state.lint:fail(name, `{hit.file}:{hit.line}: {message}`)
    end
end

local function yq(state: State, ...: string): string
    local out = os.capture({ "yq", ... }, { cwd = state.root })
    return (out:gsub("\n+$", ""))
end

local function names(state: State, ...: string): { string }
    local out: { string } = {}
    for name in yq(state, ...):gmatch("[^\n]+") do
        out[#out + 1] = (name:gsub('"', ""))
    end
    return out
end

local function field(state: State, file: string, path: string): string
    return yq(state, "-r", "-p", "toml", "-o", "json", `{path} // ""`, file)
end

local function published(state: State, manifest: string): boolean
    local value: string
    if yq(state, "-p", "toml", "-o", "yaml", ".package.publish | kind", manifest) == "map" then
        value =
            yq(state, "-p", "toml", "-o", "json", "-I0", ".workspace.package.publish", "Cargo.toml")
    else
        value = yq(state, "-p", "toml", "-o", "json", "-I0", ".package.publish", manifest)
    end
    return value ~= "false" and value ~= "[]"
end

local function resolve(state: State, manifest: string, key: string): string
    local path = `.package["{key}"]`
    if yq(state, "-p", "toml", "-o", "yaml", `{path} | kind`, manifest) == "map" then
        return field(state, "Cargo.toml", `.workspace.package["{key}"]`)
    end
    return field(state, manifest, path)
end

local function check_edition(state: State, manifest: string)
    local edition = resolve(state, manifest, "edition")
    if edition ~= EDITION then
        local shown = if edition == "" then "unset" else edition
        state.lint:fail("manifests", `{manifest}: edition is '{shown}', want {EDITION}`)
    end
end

local function check_rust_version(state: State, manifest: string)
    local rust_version = resolve(state, manifest, "rust-version")
    if not published(state, manifest) then
        if fs.is_file(`{state.root}/rust-toolchain.toml`) and rust_version ~= "" then
            state.lint:fail(
                "manifests",
                `{manifest}: declares rust-version {rust_version}, \z
                but the crate sets publish = false, \z
                so remove it and let rust-toolchain.toml pin the compiler`
            )
        end
    elseif rust_version == "" then
        state.lint:fail(
            "manifests",
            `{manifest}: declares no rust-version, but the crate is published, \z
            and it does not set publish = false`
        )
    end
end

local function check_manifest(state: State, manifest: string)
    -- Hold the yq queries the manifest checks run
    local DEPENDENCY_TABLES = [=[[.dependencies, .["dev-dependencies"], .["build-dependencies"],
     .workspace.dependencies]]=]
    local UNPINNED = DEPENDENCY_TABLES
        .. [=[ | .[] | select(. != null) | to_entries | .[]
    | select(.value | tag == "!!map") | select(.value.path != null)
    | select((.value.version // "") | test("^=") | not) | .key]=]
    local BANNED = [=[[.dependencies, .["dev-dependencies"], .["build-dependencies"],
     .workspace.dependencies, ((.target // {}) | .[] | .dependencies)]
    | .[] | select(. != null) | keys | .[]
    | select(test("^(once_cell|lazy_static|async-trait)$"))]=]
    local THISERROR = [=[[.dependencies, ((.target // {}) | .[] | .dependencies)]
    | .[] | select(. != null) | keys | .[]
    | select(. == "thiserror")]=]

    -- Reject a path dependency with no exact version
    for _, dep in ipairs(names(state, "-p", "toml", "-o", "json", UNPINNED, manifest)) do
        state.lint:fail(
            "manifests",
            `{manifest}: path dependency '{dep}' needs an exact version, \z
            such as version = "=1.2.3"`
        )
    end

    -- Reject a banned dependency
    for _, dep in ipairs(names(state, "-p", "toml", "-o", "json", BANNED, manifest)) do
        if dep == "async-trait" then
            state.lint:fail(
                "manifests",
                `{manifest}: depends on async-trait, write async trait methods as native async fn`
            )
        else
            state.lint:fail("manifests", `{manifest}: depends on {dep}, use std::sync::LazyLock`)
        end
    end

    -- Reject thiserror in a published library crate
    local thiserror = #names(state, "-p", "toml", "-o", "json", THISERROR, manifest) > 0
    local has_lib = fs.is_file(fs.join(state.root, fs.dirname(manifest), "src/lib.rs"))
    if thiserror and has_lib and published(state, manifest) then
        state.lint:fail(
            "thiserror",
            `{manifest}: a library crate depends on thiserror, \z
            write the error type by hand with Display and Error impls`
        )
    end

    -- Check the edition and rust-version
    if yq(state, "-p", "toml", "-o", "yaml", ".package | kind", manifest) ~= "map" then
        local edition = field(state, manifest, ".workspace.package.edition")
        if edition ~= "" and edition ~= EDITION then
            state.lint:fail("manifests", `{manifest}: edition is {edition}, want {EDITION}`)
        end
        return
    end
    check_edition(state, manifest)
    check_rust_version(state, manifest)
end

local function mentions_debug_assertions(state: State): boolean
    for _, file in ipairs(state.rs_files) do
        if read(state, file):find("debug_assertions", 1, true) then
            return true
        end
    end
    return false
end

local function derive_in_order(text: string): boolean
    ---Derive traits in their required order
    local CANONICAL =
        { "Copy", "Clone", "Debug", "Default", "PartialEq", "Eq", "PartialOrd", "Ord", "Hash" }
    local list = text:match("derive%(([^)]*)")
    local last = 0
    for trait in (list or ""):gmatch("[^,]+") do
        local name = trait:gsub("%s", ""):match("[^:]*$")
        for index, canonical in ipairs(CANONICAL) do
            if canonical == name then
                if index < last then
                    return false
                end
                last = index
            end
        end
    end
    return true
end

local function check_derive_order(state: State)
    state.lint:step("derive order")
    for _, hit in ipairs(state.lint:grep([[derive\(]], state.rs_files)) do
        if not derive_in_order(hit.text) then
            state.lint:fail(
                "derive order",
                `{hit.file}:{hit.line}: derive list out of order, \z
                want Copy, Clone, Debug, Default, PartialEq, Eq, PartialOrd, Ord, Hash:{hit.text}`
            )
        end
    end
end

local function module_docs_run(state: State, file: string, start: number, count: number)
    if count > 0 and count < 4 then
        state.lint:fail(
            "module docs",
            `{file}:{start}: //! block is {count} lines, \z
            make it a 4+ line essay with a # section for an API module, \z
            or replace it with one /// line at the pub mod declaration`
        )
    end
end

local function check_module_docs(state: State, file: string)
    local name = fs.basename(file)
    if name == "lib.rs" or name == "main.rs" then
        return
    end
    local start, count, prev = 0, 0, 0
    local number = 0
    for line in (`{read(state, file)}\n`):gmatch("([^\n]*)\n") do
        number += 1
        if line:find("^%s*//!") then
            if count > 0 and number == prev + 1 then
                count += 1
            else
                module_docs_run(state, file, start, count)
                count = 1
                start = number
            end
            prev = number
        end
    end
    module_docs_run(state, file, start, count)
end

local function check_cfg_imports(state: State, file: string)
    local number = 0
    local cfg_line: number? = nil
    for line in (`{read(state, file)}\n`):gmatch("([^\n]*)\n") do
        number += 1
        if line:sub(1, 6) == "#[cfg(" then
            cfg_line = cfg_line or number
        elseif line:sub(1, 2) ~= "#[" then
            if cfg_line and line:sub(1, 4) == "use " then
                state.lint:fail(
                    "cfg imports",
                    `{file}:{cfg_line}: a #[cfg] use sits at the top level of the file, \z
                    move it into the mod or function it serves`
                )
            end
            cfg_line = nil
        end
    end
end

local function crate_of(state: State, file: string): string
    local crate = fs.dirname(file)
    while crate ~= "." and not fs.is_file(fs.join(state.root, crate, "Cargo.toml")) do
        crate = fs.dirname(crate)
    end
    return crate
end

local function check_unsafe(state: State)
    local ALLOWED_UNSAFE = [=[.workspace.metadata.style["allow-unsafe"] // [] | .[]
    | sub("^\./", "") | sub("/$", "")]=]
    state.lint:step("unsafe")
    local allowed: { [string]: boolean } = {}
    local listed = names(state, "-p", "toml", "-o", "json", ALLOWED_UNSAFE, "Cargo.toml")
    for _, crate in ipairs(listed) do
        allowed[crate] = true
    end
    local regex = [[^\s*#!?\[.*\b(allow|expect)\s*\([^)]*\bunsafe_code\b]]
    for _, hit in ipairs(state.lint:grep(regex, state.rs_files)) do
        local file = hit.file:gsub("^%./", "")
        local crate = crate_of(state, file)
        if not allowed[crate] then
            state.lint:fail(
                "unsafe",
                `{file}:{hit.line}: allows unsafe_code, but \z
                [workspace.metadata.style] allow-unsafe in Cargo.toml \z
                does not list the crate at '{crate}', and only the owner adds one`
            )
        end
    end
end

local function fetch_deny_data(state: State): boolean
    local FETCH_ATTEMPTS = 4
    local FETCH_WAIT_SECS = 5
    local lint = state.lint
    lint:step("cargo deny fetch")
    for attempt = 1, FETCH_ATTEMPTS do
        if os.run({ "cargo", "deny", "fetch", "all" }, { cwd = state.root }) == 0 then
            return true
        end
        if attempt < FETCH_ATTEMPTS then
            os.nap(FETCH_WAIT_SECS)
        end
    end
    lint:fail(
        "cargo deny fetch",
        `The cargo-deny data could not be fetched after {FETCH_ATTEMPTS} attempts.`
    )
    return false
end

local function has_nightly(state: State, pin: string): boolean
    local probe = os.run(
        { "cargo", `+{pin}`, "fmt", "--version" },
        { cwd = state.root, stdout = "null", stderr = "null" }
    )
    return probe == 0
end

local function install_nightly(state: State, pin: string): boolean
    state.lint:step("rustup install")
    local install = os.run(
        { "rustup", "toolchain", "install", pin, "--profile", "minimal", "--component", "rustfmt" },
        { cwd = state.root }
    )
    return install == 0 and has_nightly(state, pin)
end

local function stylua_is_pinned(state: State): boolean
    -- Pass when the repo pins no stylua version, or the installed one is the pinned one
    local want = read(state, ".dev/stylua-version"):match("^%s*(%S+)")
    if not want then
        return true
    end
    local out = os.capture({ "stylua", "--version" }, { cwd = state.root })
    local found = out:match("(%d+%.%d+%.%d+%S*)")
    if found == want then
        return true
    end
    local have = if found then `is {found}` else "has an unknown version"
    state.lint:fail(
        "stylua",
        `The installed stylua {have}, but \`.dev/stylua-version\` pins {want}. `
            .. "Install the pinned version as CONTRIBUTING.md describes."
    )
    return false
end

local function check_fmt(state: State)
    -- Check formatting with nightly rustfmt, installing it under CI, or note that it is missing
    local lint = state.lint
    local pin = read(state, ".dev/rust-nightly"):match("^%s*(%S+)")
    local ci = os.getenv("CI")
    local in_ci = ci ~= nil and ci ~= ""
    if not pin then
        lint:fail(
            "cargo fmt",
            "The `.dev/rust-nightly` file is missing or empty. Run `dev sync` to write it."
        )
        return
    end
    local ready = has_nightly(state, pin)
    if not ready and in_ci then
        ready = install_nightly(state, pin)
        if not ready then
            lint:fail("cargo fmt", `The {pin} nightly rustfmt could not be installed with rustup.`)
        end
    end
    if ready then
        lint:check("cargo fmt", { "cargo", `+{pin}`, "fmt", "--check" })
    elseif not in_ci then
        lint:missing("nightly rustfmt", `Install {pin} with its rustfmt component.`, "cargo fmt")
    end
end

local function has_dev_lua(state: State): boolean
    return #state.lint:dev_lua() > 0
end

local function has_dev_luau(state: State): boolean
    local _, luau = lintset.split_lua(state.lint:dev_lua())
    return #luau > 0 and state.lint.report == nil
end

local function check_stylua(state: State)
    local lint = state.lint
    if stylua_is_pinned(state) then
        lint:check(
            "stylua",
            lintset.with_files(
                { "stylua", "--check", "--config-path", "stylua.toml" },
                lint:dev_lua()
            )
        )
    end
end

local CI_TYPES = "ci project update"

local function is_ci_pipeline(file: string): boolean
    return file:find("^%.ci/.+%.luau$") ~= nil and file:find("^%.ci/types/") == nil
end

---Write ci's Luau types, which the `.ci` pipelines read through `require("@ci")`.
---
---The command rewrites `.ci/types/ci.luau` and `.ci/types/.gitignore` and merges `.ci/.luaurc`, and
---it has no dry run, so the progress line names those writes.
---@return whether the types are in place and the pipelines can be analyzed
local function write_ci_types(state: State): boolean
    -- Stop at one line when ci is missing, which would fail every require of @ci
    local lint = state.lint
    if not lint:have("ci", "Install ci and put it on PATH.", CI_TYPES) then
        return false
    end

    -- Run the command in the project root
    lint:step(
        `{CI_TYPES} (rewrites .ci/types/ci.luau and .ci/types/.gitignore, merges .ci/.luaurc)`
    )
    local code = os.run({ "ci", "project", "update" }, { cwd = state.root })
    if code ~= 0 then
        lint:fail(CI_TYPES, "The command `ci project update` exited " .. code .. ".")
        return false
    end
    return true
end

local function check_luau_analyze(state: State)
    local lint = state.lint
    local all = lint:dev_lua()
    local others: { string } = {}
    for _, file in ipairs(all) do
        if not is_ci_pipeline(file) then
            others[#others + 1] = file
        end
    end

    -- Leave the pipelines out of the analysis when their types could not be written
    if #others < #all and not write_ci_types(state) then
        all = others
    end
    lint:luau_analyze(all)
end

local function check_clippy(state: State)
    state.lint:check(
        "cargo clippy",
        { "cargo", "clippy", "--all-targets", "--all-features", "--", "-D", "warnings" }
    )
end

local function check_clippy_release(state: State)
    -- Run clippy again on the release build when a source mentions debug assertions
    if mentions_debug_assertions(state) then
        state.lint:check("cargo clippy release", {
            "cargo",
            "clippy",
            "--release",
            "--all-targets",
            "--all-features",
            "--",
            "-D",
            "warnings",
        })
    end
end

local function check_ast_grep_scan(state: State)
    if #state.rs_files > 0 then
        local scan = { "ast-grep", "scan", "--config", "sgconfig.yml" }
        state.lint:check("ast-grep scan", lintset.with_files(scan, state.rs_files))
    end
end

local function check_ast_grep_test(state: State)
    state.lint:check("ast-grep test", { "ast-grep", "test", "--config", "sgconfig.yml" })
end

local function check_sort(state: State)
    state.lint:check("cargo sort", { "cargo", "sort", "--check", "--workspace" })
end

local function check_deny(state: State)
    -- Check the dependencies with cargo deny, fetching its data first with retries
    local fetched = true
    if os.getenv("CARGO_NET_OFFLINE") ~= "true" then
        fetched = fetch_deny_data(state)
    end
    if fetched then
        local check = { "cargo", "deny", "--offline", "check", "-W", "unmaintained" }
        state.lint:check("cargo deny", check)
    end
end

local function check_manifests(state: State)
    local lint = state.lint
    local manifests = lint:files({ "Cargo.toml" })
    table.sort(manifests)
    lint:step("manifests")
    for _, manifest in ipairs(manifests) do
        check_manifest(state, manifest)
    end
end

local function check_module_docs_all(state: State)
    state.lint:step("module docs")
    for _, file in ipairs(state.rs_files) do
        check_module_docs(state, file)
    end
end

local function check_cfg_imports_all(state: State)
    state.lint:step("cfg imports")
    for _, file in ipairs(state.rs_files) do
        check_cfg_imports(state, file)
    end
end

local function check_comment_periods(state: State)
    state.lint:step("comment periods")
    for _, file in ipairs(state.rs_files) do
        for _, number in ipairs(lintset.periods(read(state, file))) do
            state.lint:fail(
                "comment periods",
                `{file}:{number}: a // one-liner ends in a period, drop it`
            )
        end
    end
end

local function holds_no_row(state: State, name: string): boolean
    local rows, why = baseline.read(state.root)
    return why == nil and state.lint.report == nil and next(baseline.allowed(rows, name)) == nil
end

local function check_comment_runs(state: State)
    -- Start the step and count the runs of the Rust files
    local lint = state.lint
    lint:step("comment runs")
    local scan = assert(lintset.scanner(lintset.CHECK_RUNS, "//"))
    local found = 0
    for _, file in ipairs(state.rs_files) do
        found += #scan(file, read(state, file))
    end

    -- Pass with one line while old runs exist and the repo holds no row for them
    if found > 0 and holds_no_row(state, lintset.CHECK_RUNS) then
        command.note(
            `The comment runs check found {found} runs and the baseline holds no row for it. `
                .. 'Run dev baseline adopt "comment runs" to record them, then the check enforces.'
        )
        return
    end

    -- Hold the hits back to be judged against the baseline rows
    lint:baseline(lintset.CHECK_RUNS)
    for _, file in ipairs(state.rs_files) do
        lint:comment_runs(file, "//")
    end
end

local function check_getters(state: State)
    pattern(
        state,
        "getters",
        [[^\s*pub(\([^)]*\))?\s+(const\s+|async\s+|unsafe\s+)*fn\s+get_]],
        "pub fn get_ names an accessor with a verb, name it after the noun"
    )
end

local function check_doc_headings(state: State)
    pattern(
        state,
        "doc headings",
        [[^\s*//[/!]\s*##+\s]],
        "a doc comment heading below h1, use a single # section"
    )
end

local function check_comment_spacing(state: State)
    local lint = state.lint
    lint:step("comment spacing")
    for _, file in ipairs(lint:files({ "*.rs", "*.lua", "*.luau", "*.sh" })) do
        if file:find("%.rs$") then
            lint:comment_spacing(file, "//")
        elseif file:find("%.luau?$") then
            lint:comment_spacing(file, "--")
        else
            lint:comment_spacing(file, "#")
        end
    end
end

local function check_stanza_headers(state: State)
    local lint = state.lint
    lint:step("stanza headers")
    lint.skip_hidden = true
    for _, file in ipairs(lint:all_lua()) do
        lint:stanza_headers(file)
    end
    lint.skip_hidden = false
end

local function check_strict(state: State)
    check_strict_directive(state, state.lint:dev_lua())
end

local function check_luau_annotations(state: State)
    local lint = state.lint
    lint:step("luau annotations")
    for _, hit in ipairs(lint:grep(ANNOTATION, state_luau(state))) do
        lint:fail(
            "luau annotations",
            `{hit.file}:{hit.line}: a ---@ type line in a .luau file, write a type alias`
        )
    end
end

local function is_prose_file(file: string): boolean
    return file:find("^docs/") ~= nil
        or file:find("^%.dev/help/") ~= nil
        or file:find("^README[^/]*%.md$") ~= nil
end

local function prose_hits(state: State): { string }
    local hits: { string } = {}
    for _, file in ipairs(state.lint:files({ "*.md" }, { hidden = true })) do
        if is_prose_file(file) then
            for _, hit in ipairs(prose.check(read(state, file), prose.kind_of(file))) do
                hits[#hits + 1] = `{file}:{hit.line}: {hit.rule} "{hit.text}"`
            end
        end
    end
    return hits
end

local function check_prose(state: State)
    -- Start the step and collect the hits of the README, the docs and the help pages
    local lint = state.lint
    lint:step("prose")
    local hits = prose_hits(state)

    -- Pass with one line while the repo holds no prose row, unless a baseline run counts the hits
    if holds_no_row(state, "prose") then
        if #hits > 0 then
            command.note(
                `The prose check found {#hits} hits and the baseline holds no prose row. `
                    .. "Run dev baseline adopt prose to record them, and the check then enforces."
            )
        end
        return
    end

    -- Hold the hits back to be judged against the baseline rows
    lint:baseline("prose")
    for _, hit in ipairs(hits) do
        lint:fail("prose", hit)
    end
end

local function check_standalone(state: State)
    state.lint:standalone()
end

local HOOK_WORD = "hook"

local HOOK_CATEGORY = "project"

local HOOK_NAME = "project lint"

local function run_project(state: State, name: string, run: lintset.LintProject)
    -- Run the project check and report a raise as one failure
    local lint = state.lint
    local hook_ctx: lintset.LintProjectCtx =
        { root = state.root, verbose = lint.verbose, change = state.change }
    local ok, err = pcall(run, lint, hook_ctx)
    if not ok then
        lint:step(name)
        lint:fail(name, `.dev/project/lint.luau: {tostring(err)}`)
    end
end

local function project_checks(module: lintset.LintModule?): { lintset.Check<State> }
    -- Take no check from a project with no module
    if module == nil then
        return {}
    end

    -- Run a module that returns a function as one heavy check, since its cost is unknown
    if typeof(module) == "function" then
        local run = module :: lintset.LintProject
        return {
            {
                word = HOOK_WORD,
                category = HOOK_CATEGORY,
                description = "Run the function that .dev/project/lint.luau returns",
                heavy = true,
                run = function(state: State)
                    run_project(state, HOOK_NAME, run)
                end,
            },
        }
    end

    -- Add each check a module lists to the table
    local checks: { lintset.Check<State> } = {}
    for _, entry in ipairs(module :: { lintset.ProjectCheck }) do
        checks[#checks + 1] = {
            word = entry.word,
            category = entry.category,
            judges = entry.judges,
            globs = entry.globs,
            description = entry.description,
            fix = entry.fix,
            needs = entry.needs,
            heavy = entry.heavy,
            here = entry.here,
            run = function(state: State)
                run_project(state, entry.word, entry.run)
            end,
        }
    end
    return checks
end

---The cargo tool, which the fmt, clippy, sort and deny checks start.
local NEED_CARGO: lintset.Need = { binary = "cargo", hint = "Install Rust with rustup." }

---The stylua tool, which the stylua check starts.
local NEED_STYLUA: lintset.Need = { binary = "stylua", hint = "Install stylua and put it on PATH." }

---The luau-analyze tool, which the luau-analyze check starts.
local NEED_ANALYZE: lintset.Need =
    { binary = "luau-analyze", hint = "Install luau and put it on PATH." }

---The ast-grep tool, which the ast-grep scan and test checks start.
local NEED_AST_GREP: lintset.Need =
    { binary = "ast-grep", hint = "Install ast-grep and put it on PATH." }

---The cargo-sort tool, which the sort check starts.
local NEED_SORT: lintset.Need =
    { binary = "cargo-sort", hint = "Install cargo-sort and put it on PATH." }

---The cargo-deny tool, which the deny check starts.
local NEED_DENY: lintset.Need =
    { binary = "cargo-deny", hint = "Install cargo-deny and put it on PATH." }

---The rg tool, which every check that searches the sources starts.
local NEED_RG: lintset.Need = { binary = "rg", hint = "Install rg and put it on PATH." }

---The yq tool, which the manifests and unsafe checks start.
local NEED_YQ: lintset.Need = { binary = "yq", hint = "Install yq and put it on PATH." }

local FIX_FMT = "dev fmt"

---The checks of the Rust set in the order they run, each with its word and its category.
---
---Only clippy is heavy, since it builds the crate, and a check without `needs` starts no tool.
local CHECKS: { lintset.Check<State> } = {
    {
        word = "fmt",
        category = "tools",
        judges = "tree",
        description = "Check the Rust sources against the pinned nightly rustfmt",
        fix = FIX_FMT,
        run = check_fmt,
        needs = { NEED_CARGO },
    },
    {
        word = "stylua",
        category = "tools",
        judges = "files",
        globs = { "*.lua", "*.luau" },
        description = "Check the Lua and Luau under .dev and .ci against the pinned stylua",
        fix = FIX_FMT,
        run = check_stylua,
        applies = has_dev_lua,
        needs = { NEED_STYLUA },
    },
    {
        word = "luau-analyze",
        category = "tools",
        judges = "files",
        globs = { "*.luau" },
        description = "Type check the Luau under .dev and the ci pipelines with luau-analyze",
        run = check_luau_analyze,
        applies = has_dev_luau,
        needs = { NEED_ANALYZE },
    },
    {
        word = "cargo-clippy",
        category = "clippy",
        judges = "tree",
        description = "Fail on a clippy warning in the workspace with every feature on",
        run = check_clippy,
        needs = { NEED_CARGO },
        heavy = true,
    },
    {
        word = "cargo-clippy-release",
        category = "clippy",
        judges = "tree",
        description = "Fail on a clippy warning in the release build "
            .. "when a source tests debug assertions",
        run = check_clippy_release,
        needs = { NEED_CARGO },
        heavy = true,
    },
    {
        word = "ast-grep-scan",
        category = "ast-grep",
        judges = "files",
        globs = { "*.rs" },
        description = "Fail on a source that breaks a rule of the ast-grep config",
        run = check_ast_grep_scan,
        needs = { NEED_AST_GREP },
    },
    {
        word = "ast-grep-test",
        category = "ast-grep",
        judges = "tree",
        description = "Run the tests of every ast-grep rule",
        run = check_ast_grep_test,
        needs = { NEED_AST_GREP },
    },
    {
        word = "ast-grep-rule-ids",
        category = "ast-grep",
        judges = "tree",
        description = "Fail on an ast-grep rule test whose rule id no rules file defines",
        run = check_rule_test_ids,
    },
    {
        word = "sort",
        category = "tools",
        judges = "tree",
        description = "Check that the Cargo manifests of the workspace are sorted",
        run = check_sort,
        needs = { NEED_CARGO, NEED_SORT },
    },
    {
        word = "deny",
        category = "tools",
        judges = "tree",
        description = "Refuse a dependency that the cargo deny config bans",
        run = check_deny,
        needs = { NEED_CARGO, NEED_DENY },
    },
    {
        word = "manifests",
        category = "rust",
        judges = "files",
        globs = { "Cargo.toml" },
        description = "Check each manifest for edition 2024, "
            .. "a rust-version on a published crate only, exact versions on path dependencies, "
            .. "and no banned or library thiserror dependency",
        run = check_manifests,
        needs = { NEED_YQ },
    },
    {
        word = "derive-order",
        category = "rust",
        judges = "files",
        globs = { "*.rs" },
        description = "Require each derive list to name its traits in the style order",
        run = check_derive_order,
        needs = { NEED_RG },
    },
    {
        word = "module-docs",
        category = "rust",
        judges = "files",
        globs = { "*.rs" },
        description = "Require a //! block of four lines or more "
            .. "in a module bar lib.rs and main.rs",
        run = check_module_docs_all,
    },
    {
        word = "cfg-imports",
        category = "rust",
        judges = "files",
        globs = { "*.rs" },
        description = "Refuse a #[cfg] use at the top level of a Rust file",
        run = check_cfg_imports_all,
    },
    {
        word = "comment-periods",
        category = "comments",
        judges = "files",
        globs = { "*.rs" },
        description = "Refuse a period at the end of a one-line // comment",
        fix = FIX_FMT,
        run = check_comment_periods,
    },
    {
        word = "comment-runs",
        category = "comments",
        judges = "files",
        globs = { "*.rs" },
        description = "Refuse a run of three // comment lines or more unless it is a numbered list",
        run = check_comment_runs,
    },
    {
        word = "getters",
        category = "rust",
        judges = "files",
        globs = { "*.rs" },
        description = "Refuse a public function named get_ and a noun",
        run = check_getters,
        needs = { NEED_RG },
    },
    {
        word = "doc-headings",
        category = "rust",
        judges = "files",
        globs = { "*.rs" },
        description = "Refuse a heading below h1 in a doc comment",
        run = check_doc_headings,
        needs = { NEED_RG },
    },
    {
        word = "comment-spacing",
        category = "comments",
        judges = "files",
        globs = { "*.rs", "*.lua", "*.luau", "*.sh" },
        description = "Require a blank line above a full-line comment that follows code",
        run = check_comment_spacing,
    },
    {
        word = "unsafe",
        category = "rust",
        judges = "files",
        globs = { "*.rs" },
        description = "Refuse unsafe_code in a crate that allow-unsafe in Cargo.toml lacks",
        run = check_unsafe,
        needs = { NEED_RG, NEED_YQ },
    },
    {
        word = "stanza-headers",
        category = "comments",
        judges = "files",
        globs = { "*.lua", "*.luau" },
        description = "Require an intent comment above each block of a Lua function "
            .. "with three or more, "
            .. "and refuse a table.concat entry that ends in a newline in a test",
        run = check_stanza_headers,
    },
    {
        word = "strict-directive",
        category = "lua",
        judges = "files",
        globs = { "*.luau" },
        description = "Require --!strict, or --!nonstrict with a reason, "
            .. "in the .luau under .dev and .ci, "
            .. "and refuse --!nocheck",
        run = check_strict,
    },
    {
        word = "luau-param-docs",
        category = "lua",
        judges = "files",
        globs = { "*.luau" },
        description = "Require a lowercase start, no final period and no type word in a ---@param "
            .. "or ---@return description",
        run = check_luau_param_docs,
    },
    {
        word = "luau-field-docs",
        category = "lua",
        judges = "files",
        globs = { "*.luau" },
        description = "Require a doc line above each field of a Luau type",
        run = check_luau_field_docs,
    },
    {
        word = "luau-opts",
        category = "lua",
        judges = "files",
        globs = { "*.luau" },
        description = "Refuse a Luau parameter named o, which an options table calls opts",
        run = check_luau_opts,
    },
    {
        word = "luau-callback-types",
        category = "lua",
        judges = "files",
        globs = { "*.luau" },
        description = "Require a type on each parameter of an anonymous Luau function",
        run = check_luau_callback_types,
    },
    {
        word = "luau-summary",
        category = "lua",
        judges = "files",
        globs = { "*.luau" },
        description = "Refuse a period at the end of a command spec summary",
        run = check_luau_summary,
    },
    {
        word = "luau-summaries",
        category = "lua",
        judges = "files",
        globs = { "*.luau" },
        description = "Require a period at the end of a Luau doc summary",
        fix = FIX_FMT,
        run = check_luau_summaries,
    },
    {
        word = "require-names",
        category = "lua",
        judges = "files",
        globs = { "*.luau" },
        description = "Bind a Luau require to the first free name, let no local hide it, "
            .. "and pick test, eq, ok and raises from testing on one line",
        run = check_require_names,
    },
    {
        word = "luau-annotations",
        category = "lua",
        judges = "files",
        globs = { "*.luau" },
        description = "Refuse a ---@ type line in a Luau file, where a type alias goes",
        run = check_luau_annotations,
        needs = { NEED_RG },
    },
    {
        word = "prose",
        category = "docs",
        judges = "files",
        globs = { "*.md" },
        description = "Run the mechanical prose rules over the README, docs and help pages",
        run = check_prose,
    },
    {
        word = "standalone-shell",
        category = "shell",
        judges = "tree",
        description = "Refuse shell outside .dev/standalone, .dev/commands and .dev/helpers, "
            .. "and a bad standalone header",
        run = check_standalone,
    },
}

type LintOpts = {
    ---the words of the checks and categories to run, none for all
    only: { string }?,
    ---the words of the checks and categories to leave out
    skip: { string }?,
    ---print the check table in place of a run
    list: boolean?,
    ---the word of a check or category to describe in place of a run
    explain: string?,
    ---the revision whose change the run judges, nil for the working tree
    rev: string?,
}

local function run_lint(
    checks: { lintset.Check<State> },
    opts: LintOpts,
    paths: { string },
    ctx: command.Ctx
): number
    -- Describe the check or category that `--explain` names and run none
    if opts.explain then
        local lines, reason = lintset.explain_lines(checks, opts.explain)
        if not lines then
            return command.usage_error(ctx, reason or "The word names nothing.")
        end
        for _, line in ipairs(lines) do
            command.say(line)
        end
        return 0
    end

    -- Pick the checks the words select, or refuse the words
    local selected, why = lintset.select_checks(checks, opts.only or {}, opts.skip or {})
    if not selected then
        return command.usage_error(ctx, why or "The selection is empty.")
    end
    local picked: { lintset.Check<State> } = selected

    -- Read the revision, keep the files and change checks, and name the checks it leaves out
    local relative: { string }? = nil
    local rev_change: vcs.Change? = nil
    local rev_files: { string }? = nil
    if opts.rev then
        if #paths > 0 then
            return command.usage_error(
                ctx,
                "A path cannot run beside --rev. Name one or the other."
            )
        end
        local read, why = vcs.change_at(ctx.root, opts.rev)
        if not read then
            return command.usage_error(ctx, `The revision {opts.rev} cannot be read: {why}.`)
        end
        local narrowed, refusal = lintset.narrow_rev(picked, opts.only or {})
        if not narrowed then
            return command.usage_error(ctx, refusal or "The revision leaves no check to run.")
        end
        rev_change, picked = read, narrowed.kept
        rev_files = vcs.present(read)
        relative = rev_files
        if #narrowed.left > 0 then
            command.note(
                `The revision leaves out the tree checks: {lintset.words_of(narrowed.left)}.`
            )
        end
    elseif #paths > 0 then
        local resolved, missing = lintset.resolve_paths(ctx.root, paths)
        if not resolved then
            return command.usage_error(ctx, missing or "A path is no file or folder.")
        end
        local narrowed, refusal = lintset.narrow(picked, opts.only or {})
        if not narrowed then
            return command.usage_error(ctx, refusal or "The paths leave no check to run.")
        end
        relative, picked = resolved, narrowed.kept
        if #narrowed.left > 0 then
            command.note(
                `A path leaves out the tree and change checks: {lintset.words_of(narrowed.left)}.`
            )
        end
    end

    -- Print the picked checks in place of a run
    if opts.list then
        for _, line in ipairs(lintset.list_lines(picked)) do
            command.say(line)
        end
        return 0
    end
    if relative == nil and #picked < #checks then
        command.note(`Lint runs {#picked} of {#checks} checks on request.`)
    end

    -- Refuse a check that runs a tool over the working tree when a file differs from the revision
    if rev_change then
        local readers: { lintset.Check<State> } = {}
        for _, check in ipairs(picked) do
            local tooled = check.needs ~= nil and #check.needs > 0
            if
                tooled
                and lintset.judges_of(check) == lintset.Judges.FILES
                and lintset.tool_gap(check, lintset.on_ci()) == "run"
            then
                table.insert(readers, check)
            end
        end
        local drift = if #readers > 0 then vcs.drift(ctx.root, rev_change) else {}
        if #drift > 0 then
            return command.usage_error(
                ctx,
                `The file {drift[1]} differs between {opts.rev} and the working tree, and the checks `
                    .. `{lintset.words_of(readers)} read the working tree. Run from a workspace at `
                    .. `{opts.rev}.`
            )
        end
    end

    -- Read the working-copy change once, or leave the change checks out when none can be read
    local change: vcs.Change? = rev_change
    local judging: { lintset.Check<State> } = {}
    for _, check in ipairs(picked) do
        if rev_change == nil and lintset.judges_of(check) == lintset.Judges.CHANGE then
            table.insert(judging, check)
        end
    end
    if #judging > 0 then
        local read, why = vcs.change(ctx.root)
        if read then
            change = read
        else
            command.note(
                `The change checks are left out: {lintset.words_of(judging)}. `
                    .. `No change can be read here, since {why}.`
            )
            local kept: { lintset.Check<State> } = {}
            for _, check in ipairs(picked) do
                if lintset.judges_of(check) ~= lintset.Judges.CHANGE then
                    table.insert(kept, check)
                end
            end
            picked = kept
        end
    end

    -- Gather the Rust files, then run each picked check in order
    local lint = lintset.new(ctx)
    lint.paths = relative
    if rev_change then
        lint.at, lint.rev_files = rev_change.at, rev_files
    end
    local state: State = {
        lint = lint,
        root = ctx.root,
        rs_files = lint:files({ "*.rs" }),
        change = change,
    }
    local ci = lintset.on_ci()
    for _, check in ipairs(picked) do
        if check.applies and not check.applies(state) then
            continue
        end
        if relative and check.globs and #lint:files(check.globs, { hidden = true }) == 0 then
            continue
        end
        local gap, line = lintset.tool_gap(check, ci)
        if gap == "run" then
            check.run(state)
        elseif gap == "fail" then
            lint:step(check.word)
            lint:fail(check.word, line or "A tool is missing.")
        else
            command.note(line or "A tool is missing.")
        end
    end

    -- Print the failed checks and give the exit code
    return lint:finish()
end

local FMT_LONG = [[
Nightly rustfmt formats the Rust workspace, stylua formats the Lua under `.dev` and `.ci`, each
`//` one-liner then loses its trailing period, and each Luau doc summary gains the period it lacks.
Nightly is needed for the unstable rustfmt.toml options, and `.dev/rust-nightly` names the one dated
nightly that formats and checks. The command runs on this machine, never on ci.]]

local function run_fmt(_: unknown, _: unknown, ctx: lintset.FmtCtx): number
    -- Start from the project root
    local root = ctx.root

    -- Read the pinned nightly from the synced file
    local pin = (fs.read(fs.join(root, ".dev/rust-nightly")) or ""):match("^%s*(%S+)")
    if not pin then
        command.die("The `.dev/rust-nightly` file is missing or empty. Run `dev sync` to write it.")
    end

    -- Format the Rust sources with the pinned nightly rustfmt
    local code = os.run({ "cargo", `+{pin}`, "fmt" }, { cwd = root })
    if code ~= 0 then
        return code or 1
    end

    -- Format the dev Lua files with stylua
    local run = lintset.new(ctx)
    local dev_lua = run:dev_lua()
    if #dev_lua > 0 then
        local argv = lintset.with_files({ "stylua", "--config-path", "stylua.toml" }, dev_lua)
        code = os.run(argv, { cwd = root })
        if code ~= 0 then
            return code or 1
        end
    end

    -- Strip the period from each one-line comment
    for _, file in ipairs(run:files({ "*.rs" })) do
        local ok, err = lintset.fix_comment_periods(root, file)
        if not ok then
            command.die(tostring(err))
        end
    end

    -- Append the period to each Luau doc summary that lacks one
    for _, file in ipairs(visible_luau(run)) do
        local ok, err = lintset.fix_summary_periods(root, file)
        if not ok then
            command.die(tostring(err))
        end
    end

    -- Run the project's own formatting steps
    local run_project: lintset.FmtProject? = lintset.project_module(root, "fmt")
    if run_project then
        return run_project(ctx) or 0
    end
    return 0
end

type FlagTable = { [string]: unknown }

type ProjectRun = (
    ctx: lintset.TestCtx,
    args: { string },
    values: { [string]: unknown }
) -> (number?, boolean?)

local TEST_LONG = [[
Nextest skips doctests, so they get their own step. Arguments go to nextest (`dev test -- -j 1
module`). A run with no filter word runs all the doctests after nextest. A run with filter words
runs `cargo test --doc` after nextest and the project module, with the words that do not name an
existing path under the project root given as filters after `--`. A run whose words all name paths
skips the doctests. A filter word is one that does not start with `-` and is not the value of a
nextest flag such as `-j 1`. A run with a filter word accepts a nextest run that finds no tests when
the project has a `.dev/project/test.luau` or a word names no path. Words that match only project
suites or doctests therefore do not fail nextest. The run still fails unless the project module
selected a suite or a doctest the filter selects ran. A module that returns no second value leaves
a filtered run with no nextest test passing, and a module that returns `false` makes it fail unless
a doctest ran. The filter works on nextest test names. To narrow a run to one file's tests,
name a test (`dev test -- lintset::`) or give a suite path (`dev test -- tests/lua/vcs_test.luau`).
A filter word with a slash, or one that ends in `.bats`, `.sh` or `.luau`, is a suite path. The run
refuses a suite path that names no file or folder under the project root with `There is no suite at
WORD.` and exit code 2 before nextest builds anything. A run whose filter words all name suite files
skips nextest when the project has a `.dev/project/test.luau`, so no nextest error line shows. A run
with no filter word still fails when nextest finds no tests. Nextest runs with `INSTA_UPDATE=new`,
so a failed run prints the path and text of each pending `.snap.new` file.

The filter word `Cargo.toml` names the crate and is no filter. A run that gives it runs the Rust
tests of the crate in full, as a run with no filter word does: nextest with no filter word, every
doctest, then the project module. Every word still reaches the project module, so a suite path
beside it still selects that suite, and the word alone selects none. Board check puts it ahead of
the suites it narrows a row to, so a narrowed row still runs every Rust test.

The project module may return a table with a `run` function and a `flags` list of dev flag tables
instead of a function. Each flag is declared on this command, and `run` gets the given values as its
third argument, keyed by flag name with each hyphen as an underscore. A flag with `remote = false`
keeps the run on this machine, and a run that gives one runs the module alone, with no nextest and
no doctests. A project flag goes before the nextest words, so the first nextest word and every
word after it belong to nextest (`dev test --live -- -j 1`).]]

local NO_TESTS_RUN = 4

local MODULE_FILE = ".dev/project/test.luau"

local MODULE_MESSAGE = `The file {MODULE_FILE} must return a function, or a table with a `
    .. "run function and an optional flags list."

local FLAGS_MESSAGE = `The flags in {MODULE_FILE} must be a list of flag tables, each `
    .. "with a name of lowercase letters, digits and hyphens that no other flag uses."

local function check_flags(value: unknown): { FlagTable }
    -- Accept a missing list as no project flags
    if value == nil then
        return {}
    end
    if typeof(value) ~= "table" then
        error(FLAGS_MESSAGE, 0)
    end

    -- Refuse a table that is not a list, then each entry that is not a flag table
    local list = value :: { [unknown]: unknown }
    local count = 0
    for _ in pairs(list) do
        count += 1
    end
    if count ~= #(value :: { unknown }) then
        error(FLAGS_MESSAGE, 0)
    end
    local flags: { FlagTable } = {}
    local seen: { [string]: boolean } = {}
    for _, flag in ipairs(value :: { unknown }) do
        local name = if typeof(flag) == "table" then (flag :: FlagTable).name else nil
        if
            typeof(name) ~= "string"
            or not string.match(name, "^[%l%d][%l%d%-]*$")
            or seen[name]
        then
            error(FLAGS_MESSAGE, 0)
        end
        seen[name] = true
        flags[#flags + 1] = flag :: FlagTable
    end
    return flags
end

local function load_project_module(root: string): (ProjectRun?, { FlagTable })
    -- Accept a missing file as no module
    local file = fs.join(root, MODULE_FILE)
    if not fs.is_file(file) then
        return nil, {}
    end

    -- Take a plain function as it is, and a table as its run and flags
    local value: unknown = runtime.dofile(file)
    if typeof(value) == "function" then
        return value :: ProjectRun, {}
    end
    if typeof(value) ~= "table" or typeof((value :: FlagTable).run) ~= "function" then
        error(MODULE_MESSAGE, 0)
    end
    local module = value :: FlagTable
    return module.run :: ProjectRun, check_flags(module.flags)
end

local function flag_key(flag: FlagTable): string
    return (string.gsub(flag.name :: string, "-", "_"))
end

---Return the values the run gave for the project flags, and whether one is a local-only flag.
local function given_values(
    flags: { FlagTable },
    opts: { [string]: unknown }
): ({ [string]: unknown }, boolean)
    local values: { [string]: unknown } = {}
    local local_only = false
    for _, flag in ipairs(flags) do
        local key = flag_key(flag)
        local value = opts[key]
        values[key] = value
        local empty = typeof(value) == "table" and next(value :: { [unknown]: unknown }) == nil
        if value ~= nil and value ~= false and not empty and flag.remote == false then
            local_only = true
        end
    end
    return values, local_only
end

local function find_pending_snapshots(root: string): { string }
    return assert(glob.walk(root, {
        hidden = true,
        gitignore = false,
        include = { "*.snap.new" },
        exclude = { "target/**" },
    }))
end

local function is_suite_path(word: string): boolean
    local SUITE_SUFFIXES = { ".bats", ".sh", ".luau" }
    if word:find("/", 1, true) then
        return true
    end
    for _, suffix in ipairs(SUITE_SUFFIXES) do
        if word:sub(-#suffix) == suffix then
            return true
        end
    end
    return false
end

local function missing_suite(root: string, filters: { string }): string?
    for _, word in ipairs(filters) do
        if is_suite_path(word) then
            local path = (word:gsub("^%./", ""):gsub("/+$", ""))
            if not fs.exists(fs.join(root, path)) then
                return word
            end
        end
    end
    return nil
end

local function all_suite_paths(filters: { string }): boolean
    for _, word in ipairs(filters) do
        if not is_suite_path(word) then
            return false
        end
    end
    return #filters > 0
end

local function clear_pending_snapshots(root: string)
    for _, path in ipairs(find_pending_snapshots(root)) do
        assert(fs.remove(fs.join(root, path)))
    end
end

local function print_pending_snapshots(root: string)
    for _, path in ipairs(find_pending_snapshots(root)) do
        local text = fs.read(fs.join(root, path)) or ""
        command.say(`pending snapshot {path}\n{text}`)
    end
end

local function run_test(
    run_project: ProjectRun?,
    flags: { FlagTable },
    opts: { [string]: unknown },
    args: { nextest: { string }? },
    ctx: lintset.TestCtx
): number
    -- Read the words and build the nextest command
    local root = ctx.root
    local words = args.nextest or {}
    local values, local_only = given_values(flags, opts)
    local flag_words, filters = lintset.split_test_words(words)
    local manifest = table.find(filters, lintset.MANIFEST_WORD) ~= nil
    local argv = { "cargo", "nextest", "run", "--all-features" }
    for _, word in ipairs(if manifest then flag_words else words) do
        argv[#argv + 1] = word
    end

    -- Run the project module alone for a given local-only flag
    if local_only and run_project then
        local project_code = run_project(ctx, words, values)
        return project_code or 0
    end

    -- Refuse a suite path that does not exist before anything builds
    local missing = missing_suite(root, filters)
    if missing then
        command.note(`There is no suite at {missing}.`)
        return 2
    end

    -- Pick the filter words that name no path, which the doctests take
    local doc_filters: { string } = {}
    for _, word in ipairs(if manifest then {} else filters) do
        if not fs.exists(fs.join(root, word)) then
            doc_filters[#doc_filters + 1] = word
        end
    end

    -- Skip nextest when the project module owns every filter word
    local suite_only = run_project ~= nil and all_suite_paths(filters)

    -- Run nextest and stop on its failure
    local code = 0
    local nextest_empty = suite_only
    if not suite_only then
        clear_pending_snapshots(root)
        local env: { [string]: string | number } = { INSTA_UPDATE = "new" }
        code = os.run(argv, { cwd = root, env = env }) or 1
        if
            code == NO_TESTS_RUN
            and not manifest
            and #filters > 0
            and (run_project or #doc_filters > 0)
        then
            nextest_empty = true
            code = 0
        end
    end
    if code ~= 0 then
        print_pending_snapshots(root)
        return code
    end

    -- Run every doctest when the run has no words or names the manifest
    if #words == 0 or manifest then
        local doc = os.run({ "cargo", "test", "--doc", "--all-features" }, { cwd = root })
        if doc ~= 0 then
            return doc or 1
        end
    end

    -- Run the project module
    local suite_selected = false
    if run_project then
        local project_code, selected = run_project(ctx, words, values)
        code = project_code or 0
        suite_selected = selected ~= false
    end

    -- Run the doctests for the filter words that name no path and count the ones that ran
    local doc_code = 0
    local doc_selected = false
    if code == 0 and #doc_filters > 0 then
        local doc = { "cargo", "test", "--doc", "--all-features", "--" }
        for _, word in ipairs(doc_filters) do
            doc[#doc + 1] = word
        end
        local out, status = os.capture(doc, { cwd = root, stderr = "stdout" })
        if out ~= "" then
            print((out:gsub("\n+$", "")))
        end
        doc_code = status or 1
        code = doc_code
        for count in out:gmatch("running (%d+) tests?") do
            if (tonumber(count) or 0) > 0 then
                doc_selected = true
            end
        end
    end

    -- Fail a filtered run that selected no test, suite or doctest
    if nextest_empty and not suite_selected and not doc_selected and doc_code == 0 then
        if run_project then
            command.say(
                "The filter matched nothing. Nextest filters by test name, so name a test or give a suite path."
            )
            code = 1
        else
            code = NO_TESTS_RUN
        end
    end

    -- Hand the exit code back to the command
    return code
end

---Fields of a command spec, as a script gives them to replace the template's.
export type Overrides = { [string]: unknown }

local function word_list(checks: { lintset.Check<State> }): string
    -- Group the check words by category, in the order the table first names each
    local LIST_COLUMNS = 90
    local order: { string } = {}
    local members: { [string]: { string } } = {}
    for _, check in ipairs(checks) do
        if not members[check.category] then
            members[check.category] = {}
            order[#order + 1] = check.category
        end
        table.insert(members[check.category], check.word)
    end

    -- Wrap each category under its own line
    local lines: { string } = { "The words, by category:" }
    for _, category in ipairs(order) do
        local items = table.clone(members[category])
        for index = 1, #items - 1 do
            items[index] ..= ","
        end
        local line = `- {category}:`
        for _, item in ipairs(items) do
            if #line + 1 + #item > LIST_COLUMNS then
                lines[#lines + 1] = line
                line = "  " .. item
            else
                line ..= " " .. item
            end
        end
        lines[#lines + 1] = line
    end
    return table.concat(lines, "\n")
end

local function build(spec: { [string]: unknown }, overrides: Overrides?): command.Spec
    for key, value in pairs(overrides or {}) do
        spec[key] = value
    end
    return command(spec)
end

local M = {}

---List the checks of the Rust set in the order they run.
---@return the table that `--only` and `--skip` select from, before a project adds its checks
function M.checks(): { lintset.Check<State> }
    return table.clone(CHECKS)
end

---Turn what a project lint module returns into checks of the table.
---@param module the function or list of checks the module returned, nil for no module
---@return the checks to add after the table
function M.project_checks(module: lintset.LintModule?): { lintset.Check<State> }
    return project_checks(module)
end

---Build the `dev lint` command of a Rust workspace.
---@param overrides spec fields that replace the template's, none when nil
---@return the spec a `.dev/commands/lint.luau` script returns
function M.lint(overrides: Overrides?): command.Spec
    -- Add the checks of the project module to the table, which raises on a repeated word
    local checks = lintset.join_checks(CHECKS, project_checks(lintset.lint_module(project.root())))

    -- Offer the words of the table, and list them under the long help by category
    local words = lintset.check_words(checks)
    return build({
        summary = "Lint the Rust workspace",
        long = `{LINT_LONG}\n\n{word_list(checks)}\n\n{LINT_BASELINE}`,
        group = "Check your work",
        checks = checks,
        flags = {
            {
                name = "only",
                kind = "string",
                list = true,
                choices = words,
                help = "run only the checks of this word",
            },
            {
                name = "skip",
                kind = "string",
                list = true,
                choices = words,
                help = "leave out the checks of this word, even one that --only names",
            },
            {
                name = "list",
                kind = "boolean",
                remote = false,
                help = "print the selected checks with category, weight and what each judges, "
                    .. "and run none",
            },
            {
                name = "explain",
                kind = "string",
                choices = words,
                remote = false,
                help = "print what one check or category is, needs and fixes with, and run none",
            },
            {
                name = "rev",
                kind = "string",
                help = "judge the change of this revision: jj revset, git commit or range",
            },
        },
        args = {
            {
                name = "paths",
                list = true,
                help = "run the file checks over the files at or under these paths",
            },
        },
        run = function(opts: LintOpts, args: { paths: { string }? }, ctx: command.Ctx): number
            return run_lint(checks, opts, args.paths or {}, ctx)
        end,
    }, overrides)
end

---Build the `dev fmt` command of a Rust workspace.
---@param overrides spec fields that replace the template's, none when nil
---@return the spec a `.dev/commands/fmt.luau` script returns
function M.fmt(overrides: Overrides?): command.Spec
    return build({
        summary = "Format the Rust workspace and the Lua under .dev and .ci",
        long = FMT_LONG,
        group = "Check your work",
        see_also = { "conventions" },
        remote = false,
        run = run_fmt,
    }, overrides)
end

---Build the `dev test` command of a Rust workspace.
---@param overrides spec fields that replace the template's, none when nil
---@return the spec a `.dev/commands/test.luau` script returns
function M.test(overrides: Overrides?): command.Spec
    local run_project, flags = load_project_module(project.root())
    return build({
        summary = "Run the Rust tests with nextest and the doctests",
        long = TEST_LONG,
        group = "Check your work",
        flags = flags :: any,
        args = { { name = "nextest", list = true, rest = true, help = "arguments for nextest" } },
        run = function(
            opts: { [string]: unknown },
            args: { nextest: { string }? },
            ctx: lintset.TestCtx
        ): number
            return run_test(run_project, flags, opts, args, ctx)
        end,
    }, overrides)
end

return M

--!strict
local command = require("@dev/command")
local os = require("@dev/os")
local fs = require("@dev/fs")
local json = require("@dev/json")
local runtime = require("@dev/runtime")
local selene = require("@dev/selene")
local standalone = require("@dev/standalone")
local baseline = require("@dev/lintset/baseline")
local vcs = require("@dev/vcs")

type LintFields = {
    ---absolute project root
    root: string,
    ---0 to 4, as `ctx.verbose` has it
    verbose: number,
    ---leave hidden paths out of `files`
    skip_hidden: boolean,
    ---the name of each failed check, in order
    failed: { string },
    ---the hit lines buffered for each baselined check, keyed by the check's name
    baselined: { [string]: { string } },
    ---the file that gets the baselined hit counts in place of a verdict, nil in a normal run
    report: string?,
    ---the paths a run narrows `files` to, relative to the root, nil for the whole tree
    paths: { string }?,
    ---the commit whose content the run judges, nil for the working tree
    at: string?,
    ---the files that commit holds among those a `--rev` run touches, nil for the working tree
    rev_files: { string }?,
}

type LintMethods = {
    ---read a project file from the working tree, or from the run's commit when it has one
    read: (self: Lint, file: string) -> (string?, string?),
    ---print the name of the check that starts
    step: (self: Lint, name: string) -> (),
    ---record a failure found by an inline check
    fail: (self: Lint, name: string, message: string) -> (),
    ---judge the hits of an inline check against `.dev/project/lint-baseline.toml` at finish
    baseline: (self: Lint, name: string) -> (),
    ---run a command in the project root and record a failure without stopping
    check: (self: Lint, name: string, argv: { string }) -> (),
    ---skip a check whose tool is missing, or fail it under CI
    missing: (self: Lint, binary: string, hint: string, name: string) -> (),
    ---say whether a tool exists, and report it as missing when it does not
    have: (self: Lint, binary: string, hint: string, name: string?) -> boolean,
    ---list the project files that match the globs, inside the run's paths when it has any
    files: (self: Lint, globs: { string }, opts: { hidden: boolean? }?) -> { string },
    ---say whether a file lies at or under one of the run's paths, true when the run has none
    covers: (self: Lint, file: string) -> boolean,
    ---type-check the `.luau` files with luau-analyze
    luau_analyze: (self: Lint, files: { string }) -> (),
    ---check the `.lua` files with the selene lints built into dev
    selene: (self: Lint, files: { string }, opts: { config: string? }?) -> (),
    ---list the Lua files under `.dev` and `.ci`
    dev_lua: (self: Lint) -> { string },
    ---list every Lua file the lint and fmt commands check
    all_lua: (self: Lint) -> { string },
    ---search files with ripgrep
    grep: (self: Lint, pattern: string, files: { string }) -> { Hit },
    ---fail on each full-line comment that directly follows code
    comment_spacing: (self: Lint, file: string, marker: Marker) -> (),
    ---fail on each long run of consecutive full-line comments
    comment_runs: (self: Lint, file: string, marker: Marker) -> (),
    ---fail on each full-line comment wider than the limit
    comment_width: (self: Lint, file: string) -> (),
    ---fail on each stanza with no intent comment first
    stanza_headers: (self: Lint, file: string) -> (),
    ---fail on shell outside `.dev/standalone` and on bad headers
    standalone: (self: Lint) -> (),
    ---give the exit code, 0 when every check passed
    finish: (self: Lint) -> number,
}

export type Lint = LintFields & LintMethods

local LintImpl = {}

export type Ctx = {
    ---the project root, an absolute path
    root: string,
    ---0 to 4, after the `-v` flags
    verbose: number,
}

export type LintCtx = Ctx

export type FmtCtx = Ctx

export type TestCtx = Ctx

export type LintProjectCtx = {
    ---the project root, an absolute path
    root: string,
    ---0 to 4, after the `-v` flags
    verbose: number,
    ---the working-copy change, read once for the run, nil unless a change check is selected
    change: vcs.Change?,
}

---One tool a check starts, with the sentence that says how to get it, as `Lint.have` takes them.
export type Need = {
    ---the program looked up on the path
    binary: string,
    ---the sentence that says how to get the program
    hint: string,
}

---What a check reads to judge: the whole tree, the files of its globs, or the working-copy change.
export type Judges = "tree" | "files" | "change"

---The shape of the table of `Judges` values.
type JudgesSet = {
    ---the check reads the whole tree
    TREE: Judges,
    ---the check reads the files of its globs
    FILES: Judges,
    ---the check reads the working-copy change
    CHANGE: Judges,
}

---The values of `Judges`, by name.
local Judges: JudgesSet = {
    TREE = "tree",
    FILES = "files",
    CHANGE = "change",
}

---One check of a lint set, which `--only` and `--skip` select by its word or its category.
export type Check<S> = {
    ---the word that names this check alone
    word: string,
    ---the word that names every check of one kind
    category: string,
    ---what the check reads to judge, the tree when nil
    judges: Judges?,
    ---the file globs a files check reads, such as `*.rs`, which the runner narrows to a path
    globs: { string }?,
    ---the line that says what the check judges, which `--explain` prints, nil for a project check
    description: string?,
    ---the command that fixes what the check finds, nil when none does
    fix: string?,
    ---runs the check on the state of the lint run
    run: (state: S) -> (),
    ---says whether the check has anything to run on, nil for a check that always does
    applies: ((state: S) -> boolean)?,
    ---the tools the check starts, nil for a check that needs no tool check
    needs: { Need }?,
    ---true for a check marked too costly to run where the caller is, light when not true
    heavy: boolean?,
    ---true for a check that reads history or machine state, so it runs where the caller is
    here: boolean?,
}

---What a run does with a check once it knows whether the tools of the check are here.
export type Gap = "run" | "ci" | "skip" | "fail"

---The shape of the table of `Gap` values.
type Gaps = {
    ---every tool is here
    RUN: Gap,
    ---a tool is missing and the check goes to ci
    CI: Gap,
    ---a tool is missing and the check is skipped
    SKIP: Gap,
    ---a tool is missing on ci, where no check is skipped
    FAIL: Gap,
}

---The values of `Gap`, by name.
local Gap: Gaps = {
    RUN = "run",
    CI = "ci",
    SKIP = "skip",
    FAIL = "fail",
}

---Name the function `.dev/project/lint.luau` returns.
export type LintProject = (lint: Lint, ctx: LintProjectCtx) -> ()

---One check that `.dev/project/lint.luau` lists, which joins the table of the lint set.
export type ProjectCheck = {
    ---the word that names this check alone
    word: string,
    ---the word that names every check of one kind
    category: string,
    ---what the check reads to judge, the tree when nil
    judges: Judges?,
    ---the file globs a files check reads, such as `*.rs`
    globs: { string }?,
    ---the line that says what the check judges, which `--explain` prints, nil to print none
    description: string?,
    ---the command that fixes what the check finds, nil when none does
    fix: string?,
    ---runs the check, and a raise from it fails the check
    run: LintProject,
    ---the tools the check starts, nil for a check that needs no tool check
    needs: { Need }?,
    ---true for a check marked too costly to run where the caller is
    heavy: boolean?,
    ---true for a check that must run where the caller is
    here: boolean?,
}

---Name what `.dev/project/lint.luau` returns, one function or a list of checks.
export type LintModule = LintProject | { ProjectCheck }

---Name the function `.dev/project/fmt.luau` returns, whose number is the exit code.
export type FmtProject = (ctx: FmtCtx) -> number?

---Name the function `.dev/project/test.luau` returns, which gets the words after `--` and gives
---the exit code and whether the words selected a suite. A false there lets the test command fail a
---filter that no nextest test matched either.
export type TestProject = (ctx: TestCtx, args: { string }) -> (number?, boolean?)

local M = {}
local COMMENT_COLUMNS = 100
M.COMMENT_COLUMNS = COMMENT_COLUMNS
M.Gap = Gap
M.Judges = Judges

local PROSE_RUN = 3
local STANZA_MIN = 3
local CHECK_SPACING = "comment spacing"
local CHECK_RUNS = "comment runs"
local CHECK_WIDTH = "comment width"
local CHECK_STANZAS = "stanza headers"
local CHECK_CONCAT = "concat fixtures"
local CHECK_BASELINE = "lint baseline"
M.CHECK_SPACING = CHECK_SPACING
M.CHECK_RUNS = CHECK_RUNS
M.CHECK_WIDTH = CHECK_WIDTH
M.CHECK_STANZAS = CHECK_STANZAS
M.CHECK_CONCAT = CHECK_CONCAT
local CONCAT_OPEN = "table.concat({"
export type Kind = "none" | "blank" | "comment" | "doc" | "code" | "open"
type KindSet = {
    ---a line before any line was read
    NONE: Kind,
    ---an empty line
    BLANK: Kind,
    ---a plain comment line
    COMMENT: Kind,
    ---a doc comment line
    DOC: Kind,
    ---a line of code
    CODE: Kind,
    ---a code line that opens a table
    OPEN: Kind,
}
local Kind: KindSet = {
    NONE = "none",
    BLANK = "blank",
    COMMENT = "comment",
    DOC = "doc",
    CODE = "code",
    OPEN = "open",
}
export type Marker = "//" | "--" | "#"
type MarkerSet = {
    ---the comment marker of C-like languages
    SLASH: Marker,
    ---the comment marker of Lua
    DASH: Marker,
    ---the comment marker of shell and TOML
    HASH: Marker,
}
local Marker: MarkerSet = { SLASH = "//", DASH = "--", HASH = "#" }
---The terminators that end a shell `case` arm.
local CASE_ARM_ENDS = { [";;"] = true, [";&"] = true, [";;&"] = true }
---The last characters of a line that opens a literal in a `//` file.
local LITERAL_ENDS = { [","] = true, ["("] = true, ["["] = true }

local function lines_of(text: string): { string }
    local lines: { string } = {}
    for line in text:gmatch("([^\n]*)\n") do
        lines[#lines + 1] = line
    end
    local rest = text:match("([^\n]+)$")
    if rest then
        lines[#lines + 1] = rest
    end
    return lines
end

local function starts(text: string, prefix: string): boolean
    return text:sub(1, #prefix) == prefix
end

local function trim_left(text: string): string
    return (text:gsub("^%s+", ""))
end

local function classify(body: string, marker: Marker): Kind
    if marker == Marker.SLASH then
        if starts(body, "///") or starts(body, "//!") then
            return Kind.DOC
        end
        if starts(body, Marker.SLASH) then
            return Kind.COMMENT
        end
    elseif marker == Marker.DASH then
        if starts(body, "---") then
            return Kind.DOC
        end
        if starts(body, Marker.DASH) then
            return Kind.COMMENT
        end
    elseif marker == Marker.HASH then
        if starts(body, "#!") then
            return Kind.DOC
        end
        if starts(body, Marker.HASH) then
            return Kind.COMMENT
        end
    end
    return Kind.CODE
end

---The line numbers that begin inside a long string, a long comment or a quoted string carried
---over a line end, each with `string` or `comment`.
type LongLines = { [number]: string }

local LONG_STRING, LONG_COMMENT = "string", "comment"

---Skip a quoted literal that starts at `at`, the way the Luau lexer reads it. A backslash before
---a newline and a `\z` over white space carry the string onto the next line, and a string that
---never closes ends at its line end.
---@param text the file's text
---@param at the index of the opening quote
---@return the index after the literal
---@return how many newlines the literal crossed
local function quote_end(text: string, at: number): (number, number)
    local quote = text:sub(at, at)
    local i = at + 1
    local crossed = 0
    while i <= #text do
        local c = text:sub(i, i)
        if c == "\\" then
            local escaped = text:sub(i + 1, i + 1)
            if escaped == "\n" then
                crossed += 1
            elseif escaped == "z" then
                local space: string = text:match("^%s*", i + 2) or ""
                local _, lines = space:gsub("\n", "")
                crossed += lines
                i += #space
            end
            i += 2
        elseif c == quote then
            return i + 1, crossed
        elseif c == "\n" then
            return i, crossed
        else
            i += 1
        end
    end
    return i, crossed
end

---Find the lines of a Luau text that begin inside a `[[ ]]` long string or a `--[[ ]]` long
---comment, with any `=` level, or inside a quoted string that a backslash newline or `\z`
---carries over a line end. Such a line counts as `string`. A pair that closes on its own line
---opens nothing past that line.
---@param text the file's text
---@param marker the comment marker, and only `--` has long tokens
---@return the line numbers, each with `string` or `comment`
local function long_lines(text: string, marker: Marker): LongLines
    local inside: LongLines = {}
    if marker ~= Marker.DASH then
        return inside
    end
    local line, i = 1, 1
    while i <= #text do
        local c = text:sub(i, i)
        local kind: string? = nil
        local level = ""
        local from = i
        if c == "-" and text:sub(i, i + 1) == "--" then
            local opened: string? = text:match("^%[(=*)%[", i + 2)
            if opened then
                level = opened
                kind, from = LONG_COMMENT, i + 4 + #level
            else
                i = text:find("\n", i, true) or #text + 1
            end
        elseif c == "[" then
            local opened: string? = text:match("^%[(=*)%[", i)
            if opened then
                level = opened
                kind, from = LONG_STRING, i + 2 + #level
            else
                i += 1
            end
        elseif c == '"' or c == "'" or c == "`" then
            local crossed: number
            i, crossed = quote_end(text, i)
            for _ = 1, crossed do
                line += 1
                inside[line] = LONG_STRING
            end
        else
            if c == "\n" then
                line += 1
            end
            i += 1
        end
        if kind then
            local close = "]" .. level .. "]"
            local stop = text:find(close, from, true)
            local limit = if stop then stop else #text
            for _ in text:sub(from, limit):gmatch("\n") do
                line += 1
                inside[line] = kind
            end
            i = if stop then stop + #close else #text + 1
        end
    end
    return inside
end

type SpacingHitOpts = {
    ---the comment marker of the file
    marker: Marker,
    ---the text of the code line above the comment
    prev_text: string,
    ---whether the comment sits at the code line's indent
    same_indent: boolean,
    ---the comment's line number
    number: number,
}

local function spacing_hit(opts: SpacingHitOpts): (number?, number?)
    if opts.marker == Marker.SLASH and LITERAL_ENDS[opts.prev_text:sub(-1)] then
        return nil, opts.number
    end
    if opts.marker == Marker.HASH and CASE_ARM_ENDS[opts.prev_text] then
        return (if opts.same_indent then opts.number else nil), nil
    end
    return opts.number, nil
end

local function after_code_exempt(marker: Marker, body: string): boolean
    local first = body:sub(1, 1)
    if marker == Marker.SLASH then
        return first == "."
    end
    return marker == Marker.DASH and (first == ":" or first == ".")
end

local function opens_in_code(before: string): boolean
    local plain = before:gsub("%${#[^}]*}", ""):gsub("%$#", ""):gsub("\\.", "")
    local quotes = select(2, plain:gsub("[\"']", ""))
    return quotes % 2 == 0 and not plain:find("^#") and not plain:find("%s#")
end

type Heredoc = {
    ---the word that ends the heredoc
    word: string,
    ---whether leading tabs are stripped before the word is compared
    strip: boolean,
}

local function heredoc_openers(body: string): { Heredoc }
    local code = body:gsub("<<<", "")
    local found: { Heredoc } = {}
    if code:find("((", 1, true) or code:find("$[", 1, true) then
        return found
    end
    local from = 1
    while true do
        local at = code:find("<<", from, true)
        if not at then
            return found
        end
        from = at + 2
        if opens_in_code(code:sub(1, at - 1)) then
            local dash, matched = code:match("^(%-?)%s*(.*)$", from)
            local tail: string = matched or ""
            local word = tail:match('^"([^"]+)"')
                or tail:match("^'([^']+)'")
                or tail:match("^\\?([%a_][%w_]*)")
            if word then
                found[#found + 1] = { word = word, strip = dash == "-" }
            end
        end
    end
end

local function heredoc_closes(heredoc: Heredoc, line: string): boolean
    return (if heredoc.strip then line:gsub("^\t+", "") else line) == heredoc.word
end

---Find the line where the heredocs opened on `number` end, or `number` when no opener has a
---terminator later in the text.
local function heredoc_end(lines: { string }, number: number, body: string): number
    local last = number
    for _, heredoc in ipairs(heredoc_openers(body)) do
        local closed: number? = nil
        for at = last + 1, #lines do
            if heredoc_closes(heredoc, lines[at]) then
                closed = at
                break
            end
        end
        if not closed then
            break
        end
        last = closed
    end
    return last
end

---Find the full-line comments that directly follow a line of code.
---
---A blank line, another comment line, an opening brace line or the top of the text before a
---comment passes, and so do the places where a formatter removes the blank line.
---@param text the file's text
---@param marker the comment marker
---@return the line numbers of the findings
function M.spacing(text: string, marker: Marker): { number }
    local found: { number } = {}
    local kind, prev_indent, prev_text = Kind.NONE, "", ""
    local body_end = 0
    local pending: number? = nil
    local literal: number? = nil
    local lines = lines_of(text)
    local long = long_lines(text, marker)
    for number, line in ipairs(lines) do
        local body = trim_left(line)
        local indent = line:sub(1, #line - #body)
        if number <= body_end then
            kind = Kind.CODE
        elseif long[number] then
            kind = if long[number] == LONG_COMMENT then Kind.COMMENT else Kind.CODE
        elseif body == "" then
            kind = Kind.BLANK
        else
            local class = classify(body, marker)
            if class == Kind.DOC then
                kind = Kind.COMMENT
            elseif class == Kind.COMMENT then
                if kind == Kind.CODE and #indent <= #prev_indent then
                    local hit, lit = spacing_hit({
                        marker = marker,
                        prev_text = prev_text,
                        same_indent = indent == prev_indent,
                        number = number,
                    })
                    pending = hit or pending
                    literal = lit or literal
                end
                kind = Kind.COMMENT
            else
                if pending then
                    if not after_code_exempt(marker, body) then
                        found[#found + 1] = pending
                    end
                    pending = nil
                end
                if literal then
                    if body:find("=>", 1, true) then
                        found[#found + 1] = literal
                    end
                    literal = nil
                end
                kind = if body:sub(-1) == "{" then Kind.OPEN else Kind.CODE
                prev_indent, prev_text = indent, body
                if marker == Marker.HASH then
                    body_end = heredoc_end(lines, number, body)
                end
            end
        end
    end
    if pending then
        found[#found + 1] = pending
    end
    table.sort(found)
    return found
end

---The prefixes of the doc and block comments, which are never prose, per marker.
local NOT_PROSE: { [Marker]: { string } } = {
    [Marker.SLASH] = { "///", "//!" },
    [Marker.DASH] = { "---", "--[[" },
    [Marker.HASH] = {},
}

local function is_prose(body: string, marker: Marker): boolean
    if not starts(body, marker) or body:gsub("%s+$", "") == marker then
        return false
    end
    for _, prefix in ipairs(NOT_PROSE[marker]) do
        if starts(body, prefix) then
            return false
        end
    end
    return not (marker == Marker.DASH and body:find("^%-%-%[=+%["))
end

local function item_width(rest: string): number?
    local prefix = rest:match("^ %d+[.)] +")
    return if prefix then #prefix else nil
end

local function hangs_under(rest: string, width: number): boolean
    return rest:sub(1, width) == (" "):rep(width) and rest:find("%S", width + 1) ~= nil
end

export type Run = {
    ---the line the run starts on
    line: number,
    ---number of comment lines it holds
    count: number,
}

---Find the runs of three or more consecutive full-line comments.
---
---Doc comments and block comments are not counted and a bare marker line ends a run. A `//` run
---passes as a list when it holds a numbered item and every line after its first is a numbered
---item or is indented under the text of the item before it. A shell
---heredoc body is data, so its lines never make a run.
---@param text the file's text
---@param marker the comment marker
---@return the runs, in line order
function M.runs(text: string, marker: Marker): { Run }
    local found: { Run } = {}
    local run, start, body_end = 0, 0, 0
    local items, broken, hang = false, false, 0
    local function flush()
        if run >= PROSE_RUN and not (items and not broken) then
            found[#found + 1] = { line = start, count = run }
        end
        run = 0
    end
    local lines = lines_of(text)
    local long = long_lines(text, marker)
    for number, line in ipairs(lines) do
        local body = trim_left(line)
        if number <= body_end or long[number] then
            flush()
        elseif is_prose(body, marker) then
            local rest = body:sub(#marker + 1)
            local width = if marker == Marker.SLASH then item_width(rest) else nil
            if run == 0 then
                start = number
                items, broken, hang = false, false, 0
            elseif not width and not (hang > 0 and hangs_under(rest, hang)) then
                broken = true
            end
            if width then
                items = true
                hang = width
            end
            run += 1
        else
            flush()
            if marker == Marker.HASH then
                body_end = heredoc_end(lines, number, body)
            end
        end
    end
    flush()
    return found
end

---Find the full-line `--` and `---` comments wider than 100 columns, indent included.
---
---A `---@` annotation never takes a continuation line, so it may run past the limit.
---@param text the file's text
---@return the line numbers, in order
function M.width(text: string): { number }
    local found: { number } = {}
    local long = long_lines(text, "--")
    for number, line in ipairs(lines_of(text)) do
        local body = trim_left(line)
        if starts(body, "--") and not starts(body, "---@") and not long[number] then
            if (utf8.len(line) or #line) > COMMENT_COLUMNS then
                found[#found + 1] = number
            end
        end
    end
    return found
end

local function indent_of(line: string): number
    return #(line:match("^[ \t]*") or "")
end

local function opens_function(body: string): boolean
    if body:find("%f[%w_]end%)*,?%s*$") then
        return false
    end
    return body:find("^function[ (]") ~= nil
        or body:find("^local function[ (]") ~= nil
        or body:find("function%b()%s*$") ~= nil
end

local function closes_block(body: string): boolean
    return body:find("^end%f[^%w_]") ~= nil
end

local function continues_block(body: string): boolean
    return closes_block(body)
        or body:find("^else%f[^%w_]") ~= nil
        or body:find("^until%f[^%w_]") ~= nil
        or body:find("^[%)}%]]") ~= nil
end

---Collect the stanzas of one function body, each as the line number of its first line.
---@param lines the file's lines
---@param first the first body line
---@param last the last body line
---@param long the lines inside a long string or comment, which no stanza starts or ends in
---@return the first line of each stanza
local function stanza_starts(
    lines: { string },
    first: number,
    last: number,
    long: LongLines
): { number }
    -- Take the indent of the first code line as the body's indent
    local base = 0
    for number = first, last do
        if lines[number]:find("%S") and not long[number] then
            base = indent_of(lines[number])
            break
        end
    end

    -- Record each line that opens a run after a blank line at that indent
    local starts_at: { number } = {}
    local after_blank = true
    for number = first, last do
        local line = lines[number]
        if long[number] then
            after_blank = false
        elseif not line:find("%S") then
            after_blank = true
        else
            local body = trim_left(line)
            if after_blank and indent_of(line) == base and not continues_block(body) then
                starts_at[#starts_at + 1] = number
            end
            after_blank = false
        end
    end
    return starts_at
end

local function closing_line(
    lines: { string },
    opener: number,
    indent: number,
    long: LongLines
): number?
    for after = opener + 1, #lines do
        local candidate = lines[after]
        if
            not long[after]
            and candidate:find("%S")
            and indent_of(candidate) == indent
            and closes_block(trim_left(candidate))
        then
            return after - 1
        end
    end
    return nil
end

local function body_first(lines: { string }, opener: number, last: number, indent: number): number
    if trim_left(lines[opener]):sub(-1) == "(" then
        for after = opener + 1, last do
            if indent_of(lines[after]) == indent and trim_left(lines[after]):find("^%)") then
                return after + 1
            end
        end
    end
    return opener + 1
end

---Find the stanzas that open with no comment inside functions of three or more stanzas.
---
---A stanza is a run of lines with no blank line, taken at the indent of the function body. A
---blank line that sits before deeper code stays inside its statement. A function runs from
---its opening line to the `end` at the same indent. A stanza passes when its first line is a
---`--` comment.
---@param text the file's text
---@return the first line of each unheaded stanza, in line order
function M.unheaded(text: string): { number }
    local lines = lines_of(text)
    local found: { number } = {}
    local long = long_lines(text, "--")
    for number, line in ipairs(lines) do
        if opens_function(trim_left(line)) and not long[number] then
            -- Find the closing line at the opening line's indent
            local indent = indent_of(line)
            local last = closing_line(lines, number, indent, long)

            -- Flag each stanza that has no comment first, in a function with enough stanzas
            if last then
                local starts_at =
                    stanza_starts(lines, body_first(lines, number, last, indent), last, long)
                if #starts_at >= STANZA_MIN then
                    for _, start in ipairs(starts_at) do
                        if not starts(trim_left(lines[start]), Marker.DASH) then
                            found[#found + 1] = start
                        end
                    end
                end
            end
        end
    end

    -- Sort the hits and drop the repeats from nested functions
    table.sort(found)
    local unique: { number } = {}
    for _, start in ipairs(found) do
        if unique[#unique] ~= start then
            unique[#unique + 1] = start
        end
    end
    return unique
end

local function one_liner(body: string): boolean
    if not starts(body, Marker.SLASH) then
        return false
    end
    local third = body:sub(3, 3)
    return third ~= "/" and third ~= "!"
end

local function scan_periods(text: string, fix: boolean): ({ number }, string)
    local lines = lines_of(text)
    local found: { number } = {}
    local start, count = 0, 0
    local function flush()
        if count == 1 and (lines[start]:match("^[ \t]*(.-)[ \t]*$") or ""):find("[^.]%.$") then
            found[#found + 1] = start
            if fix then
                lines[start] = lines[start]:gsub("%.([ \t]*)$", "%1")
            end
        end
        count = 0
    end
    for number, line in ipairs(lines) do
        local body = trim_left(line)
        if one_liner(body) then
            if count == 0 then
                start = number
            end
            count += 1
        else
            flush()
        end
    end
    flush()
    return found, table.concat(lines, "\n") .. (if text:sub(-1) == "\n" then "\n" else "")
end

---Find the `//` one-liners that end in a single period.
---
---A run of one `//` line counts. A longer run, a `///` or `//!` doc comment and an ellipsis do not.
---@param text the file's text
---@return the line numbers of the findings
function M.periods(text: string): { number }
    return (scan_periods(text, false))
end

---Drop the period from each `//` one-liner that `periods` finds.
---@param text the file's text
---@return the text with every other line as it was
function M.fix_periods(text: string): string
    local _, fixed = scan_periods(text, true)
    return fixed
end

local function declaration(body: string): boolean
    return starts(body, "function ")
        or starts(body, "local function ")
        or starts(body, "export type ")
        or starts(body, "type ")
        or body:find("^[%a_][%w_]*%.[%w_%.]*%s*=%s*function") ~= nil
end

local function doc_text(line: string): string?
    local body = trim_left(line)
    if not starts(body, "---") then
        return nil
    end
    local text = trim_left(body:sub(4))
    if text == "" or starts(text, "-") or starts(text, "@") then
        return nil
    end
    return text
end

local function scan_summaries(text: string, fix: boolean): ({ number }, string)
    local lines = lines_of(text)
    local found: { number } = {}
    local number = 1
    while number <= #lines do
        local first = number
        while number <= #lines and starts(trim_left(lines[number]), "---") do
            number += 1
        end
        if number == first then
            number += 1
            continue
        end

        -- Judge the first line of a doc block that sits directly above a declaration
        local summary = doc_text(lines[first])
        local continued = first + 1 < number and doc_text(lines[first + 1]) ~= nil
        local declared = number <= #lines and declaration(trim_left(lines[number]))
        if summary and declared and not continued then
            local last = summary:match("(%S)%s*$") or ""
            if not (last == "." or last == "?" or last == "!" or last == ":") then
                found[#found + 1] = first
                if fix then
                    lines[first] = lines[first]:gsub("(%S)([ \t]*)$", "%1.%2")
                end
            end
        end
    end
    return found, table.concat(lines, "\n") .. (if text:sub(-1) == "\n" then "\n" else "")
end

---Find the one-line `---` doc summaries that do not end in a period.
---
---A summary is the first line of a `---` block that sits directly above a function, a type or an
---`M.name = function` line, and it is not a `---@` tag. A summary of more than one line does not
---count, and neither does one that ends in `?`, `!` or `:`.
---@param text the file's text
---@return the line numbers of the findings
function M.summaries(text: string): { number }
    return (scan_summaries(text, false))
end

---Append the period to each doc summary that `summaries` finds.
---@param text the file's text
---@return the text with every other line as it was
function M.fix_summaries(text: string): string
    local _, fixed = scan_summaries(text, true)
    return fixed
end

---Find the hit lines of one in-process check in a file's text.
export type Scan = (path: string, text: string) -> { string }

type Scanner = (path: string, text: string, marker: Marker) -> { string }

local function marker_of(path: string): Marker
    if path:find("%.rs$") then
        return Marker.SLASH
    end
    if path:find("%.luau?$") then
        return Marker.DASH
    end
    return Marker.HASH
end

local function spacing_line(path: string, number: number): string
    return `{path}:{number}: full-line comment directly after code, add a blank line before it`
end

local function runs_line(path: string, run: Run): string
    return `{path}:{run.line}: {run.count} consecutive comment lines, `
        .. "restructure the code or shrink the comment"
end

local function width_line(path: string, number: number): string
    return `{path}:{number}: comment wider than {COMMENT_COLUMNS} columns, wrap it`
end

local function stanza_line(path: string, number: number): string
    return `{path}:{number}: stanza with no intent comment above it, add one`
end

local function concat_line(path: string, number: number): string
    return `{path}:{number}: a table.concat fixture entry ends in a newline, `
        .. `drop it and pass "\\n" as the joiner`
end

local SCANNERS: { [string]: Scanner } = {
    [CHECK_SPACING] = function(path: string, text: string, marker: Marker): { string }
        local hits: { string } = {}
        for _, number in ipairs(M.spacing(text, marker)) do
            hits[#hits + 1] = spacing_line(path, number)
        end
        return hits
    end,
    [CHECK_RUNS] = function(path: string, text: string, marker: Marker): { string }
        local hits: { string } = {}
        for _, run in ipairs(M.runs(text, marker)) do
            hits[#hits + 1] = runs_line(path, run)
        end
        return hits
    end,
    [CHECK_WIDTH] = function(path: string, text: string, _: Marker): { string }
        local hits: { string } = {}
        for _, number in ipairs(M.width(text)) do
            hits[#hits + 1] = width_line(path, number)
        end
        return hits
    end,
    [CHECK_STANZAS] = function(path: string, text: string, _: Marker): { string }
        local hits: { string } = {}
        for _, number in ipairs(M.unheaded(text)) do
            hits[#hits + 1] = stanza_line(path, number)
        end
        return hits
    end,
    [CHECK_CONCAT] = function(path: string, text: string, _: Marker): { string }
        local hits: { string } = {}
        if path:find("_test%.luau$") then
            for _, number in ipairs(M.newline_entries(text)) do
                hits[#hits + 1] = concat_line(path, number)
            end
        end
        return hits
    end,
}

---Give the scan of a built-in in-process check.
---
---It returns the hit lines the matching `Lint` method fails on for that file, each as
---`path:line: message`.
---@param name the check's name, such as `comment spacing`
---@param marker the comment marker, taken from the path's extension when nil
---@return the scan, nil when no built-in check has the name
function M.scanner(name: string, marker: Marker?): Scan?
    local scan = SCANNERS[name]
    if not scan then
        return nil
    end
    return function(path: string, text: string): { string }
        return scan(path, text, marker or marker_of(path))
    end
end

---Append every file to a command prefix.
---@param prefix the command and its leading arguments
---@param files the files to add
---@return a new list
function M.with_files(prefix: { string }, files: { string }): { string }
    local argv: { string } = {}
    for _, word in ipairs(prefix) do
        argv[#argv + 1] = word
    end
    for _, file in ipairs(files) do
        argv[#argv + 1] = file
    end
    return argv
end

local function report_file(): string?
    local path = os.getenv(baseline.REPORT_ENV)
    if path == nil or path == "" then
        return nil
    end
    return path
end

---Start a lint run for a command.
---@param ctx the command's context
---@return the run, whose `finish` gives the exit code
function M.new(ctx: Ctx): Lint
    -- The checker cannot see the methods that LintImpl adds to the fields
    return setmetatable({
        root = ctx.root,
        verbose = ctx.verbose,
        skip_hidden = false,
        failed = {},
        baselined = {},
        report = report_file(),
    }, LintImpl) :: any
end

---Load the function a project's own file for a command returns.
---@param root the project root
---@param command_name the command name, which names `.dev/project/COMMAND.luau`
---@return the function, nil when the file is absent
function M.project_module(root: string, command_name: string): any
    local file = fs.join(root, `.dev/project/{command_name}.luau`)
    if not fs.is_file(file) then
        return nil
    end
    local value = runtime.dofile(file)
    if type(value) ~= "function" then
        error(
            `The file .dev/project/{command_name}.luau must return a function, not a {type(value)}.`,
            0
        )
    end
    return value
end

local LINT_MODULE_FILE = ".dev/project/lint.luau"

local WORD_SHAPE = "^[%l%d][%l%d%-]*$"

local function project_check(index: number, entry: unknown): ProjectCheck
    -- Refuse an entry that lacks a word, a category or a run function
    local fields: { [string]: unknown } = {}
    if type(entry) == "table" then
        fields = entry :: { [string]: unknown }
    end
    if
        type(fields.word) ~= "string"
        or type(fields.category) ~= "string"
        or type(fields.run) ~= "function"
    then
        error(`Check {index} of {LINT_MODULE_FILE} needs a word, a category and a run function.`, 0)
    end

    -- Refuse a word that a flag could not carry
    for _, given in ipairs({ fields.word, fields.category }) do
        if not string.match(given :: string, WORD_SHAPE) then
            error(`The word {given} must be lowercase letters, digits and hyphens.`, 0)
        end
    end

    -- Refuse a description or a fix that is no text
    for _, field in ipairs({ "description", "fix" }) do
        local value = fields[field]
        if value ~= nil and type(value) ~= "string" then
            error(`Check {index} of {LINT_MODULE_FILE} must give {field} as text.`, 0)
        end
    end

    -- Refuse a judges value that is none of the three, and a files check with no globs
    local judges = fields.judges
    if
        judges ~= nil
        and judges ~= Judges.TREE
        and judges ~= Judges.FILES
        and judges ~= Judges.CHANGE
    then
        error(`Check {index} of {LINT_MODULE_FILE} must give judges as tree, files or change.`, 0)
    end
    local globs = fields.globs
    local listed = type(globs) == "table" and #(globs :: { unknown }) > 0
    if judges == Judges.FILES and not listed then
        error(`Check {index} of {LINT_MODULE_FILE} judges files, so it needs a list of globs.`, 0)
    end
    if globs ~= nil and not listed then
        error(`Check {index} of {LINT_MODULE_FILE} must give globs as a list of text.`, 0)
    end
    for _, glob in ipairs(if listed then globs :: { unknown } else {}) do
        if type(glob) ~= "string" then
            error(`Check {index} of {LINT_MODULE_FILE} must give globs as a list of text.`, 0)
        end
    end

    -- Refuse a weight mark, a caller mark or a tool list of the wrong shape
    for _, mark in ipairs({ "heavy", "here" }) do
        local value = fields[mark]
        if value ~= nil and type(value) ~= "boolean" then
            error(`Check {index} of {LINT_MODULE_FILE} must give {mark} as true or false.`, 0)
        end
    end
    local needs = fields.needs
    if needs ~= nil then
        local shape = `Check {index} of {LINT_MODULE_FILE} must give needs as a list of tables`
            .. " with a binary and a hint."
        if type(needs) ~= "table" then
            error(shape, 0)
        end
        for _, need in ipairs(needs :: { unknown }) do
            local entry: { [string]: unknown } = {}
            if type(need) == "table" then
                entry = need :: { [string]: unknown }
            end
            if type(entry.binary) ~= "string" or type(entry.hint) ~= "string" then
                error(shape, 0)
            end
        end
    end
    return fields :: any
end

---Load what `.dev/project/lint.luau` returns, a function or a list of checks.
---@param root the project root
---@return the function or the list, nil when the file is absent
function M.lint_module(root: string): LintModule?
    local file = fs.join(root, LINT_MODULE_FILE)
    if not fs.is_file(file) then
        return nil
    end
    local value: unknown = runtime.dofile(file)
    if type(value) == "function" then
        return value :: LintProject
    end

    -- Refuse a value that is no list, then each entry that is no check
    local message = `The file {LINT_MODULE_FILE} must return a function or a list of checks`
    if type(value) ~= "table" then
        error(`{message}, not a {type(value)}.`, 0)
    end
    local count = 0
    for _ in pairs(value :: { [unknown]: unknown }) do
        count += 1
    end
    if count ~= #(value :: { unknown }) then
        error(`{message}, not a table with other keys.`, 0)
    end
    local checks: { ProjectCheck } = {}
    for index, entry in ipairs(value :: { unknown }) do
        checks[#checks + 1] = project_check(index, entry)
    end
    return checks
end

---Add the checks of a project to a table, and refuse a word that the result gives twice.
---
---Every check of the table needs a description and what it judges, and a files check needs its
---globs. A check added after the table may omit each.
---@param base the table the checks join, in the order its checks run
---@param extra the checks to add after the table
---@return the joined table, which raises naming the word that lacks one or repeats
function M.join_checks<S>(base: { Check<S> }, extra: { Check<S> }): { Check<S> }
    -- Refuse a check of the table that declares no description, no judges or no globs
    for _, check in ipairs(base) do
        if type(check.description) ~= "string" or check.description == "" then
            error(`The check {check.word} declares no description.`, 0)
        end
        if check.judges == nil then
            error(`The check {check.word} declares no judges.`, 0)
        end
        if check.judges == Judges.FILES and #(check.globs or {}) == 0 then
            error(`The check {check.word} judges files and declares no globs.`, 0)
        end
    end

    -- Put the added checks after the table
    local joined = table.clone(base)
    for _, check in ipairs(extra) do
        joined[#joined + 1] = check
    end

    -- Track what each word names, and refuse a word that names a second thing
    local kinds: { [string]: string } = {}
    for _, check in ipairs(joined) do
        if kinds[check.word] == "check" then
            error(`The word {check.word} names two checks.`, 0)
        elseif kinds[check.word] == "category" then
            error(`The word {check.word} names a check and a category.`, 0)
        end
        kinds[check.word] = "check"
        if kinds[check.category] == "check" then
            error(`The word {check.category} names a check and a category.`, 0)
        end
        kinds[check.category] = "category"
    end
    return joined
end

---List the words of a table of checks, each category then each check, once each.
---@param checks the table, in the order its checks run
---@return the words that `--only` and `--skip` accept
function M.check_words<S>(checks: { Check<S> }): { string }
    local words: { string } = {}
    local seen: { [string]: boolean } = {}
    for _, check in ipairs(checks) do
        if not seen[check.category] then
            seen[check.category] = true
            words[#words + 1] = check.category
        end
    end
    for _, check in ipairs(checks) do
        if not seen[check.word] then
            seen[check.word] = true
            words[#words + 1] = check.word
        end
    end
    return words
end

---Say what a check judges, which is the tree unless it declares files or a change.
---@param check the check
---@return `tree`, `files` or `change`
function M.judges_of<S>(check: Check<S>): Judges
    return check.judges or Judges.TREE
end

---Describe each check of a table as one row, in run order.
---@param checks the checks to list, in the order they run
---@return the rows, each holding the word, the category, the weight and what one check judges
function M.list_lines<S>(checks: { Check<S> }): { string }
    -- Pad the word and the category to the widest of each
    local word_width, category_width = 0, 0
    for _, check in ipairs(checks) do
        word_width = math.max(word_width, #check.word)
        category_width = math.max(category_width, #check.category)
    end

    -- Write one row per check
    local lines: { string } = {}
    for _, check in ipairs(checks) do
        local weight = if M.is_heavy(check) then "heavy" else "light"
        lines[#lines + 1] = `{check.word}{string.rep(" ", word_width - #check.word)}  `
            .. `{check.category}{string.rep(" ", category_width - #check.category)}  {weight}  `
            .. M.judges_of(check)
    end
    return lines
end

---Describe one check, or the checks of one category, of a table.
---@param checks the whole table, in the order its checks run
---@param word the check or the category to describe
---@return the lines, nil with the reason when the word names no check and no category
function M.explain_lines<S>(checks: { Check<S> }, word: string): ({ string }?, string?)
    -- Describe the check that the word names
    for _, check in ipairs(checks) do
        if check.word == word then
            local tools: { string } = {}
            for _, need in ipairs(check.needs or {}) do
                tools[#tools + 1] = need.binary
            end
            local lines = {
                check.word,
                `category: {check.category}`,
                `description: {check.description or "no description"}`,
                `tools: {if #tools > 0 then table.concat(tools, ", ") else "none"}`,
            }
            if check.fix then
                lines[#lines + 1] = `fix: {check.fix}`
            end
            return lines, nil
        end
    end

    -- Describe each check of the category that the word names
    local members: { Check<S> } = {}
    for _, check in ipairs(checks) do
        if check.category == word then
            members[#members + 1] = check
        end
    end
    if #members == 0 then
        local listed = table.concat(M.check_words(checks), ", ")
        return nil, `The word {word} names no check and no category. The words are {listed}.`
    end
    local lines = { `{word}: {#members} checks` }
    local rows = M.list_lines(members)
    for index, check in ipairs(members) do
        lines[#lines + 1] = `{rows[index]}  {check.description or "no description"}`
    end
    return lines, nil
end

---Say whether this run is a ci run, which the `CI` variable marks.
---@return true when `CI` is set and not empty
function M.on_ci(): boolean
    local ci = os.getenv("CI")
    return ci ~= nil and ci ~= ""
end

---Say whether a check is heavy, which it is only when it declares `heavy = true`.
---@param check the check, whatever its tool list holds
---@return true for a heavy check, false for a light one
function M.is_heavy<S>(check: Check<S>): boolean
    return check.heavy == true
end

---Say whether a check is bound to the caller, which it is only when it declares `here = true`.
---@param check the check
---@return true for a check that reads history or machine state
function M.is_here<S>(check: Check<S>): boolean
    return check.here == true
end

---Find the first tool of a check that is not on the path here.
---@param check the check, which needs no tool when it lists none
---@return the missing tool, nil when every tool is here or the check lists none
function M.missing_need<S>(check: Check<S>): Need?
    for _, need in ipairs(check.needs or {}) do
        if not os.which(need.binary) then
            return need
        end
    end
    return nil
end

---Decide what a run does with a check, from the tools it needs and where the run is.
---
---Off ci a check whose tool is missing goes to ci, or is skipped when it is bound to the caller.
---On ci it fails, because ci never skips a check.
---@param check the check that was selected
---@param ci whether this run is a ci run
---@return what to do, with the line that names the tool and how to get it unless it is `run`
function M.tool_gap<S>(check: Check<S>, ci: boolean): (Gap, string?)
    local need = M.missing_need(check)
    if need == nil then
        return M.Gap.RUN, nil
    end
    local outcome: Gap = if ci then M.Gap.FAIL elseif M.is_here(check) then M.Gap.SKIP else M.Gap.CI
    local what = if ci
        then "cannot run. CI never skips a check."
        elseif outcome == M.Gap.SKIP then "is skipped."
        else "goes to ci."
    return outcome, `Tool {need.binary} not found. The {check.word} check {what} {need.hint}`
end

---Pick the checks that `--only` and `--skip` select.
---
---With no `only` word every check is picked. A word in `skip` leaves its check or its category
---out even when `only` names it too.
---@param checks the table, in the order its checks run
---@param only the words that pick checks, none for every check
---@param skip the words that leave checks out
---@return the picked checks, nil with the reason when a word is unknown or no check is left
function M.select_checks<S>(
    checks: { Check<S> },
    only: { string },
    skip: { string }
): ({ Check<S> }?, string?)
    -- Refuse a word that the table lacks
    local words = M.check_words(checks)
    local listed = table.concat(words, ", ")
    local known: { [string]: boolean } = {}
    for _, word in ipairs(words) do
        known[word] = true
    end
    for _, given in ipairs({ only, skip }) do
        for _, word in ipairs(given) do
            if not known[word] then
                return nil,
                    `The word {word} names no check and no category. The words are {listed}.`
            end
        end
    end

    -- Pick each check that is named and not left out
    local named: { [string]: boolean } = {}
    for _, word in ipairs(only) do
        named[word] = true
    end
    local left: { [string]: boolean } = {}
    for _, word in ipairs(skip) do
        left[word] = true
    end
    local picked: { Check<S> } = {}
    for _, check in ipairs(checks) do
        local wanted = #only == 0 or named[check.word] or named[check.category]
        if wanted and not left[check.word] and not left[check.category] then
            picked[#picked + 1] = check
        end
    end
    if #picked == 0 then
        return nil, `The selection leaves no check to run. The words are {listed}.`
    end
    return picked, nil
end

---Turn the paths a run names into paths relative to the project root.
---
---A relative path starts at the root. The path `.` stands for the whole project and becomes the
---empty path.
---@param root the project root, an absolute path
---@param given the paths as typed
---@return the paths relative to the root, nil with the reason when one is no file or folder of it
function M.resolve_paths(root: string, given: { string }): ({ string }?, string?)
    local resolved: { string } = {}
    for _, path in ipairs(given) do
        -- Take a path under the root relative to it, and refuse an absolute path outside it
        local relative = path
        if path:sub(1, 1) == "/" then
            if path ~= root and path:sub(1, #root + 1) ~= `{root}/` then
                return nil, `The path {path} is no file or folder of the project.`
            end
            relative = path:sub(#root + 1)
        end

        -- Fold the dots, and refuse a path that climbs out of the root
        local parts: { string } = {}
        for part in relative:gmatch("[^/]+") do
            if part == ".." then
                if #parts == 0 then
                    return nil, `The path {path} is no file or folder of the project.`
                end
                table.remove(parts)
            elseif part ~= "." then
                parts[#parts + 1] = part
            end
        end
        local folded = table.concat(parts, "/")
        if not fs.exists(fs.join(root, folded)) then
            return nil, `The path {path} is no file or folder of the project.`
        end
        resolved[#resolved + 1] = folded
    end
    return resolved, nil
end

---The checks a path runs and the checks it leaves out.
export type Narrowed<S> = {
    ---the files checks, in table order
    kept: { Check<S> },
    ---the tree and change checks, in table order
    left: { Check<S> },
}

---Narrow the selected checks to the files checks, for a run that names paths.
---
---A tree or change check that `only` names by its own word is a refusal, and so is a selection
---with no files check left. A category word leaves its tree and change checks out without one.
---@param picked the checks the words selected, from `select_checks`
---@param only the words `--only` gave
---@return the kept and the left out checks, nil with the reason when the paths refuse the words
function M.narrow<S>(picked: { Check<S> }, only: { string }): (Narrowed<S>?, string?)
    local named: { [string]: boolean } = {}
    for _, word in ipairs(only) do
        named[word] = true
    end
    local narrowed: Narrowed<S> = { kept = {}, left = {} }
    for _, check in ipairs(picked) do
        local judges = M.judges_of(check)
        if judges == Judges.FILES then
            table.insert(narrowed.kept, check)
        elseif named[check.word] then
            return nil,
                `The check {check.word} judges the {judges} and cannot run beside a path. `
                    .. "Run it with no path."
        else
            table.insert(narrowed.left, check)
        end
    end
    if #narrowed.kept == 0 then
        return nil, "The paths leave no check to run, since the selection judges no files."
    end
    return narrowed, nil
end

---Narrow the selected checks to the files and change checks, for a run that names a revision.
---
---A tree check that `only` names by its own word is a refusal, and so is a selection with no files
---or change check left. A category word leaves its tree checks out without one.
---@param picked the checks the words selected, from `select_checks`
---@param only the words `--only` gave
---@return the kept and the left out checks, nil with the reason when the revision refuses the words
function M.narrow_rev<S>(picked: { Check<S> }, only: { string }): (Narrowed<S>?, string?)
    local named: { [string]: boolean } = {}
    for _, word in ipairs(only) do
        named[word] = true
    end
    local narrowed: Narrowed<S> = { kept = {}, left = {} }
    for _, check in ipairs(picked) do
        if M.judges_of(check) ~= Judges.TREE then
            table.insert(narrowed.kept, check)
        elseif named[check.word] then
            return nil,
                `The check {check.word} judges the tree and cannot run beside --rev. `
                    .. "Run it with no --rev."
        else
            table.insert(narrowed.left, check)
        end
    end
    if #narrowed.kept == 0 then
        return nil, "The revision leaves no check to run: the selection judges no files or change."
    end
    return narrowed, nil
end

---Join the words of some checks, for the line that names the ones a run leaves out.
---@param left the checks to name
---@return the words, in table order, separated by commas
function M.words_of<S>(left: { Check<S> }): string
    local words: { string } = {}
    for _, check in ipairs(left) do
        words[#words + 1] = check.word
    end
    return table.concat(words, ", ")
end

---Where a run puts each check of a table.
export type Placement<S> = {
    ---the checks that run where the caller is, in table order
    here: { Check<S> },
    ---the checks the ci job runs, in table order
    ci: { Check<S> },
    ---the checks the run leaves out, by selection or for a missing tool
    left: { Check<S> },
    ---the line for each check that goes to ci or is skipped for a missing tool
    notes: { string },
}

---Place each picked check where it runs.
---
---A check bound to the caller runs here, and one whose tool is missing here is skipped. A heavy
---check runs on ci, and so does every other check when the run is remote. A light check runs here
---when its tools are, and goes to ci when one is missing.
---@param checks the whole table, which tells the checks the selection left out
---@param picked the checks the words selected, from `select_checks`
---@param opts `remote` is true for `--remote`, and `rev` when a revision keeps change checks here
---@return the checks of each place, in table order
function M.place<S>(
    checks: { Check<S> },
    picked: { Check<S> },
    opts: { remote: boolean, rev: boolean? }
): Placement<S>
    local placement: Placement<S> = { here = {}, ci = {}, left = {}, notes = {} }
    local chosen: { [string]: boolean } = {}
    for _, check in ipairs(picked) do
        chosen[check.word] = true
    end
    for _, check in ipairs(checks) do
        if not chosen[check.word] then
            table.insert(placement.left, check)
            continue
        end
        local bound = M.is_here(check) or (opts.rev == true and M.judges_of(check) == Judges.CHANGE)
        if not bound and (M.is_heavy(check) or opts.remote) then
            table.insert(placement.ci, check)
            continue
        end
        local subject = check
        if bound and not M.is_here(check) then
            subject = table.clone(check)
            subject.here = true
        end
        local ci = false
        local gap, line = M.tool_gap(subject, ci)
        if gap == M.Gap.RUN then
            table.insert(placement.here, check)
        else
            table.insert(if gap == M.Gap.SKIP then placement.left else placement.ci, check)
            table.insert(placement.notes, line or "A tool is missing.")
        end
    end
    return placement
end

---Rewrite a file with its `//` one-liner periods dropped.
---@param root the project root
---@param file the path relative to the root
---@return nil with the reason when the file cannot be read or written
function M.fix_comment_periods(root: string, file: string): (boolean?, string?)
    local path = fs.join(root, file)
    local text, err = fs.read(path)
    if not text then
        return nil, err
    end
    local fixed = M.fix_periods(text)
    if fixed == text then
        return true, nil
    end
    return fs.write(path, fixed)
end

---Rewrite a file with a period appended to each doc summary that lacks one.
---@param root the project root
---@param file the path relative to the root
---@return nil with the reason when the file cannot be read or written
function M.fix_summary_periods(root: string, file: string): (boolean?, string?)
    local path = fs.join(root, file)
    local text, err = fs.read(path)
    if not text then
        return nil, err
    end
    local fixed = M.fix_summaries(text)
    if fixed == text then
        return true, nil
    end
    return fs.write(path, fixed)
end

---Print the name of the check that starts.
---@param name the check's name
function LintImpl.step(self: Lint, name: string)
    command.say(`> {name}`)
end

---Add a failed check's name to the list unless it is already there.
---@param failed the failed checks, in the order each first failed
---@param name the check's name
local function record(failed: { string }, name: string)
    for _, seen in ipairs(failed) do
        if seen == name then
            return
        end
    end
    failed[#failed + 1] = name
end

---Record a failure found by an inline check.
---@param name the check's name
---@param message what is wrong, written to standard error
function LintImpl.fail(self: Lint, name: string, message: string)
    local buffer = self.baselined[name]
    if buffer then
        buffer[#buffer + 1] = message
        return
    end
    command.note(message)
    record(self.failed, name)
end

---Hold the failures of an inline check back and judge them against the baseline at finish.
---
---The hit lines of a file are counted by their `file:line:` prefix. A file passes with as many
---hits as its row allows and fails above it, or with hits and no row.
---@param name the check's name
function LintImpl.baseline(self: Lint, name: string)
    self.baselined[name] = self.baselined[name] or {}
end

---Run a command in the project root and record a failure without stopping.
---
---A check that runs a tool cannot be baselined, so a baselined name raises.
---@param name the check's name
---@param argv the command and its arguments
function LintImpl.check(self: Lint, name: string, argv: { string })
    if self.baselined[name] then
        error(`The check {name} runs a tool, so it cannot be baselined.`, 0)
    end
    if self.report then
        return
    end
    if self.verbose >= 1 then
        command.say(`> {name}: {table.concat(argv, " ")}`)
    else
        self:step(name)
    end
    if os.run(argv, { cwd = self.root }) ~= 0 then
        record(self.failed, name)
    end
end

---Skip the check with a note that its tool is missing, or fail it under CI, which never skips one.
---@param binary the missing tool
---@param hint the sentence that says how to get it
---@param name the check it would have run
function LintImpl.missing(self: Lint, binary: string, hint: string, name: string)
    local strict = M.on_ci()
    local outcome = if strict then "cannot run. CI never skips a check." else "is skipped."
    local text = `Tool {binary} not found. The {name} check {outcome} {hint}`
    if strict then
        self:fail(name, text)
        return
    end
    command.note(text)
end

---Say whether a tool exists, and report it as missing when it does not.
---@param binary the tool
---@param hint the sentence that says how to get it
---@param name the check it serves, the binary when nil
function LintImpl.have(self: Lint, binary: string, hint: string, name: string?): boolean
    if os.which(binary) then
        return true
    end
    self:missing(binary, hint, name or binary)
    return false
end

type Query = {
    ---file name globs such as `*.rs`
    globs: { string },
    ---globs relative to the root that are left out
    ignored: { string },
    ---list hidden paths even when `skip_hidden` is set
    hidden: boolean?,
}

local function ignore_globs(root: string): { string }
    local text = fs.read(`{root}/.dev/lint-ignore`)
    local out: { string } = {}
    for _, line in ipairs(if text then lines_of(text) else {}) do
        if line ~= "" and line:sub(1, 1) ~= "#" then
            out[#out + 1] = line
        end
    end
    return out
end

local function is_hidden(file: string): boolean
    return file:sub(1, 1) == "." or file:find("/.", 1, true) ~= nil
end

local function visible(lint: LintFields, file: string, query: Query): boolean
    return query.hidden == true or not (lint.skip_hidden and is_hidden(file))
end

local function files_jj(lint: LintFields, query: Query): { string }?
    local globs, ignored = query.globs, query.ignored
    local root = lint.root
    if not (fs.exists(`{root}/.jj`) and os.which("jj")) then
        return nil
    end
    local include: { string } = {}
    for _, glob in ipairs(globs) do
        include[#include + 1] = `glob:"**/{glob}"`
    end
    local fileset = `({table.concat(include, " | ")})`
    for _, glob in ipairs(ignored) do
        fileset ..= ` ~ glob:"{glob}"`
    end
    fileset ..= ' ~ glob:"**/target/**"'
    local out, code = os.capture({ "jj", "file", "list", fileset }, { cwd = root, stderr = "null" })
    if code ~= 0 then
        command.note(
            `The jj file list command failed with exit {code}. A bad glob in .dev/lint-ignore is the usual cause. Lint falls back to git or rg.`
        )
        return nil
    end
    local files: { string } = {}
    for file in out:gmatch("[^\n]+") do
        if visible(lint, file, query) then
            files[#files + 1] = file
        end
    end
    return files
end

local function files_git(lint: LintFields, query: Query): { string }?
    local globs, ignored = query.globs, query.ignored
    local root = lint.root
    local _, inside = os.capture(
        { "git", "rev-parse", "--is-inside-work-tree" },
        { cwd = root, stderr = "null" }
    )
    if inside ~= 0 then
        return nil
    end
    local argv = { "git", "ls-files", "--cached", "--others", "--exclude-standard", "-z", "--" }
    for _, glob in ipairs(globs) do
        argv[#argv + 1] = `:(glob)**/{glob}`
    end
    for _, glob in ipairs(ignored) do
        argv[#argv + 1] = `:(exclude,glob){glob}`
    end
    argv[#argv + 1] = ":(exclude,glob)**/target/**"
    local out = os.capture(argv, { cwd = root })
    local files: { string } = {}
    for file in out:gmatch("([^\0]+)") do
        if
            file:sub(-1) ~= "/"
            and visible(lint, file, query)
            and fs.is_file(fs.join(root, file))
        then
            files[#files + 1] = file
        end
    end
    return files
end

local function files_rg(lint: LintFields, query: Query): { string }
    local globs, ignored = query.globs, query.ignored
    local argv = { "rg", "--files", "--no-require-git" }
    if lint.skip_hidden and not query.hidden then
        argv[#argv + 1] = "--no-hidden"
    else
        for _, word in ipairs({ "--hidden", "-g", "!.git", "-g", "!.jj" }) do
            argv[#argv + 1] = word
        end
    end
    for _, glob in ipairs(ignored) do
        argv[#argv + 1] = "-g"
        argv[#argv + 1] = `!{glob}`
    end
    for _, word in ipairs({ "-g", "!target", "." }) do
        argv[#argv + 1] = word
    end
    local patterns: { string } = {}
    for _, glob in ipairs(globs) do
        local lua_pattern = glob:gsub("[%^%$%(%)%%%.%[%]%+%-]", "%%%0")
        lua_pattern = lua_pattern:gsub("%*", "[^/]*"):gsub("%?", "[^/]")
        patterns[#patterns + 1] = `^{lua_pattern}$`
    end
    local out = os.capture(argv, { cwd = lint.root })
    local files: { string } = {}
    for file in out:gmatch("[^\n]+") do
        local name: string = file:match("[^/]*$") or ""
        for _, pattern in ipairs(patterns) do
            if name:find(pattern) then
                files[#files + 1] = file:gsub("^%./", "")
                break
            end
        end
    end
    return files
end

local function glob_part(part: string): string
    local escaped = part:gsub("[%^%$%(%)%%%.%[%]%+%-]", "%%%0")
    escaped = escaped:gsub("%*%*", "\2"):gsub("%*", "[^/]*"):gsub("%?", "[^/]")
    escaped = escaped:gsub("\2", ".*")
    return escaped
end

local function glob_patterns(glob: string, whole: boolean): { string }
    -- Match a name glob as it stands
    if not whole then
        return { `^{glob_part(glob)}$` }
    end

    -- Split a path glob at each `**/`, which stands for no folder or for one or more
    local parts: { string } = {}
    local from = 1
    while true do
        local at = glob:find("**/", from, true)
        if not at then
            parts[#parts + 1] = glob:sub(from)
            break
        end
        parts[#parts + 1] = glob:sub(from, at - 1)
        from = at + 3
    end
    local variants: { string } = { glob_part(parts[1]) }
    for index = 2, #parts do
        local grown: { string } = {}
        for _, prefix in ipairs(variants) do
            grown[#grown + 1] = prefix .. glob_part(parts[index])
            grown[#grown + 1] = `{prefix}.-/{glob_part(parts[index])}`
        end
        variants = grown
    end
    local patterns: { string } = {}
    for _, variant in ipairs(variants) do
        patterns[#patterns + 1] = `^{variant}$`
    end
    return patterns
end

local function rev_listed(lint: LintFields, query: Query): { string }
    -- Match each file of the revision by name against the globs and by path against the ignores
    local patterns: { string } = {}
    for _, glob in ipairs(query.globs) do
        table.insert(patterns, glob_patterns(glob, false)[1])
    end
    local ignores: { string } = {}
    for _, glob in ipairs(query.ignored) do
        for _, pattern in ipairs(glob_patterns(glob, true)) do
            table.insert(ignores, pattern)
        end
    end
    local kept: { string } = {}
    for _, file in ipairs(lint.rev_files or {}) do
        local name: string = file:match("[^/]*$") or ""
        local wanted = false
        for _, pattern in ipairs(patterns) do
            wanted = wanted or name:find(pattern) ~= nil
        end
        for _, pattern in ipairs(ignores) do
            wanted = wanted and not file:find(pattern)
        end
        if wanted and not file:find("^target/") and not file:find("/target/", 1, true) then
            if visible(lint, file, query) then
                kept[#kept + 1] = file
            end
        end
    end
    return kept
end

local function covered(paths: { string }?, file: string): boolean
    if paths == nil then
        return true
    end
    for _, path in ipairs(paths) do
        if path == "" or file == path or file:sub(1, #path + 1) == `{path}/` then
            return true
        end
    end
    return false
end

---Read a project file as the run judges it.
---
---A run over a revision reads the file from that commit, and any other run reads the working tree.
---@param file the path relative to the root
---@return the text, nil with the reason when the file cannot be read
function LintImpl.read(self: Lint, file: string): (string?, string?)
    if self.at == nil then
        return fs.read(fs.join(self.root, file))
    end
    local text = vcs.file_at(self.root, self.at, file)
    if text == nil then
        return nil, `the commit {self.at} holds no such file`
    end
    return text, nil
end

---Say whether a file lies at or under one of the run's paths.
---@param file the path relative to the root
---@return true when the run has no paths, or the file is one of them or lies under one
function LintImpl.covers(self: Lint, file: string): boolean
    return covered(self.paths, file)
end

---List the project's files matching the globs, never under a target directory.
---
---In a jj checkout that is what `jj file list` shows. Inside a git work tree it is what git tracks
---or would track, so a nested checkout is never walked. Elsewhere it is a ripgrep walk. A project
---lists globs relative to its root in `.dev/lint-ignore`, one per line, to leave those out, and
---`skip_hidden` drops hidden paths. A run with paths keeps only the files at or under one of them.
---@param globs file name globs such as `*.rs`
---@param opts `hidden` lists hidden paths even when `skip_hidden` is set
---@return paths relative to the root
function LintImpl.files(self: Lint, globs: { string }, opts: { hidden: boolean? }?): { string }
    local query: Query = {
        globs = globs,
        ignored = ignore_globs(self.root),
        hidden = opts and opts.hidden,
    }
    if self.rev_files then
        return rev_listed(self, query)
    end
    local listed = files_jj(self, query) or files_git(self, query) or files_rg(self, query)
    if self.paths == nil then
        return listed
    end
    local kept: { string } = {}
    for _, file in ipairs(listed) do
        if covered(self.paths, file) then
            kept[#kept + 1] = file
        end
    end
    return kept
end

---Split Lua files by extension, so selene and the Lua rules get `.lua` and luau-analyze gets
---`.luau`.
---@param files paths of `.lua` and `.luau` files
---@return the `.lua` files, in order
---@return the `.luau` files, in order
function M.split_lua(files: { string }): ({ string }, { string })
    local lua: { string } = {}
    local luau: { string } = {}
    for _, file in ipairs(files) do
        if file:find("%.luau$") then
            luau[#luau + 1] = file
        elseif file:find("%.lua$") then
            lua[#lua + 1] = file
        end
    end
    return lua, luau
end

---Flags of `dev test` that take a separate value word
local VALUE_FLAGS: { [string]: boolean } = {}
for _, flag in ipairs({
    "-p",
    "--package",
    "--exclude",
    "--bin",
    "--example",
    "--test",
    "--bench",
    "-F",
    "--features",
    "--build-jobs",
    "--cargo-profile",
    "--target",
    "--target-dir",
    "--manifest-path",
    "--cargo-message-format",
    "--config",
    "-Z",
    "--color",
    "-R",
    "--rerun",
    "--run-ignored",
    "--partition",
    "-E",
    "--filterset",
    "--filter-expr",
    "--run-id",
    "-j",
    "--test-threads",
    "--jobs",
    "--retries",
    "--flaky-result",
    "--max-fail",
    "--debugger",
    "--tracer",
    "--no-tests",
    "--stress-count",
    "--stress-duration",
    "--failure-output",
    "--success-output",
    "--status-level",
    "--final-status-level",
    "--show-progress",
    "--max-progress-running",
    "--message-format",
    "--message-format-version",
    "--archive-file",
    "--archive-format",
    "--extract-to",
    "--cargo-metadata",
    "--workspace-remap",
    "--binaries-metadata",
    "--target-dir-remap",
    "--build-dir-remap",
    "--config-file",
    "--user-config-file",
    "--tool-config-file",
    "-P",
    "--profile",
}) do
    VALUE_FLAGS[flag] = true
end

---The filter word that names the crate and runs its Rust tests in full. It is no filter.
M.MANIFEST_WORD = "Cargo.toml"

---Split a `dev test` argument list into its flag words and its test-name filters.
---@param words the words after `dev test`
---@return the flags and the values of the flags that take one, in order
---@return the words that are not flags and not the value of a flag that takes one, in order
function M.split_test_words(words: { string }): ({ string }, { string })
    local flags: { string } = {}
    local filters: { string } = {}
    local skip = false
    for _, word in ipairs(words) do
        if skip then
            skip = false
            flags[#flags + 1] = word
        elseif word:sub(1, 1) ~= "-" then
            filters[#filters + 1] = word
        else
            flags[#flags + 1] = word
            skip = VALUE_FLAGS[word] == true
        end
    end
    return flags, filters
end

---Pick the test-name filters out of a `dev test` argument list, the one split a project's test
---module and the test template share.
---@param words the words after `dev test`
---@return the words that are not flags and not the value of a flag that takes one, in order
function M.test_filters(words: { string }): { string }
    local _, filters = M.split_test_words(words)
    return filters
end

local function binds_alias_require(text: string, name: string): boolean
    for _, line in ipairs(lines_of(text)) do
        if line:match(`^%s*local%s+{name}%s*=%s*require%s*%(%s*["']@`) then
            return true
        end
    end
    return false
end

---Keep the luau-analyze findings, an unresolved require among them, except those from a file
---under the generated declarations folder. An unknown type with a dotted name is dropped when
---its file binds the prefix to an `@` alias require.
---@param text the luau-analyze output
---@param root absolute project root, which the finding paths are relative to
---@param generated the declarations folder as the `dev` alias gives it, when the project has one
---@return the finding blocks, each a header line with its continuation lines
function M.analyze_findings(text: string, root: string, generated: string?): { string }
    local found: { string } = {}
    local keep = false
    local sources: { [string]: string } = {}
    local inside = generated and fs.join(root, (generated:gsub("^%./", "")), "/")
    for _, line in ipairs(lines_of(text)) do
        local file = line:match("^(%S+)%(%d+,%d+%): ")
        if file then
            local path: string = if file:sub(1, 1) == "/"
                then file
                else fs.join(root, (file:gsub("^%./", "")))
            local prefix = line:match("Unknown type '([%w_]+)%.[%w_]+'")
            local dropped = false
            if prefix then
                sources[file] = sources[file] or fs.read(path) or ""
                dropped = binds_alias_require(sources[file], prefix)
            end
            if inside and path:sub(1, #inside) == inside then
                dropped = true
            end
            keep = not dropped
            if keep then
                found[#found + 1] = if line:find("Unknown require: unsupported path", 1, true)
                    then `{line}; write the alias in .luaurc with a leading ./, as "./.dev/lib"`
                    else line
            end
        elseif keep and line ~= "" then
            found[#found] = `{found[#found]}\n{line}`
        end
    end
    return found
end

local function ends_in_newline(body: string): boolean
    local slashes = body:match("(\\*)n$")
    return slashes ~= nil and #slashes % 2 == 1
end

---Find the string entries of a `table.concat` fixture that end in a newline.
---
---Only an entry that is a whole string literal counts, so a piece joined with `..` into a longer
---entry passes, and so does a string that is the argument of a call.
---@param text contents of a Luau file
---@return line numbers of the findings
function M.newline_entries(text: string): { number }
    local found: { number } = {}
    local from = 1
    while true do
        local open = text:find(CONCAT_OPEN, from, true)
        if not open then
            break
        end
        local pos = open + #CONCAT_OPEN
        local depth = 1
        local calls = 0
        while depth > 0 and pos <= #text do
            local char = text:sub(pos, pos)
            if char == '"' or char == "'" then
                local close = pos + 1
                while close <= #text and text:sub(close, close) ~= char do
                    if text:sub(close, close) == "\\" then
                        close += 1
                    end
                    close += 1
                end
                local after = text:match("^%s*(.)", close + 1)
                if
                    depth == 1
                    and calls == 0
                    and (after == "," or after == "}")
                    and ends_in_newline(text:sub(pos + 1, close - 1))
                then
                    local _, breaks = text:sub(1, pos):gsub("\n", "")
                    found[#found + 1] = breaks + 1
                end
                pos = close + 1
            elseif char == "-" and text:sub(pos + 1, pos + 1) == "-" then
                pos = text:find("\n", pos, true) or #text + 1
            else
                if char == "{" then
                    depth += 1
                elseif char == "}" then
                    depth -= 1
                elseif char == "(" then
                    calls += 1
                elseif char == ")" then
                    calls -= 1
                end
                pos += 1
            end
        end
        from = open + #CONCAT_OPEN
    end
    return found
end

---Read the folder the project's `.luaurc` gives the `dev` alias, or nil when it sets none.
---@param root the project root
---@return the alias value relative to the root, or nil
function M.dev_alias(root: string): string?
    local text = fs.read(`{root}/.luaurc`)
    local doc = text and json.decode(text)
    local aliases = type(doc) == "table" and doc.aliases
    local folder = type(aliases) == "table" and aliases.dev
    return type(folder) == "string" and folder or nil
end

---Type-check the `.luau` files among the paths with luau-analyze in its default non-strict mode.
---
---A `.lua` file in the list is left to selene, and a list with no `.luau` file runs nothing. When
---the project's `.luaurc` sets the `dev` alias, the dev declarations are written into its folder
---first, so luau-analyze reads them for `@dev/NAME`.
---@param files paths of `.lua` and `.luau` files
function LintImpl.luau_analyze(self: Lint, files: { string })
    local _, luau = M.split_lua(files)
    if self.report or #luau == 0 then
        return
    end
    if not self:have("luau-analyze", "Install luau and put it on PATH.") then
        return
    end
    self:step("luau-analyze")
    local folder = M.dev_alias(self.root)
    if folder then
        local changed, reason = require("@dev/luautypes").write(`{self.root}/{folder}`, self.root)
        if not changed then
            self:fail("luau-analyze", `The dev declarations were not written: {reason}`)
            return
        end
    end
    local argv = M.with_files({ "luau-analyze" }, luau)
    local out, code = os.capture(argv, { cwd = self.root, stderr = "stdout" })
    if code ~= 0 and not out:find("%(%d+,%d+%): ") then
        self:fail("luau-analyze", out)
        return
    end
    for _, finding in ipairs(M.analyze_findings(out, self.root, folder)) do
        self:fail("luau-analyze", finding)
    end
end

---Check the `.lua` files among the paths with the selene lints built into dev, which needs no
---selene binary.
---
---Each finding fails the `selene` check as `FILE:LINE:COLUMN: RULE: MESSAGE`, warnings included,
---and a config, std file or source file that does not load fails it once with a line naming it. The
---config's `exclude` does not apply. A list with no `.lua` file runs nothing.
---@param files paths of `.lua` and `.luau` files, relative to the root
---@param opts config is the config path under the root, selene.toml there when not given
function LintImpl.selene(self: Lint, files: { string }, opts: { config: string? }?)
    local lua = M.split_lua(files)
    if self.report or #lua == 0 then
        return
    end
    self:step("selene")
    local findings, reason = selene.check(self.root, lua, opts)
    if not findings then
        self:fail("selene", reason or "The selene lints did not run.")
        return
    end
    for _, found in ipairs(findings) do
        self:fail(
            "selene",
            `{found.file}:{found.line}:{found.column}: {found.rule}: {found.message}`
        )
    end
end

local function in_dev_dirs(file: string): boolean
    return file:find("^%.dev/") ~= nil or file:find("^%.ci/") ~= nil
end

---List the Lua files under the project's `.dev` and `.ci` directories, and no other Lua.
---
---The list holds them whether or not hidden paths are skipped, and `.dev/lint-ignore` still leaves
---paths out.
---@return paths relative to the root
function LintImpl.dev_lua(self: Lint): { string }
    local files: { string } = {}
    local listed: { string } = self:files({ "*.lua", "*.luau" }, { hidden = true })
    for _, file in ipairs(listed) do
        if in_dev_dirs(file) then
            files[#files + 1] = file
        end
    end
    return files
end

---List every Lua file the lint and fmt commands check once: the Lua outside `.dev` and `.ci`,
---then the `.dev` and `.ci` Lua, whether or not hidden paths are skipped.
---@return paths relative to the root
function LintImpl.all_lua(self: Lint): { string }
    local files: { string } = {}
    local listed: { string } = self:files({ "*.lua", "*.luau" })
    for _, file in ipairs(listed) do
        if not in_dev_dirs(file) then
            files[#files + 1] = file
        end
    end
    local dev_files: { string } = self:dev_lua()
    for _, file in ipairs(dev_files) do
        files[#files + 1] = file
    end
    return files
end

export type Hit = {
    ---the path as ripgrep printed it
    file: string,
    ---the line number
    line: number,
    ---the matching line
    text: string,
}

---Search files with ripgrep.
---@param pattern the regular expression
---@param files paths relative to the root
---@return the matches, in ripgrep's order
function LintImpl.grep(self: Lint, pattern: string, files: { string }): { Hit }
    if #files == 0 then
        return {}
    end
    local argv = M.with_files({
        "rg",
        "--no-heading",
        "-n",
        "--with-filename",
        "--field-match-separator",
        "::",
        pattern,
    }, files)
    local out = os.capture(argv, { cwd = self.root })
    local hits: { Hit } = {}
    for row in out:gmatch("[^\n]+") do
        local file, number, text = row:match("^(.-)::(%d+)::(.*)$")
        if file and text then
            -- The pattern matched digits, so the conversion succeeds
            hits[#hits + 1] = { file = file, line = tonumber(number) :: number, text = text }
        end
    end
    return hits
end

---Read a project file, or fail the check naming the file when it cannot be read.
---@param lint the lint run
---@param name the check that needs the file
---@param file the path relative to the root
---@return nil after the failure
local function read_or_fail(lint: Lint, name: string, file: string): string?
    local text, err = lint:read(file)
    if not text then
        lint:fail(name, `{file}: cannot read the file: {err}`)
    end
    return text
end

---Fail on each full-line comment that directly follows code.
---@param file the path relative to the root
---@param marker the comment marker
function LintImpl.comment_spacing(self: Lint, file: string, marker: Marker)
    local text = read_or_fail(self, CHECK_SPACING, file)
    if not text then
        return
    end
    for _, number in ipairs(M.spacing(text, marker)) do
        self:fail(CHECK_SPACING, spacing_line(file, number))
    end
end

---Fail on each run of three or more consecutive full-line comments.
---@param file the path relative to the root
---@param marker the comment marker
function LintImpl.comment_runs(self: Lint, file: string, marker: Marker)
    local text = read_or_fail(self, CHECK_RUNS, file)
    if not text then
        return
    end
    for _, run in ipairs(M.runs(text, marker)) do
        self:fail(CHECK_RUNS, runs_line(file, run))
    end
end

---Fail on each full-line comment wider than 100 columns, except a `---@` annotation.
---@param file the path relative to the root
function LintImpl.comment_width(self: Lint, file: string)
    local text = read_or_fail(self, CHECK_WIDTH, file)
    if not text then
        return
    end
    for _, number in ipairs(M.width(text)) do
        self:fail(CHECK_WIDTH, width_line(file, number))
    end
end

---Fail on each stanza with no `--` comment first, in a function of three or more stanzas.
---
---A `_test.luau` file anywhere, `.dev/tests` included, also fails on a `table.concat` fixture
---entry that ends in a newline.
---@param file the path relative to the root
function LintImpl.stanza_headers(self: Lint, file: string)
    local text = read_or_fail(self, CHECK_STANZAS, file)
    if not text then
        return
    end
    for _, number in ipairs(M.unheaded(text)) do
        self:fail(CHECK_STANZAS, stanza_line(file, number))
    end
    if file:find("_test%.luau$") then
        for _, number in ipairs(M.newline_entries(text)) do
            self:fail(CHECK_CONCAT, concat_line(file, number))
        end
    end
end

---Fail on non-helper shell outside .dev/standalone and on bad standalone headers.
function LintImpl.standalone(self: Lint)
    self:step("standalone shell")
    for _, line in ipairs(standalone.problems(self.root)) do
        self:fail("standalone shell", line)
    end
end

local function sorted_names(buffers: { [string]: { string } }): { string }
    local names: { string } = {}
    for name in pairs(buffers) do
        names[#names + 1] = name
    end
    table.sort(names)
    return names
end

---Write the hit count of each file of each baselined check as JSON to the report file.
---@param lint the lint run
---@param path the report file
---@return 0, or 1 when the report cannot be written
local function write_report(lint: Lint, path: string): number
    local counts: { [string]: { [string]: number } } = {}
    for name, hits in pairs(lint.baselined) do
        local by_file = baseline.group(hits)
        local per_file: { [string]: number } = {}
        for file, list in pairs(by_file) do
            per_file[file] = #list
        end
        counts[name] = per_file
    end
    local written, err = fs.write(path, assert(json.encode(counts)))
    if not written then
        command.note(`The baseline counts cannot be written to {path}: {err}`)
        return 1
    end
    return 0
end

---Judge the hits of each baselined check against its rows.
---@param lint the lint run
local function settle(lint: Lint)
    -- Stop when no check is baselined, and read the rows otherwise
    local names = sorted_names(lint.baselined)
    if #names == 0 then
        return
    end
    local rows, why = baseline.read(lint.root)
    if why then
        command.note(why)
        record(lint.failed, CHECK_BASELINE)
        return
    end

    -- Print each file above its row and every hit of it
    local fallen = 0
    for _, name in ipairs(names) do
        local by_file, loose = baseline.group(lint.baselined[name])
        local verdict = baseline.judge(name, by_file, baseline.allowed(rows, name))
        for _, line in ipairs(loose) do
            command.note(line)
            record(lint.failed, name)
        end
        for _, line in ipairs(verdict.over) do
            command.note(line)
            record(lint.failed, name)
        end
        for _, file in ipairs(verdict.fallen) do
            if lint:covers(file) then
                fallen += 1
            end
        end
    end

    -- Name the command that lowers the rows a file has fallen below
    if fallen > 0 then
        command.note(
            `The baseline holds rows above the hits of {fallen} files. `
                .. "Run dev baseline prune to lower them."
        )
    end
end

---Give the exit code: 0 when every check passed, else 1 after naming the failed checks.
function LintImpl.finish(self: Lint): number
    if self.report then
        return write_report(self, self.report)
    end
    settle(self)
    if #self.failed == 0 then
        return 0
    end
    command.note(`These checks failed: {table.concat(self.failed, ", ")}.`)
    return 1
end

-- Typing the table as LintMethods fails the analysis when a method drifts from its signature
local methods: LintMethods = LintImpl
LintImpl.__index = methods

return M

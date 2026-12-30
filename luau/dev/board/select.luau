--!strict
local check = require("@dev/board/check")
local config = require("@dev/config")
local command = require("@dev/command")
local fs = require("@dev/fs")
local glob = require("@dev/glob")
local lintset = require("@dev/lintset")
local luautypes = require("@dev/luautypes")

---The test suites a change touches, which a card's check runs in place of the whole suite.
local M = {}

export type Sources = { [string]: string }

export type Names = { [string]: string }

export type Users = { [string]: { [string]: boolean } }

local ROW = { "dev", "--remote", "test" }
local TESTS_PREFIX = "tests/"
local NATIVE_PREFIX = "tests/native/"
local EMBEDDED_PREFIX = "luau/dev/"
local DOCS_PREFIX = "docs/"
local RUNTIME = "@dev/runtime"
local TESTENV = "@dev/testenv"
---The paths a project holds its tests under when it names none.
M.DEFAULT_TEST_PATHS = { TESTS_PREFIX }
local REQUIRE = "require%s*%(?%s*[\"']([%w_%.%-@/]+)[\"']"
local PREFIX_REQUIRE = "require%s*%(?%s*[\"']([%w_%.%-@/]+[%./])[\"']%s*%.%."

local function is_suite(path: string): boolean
    if path:sub(1, #TESTS_PREFIX) ~= TESTS_PREFIX then
        return false
    end
    local base = path:match("[^/]+$")
    if not base then
        return false
    end
    return base:match("_test%.luau?$") ~= nil
        or base:match("%.bats$") ~= nil
        or base:match("_test%.sh$") ~= nil
        or base:match("^test%-.*%.sh$") ~= nil
end

local function is_native(path: string): boolean
    return path:sub(1, #NATIVE_PREFIX) == NATIVE_PREFIX
end

---Say whether a path sits under one of the test paths.
---@param path a path from the project root
---@param prefixes the test paths, which default to `tests/`
---@return whether the path is a test or a test helper
function M.is_test_path(path: string, prefixes: { string }?): boolean
    for _, prefix in ipairs(prefixes or M.DEFAULT_TEST_PATHS) do
        if path:sub(1, #prefix) == prefix then
            return true
        end
    end
    return false
end

---Name a module as its requirers write it.
---
---A Luau module under `luau/` is `@alias/x/y` for `x/y.luau` or `x/y/init.luau`, and a Lua module
---under `lua/` is the dotted `x.y`.
local function module_name(path: string): string?
    local luau = ("/" .. path):match("/luau/(.+)%.luau$")
    if luau then
        return "@" .. (luau:gsub("/init$", ""))
    end
    local tail = ("/" .. path):match("/lua/(.+)%.lua$")
    if not tail then
        return nil
    end
    return (tail:gsub("/init$", ""):gsub("/", "."))
end

local function is_doc_page(path: string): boolean
    return path:sub(1, #DOCS_PREFIX) == DOCS_PREFIX and path:match("%.md$") ~= nil
end

local function is_command(path: string): boolean
    return path:match("%.luau?$") ~= nil
        and path:sub(1, #TESTS_PREFIX) ~= TESTS_PREFIX
        and module_name(path) == nil
end

local function requires(text: string): () -> ...string
    return text:gmatch(REQUIRE)
end

---Resolve a relative `./x` or `../x` require against the requiring file.
---
---The file may be `x.luau` or `x/init.luau`. An `init.luau` stands for its own folder, so its `./x`
---is the sibling of that folder.
---@param from the requiring file's path
---@param dep the required string
---@return the two paths the require may name
function M.relative(from: string, dep: string): { string }
    local parts: { string } = {}
    local dir = from:match("^(.*)/[^/]*$") or ""
    if from == "init.luau" or from:sub(-10) == "/init.luau" then
        dir = dir:match("^(.*)/[^/]*$") or ""
    end
    for part in (dir .. "/" .. dep):gmatch("[^/]+") do
        if part == ".." then
            table.remove(parts)
        elseif part ~= "." then
            parts[#parts + 1] = part
        end
    end
    local base = table.concat(parts, "/")
    return { base .. ".luau", base .. "/init.luau" }
end

---Name what a require string loads, as the keys the closure walk uses.
---
---A relative require resolves against the requiring file.
---@param from the requiring file's path
---@param dep the required string
---@param names the module name of each path
---@return the keys, which are the string itself unless it is relative
local function targets(from: string, dep: string, names: Names): { string }
    if dep:sub(1, 1) ~= "." then
        return { dep }
    end
    local out: { string } = {}
    for _, path in ipairs(M.relative(from, dep)) do
        out[#out + 1] = names[path] or path
    end
    return out
end

---Find the modules that load a module, by name and by the prefix of a concatenated require.
---@param sources the text of each file by path
---@param names the module name of each Lua path
---@return users the loaders by required name
---@return prefix_users the loaders by name prefix
local function loaders(sources: Sources, names: Names): (Users, Users)
    local users: Users = {}
    local prefix_users: Users = {}
    for path, text in pairs(sources) do
        local name = names[path] or path
        for dep in requires(text) do
            for _, key in ipairs(targets(path, dep, names)) do
                users[key] = users[key] or {}
                users[key][name] = true
            end
        end
        for prefix in text:gmatch(PREFIX_REQUIRE) do
            prefix_users[prefix] = prefix_users[prefix] or {}
            prefix_users[prefix][name] = true
        end
    end
    return users, prefix_users
end

local function closure_of(start: string, users: Users, prefix_users: Users): { [string]: boolean }
    local closure, queue = { [start] = true }, { start }
    local head = 1
    while head <= #queue do
        local name = queue[head]
        local found = { users[name] or {} }
        for prefix, loading in pairs(prefix_users) do
            if name:sub(1, #prefix) == prefix then
                found[#found + 1] = loading
            end
        end
        for _, set in ipairs(found) do
            for user in pairs(set) do
                if not closure[user] then
                    closure[user] = true
                    queue[#queue + 1] = user
                end
            end
        end
        head = head + 1
    end
    return closure
end

---Find the suites that drive the dev binary.
---
---A bats or shell suite runs it. A Luau suite runs it when it requires `@dev/runtime` for the
---binary's path or `@dev/testenv`, which runs it, or requires a test helper that does.
---@param sources the text of each Lua file and suite by path from the root
---@param users the loaders by required name
---@return the suite paths
local function binary_suites(sources: Sources, users: Users): { string }
    -- Seed the walk with the test files that require the runtime
    local reaching: { [string]: boolean } = {}
    local queue: { string } = {}
    for _, module in ipairs({ RUNTIME, TESTENV }) do
        for path in pairs(users[module] or {}) do
            if path:sub(1, #TESTS_PREFIX) == TESTS_PREFIX and not reaching[path] then
                reaching[path] = true
                queue[#queue + 1] = path
            end
        end
    end

    -- Add the test helpers and suites that load those files
    local head = 1
    while head <= #queue do
        for user in pairs(users[queue[head]] or {}) do
            if user:sub(1, #TESTS_PREFIX) == TESTS_PREFIX and not reaching[user] then
                reaching[user] = true
                queue[#queue + 1] = user
            end
        end
        head = head + 1
    end

    -- Keep the bats, shell and reaching Luau suites outside tests/native
    local out: { string } = {}
    for path in pairs(sources) do
        local luau = path:match("%.luau?$") ~= nil
        if is_suite(path) and not is_native(path) and (not luau or reaching[path]) then
            out[#out + 1] = path
        end
    end
    return out
end

---Say whether a text holds a file name as a whole name.
---
---No letter, digit, `_`, `-` or `.` may come before it, and no letter, digit or `_` after it.
local function names_file(text: string, file: string): boolean
    local from = 1
    while true do
        local first, last = text:find(file, from, true)
        if not first or not last then
            return false
        end
        local before = text:sub(first - 1, first - 1)
        local after = text:sub(last + 1, last + 1)
        if not before:match("[%w_%-%.]") and not after:match("[%w_]") then
            return true
        end
        from = first + 1
    end
end

---Say whether a text holds a folder as a whole quoted string.
---
---Single or double quotes may wrap it, and a leading or trailing slash may sit inside them.
local function quotes_folder(text: string, folder: string): boolean
    for _, quote in ipairs({ '"', "'" }) do
        for _, lead in ipairs({ "", "/" }) do
            for _, trail in ipairs({ "", "/" }) do
                if text:find(quote .. lead .. folder .. trail .. quote, 1, true) then
                    return true
                end
            end
        end
    end
    return false
end

---Find the suites outside `tests/native/` that name a file or quote a folder and no walk picked.
---@param sources the text of each Lua file and suite by path from the root
---@param selected the suites the walks picked
---@param files the touched module file names
---@param folders the folders on the path of a touched module, the root left out
---@return the sorted suite paths
local function named_suites(
    sources: Sources,
    selected: { [string]: boolean },
    files: { string },
    folders: { string }
): { string }
    local found: { string } = {}
    for suite, text in pairs(sources) do
        if is_suite(suite) and not is_native(suite) and not selected[suite] then
            local hit = false
            for _, file in ipairs(files) do
                hit = hit or names_file(text, file)
            end
            for _, folder in ipairs(folders) do
                hit = hit or quotes_folder(text, folder)
            end
            if hit then
                found[#found + 1] = suite
            end
        end
    end
    table.sort(found)
    return found
end

---Pick the suites that cover a change from the text of every Lua file and suite.
---
---A touched suite is picked itself, except one under `tests/native/`, which leaves the map unsure.
---A path-filtered test run refuses that path. A touched Lua module picks every Lua suite that
---requires it, directly, through the modules that require it, or through a concatenated require,
---and no other.
---A touched module under `luau/dev/` also picks every suite that drives the dev binary, which
---embeds it. A touched module also picks every suite outside `tests/native/` whose text names the
---module's file name as a whole name, which catches a suite that reads the source by path. It
---also picks every such suite whose text holds, as a whole quoted string, a folder on the module's
---path below the root, which catches a suite that walks a folder.
---The binary embeds a Markdown page under `docs/`, so a touched page picks every suite that drives
---the dev binary, every suite that names the page's file name and every suite that quotes a folder
---on its path.
---A touched file that is not a Lua module, a suite or a page under `docs/`, a touched test helper,
---or a touched module that no Lua suite reaches or that a command file loads leaves the map
---unsure.
---@param sources the text of each Lua file and suite by path from the root
---@param touched the paths the change touches
---@return the sorted suite paths, nil when the whole suite should run
---@return the sorted suite paths that only the file name or folder match added
function M.pick(sources: Sources, touched: { string }): ({ string }?, { string })
    local added: { string } = {}
    if #touched == 0 then
        return nil, added
    end
    local names: Names = {}
    for path in pairs(sources) do
        local name = module_name(path)
        if name then
            names[path] = name
        end
    end
    local users, prefix_users = loaders(sources, names)
    local selected: { [string]: boolean } = {}
    local changed: { string } = {}
    local files: { string } = {}
    local folders: { string } = {}
    local seen: { [string]: boolean } = {}
    local embedded = false
    local function note_file(path: string)
        files[#files + 1] = path:match("[^/]+$") or path
        local folder = ""
        for part in path:gmatch("([^/]+)/") do
            folder = folder == "" and part or folder .. "/" .. part
            if not seen[folder] then
                seen[folder] = true
                folders[#folders + 1] = folder
            end
        end
    end
    for _, path in ipairs(touched) do
        local name = names[path]
        if is_suite(path) then
            if is_native(path) then
                return nil, added
            end
            if sources[path] then
                selected[path] = true
            end
        elseif name and path:sub(1, #TESTS_PREFIX) ~= TESTS_PREFIX then
            changed[#changed + 1] = name
            note_file(path)
            embedded = embedded or path:sub(1, #EMBEDDED_PREFIX) == EMBEDDED_PREFIX
        elseif is_doc_page(path) then
            note_file(path)
            embedded = true
        else
            return nil, added
        end
    end
    for _, name in ipairs(changed) do
        local closure = closure_of(name, users, prefix_users)
        for member in pairs(closure) do
            if sources[member] and is_command(member) then
                return nil, added
            end
        end
        local reached = false
        for suite, text in pairs(sources) do
            if is_suite(suite) and not is_native(suite) and suite:match("%.luau?$") then
                for dep in requires(text) do
                    for _, key in ipairs(targets(suite, dep, names)) do
                        if closure[key] then
                            selected[suite] = true
                            reached = true
                        end
                    end
                end
            end
        end
        if not reached then
            return nil, added
        end
    end
    if embedded then
        for _, suite in ipairs(binary_suites(sources, users)) do
            selected[suite] = true
        end
    end
    added = named_suites(sources, selected, files, folders)
    for _, suite in ipairs(added) do
        selected[suite] = true
    end
    local out: { string } = {}
    for path in pairs(selected) do
        out[#out + 1] = path
    end
    if #out == 0 then
        return nil, added
    end
    table.sort(out)
    return out, added
end

---Read the text of every Lua file and suite under a project.
---
---The folder that holds the generated type declarations is left out, to keep each declaration
---file from counting as a command file.
---@param root the project root
---@return the text by path, nil when the files could not be listed
function M.sources(root: string): Sources?
    local paths = glob.walk(root, {
        hidden = true,
        gitignore = false,
        include = { "*.lua", "*.luau", "*.bats", "*.sh" },
        exclude = { ".jj", ".git" },
    })
    if not paths then
        return nil
    end
    local declarations = luautypes.folder(root):gsub("^%./", ""):gsub("/+$", "") .. "/"
    local sources: Sources = {}
    for _, path in ipairs(paths) do
        local generated = path:sub(1, #declarations) == declarations
        if not generated and (path:match("%.luau?$") or is_suite(path)) then
            local text = fs.read(fs.join(root, path))
            if text then
                sources[path] = text
            end
        end
    end
    return sources
end

---Say whether the project lets check and the land recheck narrow a test row.
---
---A `[board.check]` table with `narrow = false` turns narrowing off, and a value that is not a
---boolean ends the process with exit 1.
---@param root the project root
---@return whether narrowing is on, which it is unless the setting is false
function M.enabled(root: string): boolean
    local key = "board.check.narrow"
    local value: unknown = config.get(root, key)
    if value == nil then
        return true
    end
    if type(value) ~= "boolean" then
        return command.die("The `" .. key .. "` setting must be true or false.")
    end
    return value
end

local function has_native_suite(sources: Sources): boolean
    for path in pairs(sources) do
        if is_suite(path) and is_native(path) then
            return true
        end
    end
    return false
end

---Say that a narrowed row is not a full test run, and which step runs the whole suite.
---@param root the project root
---@return the sentences that follow a narrowing note
function M.full_run_note(root: string): string
    local rows: unknown = config.get(root, "board.release.checks")
    if type(rows) == "table" then
        for _, row in pairs(rows :: { unknown }) do
            if type(row) == "string" and row:match("^%s*dev%s+%-%-remote%s+test%s*$") then
                return "That is not a full test run. `dev board ship` runs the whole suite."
            end
        end
    end
    return "That is not a full test run. No later step runs the whole suite, so run plain"
        .. " `dev --remote test` first when the card needs one."
end

---Say whether a row is a plain `dev --remote test` row that the project lets narrow.
---@param root the project root
---@param argv the row's words
---@return whether the row is that row and narrowing is on
local function narrowable(root: string, argv: { string }): boolean
    if #argv ~= #ROW then
        return false
    end
    for i, word in ipairs(ROW) do
        if argv[i] ~= word then
            return false
        end
    end
    return M.enabled(root)
end

---Name the suites on a plain test row.
---
---A project that holds a suite under `tests/native/` also gets the word `Cargo.toml` ahead of the
---suites, which makes the run start every Rust test and is no filter.
---@param argv the row's words
---@param sources the text of each Lua file and suite by path from the root
---@param suites the suite paths to name
---@return the row with `-- SUITES` after it
local function with_suites(argv: { string }, sources: Sources, suites: { string }): { string }
    local out = { table.unpack(argv) }
    out[#out + 1] = "--"
    if has_native_suite(sources) then
        out[#out + 1] = lintset.MANIFEST_WORD
    end
    for _, suite in ipairs(suites) do
        out[#out + 1] = suite
    end
    return out
end

---Say whether a suite list would take more than half of the record's comment budget.
---@param suites the suite paths a row would name
---@return whether the row is better run whole
local function too_many(suites: { string }): boolean
    local bytes = 0
    for _, suite in ipairs(suites) do
        bytes += #suite + 1
    end
    return bytes > check.COMMENT_BUDGET_BYTES // 2
end

---Narrow a plain `dev --remote test` row to the suites a change covers.
---
---A row that reaches too many suites to record runs whole.
---@param root the project root
---@param argv the row's words
---@param touched the paths the change touches, called for a plain test row only
---@return the row with `-- SUITES` after it, or the row as given when unsure
---@return how many suites the row names, 0 when it is unchanged
---@return the suites only the file name match added
---@return how many suites the row reached when it runs whole for reaching too many, else 0
function M.narrow(
    root: string,
    argv: { string },
    touched: () -> { string }?
): ({ string }, number, { string }, number)
    local none: { string } = {}
    if not narrowable(root, argv) then
        return argv, 0, none, 0
    end
    local paths = touched()
    local sources = paths and M.sources(root)
    local suites, added = nil, none
    if paths and sources then
        suites, added = M.pick(sources, paths)
    end
    if not suites or not sources then
        return argv, 0, none, 0
    end
    if too_many(suites) then
        return argv, 0, none, #suites
    end
    return with_suites(argv, sources, suites), #suites, added, 0
end

---Pick the suites a set of files reaches, an empty set reaching none.
---@param sources the text of each Lua file and suite by path from the root
---@param files the paths of the set
---@return the sorted suite paths, nil when the map cannot place the set
local function reached(sources: Sources, files: { string }): { string }?
    if #files == 0 then
        return {}
    end
    return (M.pick(sources, files))
end

---Pick the suites that two sets of files both reach.
---
---A suite can change its result only when it reads files of both sets, so these are the only
---suites worth running. A set the map cannot place counts as every suite, which leaves the suites
---of the other set.
---@param sources the text of each Lua file and suite by path from the root
---@param mine the first set of files
---@param theirs the second set of files
---@return the sorted common suites, empty when they share none, nil when neither set can be placed
function M.common(sources: Sources, mine: { string }, theirs: { string }): { string }?
    local first, second = reached(sources, mine), reached(sources, theirs)
    if first == nil then
        return second
    end
    if second == nil then
        return first
    end
    local in_second: { [string]: boolean } = {}
    for _, suite in ipairs(second) do
        in_second[suite] = true
    end
    local out: { string } = {}
    for _, suite in ipairs(first) do
        if in_second[suite] then
            out[#out + 1] = suite
        end
    end
    return out
end

---Narrow a plain `dev --remote test` row to the suites that two sets of files both reach.
---@param root the project root
---@param argv the row's words
---@param mine the first set of files, called for a plain test row only
---@param theirs the second set of files, called for a plain test row only
---@return the row with `-- SUITES` after it, or the row as given when unsure, nil when the sets share no suite and the row has nothing to run
---@return how many suites the row names, 0 when it is unchanged
function M.narrow_common(
    root: string,
    argv: { string },
    mine: () -> { string }?,
    theirs: () -> { string }?
): ({ string }?, number)
    if not narrowable(root, argv) then
        return argv, 0
    end
    local first, second = mine(), theirs()
    local sources = first and second and M.sources(root)
    local suites = if sources and first and second then M.common(sources, first, second) else nil
    if not suites or not sources then
        return argv, 0
    end
    if #suites == 0 then
        return nil, 0
    end
    if too_many(suites) then
        return argv, 0
    end
    return with_suites(argv, sources, suites), #suites
end

---Narrow every plain test row of a card's checks, leaving a negated row as it is.
---@param root the project root
---@param commands the card's checks rows as it holds them
---@param argvs the rows' words
---@param touched the paths the change touches
---@param note says which row was narrowed
---@param whole says which row reached too many suites to narrow, and how many
---@return the rows' words after narrowing
function M.narrow_rows(
    root: string,
    commands: { string },
    argvs: { { string } },
    touched: () -> { string }?,
    note: (row: number, count: number, added: { string }) -> (),
    whole: ((row: number, reached: number) -> ())?
): { { string } }
    local out: { { string } } = {}
    for i, argv in ipairs(argvs) do
        local count = 0
        local reached = 0
        local added: { string } = {}
        out[i] = argv
        if not commands[i]:match("^! ") then
            out[i], count, added, reached = M.narrow(root, argv, touched)
        end
        if count > 0 then
            note(i, count, added)
        elseif reached > 0 and whole then
            whole(i, reached)
        end
    end
    return out
end

return M

--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local fs = require("@dev/fs")
local json = require("@dev/json")
local runtime = require("@dev/runtime")
local luautypes = require("@dev/luautypes")
local support = require("./support")

---The `.luaurc` of a project that sets the `dev` alias
local ALIAS_RC = '{ "aliases": { "dev": "./.dev/types" } }\n'

---The native modules a declaration file is written for, by name
local MODULES = {
    runtime = runtime,
    globals = require("@dev/globals"),
    log = require("@dev/log"),
    os = os,
    fs = fs,
    link = require("@dev/link"),
    lock = require("@dev/lock"),
    hash = require("@dev/hash"),
    secret = require("@dev/secret"),
    http = require("@dev/http"),
    json = json,
    toml = require("@dev/toml"),
    manifest = require("@dev/manifest"),
    markdown = require("@dev/markdown"),
    term = require("@dev/term"),
    progress = require("@dev/progress"),
    regex = require("@dev/regex"),
    diff = require("@dev/diff"),
    selene = require("@dev/selene"),
    stylua = require("@dev/stylua"),
    tokens = require("@dev/tokens"),
    fuzzy = require("@dev/fuzzy"),
    dirs = require("@dev/dirs"),
    glob = require("@dev/glob"),
    sys = require("@dev/sys"),
    archive = require("@dev/archive"),
    time = require("@dev/time"),
    semver = require("@dev/semver"),
    base64 = require("@dev/base64"),
    uuid = require("@dev/uuid"),
    spec = require("@dev/spec"),
}

-- The highlight module exists only in a build with its Cargo feature
local has_highlight, highlight = pcall(require, "@dev/highlight")
if has_highlight then
    MODULES.highlight = highlight
end

---The fewest one-line function signatures the embedded modules hold, far under their real count
local MIN_SIGNATURES = 400

local NATIVE_SET: { [string]: boolean } = {}
for name in pairs(MODULES) do
    NATIVE_SET[name] = true
end

local NATIVE = {}
for name in pairs(MODULES) do
    NATIVE[#NATIVE + 1] = name
end
table.sort(NATIVE)

local function native_modules(): { string }
    local found = {}
    for _, entry in runtime.signatures() do
        if entry.module:find("^%l") and not table.find(found, entry.module) then
            found[#found + 1] = entry.module
        end
    end
    table.sort(found)
    return found
end

test("the declarations hold each embedded Luau module but the commands", function()
    local files = luautypes.files()
    ok(files["command.luau"], "no command.luau")
    ok(files["ui/picker.luau"], "no ui/picker.luau")
    eq(files["commands/fmt.luau"], nil)
end)

test("a module beside a folder of its name is written as that folder's init", function()
    local files = luautypes.files()
    ok(files["ui/init.luau"], "no ui/init.luau")
    eq(files["ui.luau"], nil)
    ok(files["board/init.luau"], "no board/init.luau")
end)

test("an embedded function takes the types its doc lines state", function()
    local files = luautypes.files()
    local text = assert(files["text.luau"])
    ok(text:find("function M.trim(s: string): string", 1, true), "trim is not typed")
    ok(text:find("function M.sentence(s: string): string", 1, true), "sentence is not typed")
    ok(
        assert(files["board/core.luau"]):find(
            "function M.curl_exit(kind: string?): number",
            1,
            true
        ),
        "curl_exit is not typed"
    )
end)

test("a function typed in its source keeps its own types in the declaration", function()
    local text = assert(luautypes.files()["board/land.luau"])
    ok(
        text:find("    comments: { core.Comment },\n    state: check.State,", 1, true),
        "missing_reviews lost its source types"
    )
    ok(text:find("    waiver: Waiver?\n): { string }", 1, true), "missing_reviews lost its types")
end)

test("typed_source writes each shape of doc type as Luau", function()
    local source = table.concat({
        "type Row = { n: number }",
        "---@param a integer? the count",
        "---@param list string[] words",
        "---@param map table<string, Row> rows by name",
        "---@param either string|string[] one or many",
        "---@param row Row the row",
        "---@param words the words of a description",
        "---@param opt? boolean whether",
        "---@return string name the name",
        "---@return integer? code the code",
        "function M.f(a, list, map, either, row, words, opt, ...)",
        "---@param s string the text",
        "---@return string",
        "---@return boolean",
        "function M.pair(s)",
        "---@param n unknown.Type the number",
        "---@return unknown.Type value the value",
        "function M.skip(n)",
        "function M.typed(s: string, n)",
        "---@param a string the first",
        "---@param b integer the second",
        "---@return string",
        "local function wrapped(",
        "    a,",
        "    b",
        ")",
        "    return a",
        "end",
        "",
    }, "\n")
    local want = table.concat({
        "type Row = { n: number }",
        "---@param a integer? the count",
        "---@param list string[] words",
        "---@param map table<string, Row> rows by name",
        "---@param either string|string[] one or many",
        "---@param row Row the row",
        "---@param words the words of a description",
        "---@param opt? boolean whether",
        "---@return string name the name",
        "---@return integer? code the code",
        "function M.f(a: number?, list: { string }, map: { [string]: Row }, either: string | { string }, row: Row, words: any, opt: boolean?, ...): (string, number?)",
        "---@param s string the text",
        "---@return string",
        "---@return boolean",
        "function M.pair(s: string): (string, boolean)",
        "---@param n unknown.Type the number",
        "---@return unknown.Type value the value",
        "function M.skip(n: any)",
        "function M.typed(s: string, n: any)",
        "---@param a string the first",
        "---@param b integer the second",
        "---@return string",
        "local function wrapped(a: string, b: number): string",
        "    return a",
        "end",
        "",
    }, "\n")
    eq(luautypes.typed_source(source), want)
end)

test("a typed function keeps its source and body", function()
    local files = luautypes.files()
    for path, asset in
        {
            ["text.luau"] = "luau/dev/text.luau",
            ["board/init.luau"] = "luau/dev/board/init.luau",
            ["ui/picker.luau"] = "luau/dev/ui/picker.luau",
        }
    do
        eq(files[path], luautypes.typed_source(assert(runtime.asset(asset))))
    end
    ok(
        assert(files["text.luau"]):find('return (s:gsub("%s+$", ""))', 1, true),
        "trim lost its body"
    )
end)

test("no embedded function leaves a parameter without a type", function()
    -- Read the parameters of each one-line function signature
    local bare: { string } = {}
    local seen = 0
    for path, text in luautypes.files() do
        for line in text:gmatch("[^\n]+") do
            local params = line:match("^function [%w_%.:]+%(([^()]*)%)")
                or line:match("^local function [%w_]+%(([^()]*)%)")
            if params then
                seen += 1
                for param in params:gmatch("[^,]+") do
                    if not param:find(":", 1, true) and not param:find("^%s*%.%.%.%s*$") then
                        bare[#bare + 1] = `{path}: {line}`
                    end
                end
            end
        end
    end

    -- Expect the scan to have read the modules and found no bare parameter
    ok(seen > MIN_SIGNATURES, `only {seen} functions were read`)
    eq(bare, {})
end)

test("the declarations refuse a folder with no .gitignore and name the gap", function()
    -- Write into a folder that holds a file of its own and no .gitignore
    local root = support.tempdir()
    assert(fs.write(`{root}/mine.luau`, "return {}\n"))
    local changed, reason = luautypes.write(root)

    -- Expect the refusal to name the folder, say the .gitignore is missing and leave the file
    eq(changed, nil)
    eq(reason, `The folder {root} holds files dev did not write, and its .gitignore is missing.`)
    eq(fs.read(`{root}/mine.luau`), "return {}\n")

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

test("the declarations refuse a folder whose .gitignore holds other text", function()
    -- Write into a folder whose .gitignore is a project's own
    local root = support.tempdir()
    assert(fs.write(`{root}/.gitignore`, "target\n"))
    assert(fs.write(`{root}/mine.luau`, "return {}\n"))
    local changed, reason = luautypes.write(root)

    -- Expect the refusal to say the text differs and both files left alone
    eq(changed, nil)
    eq(
        reason,
        `The folder {root} holds files dev did not write, and its .gitignore holds other text.`
    )
    eq(fs.read(`{root}/.gitignore`), "target\n")
    eq(fs.read(`{root}/mine.luau`), "return {}\n")

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

test("the declarations refuse a folder whose .gitignore cannot be read", function()
    -- Write into a folder whose .gitignore is a directory, which no read of text gets
    local root = support.tempdir()
    assert(fs.mkdir(`{root}/.gitignore`))
    assert(fs.write(`{root}/mine.luau`, "return {}\n"))
    local changed, reason = luautypes.write(root)

    -- Expect the refusal to say the .gitignore cannot be read
    eq(changed, nil)
    eq(
        reason,
        `The folder {root} holds files dev did not write, and its .gitignore cannot be read.`
    )
    eq(fs.read(`{root}/mine.luau`), "return {}\n")

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

test("the declarations accept and rewrite a folder an earlier release wrote", function()
    -- Lay out a folder as dev 0.1.44 left it, with its own stamp and a file later releases drop
    local root = support.tempdir()
    assert(fs.write(`{root}/.gitignore`, "*\n"))
    assert(fs.write(`{root}/{luautypes.STAMP}`, "0.1.44\n"))
    assert(fs.write(`{root}/os.luau`, "return {}\n"))
    assert(fs.write(`{root}/retired.luau`, "return {}\n"))

    -- Expect the write to bring the folder to the running dev
    local changed = luautypes.write(root)
    ok(changed and changed > 0, "the older folder was not rewritten")
    eq(fs.read(`{root}/os.luau`), luautypes.files()["os.luau"])
    eq(fs.read(`{root}/{luautypes.STAMP}`), `{runtime.version}\n`)
    eq(fs.exists(`{root}/retired.luau`), false)

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

---Name the native modules that a set of declaration files holds no file for.
local function undeclared(files: { [string]: string }): { string }
    local missing = {}
    for _, name in NATIVE do
        if not files[`{name}.luau`] then
            missing[#missing + 1] = name
        end
    end
    return missing
end

test("the declarations hold a file for each native module", function()
    eq(undeclared(luautypes.files()), {})
    eq(native_modules(), NATIVE)
end)

test("a native module with no declaration file is reported as undeclared", function()
    -- Drop the declaration file of one native module from the written set
    local files = {}
    for path, text in luautypes.files() do
        if path ~= "hash.luau" then
            files[path] = text
        end
    end

    -- Expect the dropped module and no other to be named
    eq(undeclared(files), { "hash" })
end)

test("the declarations hold one LuaLS file for each dev module", function()
    -- Expect a file for an embedded module, a nested one, a folder's module and the handle types
    local files = luautypes.files()
    local paths = {
        "luals/command.lua",
        "luals/ui/picker.lua",
        "luals/board/core.lua",
        "luals/board/init.lua",
        "luals/handles.lua",
    }

    -- Add a file for each native module
    for _, name in NATIVE do
        table.insert(paths, `luals/{name}.lua`)
    end

    -- Expect each file to open with ---@meta
    for _, path in paths do
        local text = files[path]
        ok(text, `no {path}`)
        ok(text:find("^---@meta\n"), `{path} does not start with ---@meta`)
    end

    -- Expect a file for every embedded module the declarations hold
    for path in files do
        local stem = path:match("^(.*)%.luau$")
        if stem and not NATIVE_SET[stem] then
            -- A module beside a folder of its name is that folder's init in the declarations
            local folder = stem:gsub("/init$", "")
            ok(files[`luals/{stem}.lua`] or files[`luals/{folder}.lua`], `no LuaLS file for {path}`)
        end
    end

    -- Expect none for the commands folder
    eq(files["luals/commands/fmt.lua"], nil)
end)

test("a native module's LuaLS file holds one field per registered member", function()
    -- Count the registered members of each native module
    local expected: { [string]: number } = {}
    for _, entry in runtime.signatures() do
        expected[entry.module] = (expected[entry.module] or 0) + 1
    end

    -- Expect the file to hold a field for each member and no other
    local meta = runtime.luals_meta()
    for _, name in NATIVE do
        local text = assert(meta[`{name}.lua`], `no LuaLS file for {name}`)
        local _, fields = text:gsub("\n%-%-%-@field ", "")
        eq(fields, expected[name])
        ok(text:find(`---@class dev.{name}\n`, 1, true), `no class for {name}`)
    end

    -- Expect one known member by name and type
    ok(
        meta["runtime.lua"]:find("---@field version string\n", 1, true),
        "runtime.version is not a string field"
    )
end)

test("the dev.command spec type is a LuaLS class with its Luau field types", function()
    local text = assert(luautypes.files()["luals/command.lua"])
    for _, line in
        {
            "---@class dev.command.Spec\n",
            "---@field summary string?\n",
            "---@field flags dev.command.Flag[]?\n",
            "---@field fetch dev.command.Fetch?\n",
            "---@class dev.command.Fetch\n---@field job string\n---@field file string\n",
        }
    do
        ok(text:find(line, 1, true), `no line {line}`)
    end
end)

test("the os declarations export RunOpts and SpawnOpts and name them in four signatures", function()
    -- Read the generated files of the os module
    local files = luautypes.files()
    local text = assert(files["os.luau"])

    -- Expect each type to be exported with the shared and spawn-only fields
    for _, line in
        {
            "export type RunOpts = {\n",
            "export type SpawnOpts = {\n",
            '    stdin: ("null" | { file: string })?,\n',
            "    detach: boolean?,\n",
        }
    do
        ok(text:find(line, 1, true), `no line {line}`)
    end

    -- Expect run, capture and exec to take RunOpts and spawn to take SpawnOpts
    for _, line in
        {
            "run: (argv: { string }, opts: RunOpts?) -> number,",
            "capture: (argv: { string }, opts: RunOpts?) -> (string, number),",
            "exec: (argv: { string }, opts: RunOpts?) -> (nil, string),",
            "spawn: (argv: { string }, opts: SpawnOpts?) -> (Process?, string?),",
        }
    do
        ok(text:find(line, 1, true), `no signature {line}`)
    end

    -- Expect the LuaLS handle types to declare both
    local handles = assert(files["luals/handles.lua"])
    ok(handles:find("---@class dev.RunOpts\n", 1, true), "no LuaLS class RunOpts")
    ok(handles:find("---@class dev.SpawnOpts\n", 1, true), "no LuaLS class SpawnOpts")
end)

test("every function of a native module carries a signature", function()
    local signed: { [string]: { [string]: boolean } } = {}
    for _, entry in runtime.signatures() do
        signed[entry.module] = signed[entry.module] or {}
        signed[entry.module][entry.name] = true
        ok(entry.signature ~= "", `{entry.module}.{entry.name} has an empty signature`)
    end
    for _, name in NATIVE do
        for key in pairs(MODULES[name]) do
            ok((signed[name] or {})[key], `dev.{name}.{key} carries no signature`)
        end
    end
end)

test("the declarations write a missing folder, then change nothing", function()
    -- Write into a folder that does not exist yet
    local root = support.tempdir()
    local dest = `{root}/.dev/types`
    local changed = luautypes.write(dest)
    ok(changed and changed > 0, "the first write wrote nothing")

    -- Hold the folder out of version control and the style lints
    eq(fs.read(`{dest}/.gitignore`), "*\n")
    ok(json.decode(assert(fs.read(`{dest}/.luaurc`))).lint, "no lint setting")

    -- Write again and find nothing to change
    eq(luautypes.write(dest), 0)

    -- Change a file, add one dev does not write, and write again
    assert(fs.write(`{dest}/os.luau`, "return {}\n"))
    assert(fs.write(`{dest}/stale.luau`, "return {}\n"))
    eq(luautypes.write(dest), 2)
    eq(fs.exists(`{dest}/stale.luau`), false)
    eq(fs.read(`{dest}/os.luau`), luautypes.files()["os.luau"])

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

---The mode of a shared copy's file, 0444, and of one made writable, 0644
local READ_ONLY = 292
local WRITABLE = 420

---Read the permission bits of a path.
local function permissions(path: string): number
    return bit32.band(assert(fs.stat(path)).mode, 511)
end

---Replace a file by removing it and writing it again, as an older dev's own folder would hold it.
local function replace(path: string, text: string)
    assert(fs.remove(path))
    assert(fs.write(path, text))
end

---Read the user id the suite runs as.
local function running_uid(): number
    local out, status = os.capture({ "id", "-u" })
    assert(status == 0, "id -u failed")
    return assert(tonumber((out:gsub("%s+", ""))), "id -u printed no number")
end

test("a read-only file refuses a write from every user id but root", function()
    local root = support.tempdir()
    assert(fs.write(`{root}/probe`, "x\n"))
    assert(fs.chmod(`{root}/probe`, READ_ONLY))
    local written = fs.write(`{root}/probe`, "y\n") ~= nil
    eq(written, running_uid() == 0)
    fs.remove(root, { recursive = true })
end)

test("the old luautypes word names no command and exits 2", function()
    local root = support.tempdir()
    local out, code = os.capture({ runtime.exe, "luautypes" }, { cwd = root, stderr = "stdout" })
    eq(code, 2)
    ok(out:find("unknown command luautypes", 1, true) ~= nil)
    eq(fs.exists(`{root}/.dev/types`), false)
    fs.remove(root, { recursive = true })
end)

---Run a test with `XDG_DATA_HOME` in a temporary folder, so no shared copy lands in the real one.
local function refresh_test(name: string, body: (data: string) -> ())
    test(name, function()
        local data = support.tempdir()
        support.with_env("XDG_DATA_HOME", data, function()
            body(data)
        end)
        fs.remove(data, { recursive = true })
    end)
end

refresh_test("refresh writes a missing folder for a project that sets the dev alias", function()
    local root = support.tempdir()
    assert(fs.write(`{root}/.luaurc`, '{ "aliases": { "dev": "./.dev/types" } }\n'))
    eq(luautypes.refresh(root), nil)
    eq(fs.read(`{root}/.dev/types/os.luau`), luautypes.files()["os.luau"])
    fs.remove(root, { recursive = true })
end)

refresh_test(
    "refresh rewrites a folder an older dev wrote and leaves a current one alone",
    function()
        -- Make a project whose alias points at the folder
        local root = support.tempdir()
        local dest = `{root}/.dev/types`
        assert(fs.write(`{root}/.luaurc`, '{ "aliases": { "dev": "./.dev/types" } }\n'))

        -- Write the folder for a project that sets the alias
        eq(luautypes.refresh(root), nil)

        -- A file replaced under a current stamp is left as it is
        replace(`{dest}/os.luau`, "return {}\n")
        eq(luautypes.refresh(root), nil)
        eq(fs.read(`{dest}/os.luau`), "return {}\n")

        -- An older stamp brings the whole folder back
        replace(`{dest}/{luautypes.STAMP}`, "0.0.0\n")
        eq(luautypes.refresh(root), nil)
        eq(fs.read(`{dest}/os.luau`), luautypes.files()["os.luau"])
        eq(fs.read(`{dest}/{luautypes.STAMP}`), `{runtime.version}\n`)

        -- A folder with no stamp is written again
        replace(`{dest}/os.luau`, "return {}\n")
        assert(fs.remove(`{dest}/{luautypes.STAMP}`))
        eq(luautypes.refresh(root), nil)
        eq(fs.read(`{dest}/os.luau`), luautypes.files()["os.luau"])
        fs.remove(root, { recursive = true })
    end
)

refresh_test("refresh rewrites a folder a newer dev wrote", function()
    -- Lay out a folder whose stamp names a dev newer than the one that runs
    local root = support.tempdir()
    local dest = `{root}/.dev/types`
    assert(fs.write(`{root}/.luaurc`, ALIAS_RC))
    eq(luautypes.refresh(root), nil)
    replace(`{dest}/os.luau`, "return {}\n")
    replace(`{dest}/{luautypes.STAMP}`, "999.0.0\n")

    -- Expect the declarations of the running dev back under its own stamp
    eq(luautypes.refresh(root), nil)
    eq(fs.read(`{dest}/os.luau`), luautypes.files()["os.luau"])
    eq(fs.read(`{dest}/{luautypes.STAMP}`), `{runtime.version}\n`)
    fs.remove(root, { recursive = true })
end)

refresh_test("refresh skips a project with no alias", function()
    local root = support.tempdir()
    eq(luautypes.refresh(root), nil)
    eq(fs.exists(`{root}/.dev`), false)
    fs.remove(root, { recursive = true })
end)

refresh_test("refresh skips a folder holding files of its own", function()
    local root = support.tempdir()
    assert(fs.write(`{root}/.luaurc`, '{ "aliases": { "dev": "./types" } }\n'))
    assert(fs.mkdir(`{root}/types`))
    assert(fs.write(`{root}/types/mine.luau`, "return {}\n"))
    eq(luautypes.refresh(root), nil)
    eq(fs.list(`{root}/types`), { "mine.luau" })
    fs.remove(root, { recursive = true })
end)

refresh_test("refresh retries a write that failed part way", function()
    local root = support.tempdir()
    local dest = `{root}/types`
    assert(fs.write(`{root}/.luaurc`, '{ "aliases": { "dev": "./types" } }\n'))
    assert(fs.mkdir(dest))
    assert(fs.write(`{dest}/.gitignore`, luautypes.files()[".gitignore"]))
    assert(fs.mkdir(`{dest}/os.luau`))
    eq(type(luautypes.refresh(root)), "string")
    eq(fs.exists(`{dest}/{luautypes.STAMP}`), false)

    assert(fs.remove(`{dest}/os.luau`, { recursive = true }))
    eq(luautypes.refresh(root), nil)
    eq(fs.read(`{dest}/os.luau`), luautypes.files()["os.luau"])
    eq(fs.read(`{dest}/{luautypes.STAMP}`), `{runtime.version}\n`)
    fs.remove(root, { recursive = true })
end)

refresh_test(
    "refresh rewrites an older folder whole when the project is on another filesystem",
    function(data: string)
        -- Put the project in /dev/shm where it exists, which a link may not cross
        local root
        if fs.is_dir("/dev/shm") then
            support.with_env("TMPDIR", "/dev/shm", function()
                root = support.tempdir()
            end)
        else
            root = support.tempdir()
        end

        -- Stop where the two folders share a filesystem, as no link fails there to be survived
        assert(fs.write(`{data}/seed`, "x"))
        if fs.hardlink(`{data}/seed`, `{root}/seed`) then
            fs.remove(root, { recursive = true })
            return
        end
        local dest = `{root}/.dev/types`
        assert(fs.write(`{root}/.luaurc`, ALIAS_RC))

        -- Lay out a folder as an earlier release wrote it
        eq(luautypes.refresh(root), nil)
        replace(`{dest}/os.luau`, "return {}\n")
        replace(`{dest}/{luautypes.STAMP}`, "0.1.44\n")

        -- Expect the refresh to leave a whole folder with its .gitignore, link or no link
        eq(luautypes.refresh(root), nil)
        eq(fs.read(`{dest}/.gitignore`), "*\n")
        eq(fs.read(`{dest}/os.luau`), luautypes.files()["os.luau"])
        eq(fs.read(`{dest}/{luautypes.STAMP}`), `{runtime.version}\n`)
        eq(luautypes.write(dest), 0)
        fs.remove(root, { recursive = true })
    end
)

refresh_test("refresh leaves no link probe behind, and clears a stale one", function()
    -- Seed a stale probe in a folder an older dev wrote
    local root = support.tempdir()
    local dest = `{root}/.dev/types`
    assert(fs.write(`{root}/.luaurc`, ALIAS_RC))
    eq(luautypes.refresh(root), nil)
    replace(`{dest}/{luautypes.STAMP}`, "0.1.44\n")
    assert(fs.write(`{dest}/.link-probe`, "stale\n"))

    -- Expect the refresh to finish with the probe gone and every file whole
    eq(luautypes.refresh(root), nil)
    eq(fs.exists(`{dest}/.link-probe`), false)
    eq(fs.read(`{dest}/.gitignore`), "*\n")
    eq(luautypes.write(dest), 0)
    fs.remove(root, { recursive = true })
end)

refresh_test("refresh names the reason when the folder cannot be written", function()
    local root = support.tempdir()
    assert(fs.write(`{root}/.luaurc`, '{ "aliases": { "dev": "./.dev/types" } }\n'))
    assert(fs.write(`{root}/.dev`, "a file where the folder should go\n"))
    local reason = luautypes.refresh(root)
    local _, want = luautypes.write(`{root}/{luautypes.folder(root)}`)
    eq(reason, tostring(want))
    ok(reason ~= "nil", tostring(reason))
    eq(fs.read(`{root}/.dev`), "a file where the folder should go\n")
    fs.remove(root, { recursive = true })
end)

refresh_test(
    "refresh builds real folders of hard links into one shared copy",
    function(data: string)
        -- Refresh a project that sets the alias
        local root = support.tempdir()
        assert(fs.write(`{root}/.luaurc`, ALIAS_RC))
        eq(luautypes.refresh(root), nil)

        -- The shared copy sits under the data home, named for the running dev
        local shared = `{data}/dev/types/{runtime.version}`
        eq(fs.read(`{shared}/os.luau`), luautypes.files()["os.luau"])
        eq(fs.read(`{shared}/{luautypes.STAMP}`), `{runtime.version}\n`)

        -- The project holds real folders and files, never a link
        local dest = `{root}/.dev/types`
        eq(fs.is_link(dest), false)
        eq(fs.is_link(`{dest}/os.luau`), false)
        eq(fs.read(`{dest}/os.luau`), luautypes.files()["os.luau"])
        for path in pairs(luautypes.files()) do
            eq(fs.read(`{dest}/{path}`), fs.read(`{shared}/{path}`), path)
        end

        -- The shared files are read-only, so a write through the project's link fails, except for
        -- root
        eq(permissions(`{shared}/os.luau`), READ_ONLY)
        if running_uid() ~= 0 then
            eq((fs.write(`{dest}/os.luau`, "return {}\n")), nil)
        end
        eq(fs.read(`{shared}/os.luau`), luautypes.files()["os.luau"])
        eq(fs.read(`{dest}/os.luau`), luautypes.files()["os.luau"])

        -- The project's file and the shared file are one, so a mode change shows in both
        assert(fs.chmod(`{dest}/os.luau`, WRITABLE))
        eq(permissions(`{shared}/os.luau`), WRITABLE)
        assert(fs.chmod(`{dest}/os.luau`, READ_ONLY))

        -- A project refresh under an older stamp replaces the file, never writing through the link
        replace(`{dest}/os.luau`, "return {}\n")
        replace(`{dest}/{luautypes.STAMP}`, "0.0.0\n")
        eq(luautypes.refresh(root), nil)
        eq(fs.read(`{dest}/os.luau`), luautypes.files()["os.luau"])
        eq(fs.read(`{shared}/os.luau`), luautypes.files()["os.luau"])
        fs.remove(root, { recursive = true })
    end
)

refresh_test(
    "refresh writes an edited shared copy again under a current stamp",
    function(data: string)
        -- Link a project's folder to the shared copy
        local root = support.tempdir()
        assert(fs.write(`{root}/.luaurc`, ALIAS_RC))
        eq(luautypes.refresh(root), nil)
        local shared = `{data}/dev/types/{runtime.version}`
        local dest = `{root}/.dev/types`

        -- Edit a shared file the way a tool that saved through a link would, the stamp left current
        replace(`{shared}/os.luau`, "return {}\n")
        replace(`{dest}/{luautypes.STAMP}`, "0.0.0\n")

        -- The next refresh of the stale project heals the shared copy and the project
        eq(luautypes.refresh(root), nil)
        eq(fs.read(`{shared}/os.luau`), luautypes.files()["os.luau"])
        eq(fs.read(`{dest}/os.luau`), luautypes.files()["os.luau"])
        eq(permissions(`{shared}/os.luau`), READ_ONLY)
        fs.remove(root, { recursive = true })
    end
)

refresh_test(
    "refresh writes a missing shared file again under a current stamp",
    function(data: string)
        -- Link a project's folder to the shared copy
        local root = support.tempdir()
        assert(fs.write(`{root}/.luaurc`, ALIAS_RC))
        eq(luautypes.refresh(root), nil)
        local shared = `{data}/dev/types/{runtime.version}`
        local dest = `{root}/.dev/types`

        -- Lose a shared file, the stamp left current
        assert(fs.remove(`{shared}/os.luau`))
        replace(`{dest}/{luautypes.STAMP}`, "0.0.0\n")

        -- The next refresh of the stale project writes it again
        eq(luautypes.refresh(root), nil)
        eq(fs.read(`{shared}/os.luau`), luautypes.files()["os.luau"])
        eq(fs.read(`{dest}/os.luau`), luautypes.files()["os.luau"])
        fs.remove(root, { recursive = true })
    end
)

refresh_test(
    "write replaces a hard-linked file without writing through the link",
    function(data: string)
        -- Link a project's folder to the shared copy, then change the file both name
        local root = support.tempdir()
        assert(fs.write(`{root}/.luaurc`, ALIAS_RC))
        eq(luautypes.refresh(root), nil)
        local shared = `{data}/dev/types/{runtime.version}`
        local dest = `{root}/.dev/types`
        assert(fs.chmod(`{shared}/os.luau`, WRITABLE))
        assert(fs.write(`{shared}/os.luau`, "return {}\n"))

        -- A write to the project folder puts the declaration back in the project only
        eq(luautypes.write(dest), 1)
        eq(fs.read(`{dest}/os.luau`), luautypes.files()["os.luau"])
        eq(fs.read(`{shared}/os.luau`), "return {}\n")
        fs.remove(root, { recursive = true })
    end
)

refresh_test(
    "refresh gives the project its own copy when the shared copy cannot be written",
    function(data: string)
        -- Make the data home a file, so no shared copy can be written
        assert(fs.remove(data, { recursive = true }))
        assert(fs.write(data, "a file where the data home should go\n"))
        local root = support.tempdir()
        assert(fs.write(`{root}/.luaurc`, ALIAS_RC))

        -- The project still gets a whole folder and the call gives no reason
        eq(luautypes.refresh(root), nil)
        eq(fs.read(`{root}/.dev/types/os.luau`), luautypes.files()["os.luau"])
        eq(fs.read(`{root}/.dev/types/{luautypes.STAMP}`), `{runtime.version}\n`)
        eq(fs.read(data), "a file where the data home should go\n")
        fs.remove(root, { recursive = true })
    end
)

refresh_test(
    "refresh prunes every older shared version but the newest and keeps newer ones",
    function(data: string)
        -- Hold three older versions, a newer one and a folder that is no version
        local shared = `{data}/dev/types`
        for _, name in ipairs({ "0.0.1", "0.0.2", "0.0.3", "9999.0.0", "notes" }) do
            assert(fs.mkdir(`{shared}/{name}`, { parents = true }))
        end
        local root = support.tempdir()
        assert(fs.write(`{root}/.luaurc`, ALIAS_RC))

        -- Keep the running version, the newer one, the newest older one and the other folder
        eq(luautypes.refresh(root), nil)
        local want = { "0.0.3", "9999.0.0", runtime.version, "notes" }
        table.sort(want)
        eq(fs.list(shared), want)
        fs.remove(root, { recursive = true })
    end
)

refresh_test("refresh leaves the alias and a folder it did not write alone", function()
    local root = support.tempdir()
    assert(fs.write(`{root}/.luaurc`, ALIAS_RC))
    assert(fs.mkdir(`{root}/.dev/types`, { parents = true }))
    assert(fs.write(`{root}/.dev/types/mine.luau`, "return {}\n"))
    eq(luautypes.refresh(root), nil)
    eq(fs.list(`{root}/.dev/types`), { "mine.luau" })
    eq(fs.read(`{root}/.luaurc`), ALIAS_RC)
    fs.remove(root, { recursive = true })
end)

---The module a dev project's tree holds and the running dev does not, which exports one type
local TREE_MODULE = table.concat({
    "--!strict",
    "export type Mark = { name: string }",
    "return {}",
    "",
}, "\n")

---Make a project with the layout of dev's own repo: a small `luau/dev` tree and the `dev` alias.
local function tree_project(): string
    local root = support.tempdir()
    assert(fs.mkdir(`{root}/luau/dev/commands`, { parents = true }))
    assert(fs.mkdir(`{root}/luau/dev/board`))
    assert(fs.write(`{root}/luau/dev/luautypes.luau`, "return {}\n"))
    assert(fs.write(`{root}/luau/dev/extra.luau`, TREE_MODULE))
    assert(fs.write(`{root}/luau/dev/board/deep.luau`, "return {}\n"))
    assert(fs.write(`{root}/luau/dev/notes.txt`, "not a module\n"))
    assert(fs.write(`{root}/luau/dev/commands/skipped.luau`, "return {}\n"))
    local doc = { aliases = { dev = luautypes.ALIAS }, lint = { ["*"] = false } }
    assert(fs.write(`{root}/.luaurc`, assert(json.encode(doc))))
    return root
end

test("files for a dev project hold the tree modules and the natives only", function()
    -- Build the files for a project with a small tree
    local root = tree_project()
    local files = luautypes.files(root)

    -- The tree's modules are written, the commands folder and a non-module file are not
    ok(files["extra.luau"], "no tree module extra.luau")
    ok(files["extra.luau"]:find("export type Mark", 1, true), "extra.luau is not the tree text")
    ok(files["luautypes.luau"], "no tree module luautypes.luau")
    ok(files["board/deep.luau"], "no nested tree module")
    eq(files["commands/skipped.luau"], nil)
    eq(files["notes.txt"], nil)

    -- A built-in module the tree lacks is not written, and the natives and stamp stay
    eq(files["testing.luau"], nil)
    ok(files["os.luau"], "no native os declaration")
    ok(files["luals/handles.lua"], "no native handles LuaLS file")
    eq(files[luautypes.STAMP], `{runtime.version}\n`)

    -- Without a root the built-in modules stay
    ok(luautypes.files()["testing.luau"], "no built-in testing module")
    eq(luautypes.files()["extra.luau"], nil)
    fs.remove(root, { recursive = true })
end)

test("write for a dev project puts the tree modules in the folder", function()
    local root = tree_project()
    local dest = `{root}/{luautypes.FOLDER}`
    assert(luautypes.write(dest, root))
    eq(fs.read(`{dest}/extra.luau`), luautypes.files(root)["extra.luau"])
    eq(fs.exists(`{dest}/testing.luau`), false)
    ok(fs.exists(`{dest}/os.luau`), "no native os declaration")
    eq(luautypes.write(dest, root), 0)
    fs.remove(root, { recursive = true })
end)

refresh_test("refresh gives a dev project its own folder and no shared copy", function(data: string)
    -- Make a dev project with no folder yet
    local root = tree_project()
    local dest = `{root}/{luautypes.FOLDER}`

    -- Expect the folder to hold the tree and the data home to hold nothing
    eq(luautypes.refresh(root), nil)
    eq(fs.read(`{dest}/extra.luau`), luautypes.files(root)["extra.luau"])
    eq(fs.exists(`{dest}/testing.luau`), false)
    eq(fs.exists(luautypes.shared_root()), false)
    eq(fs.exists(`{data}/dev`), false)

    -- A newer stamp brings the tree folder back under the running stamp
    replace(`{dest}/extra.luau`, "return {}\n")
    replace(`{dest}/{luautypes.STAMP}`, "999.0.0\n")
    eq(luautypes.refresh(root), nil)
    eq(fs.read(`{dest}/extra.luau`), luautypes.files(root)["extra.luau"])
    eq(fs.read(`{dest}/{luautypes.STAMP}`), `{runtime.version}\n`)
    eq(fs.exists(`{data}/dev`), false)
    fs.remove(root, { recursive = true })
end)

refresh_test("refresh names the reason when a dev project folder cannot be written", function()
    -- Put a file where the folder should go
    local root = tree_project()
    assert(fs.write(`{root}/.dev`, "a file where the folder should go\n"))

    -- Expect the reason the write gives
    local reason = luautypes.refresh(root)
    local _, want = luautypes.write(`{root}/{luautypes.folder(root)}`, root)
    eq(type(want), "string")
    eq(reason, want)
    fs.remove(root, { recursive = true })
end)

test("the written testing module annotates its parameters and returns", function()
    local text = assert(luautypes.files()["testing.luau"])
    for _, signature in
        {
            "function M.test(name: string, fn: () -> ())",
            "function M.eq(got: unknown, want: unknown, message: string?)",
            "function M.ok(value: unknown, message: string?)",
            "function M.raises(fn: () -> (), pattern: string?)",
            "function M.tests(): { Case }",
        }
    do
        ok(text:find(signature, 1, true), `no annotated {signature}`)
    end
end)

test("the written spec module declares parse with an assert-safe return list", function()
    local text = assert(luautypes.files()["spec.luau"])
    local signature =
        "parse: (spec: { [any]: any }, argv: { string }) -> ({ [any]: any }?, any, ...any),"
    ok(text:find(signature, 1, true), "no assert-safe parse signature")
end)

local function project(): string
    local root = support.tempdir()
    assert(luautypes.write(`{root}/{luautypes.FOLDER}`))
    local doc = { aliases = { dev = luautypes.ALIAS }, lint = { ["*"] = false } }
    assert(fs.write(`{root}/.luaurc`, assert(json.encode(doc))))
    return root
end

local function analyze(root: string, ...: string): (string, number)
    return os.capture({ "luau-analyze", ... }, { cwd = root, stderr = "stdout" })
end

if os.which("luau-analyze") then
    test("a strict file that requires @dev/os and @dev/command type-checks clean", function()
        -- Write a strict file that calls both modules the right way
        local root = project()
        local source = table.concat({
            "--!strict",
            'local os = require("@dev/os")',
            'local command = require("@dev/command")',
            'local code: number = os.run({ "true" })',
            "os.stdout:write(tostring(code))",
            "return command",
            "",
        }, "\n")
        assert(fs.write(`{root}/ok.luau`, source))

        -- Expect no finding
        local out, code = analyze(root, "ok.luau")
        eq({ out, code }, { "", 0 })

        -- Remove the directory
        fs.remove(root, { recursive = true })
    end)

    test(
        "a strict file that calls testing.test, testing.eq and testing.ok type-checks clean",
        function()
            -- Write a strict file that registers a case and checks values
            local root = project()
            local source = table.concat({
                "--!strict",
                'local testing = require("@dev/testing")',
                'testing.test("adds", function()',
                "    testing.eq(1 + 1, 2)",
                '    testing.eq("a", "a", "same text")',
                '    testing.ok(true, "truthy")',
                "    testing.ok(1)",
                '    testing.raises(function() error("x") end, "x")',
                "end)",
                "local cases: { testing.Case } = testing.tests()",
                "print(#cases)",
                "",
            }, "\n")
            assert(fs.write(`{root}/ok.luau`, source))

            -- Expect no finding
            local out, code = analyze(root, "ok.luau")
            eq({ out, code }, { "", 0 })

            -- Remove the directory
            fs.remove(root, { recursive = true })
        end
    )

    test(
        "a strict file that asserts on each native with a failure triple type-checks clean",
        function()
            -- Write a strict file that passes each failure triple to assert
            local root = project()
            local source = table.concat({
                "--!strict",
                'local fs = require("@dev/fs")',
                'local http = require("@dev/http")',
                'local spec = require("@dev/spec")',
                "local path: string = assert(fs.mktemp({ prefix = 'x' }))",
                "local names = assert(fs.list(path))",
                "local moved = assert(fs.move(path, path .. 'x'))",
                "local real: string = assert(fs.realpath(path))",
                "local target: string = assert(fs.readlink(path))",
                'local reply = assert(http.request({ url = "http://localhost" }))',
                'local saved = assert(http.download({ url = "http://localhost", path = path }))',
                "local checked = assert(spec.validate({}))",
                "local _, _, reason = fs.mktemp()",
                "print(#names, moved, real, target, reply.status, saved.status, checked, reason)",
                "",
            }, "\n")
            assert(fs.write(`{root}/ok.luau`, source))

            -- Expect no finding
            local out, code = analyze(root, "ok.luau")
            eq({ out, code }, { "", 0 })

            -- Remove the directory
            fs.remove(root, { recursive = true })
        end
    )

    test(
        "a strict file that asserts on spec.parse and reads its failure message type-checks clean",
        function()
            -- Write a strict file that asserts on spec.parse and reads the failure as a string
            local root = project()
            local source = table.concat({
                "--!strict",
                'local spec = require("@dev/spec")',
                "local opts, args, pass = spec.parse({}, {})",
                "local parsed = assert(spec.parse({}, {}))",
                "local _, message = spec.parse({}, { '--nope' })",
                "local text: string = message",
                "print(opts, args, pass, parsed, text)",
                "",
            }, "\n")
            assert(fs.write(`{root}/ok.luau`, source))

            -- Expect no finding
            local out, code = analyze(root, "ok.luau")
            eq({ out, code }, { "", 0 })

            -- Remove the directory
            fs.remove(root, { recursive = true })
        end
    )

    refresh_test(
        "luau-analyze reads a hard-linked .dev/types, also after the shared copy is pruned",
        function(data: string)
            -- Link a project's folder to the shared copy
            local root = support.tempdir()
            assert(fs.write(`{root}/.luaurc`, ALIAS_RC))
            eq(luautypes.refresh(root), nil)
            local source = table.concat({
                "--!strict",
                'local os = require("@dev/os")',
                'local command = require("@dev/command")',
                'local code: number = os.run({ "true" })',
                "return { code, command }",
                "",
            }, "\n")
            assert(fs.write(`{root}/ok.luau`, source))

            -- The linked folder analyzes clean
            eq({ analyze(root, "ok.luau") }, { "", 0 })

            -- Pruning the shared copy leaves the project's links reading as before
            assert(fs.remove(`{data}/dev/types`, { recursive = true }))
            eq({ analyze(root, "ok.luau") }, { "", 0 })
            fs.remove(root, { recursive = true })
        end
    )

    test("luau-analyze reads a type only the tree exports, in a dev project only", function()
        -- Write a strict file that uses the type the tree module exports
        local source = table.concat({
            "--!strict",
            'local extra = require("@dev/extra")',
            'local mark: extra.Mark = { name = "x" }',
            "return mark",
            "",
        }, "\n")

        -- A dev project, whose folder is written from its tree, analyzes it clean
        local tree = tree_project()
        assert(luautypes.write(`{tree}/{luautypes.FOLDER}`, tree))
        assert(fs.write(`{tree}/ok.luau`, source))
        eq({ analyze(tree, "ok.luau") }, { "", 0 })

        -- A project without luau/dev/luautypes.luau reports the unknown require
        local plain = project()
        assert(fs.write(`{plain}/ok.luau`, source))
        local out, code = analyze(plain, "ok.luau")
        eq(code, 1)
        ok(out:find("Unknown require", 1, true), out)
        ok(out:find("Unknown type 'extra.Mark'", 1, true), out)

        -- Remove the directories
        fs.remove(tree, { recursive = true })
        fs.remove(plain, { recursive = true })
    end)

    test("luau-analyze reports a wrong call to a native function", function()
        -- Write a strict file that passes a number where run takes a list of words
        local root = project()
        local source = table.concat({
            "--!strict",
            'local os = require("@dev/os")',
            "os.run(42)",
            "",
        }, "\n")
        assert(fs.write(`{root}/bad.luau`, source))

        -- Expect the call named as a type error
        local out, code = analyze(root, "bad.luau")
        eq(code, 1)
        ok(out:find("bad.luau(3,", 1, true), out)
        ok(out:find("TypeError", 1, true), out)

        -- Remove the directory
        fs.remove(root, { recursive = true })
    end)

    test("luau-analyze reads every generated native declaration without a finding", function()
        -- Analyze the file of each native module
        local root = project()
        local argv = {}
        for _, name in NATIVE do
            argv[#argv + 1] = `{luautypes.FOLDER}/{name}.luau`
        end
        local out, code = analyze(root, table.unpack(argv))

        -- Expect no finding
        eq({ out, code }, { "", 0 })

        -- Remove the directory
        fs.remove(root, { recursive = true })
    end)

    test(
        "luau-analyze reports a wrong call to a typed dev function and to a release.Session method",
        function()
            -- Write a strict file that passes a number where each call takes text
            local root = project()
            local source = table.concat({
                "--!strict",
                'local command = require("@dev/command")',
                'local release = require("@dev/release")',
                "local function bad(ctx: command.Ctx, session: release.Session)",
                "    command.usage_error(ctx, 42)",
                "    session:die(42)",
                "end",
                "return bad",
                "",
            }, "\n")
            assert(fs.write(`{root}/bad.luau`, source))

            -- Expect each call named as a type error
            local out, code = analyze(root, "bad.luau")
            eq(code, 1)
            ok(out:find("bad.luau(5,", 1, true), out)
            ok(out:find("bad.luau(6,", 1, true), out)

            -- Remove the directory
            fs.remove(root, { recursive = true })
        end
    )

    test("a strict path ending in return command.usage_error needs no extra exit", function()
        -- Write a strict file whose last path returns the usage error and no number
        local root = project()
        local source = table.concat({
            "--!strict",
            'local command = require("@dev/command")',
            "local function count(ctx: command.Ctx, word: string): number",
            "    local value = tonumber(word)",
            "    if value then",
            "        return value",
            "    end",
            '    return command.usage_error(ctx, "not a number")',
            "end",
            "return count",
            "",
        }, "\n")
        assert(fs.write(`{root}/never.luau`, source))

        -- Expect no finding
        local out, code = analyze(root, "never.luau")
        eq({ out, code }, { "", 0 })

        -- Remove the directory
        fs.remove(root, { recursive = true })
    end)

    test(
        "a strict file calls the named dev functions and types a session as release.Session",
        function()
            -- Write a strict file that calls each named function without a cast
            local root = project()
            local source = table.concat({
                "--!strict",
                'local command = require("@dev/command")',
                'local vcs = require("@dev/vcs")',
                'local help = require("@dev/help")',
                'local registry = require("@dev/registry")',
                'local remote = require("@dev/remote")',
                'local testenv = require("@dev/testenv")',
                'local pins = require("@dev/pkg/release")',
                'local picker = require("@dev/ui/picker")',
                'local ui = require("@dev/ui")',
                'local release = require("@dev/release")',
                "",
                "local function strict_calls(ctx: command.Ctx, reg: registry.Registry)",
                '    command.usage_error(ctx, "bad")',
                '    local sentence: string = command.vcs_sentence("no_jj", "/p")',
                '    local names: string?, why: string? = vcs.files("/p", "git")',
                "    local drawing: ui.Context = ui.context({ width = 80 })",
                '    local items: { picker.Item } = { { value = "a", cells = { "a" } } }',
                '    local picked = picker.run(drawing, items, { title = "pick" })',
                '    local topic: string? = help.topic_text(ctx, "conventions")',
                "    local overview: string = help.overview_text(ctx, reg, drawing)",
                '    local loaded: registry.Registry = registry.load("/p", {})',
                "    local code: number = remote.ci_runner(",
                '        { words = { "lint" }, args = {}, detach = false, priority = false, root = "/p", verbose = 0 },',
                "        { verbosity = 0 }",
                "    )",
                '    testenv.fake("/p", "tool", { code = 1 })',
                '    local out: string, status: number, err: string = testenv.command("/p", { "help" })',
                '    local read = assert(pins.read("/p/pins.tsv"))',
                '    local pin: pins.Pin? = read["tool"]',
                "    return { sentence, names, why, picked, topic, overview, loaded, code, out, status, err, pin }",
                "end",
                "",
                "local function install(session: release.Session): number?",
                "    local name: string = session.tool",
                "    local dry: boolean = session.dry_run",
                '    session:need("git", "jj")',
                "    local dir: string = session:tmp()",
                '    session:step({ "true" }, dir)',
                '    local os_name: string, arch: string = session:platform({ x86_64 = "a", arm64 = "b" })',
                '    local tag: string, bare: string = session:resolve("owner/name")',
                '    local current: boolean = session:is_at("/bin/tool", bare)',
                "    return session:die(name .. tostring(dry) .. os_name .. arch .. tag .. tostring(current))",
                "end",
                "",
                'local value: string = release.env("HOME", "")',
                'release.warn_path("/bin")',
                'local exit_code: number = release.main("tool", {}, install)',
                "return { strict_calls, value, exit_code }",
                "",
            }, "\n")
            assert(fs.write(`{root}/consumer.luau`, source))

            -- Expect no finding
            local out, code = analyze(root, "consumer.luau")
            eq({ out, code }, { "", 0 })

            -- Remove the directory
            fs.remove(root, { recursive = true })
        end
    )

    test("a strict file types its options with the exported os and testenv types", function()
        -- Write a strict file that imports each exported type
        local root = project()
        local source = table.concat({
            "--!strict",
            'local os = require("@dev/os")',
            'local testenv = require("@dev/testenv")',
            "",
            "local run_opts: os.RunOpts = {",
            '    stdin = "null", env = { A = 1 }, cwd = "/p", unset = { "B" }, stdout = "null", stderr = "null",',
            "}",
            'local spawn_opts: os.SpawnOpts = { detach = true, stdin = { file = "f" } }',
            'local fake: testenv.Fake = { code = { 0, 1 }, out = { "a" }, err = "b" }',
            "local command_opts: testenv.CommandOpts = {",
            '    stdin = { file = "f" }, clean_env = true, wrap = { "env", "A=1" },',
            "}",
            "",
            'local code: number = os.run({ "true" }, run_opts)',
            'local out: string, status: number = os.capture({ "true" }, run_opts)',
            'local proc = os.spawn({ "true" }, spawn_opts)',
            'local replaced, reason = os.exec({ "true" }, run_opts)',
            'testenv.fake("/p", "tool", fake)',
            'local text: string = testenv.command("/p", { "help" }, command_opts)',
            "return { code, out, status, proc, replaced, reason, text }",
            "",
        }, "\n")
        assert(fs.write(`{root}/consumer.luau`, source))

        -- Write a twin that gives a field the wrong type
        local twin = table.concat({
            "--!strict",
            'local os = require("@dev/os")',
            "local bad: os.RunOpts = { cwd = 1 }",
            "return bad",
            "",
        }, "\n")
        assert(fs.write(`{root}/twin.luau`, twin))

        -- Expect no finding for the first file and one for the twin
        local out, code = analyze(root, "consumer.luau")
        eq({ out, code }, { "", 0 })
        local bad_out, bad_code = analyze(root, "twin.luau")
        eq(bad_code, 1)
        ok(bad_out:find("twin.luau", 1, true), `no finding for the wrong cwd: {bad_out}`)

        -- Remove the directory
        fs.remove(root, { recursive = true })
    end)

    test(
        "a strict file uses the vcs, config, ui, pipelines and dirs results without a cast",
        function()
            -- Write a strict file that uses each result as its type
            local root = project()
            local source = table.concat({
                "--!strict",
                'local vcs = require("@dev/vcs")',
                'local config = require("@dev/config")',
                'local ui = require("@dev/ui")',
                'local pipelines = require("@dev/pipelines")',
                'local dirs = require("@dev/dirs")',
                'local config_cmd = require("@dev/cmd/config")',
                "",
                "local function strict_calls(ctx: ui.Context): { any }",
                '    local backend: vcs.Backend? = vcs.require("/p")',
                '    local chosen: vcs.Backend = backend or "git"',
                '    local argv: { string } = vcs.with({ "git" }, "status", "-s")',
                '    local prefix: { string } = vcs.base("/p", chosen, { quiet = true })',
                '    local names: { string } = vcs.remotes("/p", chosen)',
                '    local listing: string = assert(vcs.files("/p", chosen))',
                '    local value = config.get("/p", "remote.runner")',
                '    local mine = config.user("board.pomb.token")',
                '    local yes: boolean = ui.confirm(ctx, "Go?", "It changes things.")',
                "    local target: string? = pipelines.target(true)",
                "    local home: string = dirs.config()",
                '    config_cmd.prompt("board.pomb.token")',
                "    return { argv, prefix, names, listing, value, mine, yes, target, home }",
                "end",
                "return strict_calls",
                "",
            }, "\n")
            assert(fs.write(`{root}/consumer.luau`, source))

            -- Expect no finding
            local out, code = analyze(root, "consumer.luau")
            eq({ out, code }, { "", 0 })

            -- Remove the directory
            fs.remove(root, { recursive = true })
        end
    )

    test("a strict file passes the narrowed vcs.backend result to vcs.remotes", function()
        -- Write a strict file that narrows the backend and lists its remotes
        local root = project()
        local source = table.concat({
            "--!strict",
            'local vcs = require("@dev/vcs")',
            "",
            "local function remotes_of(path: string): { string }",
            "    local backend, reason = vcs.backend(path)",
            "    if backend == nil then",
            "        local why: vcs.Reason = assert(reason)",
            "        return { why }",
            "    end",
            "    return vcs.remotes(path, backend)",
            "end",
            "return remotes_of",
            "",
        }, "\n")
        assert(fs.write(`{root}/consumer.luau`, source))

        -- Expect no finding
        local out, code = analyze(root, "consumer.luau")
        eq({ out, code }, { "", 0 })

        -- Remove the directory
        fs.remove(root, { recursive = true })
    end)

    test("a strict file indexes vcs.LABEL with a Backend and no cast", function()
        -- Write a strict file that reads the label of a narrowed backend
        local root = project()
        local source = table.concat({
            "--!strict",
            'local vcs = require("@dev/vcs")',
            "",
            "local function label_of(path: string): string",
            '    local backend: vcs.Backend = vcs.backend(path) or "jj"',
            "    return vcs.LABEL[backend]",
            "end",
            "return label_of",
            "",
        }, "\n")
        assert(fs.write(`{root}/consumer.luau`, source))

        -- Expect no finding
        local out, code = analyze(root, "consumer.luau")
        eq({ out, code }, { "", 0 })

        -- Remove the directory
        fs.remove(root, { recursive = true })
    end)

    test("a strict file builds a remote.Run with job_timeout left out or set", function()
        -- Write a strict file that builds a Run both ways
        local root = project()
        local source = table.concat({
            "--!strict",
            'local remote = require("@dev/remote")',
            "local bare: remote.Run = {",
            '    words = { "lint" },',
            "    args = {},",
            "    detach = false,",
            "    priority = false,",
            '    root = "/p",',
            "    verbose = 0,",
            "}",
            "local timed: remote.Run = {",
            '    words = { "test" },',
            '    args = { "a" },',
            "    detach = true,",
            "    priority = true,",
            '    job_timeout = "30m",',
            '    root = "/p",',
            "    verbose = 2,",
            "}",
            "return { bare, timed }",
            "",
        }, "\n")
        assert(fs.write(`{root}/run.luau`, source))

        -- Expect no finding
        local out, code = analyze(root, "run.luau")
        eq({ out, code }, { "", 0 })

        -- Remove the directory
        fs.remove(root, { recursive = true })
    end)

    test("luau-analyze reports a remote.Run with a field of the wrong type", function()
        -- Write a strict file with one wrong field value per line
        local root = project()
        local source = table.concat({
            "--!strict",
            'local remote = require("@dev/remote")',
            "local ok: remote.Run = {",
            '    words = { "lint" },',
            "    args = {},",
            "    detach = false,",
            "    priority = false,",
            '    root = "/p",',
            "    verbose = 0,",
            "}",
            "local bad_words: remote.Run = { words = 1, args = ok.args, detach = false, priority = false, root = '/p', verbose = 0 }",
            "local bad_args: remote.Run = { words = ok.words, args = 1, detach = false, priority = false, root = '/p', verbose = 0 }",
            "local bad_detach: remote.Run = { words = ok.words, args = ok.args, detach = 1, priority = false, root = '/p', verbose = 0 }",
            "local bad_priority: remote.Run = { words = ok.words, args = ok.args, detach = false, priority = 1, root = '/p', verbose = 0 }",
            "local bad_timeout: remote.Run = { words = ok.words, args = ok.args, detach = false, priority = false, job_timeout = 1, root = '/p', verbose = 0 }",
            "local bad_root: remote.Run = { words = ok.words, args = ok.args, detach = false, priority = false, root = 1, verbose = 0 }",
            "local bad_verbose: remote.Run = { words = ok.words, args = ok.args, detach = false, priority = false, root = '/p', verbose = 'x' }",
            "return { ok, bad_words, bad_args, bad_detach, bad_priority, bad_timeout, bad_root, bad_verbose }",
            "",
        }, "\n")
        assert(fs.write(`{root}/bad_run.luau`, source))

        -- Expect each line named as a type error
        local out, code = analyze(root, "bad_run.luau")
        eq(code, 1)
        for line = 11, 17 do
            ok(out:find(`bad_run.luau({line},`, 1, true), out)
        end

        -- Remove the directory
        fs.remove(root, { recursive = true })
    end)

    test(
        "a strict file calls text, version, project and root functions with correct arguments",
        function()
            -- Write a strict file that calls functions whose sources have no annotations
            local root = project()
            local source = table.concat({
                "--!strict",
                'local text = require("@dev/text")',
                'local version = require("@dev/version")',
                'local project = require("@dev/project")',
                'local root = require("@dev/root")',
                'local trimmed: string = text.trim("a  ")',
                'local sentence: string = text.sentence("hello")',
                'local order: number? = version.compare("1.0.0", "1.0.1")',
                "local top: string = project.root()",
                'local usage: string? = root.usage({ "project", "tools", "check" })',
                "return { trimmed, sentence, order, top, usage }",
                "",
            }, "\n")
            assert(fs.write(`{root}/ok.luau`, source))

            -- Expect no finding
            local out, code = analyze(root, "ok.luau")
            eq({ out, code }, { "", 0 })

            -- Remove the directory
            fs.remove(root, { recursive = true })
        end
    )

    test("a strict file requires @dev/board and calls land and check functions", function()
        -- Write a strict file that calls one function of each board module
        local root = project()
        local source = table.concat({
            "--!strict",
            'local board = require("@dev/board")',
            'local check = require("@dev/board/check")',
            'local land = require("@dev/board/land")',
            "local prefix: number = board.MIN_PREFIX",
            'local named: boolean = board.is_card_prefix("7a328dc3")',
            'local sum: string = check.fingerprint({ "dev lint" })',
            'local short: string = land.short("0123456789abcdef")',
            "return { prefix, named, sum, short }",
            "",
        }, "\n")
        assert(fs.write(`{root}/ok.luau`, source))

        -- Expect no finding
        local out, code = analyze(root, "ok.luau")
        eq({ out, code }, { "", 0 })

        -- Remove the directory
        fs.remove(root, { recursive = true })
    end)

    test("a strict project command calls board, land and check functions", function()
        -- Write a strict command body that calls a sample of each with correct arguments
        local root = project()
        local source = table.concat({
            "--!strict",
            'local board = require("@dev/board")',
            'local check = require("@dev/board/check")',
            'local command = require("@dev/command")',
            'local land = require("@dev/board/land")',
            "",
            "local function run(ctx: command.Ctx): number",
            '    local reserved: boolean = board.reserved("a note")',
            "    local card: board.Card = {",
            '        id = "7a328dc3",',
            '        name = "a card",',
            '        column = "Ready",',
            '        size = "yellow",',
            '        labels = { "needs:lead" },',
            "        checks = {},",
            "        allow = {},",
            "        tests = {},",
            "        files = {},",
            "        outcomes = {},",
            "    }",
            '    local held: boolean = board.labelled(card, "needs:lead")',
            '    local sum: string = check.fingerprint({ "dev lint" })',
            "    local record = check.parse(sum)",
            "    local short: string = land.short(card.id)",
            "    return #short + (if reserved or held or record then 1 else 0)",
            "end",
            "return run",
            "",
        }, "\n")
        assert(fs.write(`{root}/command.luau`, source))

        -- Expect no finding
        local out, code = analyze(root, "command.luau")
        eq({ out, code }, { "", 0 })

        -- Remove the directory
        fs.remove(root, { recursive = true })
    end)

    test("luau-analyze reports a wrong argument to a board land function", function()
        -- Write a strict file that passes a number where each call takes text
        local root = project()
        local source = table.concat({
            "--!strict",
            'local board = require("@dev/board")',
            'local land = require("@dev/board/land")',
            "land.short(42)",
            "board.is_card_prefix(1)",
            "",
        }, "\n")
        assert(fs.write(`{root}/bad.luau`, source))

        -- Expect each call named as a type error
        local out, code = analyze(root, "bad.luau")
        eq(code, 1)
        for line = 4, 5 do
            ok(out:find(`bad.luau({line},`, 1, true), out)
        end
        ok(out:find("TypeError", 1, true), out)
        ok(out:find("'string'", 1, true), out)

        -- Remove the directory
        fs.remove(root, { recursive = true })
    end)

    test("luau-analyze reports a wrong argument to a dev Luau function", function()
        -- Write a strict file that passes a number where each function takes text
        local root = project()
        local source = table.concat({
            "--!strict",
            'local text = require("@dev/text")',
            'local version = require("@dev/version")',
            'local root = require("@dev/root")',
            "text.trim(42)",
            "version.compare(1, {})",
            "root.usage(42)",
            "",
        }, "\n")
        assert(fs.write(`{root}/bad.luau`, source))

        -- Expect each call named as a type error
        local out, code = analyze(root, "bad.luau")
        eq(code, 1)
        for line = 5, 7 do
            ok(out:find(`bad.luau({line},`, 1, true), out)
        end
        ok(out:find("TypeError", 1, true), out)

        -- Remove the directory
        fs.remove(root, { recursive = true })
    end)

    test("luau-analyze reads every typed embedded module without a finding", function()
        -- Analyze each embedded module as written, the require cycle of the board apart
        local root = project()
        local argv: { string } = {}
        for path in luautypes.files() do
            if path:find("%.luau$") and not NATIVE_SET[path:gsub("%.luau$", "")] then
                argv[#argv + 1] = `{luautypes.FOLDER}/{path}`
            end
        end
        table.sort(argv)
        ok(#argv > 0, "no embedded module was written")
        local out, code = analyze(root, table.unpack(argv))

        -- Expect no finding
        local found: { string } = {}
        for line in out:gmatch("[^\n]+") do
            if not line:find("^%s") then
                found[#found + 1] = line
            end
        end
        ok(code == 0 or code == 1, `luau-analyze ended with {code}`)
        eq(found, {})

        -- Remove the directory
        fs.remove(root, { recursive = true })
    end)

    test("a remote.Run missing a required field is a type error", function()
        -- Write a strict file whose Run leaves out root and verbose
        local root = project()
        local source = table.concat({
            "--!strict",
            'local remote = require("@dev/remote")',
            "local short: remote.Run = { words = {}, args = {}, detach = false, priority = false }",
            "return short",
            "",
        }, "\n")
        assert(fs.write(`{root}/short_run.luau`, source))

        -- Expect the line named as a type error
        local out, code = analyze(root, "short_run.luau")
        eq(code, 1)
        ok(out:find("short_run.luau(3,", 1, true), out)

        -- Remove the directory
        fs.remove(root, { recursive = true })
    end)
end

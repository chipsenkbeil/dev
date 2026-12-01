--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local json = require("@dev/json")
local runtime = require("@dev/runtime")
local luautypes = require("@dev/luautypes")
local support = require("./support")

---The native modules a declaration file is written for, by name
local MODULES = {
    runtime = runtime,
    globals = require("@dev/globals"),
    log = require("@dev/log"),
    os = dev_os,
    fs = fs,
    lock = require("@dev/lock"),
    hash = require("@dev/hash"),
    http = require("@dev/http"),
    json = json,
    toml = require("@dev/toml"),
    manifest = require("@dev/manifest"),
    term = require("@dev/term"),
    spec = require("@dev/spec"),
}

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

testing.test("the declarations hold each embedded Luau module as it is", function()
    local files = luautypes.files()
    testing.eq(files["command.luau"], runtime.asset("luau/dev/command.luau"))
    testing.eq(files["ui/picker.luau"], runtime.asset("luau/dev/ui/picker.luau"))
    testing.eq(files["commands/fmt.luau"], nil)
end)

testing.test("a module beside a folder of its name is written as that folder's init", function()
    local files = luautypes.files()
    testing.eq(files["ui/init.luau"], runtime.asset("luau/dev/ui.luau"))
    testing.eq(files["ui.luau"], nil)
    testing.eq(files["board/init.luau"], runtime.asset("luau/dev/board.luau"))
end)

testing.test("the declarations refuse a folder that holds files dev did not write", function()
    -- Write into a folder that holds a file of its own
    local root = support.tempdir()
    assert(fs.write(`{root}/mine.luau`, "return {}\n"))
    local changed, reason = luautypes.write(root)

    -- Expect the refusal and the file left alone
    testing.eq(changed, nil)
    testing.ok(reason and reason:find("did not write", 1, true), tostring(reason))
    testing.eq(fs.read(`{root}/mine.luau`), "return {}\n")

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

testing.test("the declarations hold a file for each native module", function()
    local files = luautypes.files()
    for _, name in NATIVE do
        testing.ok(files[`{name}.luau`], `no declaration file for {name}`)
    end
    testing.eq(native_modules(), NATIVE)
end)

testing.test("every function of a native module carries a signature", function()
    local signed: { [string]: { [string]: boolean } } = {}
    for _, entry in runtime.signatures() do
        signed[entry.module] = signed[entry.module] or {}
        signed[entry.module][entry.name] = true
        testing.ok(entry.signature ~= "", `{entry.module}.{entry.name} has an empty signature`)
    end
    for _, name in NATIVE do
        for key in pairs(MODULES[name]) do
            testing.ok((signed[name] or {})[key], `dev.{name}.{key} carries no signature`)
        end
    end
end)

testing.test("the declarations write a missing folder, then change nothing", function()
    -- Write into a folder that does not exist yet
    local root = support.tempdir()
    local dest = `{root}/.dev/types`
    local changed = luautypes.write(dest)
    testing.ok(changed and changed > 0, "the first write wrote nothing")

    -- Hold the folder out of version control and the style lints
    testing.eq(fs.read(`{dest}/.gitignore`), "*\n")
    testing.ok(json.decode(assert(fs.read(`{dest}/.luaurc`))).lint, "no lint setting")

    -- Write again and find nothing to change
    testing.eq(luautypes.write(dest), 0)

    -- Change a file, add one dev does not write, and write again
    assert(fs.write(`{dest}/os.luau`, "return {}\n"))
    assert(fs.write(`{dest}/stale.luau`, "return {}\n"))
    testing.eq(luautypes.write(dest), 2)
    testing.eq(fs.exists(`{dest}/stale.luau`), false)
    testing.eq(fs.read(`{dest}/os.luau`), luautypes.files()["os.luau"])

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

testing.test("refresh writes a missing folder for a project that sets the dev alias", function()
    local root = support.tempdir()
    assert(fs.write(`{root}/.luaurc`, '{ "aliases": { "dev": "./.dev/types" } }\n'))
    testing.eq(luautypes.refresh(root), nil)
    testing.eq(fs.read(`{root}/.dev/types/os.luau`), luautypes.files()["os.luau"])
    fs.remove(root, { recursive = true })
end)

testing.test(
    "refresh rewrites a folder an older dev wrote and leaves a current one alone",
    function()
        -- Make a project whose alias points at the folder
        local root = support.tempdir()
        local dest = `{root}/.dev/types`
        assert(fs.write(`{root}/.luaurc`, '{ "aliases": { "dev": "./.dev/types" } }\n'))

        -- Write the folder for a project that sets the alias
        testing.eq(luautypes.refresh(root), nil)

        -- A file changed under a current stamp is left as it is
        assert(fs.write(`{dest}/os.luau`, "return {}\n"))
        testing.eq(luautypes.refresh(root), nil)
        testing.eq(fs.read(`{dest}/os.luau`), "return {}\n")

        -- An older stamp brings the whole folder back
        assert(fs.write(`{dest}/{luautypes.STAMP}`, "0.0.0\n"))
        testing.eq(luautypes.refresh(root), nil)
        testing.eq(fs.read(`{dest}/os.luau`), luautypes.files()["os.luau"])
        testing.eq(fs.read(`{dest}/{luautypes.STAMP}`), `{runtime.version}\n`)

        -- A folder with no stamp is written again
        assert(fs.write(`{dest}/os.luau`, "return {}\n"))
        assert(fs.remove(`{dest}/{luautypes.STAMP}`))
        testing.eq(luautypes.refresh(root), nil)
        testing.eq(fs.read(`{dest}/os.luau`), luautypes.files()["os.luau"])
        fs.remove(root, { recursive = true })
    end
)

testing.test("refresh skips a project with no alias", function()
    local root = support.tempdir()
    testing.eq(luautypes.refresh(root), nil)
    testing.eq(fs.exists(`{root}/.dev`), false)
    fs.remove(root, { recursive = true })
end)

testing.test("refresh skips a folder holding files of its own", function()
    local root = support.tempdir()
    assert(fs.write(`{root}/.luaurc`, '{ "aliases": { "dev": "./types" } }\n'))
    assert(fs.mkdir(`{root}/types`))
    assert(fs.write(`{root}/types/mine.luau`, "return {}\n"))
    testing.eq(luautypes.refresh(root), nil)
    testing.eq(fs.list(`{root}/types`), { "mine.luau" })
    fs.remove(root, { recursive = true })
end)

testing.test("refresh retries a write that failed part way", function()
    local root = support.tempdir()
    local dest = `{root}/types`
    assert(fs.write(`{root}/.luaurc`, '{ "aliases": { "dev": "./types" } }\n'))
    assert(fs.mkdir(dest))
    assert(fs.write(`{dest}/.gitignore`, luautypes.files()[".gitignore"]))
    assert(fs.mkdir(`{dest}/os.luau`))
    testing.eq(type(luautypes.refresh(root)), "string")
    testing.eq(fs.exists(`{dest}/{luautypes.STAMP}`), false)

    assert(fs.remove(`{dest}/os.luau`, { recursive = true }))
    testing.eq(luautypes.refresh(root), nil)
    testing.eq(fs.read(`{dest}/os.luau`), luautypes.files()["os.luau"])
    testing.eq(fs.read(`{dest}/{luautypes.STAMP}`), `{runtime.version}\n`)
    fs.remove(root, { recursive = true })
end)

testing.test("refresh names the reason when the folder cannot be written", function()
    local root = support.tempdir()
    assert(fs.write(`{root}/.luaurc`, '{ "aliases": { "dev": "./.dev/types" } }\n'))
    assert(fs.write(`{root}/.dev`, "a file where the folder should go\n"))
    local reason = luautypes.refresh(root)
    local _, want = luautypes.write(`{root}/{luautypes.folder(root)}`)
    testing.eq(reason, tostring(want))
    testing.ok(reason ~= "nil", tostring(reason))
    testing.eq(fs.read(`{root}/.dev`), "a file where the folder should go\n")
    fs.remove(root, { recursive = true })
end)

testing.test("the written testing module annotates its parameters and returns", function()
    local text = assert(luautypes.files()["testing.luau"])
    for _, signature in
        {
            "function M.test(name: string, fn: () -> ())",
            "function M.eq(got: any, want: any, message: string?)",
            "function M.ok(value: any, message: string?)",
            "function M.raises(fn: () -> (), pattern: string?)",
            "function M.tests(): { Case }",
        }
    do
        testing.ok(text:find(signature, 1, true), `no annotated {signature}`)
    end
end)

testing.test("the written spec module declares parse with an assert-safe return list", function()
    local text = assert(luautypes.files()["spec.luau"])
    local signature =
        "parse: (spec: { [any]: any }, argv: { string }) -> ({ [any]: any }?, any, ...any),"
    testing.ok(text:find(signature, 1, true), "no assert-safe parse signature")
end)

local function project(): string
    local root = support.tempdir()
    assert(luautypes.write(`{root}/{luautypes.FOLDER}`))
    local doc = { aliases = { dev = luautypes.ALIAS }, lint = { ["*"] = false } }
    assert(fs.write(`{root}/.luaurc`, assert(json.encode(doc))))
    return root
end

local function analyze(root: string, ...: string): (string, number)
    return dev_os.capture({ "luau-analyze", ... }, { cwd = root, stderr = "stdout" })
end

if dev_os.which("luau-analyze") then
    testing.test(
        "a strict file that requires @dev/os and @dev/command type-checks clean",
        function()
            -- Write a strict file that calls both modules the right way
            local root = project()
            local source = table.concat({
                "--!strict",
                'local dev_os = require("@dev/os")',
                'local dev_command = require("@dev/command")',
                'local code: number = dev_os.run({ "true" })',
                "dev_os.stdout:write(tostring(code))",
                "return dev_command",
                "",
            }, "\n")
            assert(fs.write(`{root}/ok.luau`, source))

            -- Expect no finding
            local out, code = analyze(root, "ok.luau")
            testing.eq({ out, code }, { "", 0 })

            -- Remove the directory
            fs.remove(root, { recursive = true })
        end
    )

    testing.test(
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
            testing.eq({ out, code }, { "", 0 })

            -- Remove the directory
            fs.remove(root, { recursive = true })
        end
    )

    testing.test(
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
            testing.eq({ out, code }, { "", 0 })

            -- Remove the directory
            fs.remove(root, { recursive = true })
        end
    )

    testing.test(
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
            testing.eq({ out, code }, { "", 0 })

            -- Remove the directory
            fs.remove(root, { recursive = true })
        end
    )

    testing.test("luau-analyze reports a wrong call to a native function", function()
        -- Write a strict file that passes a number where run takes a list of words
        local root = project()
        local source = table.concat({
            "--!strict",
            'local dev_os = require("@dev/os")',
            "dev_os.run(42)",
            "",
        }, "\n")
        assert(fs.write(`{root}/bad.luau`, source))

        -- Expect the call named as a type error
        local out, code = analyze(root, "bad.luau")
        testing.eq(code, 1)
        testing.ok(out:find("bad.luau(3,", 1, true), out)
        testing.ok(out:find("TypeError", 1, true), out)

        -- Remove the directory
        fs.remove(root, { recursive = true })
    end)

    testing.test(
        "luau-analyze reads every generated native declaration without a finding",
        function()
            -- Analyze the file of each native module
            local root = project()
            local argv = {}
            for _, name in NATIVE do
                argv[#argv + 1] = `{luautypes.FOLDER}/{name}.luau`
            end
            local out, code = analyze(root, table.unpack(argv))

            -- Expect no finding
            testing.eq({ out, code }, { "", 0 })

            -- Remove the directory
            fs.remove(root, { recursive = true })
        end
    )

    testing.test(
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
            testing.eq(code, 1)
            testing.ok(out:find("bad.luau(5,", 1, true), out)
            testing.ok(out:find("bad.luau(6,", 1, true), out)

            -- Remove the directory
            fs.remove(root, { recursive = true })
        end
    )

    testing.test(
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
            testing.eq({ out, code }, { "", 0 })

            -- Remove the directory
            fs.remove(root, { recursive = true })
        end
    )

    testing.test(
        "a strict file uses the vcs, config, ui, pipelines and xdg results without a cast",
        function()
            -- Write a strict file that uses each result as its type
            local root = project()
            local source = table.concat({
                "--!strict",
                'local vcs = require("@dev/vcs")',
                'local config = require("@dev/config")',
                'local ui = require("@dev/ui")',
                'local pipelines = require("@dev/pipelines")',
                'local xdg = require("@dev/xdg")',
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
                "    local home: string = xdg.config_home()",
                '    config_cmd.prompt("board.pomb.token")',
                "    return { argv, prefix, names, listing, value, mine, yes, target, home }",
                "end",
                "return strict_calls",
                "",
            }, "\n")
            assert(fs.write(`{root}/consumer.luau`, source))

            -- Expect no finding
            local out, code = analyze(root, "consumer.luau")
            testing.eq({ out, code }, { "", 0 })

            -- Remove the directory
            fs.remove(root, { recursive = true })
        end
    )

    testing.test("a strict file builds a remote.Run with job_timeout left out or set", function()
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
        testing.eq({ out, code }, { "", 0 })

        -- Remove the directory
        fs.remove(root, { recursive = true })
    end)

    testing.test("luau-analyze reports a remote.Run with a field of the wrong type", function()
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
        testing.eq(code, 1)
        for line = 11, 17 do
            testing.ok(out:find(`bad_run.luau({line},`, 1, true), out)
        end

        -- Remove the directory
        fs.remove(root, { recursive = true })
    end)

    testing.test("a remote.Run missing a required field is a type error", function()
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
        testing.eq(code, 1)
        testing.ok(out:find("short_run.luau(3,", 1, true), out)

        -- Remove the directory
        fs.remove(root, { recursive = true })
    end)
end

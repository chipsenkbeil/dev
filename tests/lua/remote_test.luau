--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local fs = require("@dev/fs")
local support = require("./support")

local REPO = arg[0]:match("^(.*)/tests/lua/") or "."

local STUB = table.concat({
    "#!/usr/bin/env bash",
    'root=""',
    'if [ "$1" = -C ]; then root="$2"; shift 2; fi',
    'case "$1 ${2:-}" in',
    '"machine ls")',
    '    printf \'%s\\n\' "$*" >>"$STUB_LOG.forms"',
    '    echo \'{"ok":true,"boxes":[{"name":"b1","state":"running","tailnet_name":"b1"}]}\'',
    "    ;;",
    '"host ls")',
    '    printf \'%s\\n\' "$*" >>"$STUB_LOG.forms"',
    '    printf \'{"machines":[],"connectables":[{"name":"vm1","machine":"m","kind":"incus",\'',
    '    printf \'"user":"dev","state":"running"}],"connectable_notes":[]}\\n\'',
    "    ;;",
    '"run --list")',
    '    printf \'%s\\n\' "$*" >>"$STUB_LOG.list"',
    '    if [ "$3" = --all ] && [ "${CI_STUB_UNPINNED:-}" = 1 ]; then',
    '        printf \'{"jobs":[{"name":"client","targets":["%s"]}],\' "${CI_DEFAULT_TARGET:-ci-default}"',
    '        printf \'"pipeline":"%s/.ci/client.lua"}\\n\' "$root"',
    "        exit 0",
    "    fi",
    '    if [ "$3" = --all ] && [ "${CI_STUB_ALL:-}" = fail ]; then',
    '        echo "error: job nix has unknown key single_flight" >&2',
    "        exit 4",
    "    fi",
    '    if [ "$3" = --all ] && [ "${CI_STUB_ALL:-}" = silent ]; then',
    "        exit 5",
    "    fi",
    '    if [ "$3" = --all ]; then',
    '        printf \'{"jobs":[{"name":"client","targets":["macos-vm-rust","linux-x86-rust"]}],\'',
    '        printf \'"pipeline":"%s/.ci/client.lua"}\\n\' "$root"',
    "        exit 0",
    "    fi",
    '    case "${CI_STUB_JOBS:-}" in',
    "    fail)",
    '        echo "hub unreachable" >&2',
    "        exit 9",
    "        ;;",
    "    bad)",
    '        echo "not json"',
    "        exit 0",
    "        ;;",
    "    empty)",
    '        echo "{}"',
    "        exit 0",
    "        ;;",
    "    array)",
    '        echo "[]"',
    "        exit 0",
    "        ;;",
    "    esac",
    '    if [ "$3" = bootstrap ] || [ "$3" = soak ]; then',
    '        printf \'{"jobs":[{"name":"%s"}]}\\n\' "$3"',
    "    else",
    '        printf \'{"jobs":[{"name":"test"},{"name":"widget-save"},{"name":"n-m-x"}]}\\n\'',
    "    fi",
    "    ;;",
    "run*)",
    '    printf \'ci -C %s\' "$root" >>"$STUB_LOG"',
    '    printf \' [%s]\' "$@" >>"$STUB_LOG"',
    "    printf '\\n' >>\"$STUB_LOG\"",
    '    printf \'%s\\n\' "${DEV_AGENT:-}" >>"$STUB_LOG.agent"',
    '    printf \'%s\\n\' "${CI_DEFAULT_TARGET:-}" >>"$STUB_LOG.target"',
    '    if [ -n "${CI_STUB_KILL:-}" ]; then',
    '        kill "-$CI_STUB_KILL" "$PPID"',
    "        exec sleep 30",
    "    fi",
    '    [ -z "${CI_STUB_WARN:-}" ] || echo "$CI_STUB_WARN" >&2',
    '    case " $* " in',
    '    *" --detach "*) [ "${CI_STUB_RC:-0}" = 0 ] && echo 123abc ;;',
    "    esac",
    '    exit "${CI_STUB_RC:-0}"',
    "    ;;",
    '"ps -a")',
    '    case "${CI_STUB_PS:-}" in',
    '    fail) echo "hub unreachable" >&2; exit 3 ;;',
    '    junk) echo "not json"; exit 0 ;;',
    "    esac",
    "    now=$(date +%s)",
    '    listed() { printf \'{"run":"%s","created_by":"%s","created_at":%s},\' "$1" "${CI_STUB_BY:-p/remote}" "$2"; }',
    '    printf \'{"protocol":1,"runs":[\'',
    '    case "${CI_STUB_PS:-}" in',
    "    none) ;;",
    '    stale) listed 5a1e00 "$((now - 3600))" ;;',
    '    many) listed 9f2c10 "$now"; listed a0b1c2 "$((now - 5))" ;;',
    '    *) listed 9f2c10 "$now" ;;',
    "    esac",
    '    printf \'{"run":"old001","created_by":"other","created_at":%s}]}\\n\' "$now"',
    "    ;;",
    '"ps 123abc")',
    '    printf \'ci -C %s [ps] [%s]\\n\' "$root" "$3" >>"$STUB_LOG"',
    '    if [ "$3" = --json ]; then',
    '        printf \'{"status":"%s","jobs":[{"name":"client","target":"%s","index":2}]}\\n\' \\',
    '            "${CI_STUB_STATUS:-passed}" "${CI_STUB_TARGET:-macos-vm-rust}"',
    "    fi",
    "    ;;",
    '"logs 123abc")',
    '    printf \'ci -C %s [logs] [%s] [%s] [%s]\\n\' "$root" "$2" "$3" "$4" >>"$STUB_LOG"',
    "    printf '%s' \"${CI_STUB_LOGS:-}\"",
    "    ;;",
    '"cp 123abc:"*)',
    '    printf \'ci -C %s [cp] [%s] [%s]\\n\' "$root" "$2" "${4:+--force}" >>"$STUB_LOG"',
    '    if [ -n "${CI_STUB_PATCH:-}" ]; then',
    '        cp "$CI_STUB_PATCH" "$3/${2##*/}"',
    "    else",
    "        printf 'binary\\n' >\"$3/${2##*/}\"",
    "    fi",
    "    ;;",
    "*)",
    '    printf \'%s\\n\' "$*" >>"$STUB_LOG.unknown"',
    "    ;;",
    "esac",
    "",
}, "\n")

local function write_exec(path, text)
    assert(fs.mkdir(fs.dirname(path), { parents = true }))
    assert(fs.write(path, text))
    assert(os.run({ "chmod", "755", path }) == 0, "chmod failed")
end

local function setup(files)
    -- Make a project tree with the ci stub on the box's path
    local base = assert(fs.realpath(support.tempdir()))
    local root = base .. "/p"
    assert(fs.mkdir(root .. "/.dev", { parents = true }))
    assert(fs.mkdir(root .. "/.ci", { parents = true }))
    assert(fs.write(root .. "/.ci/jobs.lua", "return {}\n"))
    write_exec(base .. "/bin/ci", STUB)

    -- Install each requested command or helper under the project
    for name, text in pairs(files or {}) do
        local where = name:find("^helpers/") and "/.dev/" or "/.dev/commands/"
        write_exec(root .. where .. name, text)
    end
    return root, base
end

local function project_runner()
    -- Install the project's runner with the lib modules and aliases it requires
    local override = assert(fs.read(REPO .. "/.dev/helpers/remote.luau"))
    local root, base = setup({ ["helpers/remote.luau"] = override })
    assert(fs.mkdir(root .. "/.dev/lib/devrepo", { parents = true }))
    for _, name in ipairs({ "checks", "suitepath" }) do
        local text = assert(fs.read(`{REPO}/.dev/lib/devrepo/{name}.luau`))
        assert(fs.write(`{root}/.dev/lib/devrepo/{name}.luau`, text))
    end
    assert(fs.write(root .. "/.luaurc", assert(fs.read(REPO .. "/.luaurc"))))
    return root, base
end

local function write_config(base, body)
    assert(fs.mkdir(base .. "/home/.config/dev", { parents = true }))
    local text = table.concat({ "[remote]", body, "" }, "\n")
    assert(fs.write(base .. "/home/.config/dev/config.toml", text))
end

local function with_empty_home(body)
    local previous = os.getenv("HOME")
    os.setenv("HOME", support.tempdir())
    local passed, err = pcall(body)
    os.setenv("HOME", previous or "")
    assert(passed, err)
end

local function dev_env(base, env)
    local merged = {
        STUB_LOG = base .. "/log",
        PATH = base .. "/bin:" .. os.getenv("PATH"),
        HOME = base .. "/home",
        CI = "",
        CI_ARGS = "",
        CI_JOB = "",
        CI_DEFAULT_TARGET = "",
        DEV_AGENT = "",
        DEV_CI_COMMAND = "",
        DEV_CI_CARD = "",
        DEV_CI_PRIORITY = "",
        DEV_BOX_MARKER = base .. "/no-box",
        DEV_HOST_KERNEL = "Darwin",
        DEV_HOST_ARCH = "arm64",
    }
    for key, value in pairs(env or {}) do
        merged[key] = value
    end
    return merged
end

local function dev(root, base, args, env)
    -- Build the dev argv from the words given
    local argv = { support.DEV }
    for _, word in ipairs(args) do
        argv[#argv + 1] = word
    end

    -- Start each run with an empty ci log
    fs.remove(base .. "/log")
    fs.remove(base .. "/log.list")
    fs.remove(base .. "/log.forms")
    fs.remove(base .. "/log.unknown")

    -- Run dev from the project with the sandboxed environment
    local out, code = os.capture(
        argv,
        { cwd = root, stderr = "stdout", stdin = "null", env = dev_env(base, env) }
    )
    return out, code, fs.read(base .. "/log") or ""
end

local HELLO = table.concat({ "#!/usr/bin/env bash", "echo hi", "" }, "\n")

test("--remote runs ci with the arguments after -- as separate words", function()
    local root, base = setup()
    local _, code, log = dev(root, base, { "--remote", "test", "--", "a", "b c", "$(x)" })
    eq(code, 0)
    eq(
        log,
        "ci -C "
            .. root
            .. " [run] [--tree] [local] [--follow] [--job] [test] [--] [a] [b c] [$(x)]\n"
    )
end)

test("--detach replaces --follow and the flag order does not matter", function()
    -- Detach with the flag ahead of the command
    local root, base = setup()
    local _, _, log = dev(root, base, { "--remote", "--detach", "test" })
    ok(log:find("[--detach] [--job] [test]", 1, true), log)
    ok(not log:find("--follow", 1, true), log)

    -- Follow when the flag is left out
    _, _, log = dev(root, base, { "--remote", "test" })
    ok(log:find("[--follow] [--job] [test]", 1, true), log)
end)

test("--detach without --remote is a usage error", function()
    local root, base = setup()
    local out, code, log = dev(root, base, { "--detach", "test" })
    eq(code, 2)
    eq(out, "The flag `--detach` needs `--remote`.\n")
    eq(log, "")
end)

test("--priority without --remote is a usage error", function()
    local root, base = setup()
    local out, code, log = dev(root, base, { "--priority", "test" })
    eq(code, 2)
    eq(out, "The flag `--priority` needs `--remote`.\n")
    eq(log, "")
end)

test("--remote --priority puts --priority before the double dash", function()
    -- Put the flag ahead of the double dash when it is given
    local root, base = setup()
    local _, code, log = dev(root, base, { "--remote", "--priority", "test", "--", "-k", "x" })
    eq(code, 0)
    ok(log:find("[--job] [test] [--priority] [--] [-k] [x]", 1, true), log)

    -- Leave the flag out when it is not given
    _, code, log = dev(root, base, { "--remote", "test", "--", "-k", "x" })
    eq(code, 0)
    ok(not log:find("--priority", 1, true), log)
end)

test("a parent command and its subcommand are one job named with a hyphen", function()
    local root, base = setup({
        ["widget/save.sh"] = table.concat({ "#!/usr/bin/env bash", "true", "" }, "\n"),
    })
    local _, _, log = dev(root, base, { "--remote", "widget", "save" })
    ok(log:find("[--job] [widget-save]", 1, true), log)
end)

test("ci's exit code is dev's", function()
    local root, base = setup()
    local _, code = dev(root, base, { "--remote", "test" }, { CI_STUB_RC = "7" })
    eq(code, 7)
end)

test("ci's exit 12 for a refused hub is dev's exit 12, never remapped", function()
    -- Make ci end the run with its draining code and a refusal line
    local root, base = setup()
    local out, code = dev(
        root,
        base,
        { "--remote", "test" },
        { CI_STUB_RC = "12", CI_STUB_WARN = "error: the hub is closed" }
    )

    -- Check dev exits 12 as ci did and says nothing of its own about it
    eq(code, 12, out)
    ok(out:find("the hub is closed", 1, true), out)
end)

test("remote hands arguments given without -- to the job", function()
    local root, base = setup()
    local _, code, log = dev(root, base, { "--remote", "test", "name", "other" })
    eq(code, 0)
    eq(
        log,
        "ci -C "
            .. root
            .. " [run] [--tree] [local] [--follow] [--job] [test] [--] [name] [other]\n"
    )
end)

test("a verb runs every job its remote.jobs entry lists in one ci run", function()
    -- List two jobs for the verb
    local root, base = setup()
    assert(fs.write(root .. "/.dev/config.toml", '[remote.jobs]\ntest = ["test", "widget-save"]\n'))
    local _, code, log = dev(root, base, { "--remote", "test", "--", "a" })
    eq(code, 0)
    eq(
        log,
        "ci -C "
            .. root
            .. " [run] [--tree] [local] [--follow] [--job] [test] [--job] [widget-save] [--] [a]\n"
    )

    -- Leave the entry of another verb alone
    assert(fs.write(root .. "/.dev/config.toml", '[remote.jobs]\nother = ["widget-save"]\n'))
    _, code, log = dev(root, base, { "--remote", "test" })
    eq(code, 0)
    eq(log, "ci -C " .. root .. " [run] [--tree] [local] [--follow] [--job] [test] [--]\n")
end)

test("a listed job missing from the pipeline is refused before ci starts", function()
    local root, base = setup()
    assert(fs.write(root .. "/.dev/config.toml", '[remote.jobs]\ntest = ["test", "macos"]\n'))
    local out, code, log = dev(root, base, { "--remote", "test" })
    eq(code, 1)
    eq(
        out,
        "No job named macos exists in the project's default pipeline (.ci/jobs.lua)."
            .. " Add one to run it with `--remote`.\n"
    )
    eq(log, "")
end)

test("a remote.jobs entry that is empty or holds no job names is refused", function()
    local root, base = setup()
    for _, entry in ipairs({ "[]", '["a b"]', "[1]", '"test"' }) do
        assert(fs.write(root .. "/.dev/config.toml", "[remote.jobs]\ntest = " .. entry .. "\n"))
        local out, code, log = dev(root, base, { "--remote", "test" })
        eq(code, 1, entry)
        eq(out, "The `remote.jobs.test` setting must be a list of job names, not empty.\n", entry)
        eq(log, "", entry)
    end
end)

test("remote refuses arguments on both sides of -- and prints the working command", function()
    local root, base = setup()
    local out, code, log = dev(root, base, { "--remote", "test", "a", "--", "b" })
    eq(code, 2)
    eq(
        out,
        "dev test: --remote takes arguments on one side of -- only. "
            .. "Run `dev --remote test -- a b` instead.\n"
    )
    eq(log, "")
end)

test("the both-sides refusal quotes a spaced argument and leaves a plain one bare", function()
    local root, base = setup()
    local out, code, log = dev(root, base, { "--remote", "test", "a", "--", "b c", "it's" })
    eq(code, 2)
    eq(
        out,
        "dev test: --remote takes arguments on one side of -- only. "
            .. "Run `dev --remote test -- a 'b c' 'it'\\''s'` instead.\n"
    )
    eq(log, "")
end)

test("a command with no job exits 1 and runs nothing", function()
    local root, base = setup()
    local out, code, log = dev(root, base, { "--remote", "build" })
    eq(code, 1)
    ok(out:find("No job named build exists in the project's default pipeline", 1, true), out)
    eq(log, "")
end)

test("a machine-local command is refused with the mockup text", function()
    local root, base = setup()
    for _, words in ipairs({ { "fetch" }, { "machine", "ls" }, { "project", "tools", "check" } }) do
        local args = { "--remote" }
        for _, word in ipairs(words) do
            args[#args + 1] = word
        end
        local out, code, log = dev(root, base, args)
        eq(code, 2)
        eq(
            out,
            "dev "
                .. table.concat(words, " ")
                .. ": runs on this machine only, so --remote does not apply\n"
        )
        eq(log, "")
    end
end)

test("DEV_REMOTE counts as --remote", function()
    -- Send the run to ci when the variable is 1
    local root, base = setup()
    local _, _, log = dev(root, base, { "test" }, { DEV_REMOTE = "1" })
    ok(log:find("[--job] [test]", 1, true), log)

    -- Keep the run here when the variable is 0 under a local default
    write_config(base, 'default = "local"')
    _, _, log = dev(root, base, { "test" }, { DEV_REMOTE = "0" })
    eq(log, "")
end)

test("with no setting a command with a job runs on ci and --local keeps it here", function()
    -- Send a command with a job to ci by default
    local root, base = setup()
    local _, code, log = dev(root, base, { "test", "a", "--", "b" })
    eq(code, 0)
    eq(log, "ci -C " .. root .. " [run] [--tree] [local] [--follow] [--job] [test] [--] [a] [b]\n")

    -- Keep the run here under the local flag
    _, _, log = dev(root, base, { "--local", "test" })
    eq(log, "")

    -- Refuse the two flags together
    local out, code2 = dev(root, base, { "--local", "--remote", "test" })
    eq(code2, 2)
    eq(out, "The flags `--local` and `--remote` cannot be used together.\n")
end)

test("remote.default local runs here and --remote still goes to ci", function()
    -- Keep a plain run here under the local default
    local root, base = setup()
    write_config(base, 'default = "local"')
    local _, _, log = dev(root, base, { "test" })
    eq(log, "")

    -- Send the run to ci when the flag asks for it
    _, _, log = dev(root, base, { "--remote", "test" })
    ok(log:find("[--job] [test]", 1, true), log)
end)

test("remote: false keeps a command with a ci job here, under an agent too", function()
    -- Run here by default though ci lists a job named like the command
    local root, base = setup({
        ["test.sh"] = table.concat(
            { "#!/usr/bin/env bash", "# remote: false", "echo hi", "" },
            "\n"
        ),
    })
    local out, code, log = dev(root, base, { "test" })
    eq(code, 0)
    eq(out, "hi\n")
    eq(log, "")

    -- Skip the agent refusal for the same command
    out, code, log = dev(root, base, { "test" }, { DEV_AGENT = "w" })
    eq(code, 0)
    eq(out, "hi\n")
    eq(log, "")
end)

test("the user file beats the project file for remote.default", function()
    -- Follow the project file while the user has no setting
    local root, base = setup()
    assert(fs.write(
        root .. "/.dev/config.toml",
        table.concat({
            "[remote]",
            'default = "local"',
            "",
        }, "\n")
    ))
    local _, _, log = dev(root, base, { "test" })
    eq(log, "")

    -- Follow the user file once it sets the default
    write_config(base, 'default = "remote"')
    _, _, log = dev(root, base, { "test" })
    ok(log:find("[--job] [test]", 1, true), log)
end)

test("a bad remote.default is one line and exit 1", function()
    local root, base = setup()
    write_config(base, 'default = "far"')
    local out, code = dev(root, base, { "test" })
    eq(code, 1)
    ok(out:find('The `remote.default` setting must be "remote" or "local", not far.', 1, true), out)
end)

test("CI=true or a box marker runs here, whatever the flags and default", function()
    -- Run here on a ci job without any flag
    local root, base = setup()
    local _, _, log = dev(root, base, { "test" }, { CI = "true" })
    eq(log, "")

    -- Run here on a ci job even under the remote flag
    _, _, log = dev(root, base, { "--remote", "test" }, { CI = "true" })
    eq(log, "")

    -- Run here in a box even under the remote flag
    assert(fs.write(base .. "/box", "name=x\n"))
    _, _, log = dev(root, base, { "--remote", "test" }, { DEV_BOX_MARKER = base .. "/box" })
    eq(log, "")
end)

local SHOW = table.concat({ "#!/usr/bin/env bash", 'echo "args:$*"', "" }, "\n")

local function in_job(args, job, exported, ci)
    -- Run the show commands inside a ci job whose run exported CI_ARGS
    local root, base = setup({ ["show.sh"] = SHOW, ["a/b.sh"] = SHOW })
    local env = { CI = ci or "true", CI_JOB = job, CI_ARGS = exported }
    local out, code = dev(root, base, args, env)
    return out, code
end

test("a dev line outside a ci job takes no exported arguments and ignores a bad value", function()
    local out, code = in_job({ "show" }, "show", '["skip"]', "")
    eq(out, "args:\n")
    eq(code, 0)
    out, code = in_job({ "show" }, "show", "{}", "")
    eq(out, "args:\n")
    eq(code, 0)
end)

test("a nested command's job is its words joined with a hyphen", function()
    local out = in_job({ "a", "b" }, "a-b", '["skip","deny"]')
    eq(out, "args:skip deny\n")
    out = in_job({ "a", "b" }, "a b", '["skip","deny"]')
    eq(out, "args:\n")
    out = in_job({ "a", "b" }, "ab", '["skip","deny"]')
    eq(out, "args:\n")
end)

test("a bare dev line followed by a typed -- takes no exported arguments", function()
    local out = in_job({ "show", "--" }, "show", '["skip"]')
    ok(not out:find("skip", 1, true), out)
end)

test("a bare dev line in its own job takes the run's arguments", function()
    local out, code = in_job({ "show" }, "show", '["skip","deny","a b"]')
    eq(out, "args:skip deny a b\n")
    eq(code, 0)
end)

test("a bare dev line that a job's dev starts takes no exported arguments", function()
    -- Make a step that prints its words, then runs the same command bare as a child dev line
    local step = table.concat({
        "#!/usr/bin/env bash",
        'echo "step:$*"',
        'if [ -n "$NESTED" ]; then exit 0; fi',
        `NESTED=1 '{support.DEV}' show`,
        "",
    }, "\n")
    local root, base = setup({ ["show.sh"] = step })
    local env = { CI = "true", CI_JOB = "show", CI_ARGS = '["skip","deny"]' }
    local out, code = dev(root, base, { "show" }, env)
    eq(out, "step:skip deny\nstep:\n")
    eq(code, 0)
end)

test("a dev line with its own arguments keeps them and takes no exported ones", function()
    local out = in_job({ "show", "mine" }, "show", '["--skip","deny"]')
    eq(out, "args:mine\n")
end)

test("a bare dev line in a job named for another command takes no exported arguments", function()
    local out = in_job({ "show" }, "lint", '["--skip","deny"]')
    eq(out, "args:\n")
    out = in_job({ "show" }, "", '["--skip","deny"]')
    eq(out, "args:\n")
end)

test("an unset, empty or [] CI_ARGS runs a bare dev line bare with no error", function()
    for _, exported in ipairs({ "", "[]" }) do
        local out, code = in_job({ "show" }, "show", exported)
        eq(out, "args:\n")
        eq(code, 0)
    end
end)

test("a CI_ARGS that is no JSON array of strings is refused in the command's job", function()
    for _, exported in ipairs({ "[", "{}", '{"a":"b"}', "3", '"x"', "null", '["a",1]', "[null]" }) do
        local out, code = in_job({ "show" }, "show", exported)
        eq(out, "The environment variable `CI_ARGS` must be a JSON array of strings.\n")
        eq(code, 2)
    end
end)

test("a CI_ARGS that is no JSON array is ignored where a guard fails", function()
    local out, code = in_job({ "show" }, "lint", "{}")
    eq(out, "args:\n")
    eq(code, 0)
    out, code = in_job({ "show", "mine" }, "show", "{}")
    eq(out, "args:mine\n")
    eq(code, 0)
end)

test("commands without a job and machine-local commands run here under the default", function()
    -- Run a command without a job here
    local root, base = setup({ ["hello.sh"] = HELLO })
    local out, code, log = dev(root, base, { "hello" })
    eq(out, "hi\n")
    eq(code, 0)
    eq(log, "")

    -- Run a machine-local command here
    out, code, log = dev(root, base, { "board", "status" })
    eq(log, "")
    eq(out, "This project has no board.\n")
    eq(code, 1)
end)

test("without ci on PATH the default fails with the --local hint", function()
    -- Fail the default run with the hint when ci is missing
    local root, base = setup({ ["hello.sh"] = HELLO })
    local env = { PATH = "/usr/bin:/bin" }
    local out, code = dev(root, base, { "hello" }, env)
    eq(code, 1)
    eq(out, "The ci client is not on PATH. Rerun it, or pass `--local` to run it here.\n")

    -- Fail the remote flag with the plain error when ci is missing
    out, code = dev(root, base, { "--remote", "test" }, env)
    eq(code, 1)
    ok(out:find("The ci client is not found", 1, true), out)

    -- Run here under each way of opting out of ci
    out, code = dev(root, base, { "--local", "hello" }, { PATH = env.PATH })
    eq(out, "hi\n")
    eq(code, 0)
    out, code = dev(root, base, { "hello" }, { PATH = env.PATH, CI = "true" })
    eq(out, "hi\n")
    eq(code, 0)
    out = dev(root, base, { "hello" }, { PATH = env.PATH, DEV_REMOTE = "0" })
    eq(out, "hi\n")
    write_config(base, 'default = "local"')
    out = dev(root, base, { "hello" }, env)
    eq(out, "hi\n")
end)

test("a failing ci run --list under the default fails with ci's error and the hint", function()
    -- Fail the default run with ci's error and the hint
    local root, base = setup({ ["hello.sh"] = HELLO })
    local out, code, log = dev(root, base, { "hello" }, { CI_STUB_JOBS = "fail" })
    eq(code, 9)
    eq(
        out,
        "The command `ci run --list` failed. The error was: hub unreachable. Rerun it, or pass `--local` to run it here.\n"
    )
    eq(log, "")

    -- Run here under the local flag despite the failing ci
    out, code = dev(root, base, { "--local", "hello" }, { CI_STUB_JOBS = "fail" })
    eq(out, "hi\n")
    eq(code, 0)
end)

test("a project with no pipeline file runs here without calling ci", function()
    local root, base = setup({ ["hello.sh"] = HELLO })
    assert(os.run({ "rm", "-rf", root .. "/.ci" }) == 0, "rm failed")
    local out, code = dev(root, base, { "hello" }, { CI_STUB_JOBS = "fail" })
    eq(out, "hi\n")
    eq(code, 0)
end)

test(
    "a helpers/remote.luau runner gets the words, args, detach and root and its integer is the exit code",
    function()
        -- Hand the words, args and root to the runner and take its integer as the exit code
        local root, base = setup({
            ["helpers/remote.luau"] = table.concat({
                "return function(run)",
                '    require("@dev/os").stdout:write(table.concat(run.words, " "), "|", table.concat(run.args, ","), "|", tostring(run.detach), "|", run.root, "\\n")',
                "    return 5",
                "end",
                "",
            }, "\n"),
        })
        local out, code, log = dev(root, base, { "--remote", "test", "--", "a", "b c" })
        eq(code, 5)
        eq(out, "test|a,b c|false|" .. root .. "\n")
        eq(log, "")

        -- Hand over the detach flag when it is given
        out = dev(root, base, { "--remote", "--detach", "test" })
        eq(out, "test||true|" .. root .. "\n")
    end
)

test(
    "a helpers/remote.luau that errors or returns no function ends with one line and exit 1",
    function()
        -- Refuse a runner file that returns no function
        local root, base = setup({ ["helpers/remote.luau"] = "return 3\n" })
        local out, code = dev(root, base, { "--remote", "test" })
        eq(code, 1)
        ok(out:find(" must return a function.", 1, true), out)

        -- Report the error a runner raises as one line
        write_exec(root .. "/.dev/helpers/remote.luau", "return function() error('nope', 0) end\n")
        out, code = dev(root, base, { "--remote", "test" })
        eq(code, 1)
        eq(out, "nope\n")
    end
)

test("a failing ci run --list is reported with ci's exit code, not as a missing job", function()
    -- Pass ci's own exit code and error through
    local root, base = setup()
    local out, code, log = dev(root, base, { "--remote", "test" }, { CI_STUB_JOBS = "fail" })
    eq(code, 9)
    eq(out, "The command `ci run --list` failed. The error was: hub unreachable.\n")
    eq(log, "")

    -- Report an unreadable listing as a failure, not a missing job
    out, code, log = dev(root, base, { "--remote", "test" }, { CI_STUB_JOBS = "bad" })
    eq(code, 1)
    ok(out:find("The command `ci run --list` failed.", 1, true), out)
    ok(not out:find("No job named", 1, true), out)
    eq(log, "")

    -- Report a listing of the wrong shape the same way
    for _, mode in ipairs({ "empty", "array" }) do
        out, code, log = dev(root, base, { "--remote", "test" }, { CI_STUB_JOBS = mode })
        eq(code, 1)
        eq(out, "The command `ci run --list` failed.\n")
        eq(log, "")
    end
end)

test("an unreadable helpers/remote.luau ends with one line and exit 1", function()
    local root, base = setup({ ["helpers/remote.luau"] = "return function() return 0 end\n" })
    assert(os.run({ "chmod", "000", root .. "/.dev/helpers/remote.luau" }) == 0, "chmod failed")
    local out, code = dev(root, base, { "--remote", "test" })
    os.run({ "chmod", "644", root .. "/.dev/helpers/remote.luau" })
    if os.capture({ "id", "-u" }) == "0" then
        return
    end
    eq(code, 1)
    ok(out:find("The file " .. root .. "/.dev/helpers/remote.luau cannot be read", 1, true), out)
    ok(not out:find("traceback", 1, true), out)
end)

test("a helpers/remote.luau that returns a non-integer ends with one line and exit 1", function()
    local root, base = setup()
    for _, value in ipairs({ "2.5", '"x"' }) do
        write_exec(
            root .. "/.dev/helpers/remote.luau",
            "return function() return " .. value .. " end\n"
        )
        local out, code = dev(root, base, { "--remote", "test" })
        eq(code, 1)
        eq(
            out,
            "The file "
                .. root
                .. "/.dev/helpers/remote.luau returned "
                .. value:gsub('"', "")
                .. ", not an exit code.\n"
        )
    end
end)

test("-- before the command or parent command still names the job", function()
    -- Name a plain command's job after a leading double dash
    local root, base = setup({
        ["widget/save.sh"] = table.concat({ "#!/usr/bin/env bash", "true", "" }, "\n"),
    })
    local _, code, log = dev(root, base, { "--remote", "--", "test", "a" })
    eq(code, 0)
    eq(log, "ci -C " .. root .. " [run] [--tree] [local] [--follow] [--job] [test] [--] [a]\n")

    -- Name a parent command's job after a leading double dash
    _, code, log = dev(root, base, { "--remote", "--", "widget", "save" })
    eq(code, 0)
    ok(log:find("[--job] [widget-save] [--]", 1, true), log)

    -- Name a parent command's job when the dash sits between its words
    _, code, log = dev(root, base, { "--remote", "widget", "--", "save" })
    ok(log:find("[--job] [widget-save] [--]", 1, true), log)
end)

test("-- before a machine-local parent command is still refused", function()
    local root, base = setup()
    local out, code, log = dev(root, base, { "--remote", "--", "machine", "ls" })
    eq(code, 2)
    eq(out, "dev machine ls: runs on this machine only, so --remote does not apply\n")
    eq(log, "")
end)

test("-v prints the ci argv to stderr", function()
    local root, base = setup()
    local out, code = dev(root, base, { "-v", "--remote", "test", "--", "a" })
    eq(code, 0)
    ok(out:find("+ ci -C " .. root .. " run --tree local --follow --job test -- a\n", 1, true), out)
end)

test("arguments after -- reach the job untouched", function()
    local root, base = setup()
    local _, _, log = dev(root, base, { "--remote", "test", "--", "--anything" })
    ok(log:find("[--] [--anything]", 1, true), log)
end)

test(
    "the project's helpers/remote.luau refuses a missing suite path and starts no ci run",
    function()
        -- Name a suite that does not exist beside one that does
        local root, base = project_runner()
        assert(fs.mkdir(root .. "/tests/lua", { parents = true }))
        assert(fs.write(root .. "/tests/lua/shape_test.luau", ""))
        local out, code, log =
            dev(root, base, { "--remote", "test", "--", "tests/lua/shapes_test.luau" })
        eq(code, 2)
        eq(
            out,
            "dev test: There is no suite at tests/lua/shapes_test.luau."
                .. " Did you mean tests/lua/shape_test.luau?\n"
        )
        eq(log, "")

        -- Refuse the same path given without the double dash
        out, code, log = dev(root, base, { "--remote", "test", "tests/lua/gone_test.luau" })
        eq(code, 2)
        eq(out, "dev test: There is no suite at tests/lua/gone_test.luau.\n")
        eq(log, "")

        -- Refuse a missing folder written with a dot slash and a trailing slash
        out, code, log = dev(root, base, { "--remote", "test", "--", "./tests/gone/" })
        eq(code, 2)
        eq(out, "dev test: There is no suite at ./tests/gone/.\n")
        eq(log, "")
    end
)

test("the project's helpers/remote.luau passes real suite paths and filters to ci", function()
    local root, base = project_runner()
    assert(fs.mkdir(root .. "/tests/lua", { parents = true }))
    assert(fs.write(root .. "/tests/lua/shape_test.luau", ""))
    local _, code, log =
        dev(root, base, { "--remote", "test", "--", "-j", "1", "lintset::", "./tests/lua/" })
    eq(code, 0)
    eq(
        log,
        "ci -C "
            .. root
            .. " [run] [--tree] [local] [--follow] [--job] [test] [--] [-j] [1] [lintset::] [./tests/lua/]\n"
    )
end)

test("the project's helpers/remote.luau sends soak to the soak pipeline", function()
    -- Send a followed soak run to the soak pipeline
    local root, base = project_runner()
    local _, code, log = dev(root, base, { "--remote", "soak", "--", "--runs", "5" })
    eq(code, 0)
    eq(
        log,
        "ci -C "
            .. root
            .. " [run] [soak] [--tree] [local] [--follow] [--job] [soak] [--] [--runs] [5]\n"
    )

    -- Send a detached soak run to the soak pipeline
    _, code, log = dev(root, base, { "--remote", "--detach", "soak" })
    eq(code, 0)
    eq(log, "ci -C " .. root .. " [run] [soak] [--tree] [local] [--detach] [--job] [soak] [--]\n")
end)

test(
    "the project's helpers/remote.luau sends every other command to the default pipeline",
    function()
        local root, base = project_runner()
        local _, code, log = dev(root, base, { "--remote", "test", "--", "x" })
        eq(code, 0)
        eq(log, "ci -C " .. root .. " [run] [--tree] [local] [--follow] [--job] [test] [--] [x]\n")
    end
)

test("the project's helpers/remote.luau keeps the default runner's job-not-found error", function()
    local root, base = project_runner()
    local out, code, log = dev(root, base, { "--remote", "lint" })
    eq(code, 1)
    ok(out:find("No job named lint exists in the project's default pipeline", 1, true), out)
    eq(log, "")
end)

test("the project's helpers/remote.luau keeps -v and -vv for the ci echo", function()
    -- Install the project's runner in a fresh tree
    local root, base = project_runner()

    -- Echo the ci command for each verbose flag
    for _, flag in ipairs({ "-v", "-vv" }) do
        local out = dev(root, base, { flag, "--remote", "soak" })
        ok(
            out:find(
                "+ ci -C " .. root .. " run soak --tree local --follow --job soak --\n",
                1,
                true
            ),
            out
        )
        out = dev(root, base, { flag, "--remote", "test" })
        ok(
            out:find("+ ci -C " .. root .. " run --tree local --follow --job test --\n", 1, true),
            out
        )
    end

    -- Stay quiet without a verbose flag
    local out = dev(root, base, { "--remote", "test" })
    ok(not out:find("+ ci", 1, true), out)
end)

test("a parent command nested two deep is one job with a hyphen between each word", function()
    local root, base = setup({
        ["n/m/x.sh"] = table.concat({ "#!/usr/bin/env bash", "true", "" }, "\n"),
    })
    local _, code, log = dev(root, base, { "--remote", "n", "m", "x" })
    eq(code, 0)
    ok(log:find("[--job] [n-m-x]", 1, true), log)
end)

test("DEV_REMOTE=0 runs here under the default and --remote still wins", function()
    -- Keep a plain run here when the variable is 0
    local root, base = setup()
    local _, _, log = dev(root, base, { "test" }, { DEV_REMOTE = "0" })
    eq(log, "")

    -- Send the run to ci when the flag asks for it
    _, _, log = dev(root, base, { "--remote", "test" }, { DEV_REMOTE = "0" })
    ok(log:find("[--job] [test]", 1, true), log)
end)

test("a runs_local header keeps a command with a same-named job here until --remote", function()
    -- Keep the command here while it carries the header
    local root, base = setup({
        ["test.sh"] = table.concat({
            "#!/usr/bin/env bash",
            "# Run the tests.",
            "# runs_local",
            "echo ran-local",
            "",
        }, "\n"),
    })
    local out, code, log = dev(root, base, { "test" })
    eq(out, "ran-local\n")
    eq(code, 0)
    eq(log, "")

    -- Send the command to ci when the flag asks for it
    _, _, log = dev(root, base, { "--remote", "test" })
    ok(log:find("[--job] [test]", 1, true), log)

    -- Describe the behaviour in the help without echoing the header
    out = dev(root, base, { "help", "test" })
    ok(out:find("runs here under the remote default", 1, true), out)
    ok(not out:find("# runs_local", 1, true), out)
end)

test("a global script replacing a built-in with a job runs here", function()
    -- Install a global script that shadows the built-in test
    local root, base = setup()
    write_exec(
        base .. "/home/.config/dev/commands/test.sh",
        table.concat({
            "#!/usr/bin/env bash",
            "# Run the tests.",
            "echo ran-global",
            "",
        }, "\n")
    )
    local env = { XDG_CONFIG_HOME = "" }

    -- Run the script here with nothing sent to ci
    local out, code, log = dev(root, base, { "test" }, env)
    eq(out, "ran-global\n")
    eq(code, 0)
    eq(log, "")

    -- Refuse an agent without pointing it at the built-in on ci
    env.DEV_AGENT = "dev/implementer/x"
    out, code, log = dev(root, base, { "test" }, env)
    eq(code, 2)
    ok(out:find("is your global script and runs only here", 1, true), out)
    ok(not out:find("--remote", 1, true), out)
    eq(log, "")
end)

test("a prefixed built-in with a job is refused for an agent without a hint", function()
    -- Shadow the built-in test so its prefix is the way to reach it
    local root, base = setup()
    write_exec(
        base .. "/home/.config/dev/commands/test.sh",
        table.concat({
            "#!/usr/bin/env bash",
            "# Run the tests.",
            "echo ran-global",
            "",
        }, "\n")
    )
    local env = { XDG_CONFIG_HOME = "", DEV_AGENT = "dev/implementer/x" }

    -- Say the prefixed command runs only here and send nothing to ci
    local out, code, log = dev(root, base, { "builtin:test" }, env)
    eq(code, 2)
    ok(out:find("`builtin:test` runs only here", 1, true), out)
    ok(not out:find("--remote", 1, true), out)
    eq(log, "")
end)

test("a command script without runs_local keeps routing to its job", function()
    local root, base = setup({
        ["test.sh"] = table.concat({
            "#!/usr/bin/env bash",
            "# Run the tests.",
            "echo ran-local",
            "",
        }, "\n"),
    })
    local out, _, log = dev(root, base, { "test" })
    eq(out, "")
    ok(log:find("[--job] [test]", 1, true), log)
end)

test(
    "runs_local also works in a luau spec and a parent command subcommand, and shows under -h",
    function()
        -- Keep a luau subcommand here while its spec sets the flag
        local root, base = setup({
            ["widget/save.luau"] = table.concat({
                'local c = require("@dev/command")',
                'return c({ summary = "Save it.", runs_local = true, run = function() print("ran-lua") end })',
                "",
            }, "\n"),
        })
        local out, code, log = dev(root, base, { "widget", "save" })
        eq(out, "ran-lua\n")
        eq(code, 0)
        eq(log, "")

        -- Describe the behaviour in the subcommand's help
        out = dev(root, base, { "widget", "save", "-h" })
        ok(out:find("runs here under the remote default", 1, true), out)
    end
)

local LIVE_SPEC = table.concat({
    'local c = require("@dev/command")',
    "return c({",
    '    summary = "Run the tests.",',
    "    flags = {",
    '        { name = "live", short = "l", kind = "boolean", remote = false },',
    '        { name = "mode", kind = "string" },',
    '        { name = "token", kind = "string", remote = false },',
    "    },",
    '    run = function() print("ran-live") end,',
    "})",
    "",
}, "\n")

test("a flag with remote false keeps its command here", function()
    -- Load a test command whose flags opt out of ci
    local root, base = setup({ ["test.luau"] = LIVE_SPEC })

    -- Keep each spelling of the flag here under the remote default
    for _, argv in ipairs({ { "test", "--live" }, { "test", "-l" }, { "test", "--token=abc" } }) do
        local out, code, log = dev(root, base, argv)
        eq(out, "ran-live\n")
        eq(code, 0)
        eq(log, "")
    end

    -- Keep it here for a DEV_AGENT caller, which refuses a plain local run
    local out, code, log = dev(
        root,
        base,
        { "test", "--live" },
        { DEV_AGENT = "dev/implementer/x" }
    )
    eq(out, "ran-live\n")
    eq(code, 0)
    eq(log, "")
end)

test("a flag with remote false refuses --remote and DEV_REMOTE", function()
    -- Load a test command whose flags opt out of ci
    local root, base = setup({ ["test.luau"] = LIVE_SPEC })

    -- Refuse the flag next to --remote and start no job
    local out, code, log = dev(root, base, { "--remote", "test", "--live" })
    eq(code, 2)
    ok(out:find("--live runs on this machine only, so --remote does not apply", 1, true), out)
    eq(log, "")

    -- Refuse the short letter when DEV_REMOTE asks for a remote run
    out, code, log = dev(root, base, { "test", "-l" }, { DEV_REMOTE = "1" })
    eq(code, 2)
    ok(out:find("--live runs on this machine only, so --remote does not apply", 1, true), out)
    eq(log, "")
end)

test("a run without the remote false flag still routes to its job", function()
    -- Load a test command whose flags opt out of ci
    local root, base = setup({ ["test.luau"] = LIVE_SPEC })

    -- Send the plain run to its job
    local out, _, log = dev(root, base, { "test" })
    eq(out, "")
    ok(log:find("[--job] [test]", 1, true), log)

    -- Leave a word after the double dash to the job
    _, _, log = dev(root, base, { "test", "--", "--live" })
    ok(log:find("[--job] [test]", 1, true), log)
end)

test("a global flag after a remote command's word is refused with the corrected line", function()
    -- Refuse the flag under the remote default and show it before the command word
    local root, base = setup()
    local out, code, log = dev(root, base, { "test", "--local", "--", "skills_eval" })
    eq(code, 2)
    eq(
        out,
        "dev test: The flag `--local` goes before the command word. "
            .. "Run `dev --local test -- skills_eval` instead.\n"
    )
    eq(log, "")

    -- Refuse it under --remote too, and carry a value with its flag
    out, code, log = dev(root, base, { "--remote", "test", "-C", "x y", "a" })
    eq(code, 2)
    eq(
        out,
        "dev test: The flag `-C` goes before the command word. "
            .. "Run `dev -C 'x y' test a` instead.\n"
    )
    eq(log, "")
end)

test("a word after -- is never taken for a global flag", function()
    local root, base = setup()
    local _, code, log = dev(root, base, { "test", "--", "--local", "-C" })
    eq(code, 0)
    eq(log, `ci -C {root} [run] [--tree] [local] [--follow] [--job] [test] [--] [--local] [-C]\n`)
end)

test("each placement flag is refused with the value it takes moved along", function()
    local root, base = setup()
    local cases = {
        { { "test", "--priority", "a" }, "--priority", "dev --priority test a" },
        { { "test", "--detach" }, "--detach", "dev --detach test" },
        { { "test", "--remote" }, "--remote", "dev --remote test" },
        { { "test", "--agent", "x/y" }, "--agent", "dev --agent x/y test" },
        { { "test", "--job-timeout", "30m" }, "--job-timeout", "dev --job-timeout 30m test" },
        { { "test", "--job-timeout", "-5" }, "--job-timeout", "dev --job-timeout test -5" },
        { { "test", "-C" }, "-C", "dev -C test" },
        { { "test", "--detach", "--priority" }, "--detach", "dev --detach --priority test" },
    }
    for _, case in ipairs(cases) do
        local args, flag, line = case[1], case[2], case[3]
        local out, code, log = dev(root, base, args)
        eq(code, 2, line)
        eq(
            out,
            `dev test: The flag \`{flag}\` goes before the command word. Run \`{line}\` instead.\n`,
            line
        )
        eq(log, "", line)
    end
end)

test("a command that declares the flag keeps it, short form and value included", function()
    -- Declare a boolean --local and a valued -C on a project command
    local root, base = setup({
        ["widget/save.luau"] = table.concat({
            'local c = require("@dev/command")',
            "return c({",
            '    summary = "Save it.",',
            '    flags = { { name = "local", kind = "boolean" }, { name = "out", short = "C" } },',
            "    run = function() end,",
            "})",
            "",
        }, "\n"),
    })

    -- Keep a declared long flag
    local out, code, log = dev(root, base, { "widget", "save", "--local" })
    eq(code, 0)
    eq(out, "")
    ok(log:find("[--job] [widget-save] [--] [--local]", 1, true), log)

    -- Keep a declared short flag and the placement-looking word it takes as its value
    out, code, log = dev(root, base, { "widget", "save", "-C", "--local" })
    eq(code, 0)
    eq(out, "")
    ok(log:find("[--job] [widget-save] [--] [-C] [--local]", 1, true), log)
end)

test("--remote ci run label is repo/remote when DEV_AGENT is unset", function()
    local root, base = setup()
    local _, code = dev(root, base, { "--remote", "test" })
    eq(code, 0)
    eq(fs.read(base .. "/log.agent"), "p/remote\n")
end)

test("--remote ci run label takes DEV_CI_COMMAND and DEV_CI_CARD", function()
    -- Label a run with the command and the card
    local root, base = setup()
    local _, code = dev(
        root,
        base,
        { "--remote", "test" },
        { DEV_CI_COMMAND = "land", DEV_CI_CARD = "d9f0e004" }
    )
    eq(code, 0)
    eq(fs.read(base .. "/log.agent"), "p/land/d9f0e004\n")

    -- Label a run with the command alone when no card is set
    fs.remove(base .. "/log.agent")
    _, code = dev(root, base, { "--remote", "test" }, { DEV_CI_COMMAND = "release" })
    eq(code, 0)
    eq(fs.read(base .. "/log.agent"), "p/release\n")
end)

local function write_ci_config(base, body)
    assert(fs.mkdir(base .. "/home/.config/dev", { parents = true }))
    local text = table.concat({ "[ci]", body, "" }, "\n")
    assert(fs.write(base .. "/home/.config/dev/config.toml", text))
end

test("--remote starts a Rust project's run on ci.rust_target", function()
    local root, base = setup()
    assert(fs.write(root .. "/Cargo.toml", "[package]\n"))
    write_ci_config(base, table.concat({ 'target = "plain"', 'rust_target = "ci-rust"' }, "\n"))
    local _, code = dev(root, base, { "--remote", "test" })
    eq(code, 0)
    eq(fs.read(base .. "/log.target"), "ci-rust\n")
end)

test("--remote starts any other project's run on ci.target", function()
    local root, base = setup()
    write_ci_config(base, table.concat({ 'target = "plain"', 'rust_target = "ci-rust"' }, "\n"))
    local _, code = dev(root, base, { "--remote", "test" })
    eq(code, 0)
    eq(fs.read(base .. "/log.target"), "plain\n")
end)

test("--remote leaves the ci default target when neither key is set", function()
    local root, base = setup()
    assert(fs.write(root .. "/Cargo.toml", "[package]\n"))
    local _, code = dev(root, base, { "--remote", "test" })
    eq(code, 0)
    eq(fs.read(base .. "/log.target"), "\n")
end)

test("--remote keeps a CI_DEFAULT_TARGET the caller set", function()
    local root, base = setup()
    assert(fs.write(root .. "/Cargo.toml", "[package]\n"))
    write_ci_config(base, 'rust_target = "ci-rust"')
    local _, code = dev(root, base, { "--remote", "test" }, { CI_DEFAULT_TARGET = "mine" })
    eq(code, 0)
    eq(fs.read(base .. "/log.target"), "mine\n")
end)

test("--remote passes --priority to ci run only when DEV_CI_PRIORITY is 1", function()
    -- Leave the flag out when the variable is unset
    local root, base = setup()
    local _, code, log = dev(root, base, { "--remote", "test" })
    eq(code, 0)
    ok(not log:find("--priority", 1, true), log)

    -- Pass the flag when the variable is 1
    _, code, log = dev(root, base, { "--remote", "test" }, { DEV_CI_PRIORITY = "1" })
    eq(code, 0)
    ok(log:find("[--job] [test] [--priority] [--]", 1, true), log)
end)

test("a ci folder of luau files has a default job", function()
    -- Call ci when the folder holds only a .luau pipeline
    local root, base = setup()
    assert(os.run({ "mv", root .. "/.ci/jobs.lua", root .. "/.ci/jobs.luau" }) == 0, "mv failed")
    local _, code, log = dev(root, base, { "--remote", "test" })
    eq(code, 0)
    ok(log:find("[--job] [test]", 1, true), log)

    -- Call ci when the folder holds only a .lua pipeline
    root, base = setup()
    _, code, log = dev(root, base, { "--remote", "test" })
    eq(code, 0)
    ok(log:find("[--job] [test]", 1, true), log)
end)

test("a word holding a dot or an underscore is not a job", function()
    local remote = require("@dev/remote")
    local root = setup()
    eq(remote.has_default_job(root, { "a.b" }), false)
    eq(remote.has_default_job(root, { "widget", "save_it" }), false)
end)

test("run label is unset for a bare run in a terminal", function()
    local remote = require("@dev/remote")
    local root = setup()
    with_empty_home(function()
        local terminal = { tty = true }
        eq(remote.run_label(root, {}, terminal), nil)
        eq(remote.run_label(root, { DEV_AGENT = "", DEV_CI_COMMAND = "" }, terminal), nil)
        eq(remote.run_label(root, { DEV_CI_CARD = "d9f0e004" }, terminal), nil)
    end)
end)

test("run label keeps check and release labels in a terminal", function()
    local remote = require("@dev/remote")
    local root = setup()
    with_empty_home(function()
        local check = { DEV_CI_COMMAND = remote.Command.CHECK, DEV_CI_CARD = "d9f0e004" }
        local terminal, piped = { tty = true }, { tty = false }
        eq(remote.run_label(root, check, terminal), "p/check/d9f0e004")
        local release = "release"
        eq(remote.run_label(root, { DEV_CI_COMMAND = release }, terminal), "p/" .. release)
        eq(remote.run_label(root, {}, piped), "p/remote")
        local agent = { DEV_AGENT = "dotfiles/implementer/x/1" }
        eq(remote.run_label(root, agent, piped), nil)
        eq(remote.run_label(root, agent, terminal), nil)
    end)
end)

test("run label names a check run even under an agent DEV_AGENT", function()
    local remote = require("@dev/remote")
    local root = setup()
    with_empty_home(function()
        local agent = "dotfiles/implementer/d9f0e004"
        local check =
            { DEV_AGENT = agent, DEV_CI_COMMAND = remote.Command.CHECK, DEV_CI_CARD = "d9f0e004" }
        eq(remote.run_label(root, check, { tty = false }), "p/check/d9f0e004")
        eq(remote.run_label(root, check, { tty = true }), "p/check/d9f0e004")
        eq(remote.run_label(root, { DEV_AGENT = agent }, { tty = false }), nil)
    end)
end)

test("--remote ci run label is unset when run from a real terminal", function()
    local root, base = setup()
    if os.name() ~= "Linux" then
        testing.skip("the terminal run needs util-linux script, so it runs on Linux only")
    end
    local argv = { support.DEV, "--remote", "test" }
    local _, code = os.capture(
        { "script", "-qec", os.command(argv), "/dev/null" },
        { cwd = root, stderr = "stdout", env = dev_env(base) }
    )
    eq(code, 0)
    eq(fs.read(base .. "/log.agent"), "\n")
end)

local FETCH_COMMAND = table.concat({
    "#!/usr/bin/env bash",
    "# Show the file ci built.",
    "# fetch client ci",
    'echo "fetched=${DEV_FETCHED:-none}"',
    '[ -z "${DEV_FETCHED:-}" ] || cat "$DEV_FETCHED"',
    "",
}, "\n")

local function fetch_setup()
    return setup({ ["show.sh"] = FETCH_COMMAND })
end

local FETCH_LOG = table.concat({
    "ci -C %s [run] [client] [--tree] [local] [--detach] [--job] [client:%s] [--arch] [%s]",
    "ci -C %s [ps] [-w]",
    "ci -C %s [ps] [--json]",
    "ci -C %s [cp] [123abc:client.2.%s/ci] [--force]",
    "",
}, "\n")

test("a fetch command run remote runs here with the pulled file for this platform", function()
    local root, base = fetch_setup()
    local expected =
        FETCH_LOG:format(root, "macos-vm-rust", "aarch64", root, root, root, "macos-vm-rust")
    for _, args in ipairs({ { "show" }, { "--remote", "show" } }) do
        local out, code, log = dev(root, base, args)
        eq(code, 0, out)
        ok(out:find("fetched=/", 1, true), out)
        ok(out:find("binary", 1, true), out)
        eq(log, expected)
    end
end)

test("a fetch command picks the target for this host's OS and architecture", function()
    local root, base = fetch_setup()
    local out, code, log = dev(
        root,
        base,
        { "show" },
        { DEV_HOST_KERNEL = "Linux", DEV_HOST_ARCH = "x86_64", CI_STUB_TARGET = "linux-x86-rust" }
    )
    eq(code, 0, out)
    eq(log, FETCH_LOG:format(root, "linux-x86-rust", "x86_64", root, root, root, "linux-x86-rust"))
end)

test("a fetch command passes the tree flag to ci", function()
    -- Fetch a file and read the words of the run
    local root, base = fetch_setup()
    local out, code, log = dev(root, base, { "show" })
    eq(code, 0, out)
    ok(log:find("[run] [client] [--tree] [local] [--detach] [--job]", 1, true), log)
    ok(not log:find("[--local]", 1, true), log)
end)

test("a fetch command under --local or default local runs here with no fetch", function()
    -- Run here under the local flag and the variable
    local root, base = fetch_setup()
    local runs = {
        { args = { "--local", "show" }, env = {} },
        { args = { "show" }, env = { DEV_REMOTE = "0" } },
    }
    for _, case in ipairs(runs) do
        local out, code, log = dev(root, base, case.args, case.env)
        eq(code, 0, out)
        eq(out, "fetched=none\n")
        eq(log, "")
    end

    -- Run here under the local default
    write_config(base, 'default = "local"')
    local out, code, log = dev(root, base, { "show" })
    eq(code, 0, out)
    eq(out, "fetched=none\n")
    eq(log, "")
end)

test("a fetch command on a platform with no target names it and hints --local", function()
    local root, base = fetch_setup()
    local out, code, log = dev(
        root,
        base,
        { "show" },
        { DEV_HOST_KERNEL = "Windows", DEV_HOST_ARCH = "x86_64" }
    )
    eq(code, 1)
    ok(out:find("has no matrix entry for Windows x86_64", 1, true), out)
    ok(out:find("Pass `--local` to build it here.", 1, true), out)
    ok(not log:find("[--detach]", 1, true), log)
end)

test("a fetch command whose ci listing fails shows ci's error and exits 1", function()
    local root, base = fetch_setup()
    local out, code, log = dev(root, base, { "show" }, { CI_STUB_ALL = "fail" })
    eq(code, 1)
    eq(
        out,
        "The command `ci run --list --all` failed. The error was: error: job nix has unknown key single_flight. Pass `--local` to build it here.\n"
    )
    ok(not log:find("[--detach]", 1, true), log)

    -- Leave out the error clause when ci printed nothing
    out, code = dev(root, base, { "show" }, { CI_STUB_ALL = "silent" })
    eq(code, 1)
    eq(out, "The command `ci run --list --all` failed. Pass `--local` to build it here.\n")
end)

test("a fetch command fails and names the run when the job does not pass", function()
    local root, base = fetch_setup()
    local out, code = dev(root, base, { "show" }, { CI_STUB_STATUS = "failed" })
    eq(code, 1)
    ok(out:find("The ci run 123abc of job client did not pass.", 1, true), out)
end)

-- Start the job with a warning on standard error and read the run id from standard output
test("a fetch command reads the run id past a warning on standard error", function()
    local root, base = fetch_setup()
    local out, code, log = dev(root, base, { "show" }, { CI_STUB_WARN = "warning: ci is old" })
    eq(code, 0, out)
    ok(out:find("fetched=/", 1, true), out)
    ok(log:find("ci -C " .. root .. " [cp] [123abc:", 1, true), log)
end)

-- Fail the start and show the standard error in the refusal
test("a fetch command whose ci start fails shows what ci printed on standard error", function()
    local root, base = fetch_setup()
    local out, code = dev(
        root,
        base,
        { "show" },
        { CI_STUB_RC = "7", CI_STUB_WARN = "error: hub unreachable" }
    )
    eq(code, 1)
    ok(out:find("could not start on macos-vm-rust", 1, true), out)
    ok(out:find("error: hub unreachable", 1, true), out)
end)

local PATCH_COMMAND = table.concat({
    "#!/usr/bin/env bash",
    "# Format the tree.",
    "# patch client fmt.patch",
    'echo "ran-here"',
    "",
}, "\n")

local PATCH_LOG = table.concat({
    "ci -C %s [run] [client] [--tree] [local] [--detach] [--job] [client:macos-vm-rust]",
    "ci -C %s [ps] [-w]",
    "ci -C %s [ps] [--json]",
    "ci -C %s [cp] [123abc:client.2.macos-vm-rust/fmt.patch] [--force]",
    "",
}, "\n")

local PATCH_TEXT = table.concat({
    "--- a/a.txt",
    "+++ b/a.txt",
    "@@ -1 +1 @@",
    "-old",
    "+new",
    "",
}, "\n")

local function patch_setup(patch)
    local root, base = setup({ ["fmt.sh"] = PATCH_COMMAND })
    assert(fs.write(root .. "/a.txt", "old\n"))
    assert(fs.write(base .. "/patch", patch))
    return root, base, { CI_STUB_PATCH = base .. "/patch" }
end

test("a patch command run remote applies the pulled patch and never runs the script", function()
    local root, base, env = patch_setup(PATCH_TEXT)
    local expected = PATCH_LOG:format(root, root, root, root)
    for _, args in ipairs({ { "fmt" }, { "--remote", "fmt" } }) do
        assert(fs.write(root .. "/a.txt", "old\n"))
        local out, code, log = dev(root, base, args, env)
        eq(code, 0, out)
        ok(not out:find("ran-here", 1, true), out)
        eq(fs.read(root .. "/a.txt"), "new\n")
        eq(log, expected)
    end
end)

local function commit_all(root)
    for _, argv in ipairs({
        { "git", "-C", root, "init", "-q" },
        { "git", "-C", root, "add", "-A" },
        {
            "git",
            "-C",
            root,
            "-c",
            "user.name=t",
            "-c",
            "user.email=t@t",
            "commit",
            "-q",
            "-m",
            "x",
        },
    }) do
        assert(os.run(argv) == 0, table.concat(argv, " "))
    end
end

local ROLE = support.ROLE
local RUNNER, CODER = "runner", "coder"
local WORKSPACE_ROLES =
    { RUNNER, CODER, ROLE.PLANNER, ROLE.IMPLEMENTER, ROLE.REVIEWER, ROLE.VERIFIER }

test("a patch command is refused to a workspace role in the primary checkout before ci", function()
    -- Hold a primary checkout and the workspace folder its agents would use
    local root, base, env = patch_setup(PATCH_TEXT)
    commit_all(root)
    local folder = base .. "/wsroot/p/c"
    assert(fs.mkdir(folder, { parents = true }))
    env.DEV_WS_ROOT = base .. "/wsroot"

    -- Refuse each workspace role, remote or not, and name the workspace to use
    for _, role in ipairs(WORKSPACE_ROLES) do
        env.DEV_AGENT = `repo/{role}/c`
        for _, args in ipairs({ { "fmt" }, { "--remote", "fmt" } }) do
            local out, code, log = dev(root, base, args, env)
            eq(code, 2, out)
            ok(
                out:find(
                    `DEV_AGENT is the workspace role {role}, which never runs it in the primary checkout.`,
                    1,
                    true
                ),
                out
            )
            ok(out:find(`dev -C {folder} fmt`, 1, true), out)
            eq(log, "")
            eq(fs.read(root .. "/a.txt"), "old\n")
        end
    end
end)

test(
    "a refused patch command names WS when the agent has no card or its workspace is missing",
    function()
        -- Hold a primary checkout with no workspace folders
        local root, base, env = patch_setup(PATCH_TEXT)
        commit_all(root)
        env.DEV_WS_ROOT = base .. "/wsroot"

        -- Refuse an agent with no card and one whose card has no folder
        for _, agent in ipairs({ `repo/{RUNNER}`, `repo/{RUNNER}/missing` }) do
            env.DEV_AGENT = agent
            local out, code, log = dev(root, base, { "fmt" }, env)
            eq(code, 2, out)
            ok(out:find("dev -C WS fmt", 1, true), out)
            eq(log, "")
        end
    end
)

test(
    "a patch command still applies its patch for the lead and for no agent in the primary",
    function()
        -- Hold a primary checkout
        local root, base, env = patch_setup(PATCH_TEXT)
        commit_all(root)

        -- Apply the patch as the lead and with DEV_AGENT unset
        for _, agent in ipairs({ `repo/{ROLE.LEAD}/c`, "" }) do
            assert(fs.write(root .. "/a.txt", "old\n"))
            env.DEV_AGENT = agent
            local out, code = dev(root, base, { "--remote", "fmt" }, env)
            eq(code, 0, out)
            eq(fs.read(root .. "/a.txt"), "new\n")
        end
    end
)

test("a patch command still applies its patch to a workspace under a workspace role", function()
    -- Add a workspace of the primary checkout
    local root, base, env = patch_setup(PATCH_TEXT)
    commit_all(root)
    local workspace = base .. "/w"
    assert(os.run({ "git", "-C", root, "worktree", "add", "-q", workspace }) == 0, "worktree add")

    -- Apply the patch there as an implementer
    env.DEV_AGENT = `repo/{ROLE.IMPLEMENTER}/c`
    local out, code = dev(workspace, base, { "--remote", "fmt" }, env)
    eq(code, 0, out)
    eq(fs.read(workspace .. "/a.txt"), "new\n")
    eq(fs.read(root .. "/a.txt"), "old\n")
end)

local WORDS_COMMAND = table.concat({
    "#!/usr/bin/env bash",
    "# Move one crate.",
    "# patch client fmt.patch",
    "# passthrough",
    'echo "ran-here"',
    "",
}, "\n")

local function words_setup()
    local root, base = setup({ ["bump.sh"] = WORDS_COMMAND })
    assert(fs.write(root .. "/a.txt", "old\n"))
    assert(fs.write(base .. "/patch", PATCH_TEXT))
    return root, base, { CI_STUB_PATCH = base .. "/patch" }
end

test("a patch command hands the words after -- to the job and applies its patch", function()
    local root, base, env = words_setup()
    local out, code, log = dev(root, base, { "bump", "--", "-p", "serde" }, env)
    eq(code, 0, out)
    eq(fs.read(root .. "/a.txt"), "new\n")
    local expected = table.concat({
        "ci -C %s [run] [client] [--tree] [local] [--detach] [--job] [client:macos-vm-rust] [--] [-p] [serde]",
        "ci -C %s [ps] [-w]",
        "ci -C %s [ps] [--json]",
        "ci -C %s [cp] [123abc:client.2.macos-vm-rust/fmt.patch] [--force]",
        "",
    }, "\n")
    eq(log, expected:format(root, root, root, root))
end)

test("a patch command with no words starts the job with no -- and no log read", function()
    local root, base, env = words_setup()
    local out, code, log = dev(root, base, { "bump" }, env)
    eq(code, 0, out)
    eq(log, PATCH_LOG:format(root, root, root, root))
end)

test("a patch job that fails shows the tail of its log and leaves the files alone", function()
    local root, base, env = words_setup()
    local lines = {}
    for i = 1, 25 do
        lines[i] = "line " .. i
    end
    lines[26] = "error: package ID specification `nope` did not match any packages"
    lines[27] = ""
    env.CI_STUB_STATUS = "failed"
    env.CI_STUB_LOGS = table.concat(lines, "\n")
    local out, code, log = dev(root, base, { "bump", "--", "-p", "nope" }, env)
    eq(code, 1)
    ok(out:find("The ci run 123abc of job client did not pass.", 1, true), out)
    ok(out:find("did not match any packages", 1, true), out)
    ok(out:find("line 7\n", 1, true), out)
    ok(not out:find("line 6\n", 1, true), out)
    ok(log:find("ci -C " .. root .. " [logs] [123abc] [--job] [client]", 1, true), log)
    eq(fs.read(root .. "/a.txt"), "old\n")
end)

local CARGO_STUB = table.concat({
    "#!/usr/bin/env bash",
    'printf \'cargo [%s]\\n\' "$*" >>"$STUB_LOG"',
    'exit "${CARGO_STUB_RC:-0}"',
    "",
}, "\n")

local function lock_setup()
    local text = assert(fs.read(REPO .. "/.dev/commands/lock.luau"))
    local root, base = setup({ ["lock.luau"] = text })
    write_exec(base .. "/bin/cargo", CARGO_STUB)
    return root, base
end

test("dev lock run here runs cargo fetch with no words and cargo update with words", function()
    local root, base = lock_setup()
    local out, code, log = dev(root, base, { "--local", "lock" })
    eq(code, 0, out)
    eq(log, "cargo [fetch]\n")

    out, code, log = dev(root, base, { "--local", "lock", "--", "-p", "serde" })
    eq(code, 0, out)
    eq(log, "cargo [update -p serde]\n")
end)

test("dev lock run here ends with the exit code of a cargo update that fails", function()
    local root, base = lock_setup()
    local _, code, log = dev(root, base, { "--local", "lock", "--", "-p", "nope" }, {
        CARGO_STUB_RC = "101",
    })
    eq(code, 101)
    eq(log, "cargo [update -p nope]\n")
end)

local PATCH_TARGET_CONFIG =
    table.concat({ 'target = "plain-box"', 'rust_target = "rust-box"' }, "\n")

test("a patch command whose ci listing fails shows ci's error and exits 1", function()
    local root, base, env = patch_setup(PATCH_TEXT)
    env.CI_STUB_ALL = "fail"
    local out, code, log = dev(root, base, { "fmt" }, env)
    eq(code, 1)
    ok(out:find("The error was: error: job nix has unknown key single_flight.", 1, true), out)
    ok(not out:find("ran-here", 1, true), out)
    eq(log, "")
end)

test("a patch command in a Rust project runs on ci.rust_target", function()
    local root, base, env = patch_setup(PATCH_TEXT)
    assert(fs.write(root .. "/Cargo.toml", "[package]\n"))
    write_ci_config(base, PATCH_TARGET_CONFIG)
    env.CI_STUB_UNPINNED = "1"
    env.CI_STUB_TARGET = "rust-box"
    local out, code, log = dev(root, base, { "--remote", "fmt" }, env)
    eq(code, 0, out)
    ok(log:find("[--job] [client:rust-box]", 1, true), log)
    eq(fs.read(base .. "/log.target"), "rust-box\n")
end)

test("a patch command in any other project runs on ci.target", function()
    local root, base, env = patch_setup(PATCH_TEXT)
    write_ci_config(base, PATCH_TARGET_CONFIG)
    env.CI_STUB_UNPINNED = "1"
    env.CI_STUB_TARGET = "plain-box"
    local out, code, log = dev(root, base, { "--remote", "fmt" }, env)
    eq(code, 0, out)
    ok(log:find("[--job] [client:plain-box]", 1, true), log)
    eq(fs.read(base .. "/log.target"), "plain-box\n")
end)

test("a patch command keeps a CI_DEFAULT_TARGET the caller set", function()
    local root, base, env = patch_setup(PATCH_TEXT)
    assert(fs.write(root .. "/Cargo.toml", "[package]\n"))
    write_ci_config(base, PATCH_TARGET_CONFIG)
    env.CI_STUB_UNPINNED = "1"
    env.CI_STUB_TARGET = "mine"
    env.CI_DEFAULT_TARGET = "mine"
    local out, code, log = dev(root, base, { "--remote", "fmt" }, env)
    eq(code, 0, out)
    ok(log:find("[--job] [client:mine]", 1, true), log)
    eq(fs.read(base .. "/log.target"), "mine\n")
end)

test("a patch command keeps the target its job pins", function()
    local root, base, env = patch_setup(PATCH_TEXT)
    assert(fs.write(root .. "/Cargo.toml", "[package]\n"))
    write_ci_config(base, PATCH_TARGET_CONFIG)
    local out, code, log = dev(root, base, { "--remote", "fmt" }, env)
    eq(code, 0, out)
    ok(log:find("[--job] [client:macos-vm-rust]", 1, true), log)
end)

test("a patch command leaves every file untouched on an empty patch", function()
    local root, base, env = patch_setup("")
    local out, code = dev(root, base, { "fmt" }, env)
    eq(code, 0, out)
    ok(out:find("No file changed.", 1, true), out)
    eq(fs.read(root .. "/a.txt"), "old\n")
end)

test("a patch command that does not apply changes nothing and names the run and patch", function()
    -- Offer a patch whose second file no longer matches
    local first = table.concat({
        "--- a/b.txt",
        "+++ b/b.txt",
        "@@ -1 +1 @@",
        "-old",
        "+new",
        "",
    }, "\n")
    local root, base, env = patch_setup(first .. PATCH_TEXT)
    assert(fs.write(root .. "/b.txt", "old\n"))
    assert(fs.write(root .. "/a.txt", "other\n"))

    -- Refuse the patch and name the run
    local out, code = dev(root, base, { "fmt" }, env)
    eq(code, 1)
    ok(out:find("ci run 123abc does not apply", 1, true), out)
    ok(out:find("fmt.patch", 1, true), out)

    -- Leave both files as they were
    eq(fs.read(root .. "/a.txt"), "other\n")
    eq(fs.read(root .. "/b.txt"), "old\n")
end)

test("a patch command on a ci job or in a box runs here with no ci call", function()
    -- Mark a box beside the project
    local root, base, env = patch_setup(PATCH_TEXT)
    assert(fs.write(base .. "/box", "name=x\n"))
    local marker = { DEV_BOX_MARKER = base .. "/box" }

    -- Run here on a ci job and in a box without calling ci
    for _, extra in ipairs({ { CI = "true" }, marker }) do
        extra.CI_STUB_PATCH = env.CI_STUB_PATCH
        local out, code, log = dev(root, base, { "fmt" }, extra)
        eq(code, 0, out)
        eq(out, "ran-here\n")
        eq(log, "")
    end
end)

test("a patch command shows its help under --remote and applies nothing", function()
    local root, base, env = patch_setup(PATCH_TEXT)
    local out, code, log = dev(root, base, { "--remote", "fmt", "-h" }, env)
    eq(code, 0, out)
    ok(out:find("Format the tree.", 1, true), out)
    eq(log, "")
    eq(fs.read(root .. "/a.txt"), "old\n")
end)

test("a patch command under --local or default local runs here with no ci call", function()
    -- Run here under the local flag and the variable
    local root, base, env = patch_setup(PATCH_TEXT)
    local runs = {
        { args = { "--local", "fmt" }, env = env },
        { args = { "fmt" }, env = { DEV_REMOTE = "0", CI_STUB_PATCH = env.CI_STUB_PATCH } },
    }
    for _, case in ipairs(runs) do
        local out, code, log = dev(root, base, case.args, case.env)
        eq(code, 0, out)
        eq(out, "ran-here\n")
        eq(log, "")
    end

    -- Run here under the local default
    write_config(base, 'default = "local"')
    local out, code, log = dev(root, base, { "fmt" }, env)
    eq(code, 0, out)
    eq(out, "ran-here\n")
    eq(log, "")
    eq(fs.read(root .. "/a.txt"), "old\n")
end)

test("--remote ci run label keeps a caller's DEV_AGENT", function()
    local root, base = setup()
    local _, code = dev(
        root,
        base,
        { "--remote", "test" },
        { DEV_AGENT = "dotfiles/implementer/x/1", DEV_CI_COMMAND = "land" }
    )
    eq(code, 0)
    eq(fs.read(base .. "/log.agent"), "dotfiles/implementer/x/1\n")
end)

test("--remote passes --by with the caller's DEV_AGENT to ci run", function()
    local root, base = setup()
    local _, code, log = dev(
        root,
        base,
        { "--remote", "test" },
        { DEV_AGENT = "dotfiles/implementer/x/1", DEV_CI_COMMAND = "land" }
    )
    eq(code, 0)
    ok(log:find("[--job] [test] [--by] [dotfiles/implementer/x/1]", 1, true), log)
end)

test("--remote passes no --by without a DEV_AGENT", function()
    local root, base = setup()
    local _, code, log = dev(root, base, { "--remote", "test" })
    eq(code, 0)
    ok(log:find("[--job] [test]", 1, true), log)
    ok(not log:find("--by", 1, true), log)
end)

test("--remote passes no --by for a check run under a DEV_AGENT", function()
    local remote = require("@dev/remote")
    local root, base = setup()
    local _, code, log = dev(root, base, { "--remote", "test" }, {
        DEV_AGENT = "dotfiles/implementer/x/1",
        DEV_CI_COMMAND = remote.Command.CHECK,
        DEV_CI_CARD = "d9f0e004",
    })
    eq(code, 0)
    ok(log:find("[--job] [test]", 1, true), log)
    ok(not log:find("--by", 1, true), log)
    ok(fs.read(base .. "/log.agent"):find("/check/d9f0e004", 1, true))
end)

test("--remote hands over the words after the command with or without a dash", function()
    -- Hand over words given without a dash
    local root, base = setup()
    local _, code, log = dev(root, base, { "--remote", "test", "a", "b" })
    eq(code, 0)
    ok(log:find("[--job] [test] [--] [a] [b]", 1, true), log)

    -- Hand over words given after a dash
    _, code, log = dev(root, base, { "--remote", "test", "--", "a", "b" })
    eq(code, 0)
    ok(log:find("[--job] [test] [--] [a] [b]", 1, true), log)

    -- Refuse words given on both sides of the dash
    local out
    out, code, log = dev(root, base, { "--remote", "test", "a", "--", "b" })
    eq(code, 2)
    ok(out:find("takes arguments on one side of --", 1, true), out)
    eq(log, "")
end)

test("a signal during the ci run names the signal and the run id", function()
    -- Stop dev with each signal the harness may send while ci is watching
    local root, base = setup()
    for _, case in ipairs({ { "HUP", 129 }, { "INT", 130 }, { "TERM", 143 } }) do
        local signal, status = case[1], case[2]
        local out, code = dev(root, base, { "--remote", "test" }, { CI_STUB_KILL = signal })
        eq(code, status, signal)
        eq(
            out,
            `Dev stopped on SIG{signal} before ci reported a result. `
                .. "The ci run 9f2c10 may still be going. Watch it with `ci ps 9f2c10 -w`.\n"
        )
    end
end)

test("a signal during the ci run names the newest run of several", function()
    -- List the newer run first and an older one after it
    local root, base = setup()
    local out, code = dev(
        root,
        base,
        { "--remote", "test" },
        { CI_STUB_KILL = "TERM", CI_STUB_PS = "many" }
    )
    eq(code, 143)
    ok(out:find("The ci run 9f2c10 may still be going.", 1, true), out)
end)

test("a signal during the ci run says so when no listed run is from this start", function()
    -- Stop dev with no run by the caller, an old run by the caller, or an unusable listing
    local root, base = setup()
    for _, mode in ipairs({ "none", "stale", "fail", "junk" }) do
        local out, code = dev(
            root,
            base,
            { "--remote", "test" },
            { CI_STUB_KILL = "TERM", CI_STUB_PS = mode }
        )
        eq(code, 143, mode)
        eq(
            out,
            "Dev stopped on SIGTERM before ci reported a result. "
                .. "No ci run by p/remote is listed from this start, so there is no run id.\n",
            mode
        )
    end
end)

test("a signal during the ci run names the run of the caller's DEV_AGENT", function()
    -- Look the run up under DEV_AGENT, which ci records as the creator
    local root, base = setup()
    local agent = "dev/implementer/e97e5e37"
    local out, code = dev(
        root,
        base,
        { "--remote", "test" },
        { CI_STUB_KILL = "TERM", DEV_AGENT = agent, CI_STUB_BY = agent }
    )
    eq(code, 143)
    ok(out:find("The ci run 9f2c10 may still be going.", 1, true), out)
end)

test("a signal during a custom remote helper exits quietly with the signal's status", function()
    -- Stop dev from inside a helper that runs its own command
    local helper = table.concat({
        'local os = require("@dev/os")',
        "return function()",
        '    return os.run({ "sh", "-c", "kill -TERM $PPID; exec sleep 30" })',
        "end",
        "",
    }, "\n")
    local root, base = setup({ ["helpers/remote.luau"] = helper })
    local out, code = dev(root, base, { "--remote", "test" })
    eq(code, 143)
    eq(out, "")
end)

local function lines_of(path: string): { string }
    local lines = {}
    for line in (fs.read(path) or ""):gmatch("[^\n]+") do
        lines[#lines + 1] = line
    end
    return lines
end

test("dev lists jobs with one ci form for a remote run and for a fetch command", function()
    -- List jobs with --list for a remote run
    local root, base = setup()
    local out, code = dev(root, base, { "--remote", "test" })
    eq(code, 0, out)
    eq(lines_of(base .. "/log.list"), { "run --list --json" })

    -- List every pipeline for a fetch command the same way
    root, base = fetch_setup()
    out, code = dev(root, base, { "show" })
    eq(code, 0, out)
    eq(lines_of(base .. "/log.list"), { "run --list --all --json" })
end)

test("dev asks for the job list once for the default and once for the runner", function()
    -- Make two listing calls in one run, one for the default and one for the runner
    local root, base = setup()
    local out, code = dev(root, base, { "test" })
    eq(code, 0, out)
    eq(lines_of(base .. "/log.list"), { "run --list --json", "run --list --json" })
end)

test("dev speaks the protocol 150 forms with no protocol read", function()
    -- Run a job on the local tree and name no protocol
    local root, base = setup()
    write_exec(base .. "/bin/ssh", "#!/bin/sh\nexit 0\n")
    local out, code, log = dev(root, base, { "--remote", "test" })
    eq(code, 0, out)
    eq(log, "ci -C " .. root .. " [run] [--tree] [local] [--follow] [--job] [test] [--]\n")
    eq(fs.read(base .. "/log.unknown"), nil)

    -- Call the machine group of a box
    out, code = dev(root, base, { "machine", "ls" })
    eq(code, 0, out)
    eq(lines_of(base .. "/log.forms"), { "machine ls --json" })
    eq(fs.read(base .. "/log.unknown"), nil)

    -- List the hosts of dev connect through host ls
    out, code = dev(root, base, { "connect", "vm1" })
    eq(code, 0, out)
    eq(lines_of(base .. "/log.forms"), { "machine ls --json", "host ls --json" })
    eq(fs.read(base .. "/log.unknown"), nil)
end)

test("dev passes every ci time flag a duration with a unit for the run timeout", function()
    -- Turn a bare number into seconds and leave a duration with a unit alone
    local root, base = setup()
    local cases = { ["3600"] = "3600s", ["4h"] = "4h", ["90m"] = "90m" }
    for given, sent in pairs(cases) do
        local out, code, log = dev(root, base, { "--remote", "--job-timeout", given, "test" })
        eq(code, 0, out)
        ok(log:find(`[--job] [test] [--timeout] [{sent}] [--]`, 1, true), log)
    end
end)

local CHECKED = table.concat({
    'local c = require("@dev/command")',
    'local os = require("@dev/os")',
    "local function noop() end",
    "return c({",
    '    summary = "Check it.",',
    "    checks = {",
    '        { word = "fmt", category = "tools", judges = "files", globs = { "*.rs" }, run = noop },',
    '        { word = "style", category = "tools", judges = "files", globs = { "*.rs" }, run = noop },',
    '        { word = "audit", category = "history", judges = "change", here = true, run = noop },',
    '        { word = "build", category = "clippy", judges = "tree", heavy = true, run = noop },',
    "    },",
    '    args = { { name = "paths", list = true } },',
    "    flags = {",
    '        { name = "only", kind = "string", repeatable = true },',
    '        { name = "skip", kind = "string", repeatable = true },',
    "    },",
    "    run = function(opts)",
    '        print("ran:" .. table.concat(opts.only or {}, ","))',
    '        return tonumber(os.getenv("CHECK_CODE") or "0")',
    "    end,",
    "})",
    "",
}, "\n")

local AGENT = "dev/implementer/e97e5e37"

local function checked_setup(): (string, string)
    -- Replace the test command with one that holds a check table
    return setup({ ["test.luau"] = CHECKED })
end

test("a light selection runs here under an agent name", function()
    -- Run the light category under an agent, which refuses a plain local run
    local root, base = checked_setup()
    local out, code, log = dev(root, base, { "test", "--only", "tools" }, { DEV_AGENT = AGENT })
    eq(code, 0, out)
    ok(out:find("ran:tools\n", 1, true), out)
    eq(log, "")
    eq(fs.read(base .. "/log.list"), nil)

    -- Keep a selection of the caller-bound check here as well
    out, code, log = dev(root, base, { "test", "--only", "audit" }, { DEV_AGENT = AGENT })
    eq(code, 0, out)
    ok(out:find("ran:audit\n", 1, true), out)
    eq(log, "")

    -- Run words that name no check here too, for the command to refuse itself
    out, code, log = dev(root, base, { "test", "--only", "nope", "FOO=1" }, { DEV_AGENT = AGENT })
    eq(code, 0, out)
    ok(out:find("ran:nope\n", 1, true), out)
    eq(log, "")
end)

test("a light selection with a path starts no ci call and no tool", function()
    -- Name a file under an agent name, which leaves the heavy and change checks out
    local root, base = checked_setup()
    assert(fs.write(root .. "/a.rs", "x\n"))
    local out, code, log = dev(root, base, { "test", "a.rs" }, { DEV_AGENT = AGENT })
    eq(code, 0, out)

    -- Expect the command to run here as typed, with the files checks placed here and no ci call
    ok(out:find("ran:\n", 1, true), out)
    ok(out:find("Ran here: fmt, style. Ran on ci: none. Left out: audit, build.\n", 1, true), out)
    eq(log, "")
    eq(fs.read(base .. "/log.list"), nil)
end)

test("a KEY=value word does not hide the heavy check from the job", function()
    -- Run the full table with a variable word under an agent name
    local root, base = checked_setup()
    local out, code, log = dev(root, base, { "test", "FOO=1" }, { DEV_AGENT = AGENT })
    eq(code, 0, out)

    -- Keep the heavy check off this host and hand it to the job
    ok(out:find("ran:fmt,style,audit\n", 1, true), out)
    ok(log:find("[--] [--only] [build]\n", 1, true), log)
end)

test("a caller bound check with a missing tool is left out of the job", function()
    -- Make the audit check need a tool the host lacks
    local source = CHECKED:gsub("here = true, run = noop }", function(): string
        return 'here = true, run = noop, needs = { { binary = "no-such-tool-zz", hint = "Get it." } } }'
    end)
    local root, base = setup({ ["test.luau"] = source })
    local out, code, log = dev(
        root,
        base,
        { "test", "--only", "audit", "--only", "build" },
        { DEV_AGENT = AGENT }
    )
    eq(code, 0, out)

    -- Hand the job the heavy check alone, with nothing run here
    ok(log:find("[--] [--only] [build]\n", 1, true), log)
    ok(not log:find("audit", 1, true), log)
    ok(out:find("The audit check is skipped.", 1, true), out)
end)

test("the last line says so when ci starts no run", function()
    -- Refuse the job at ci
    local root, base = checked_setup()
    local env = { DEV_AGENT = AGENT, CI_STUB_RC = "1", CI_STUB_PS = "none" }
    local out, code = dev(root, base, { "test", "--only", "build" }, env)
    eq(code, 1, out)
    ok(out:find("Ran on ci: none, since no ci run started. Left to ci: build.", 1, true), out)
end)

test("a light check whose tool is missing goes to the ci job", function()
    -- Add a light check that needs a tool the host lacks
    local gap = table.concat({
        '        { word = "gap", category = "tools", run = noop,',
        '          needs = { { binary = "no-such-tool-zz", hint = "Install it." } } },',
        '        { word = "build"',
    }, "\n")
    local source = CHECKED:gsub('        { word = "build"', function(): string
        return gap
    end)
    local root, base = setup({ ["test.luau"] = source })
    local out, code, log = dev(root, base, { "test", "--only", "tools" }, { DEV_AGENT = AGENT })
    eq(code, 0, out)

    -- Say where the check goes and hand the job that check alone
    ok(out:find("The gap check goes to ci.", 1, true), out)
    ok(log:find("[--] [--only] [gap]\n", 1, true), log)
    ok(out:find("Ran here: fmt, style. Ran on ci", 1, true), out)
end)

test("a full run starts no ci job when a light check fails", function()
    -- Fail the checks that run here
    local root, base = checked_setup()
    local env = { DEV_AGENT = AGENT, CHECK_CODE = "1" }
    local out, code, log = dev(root, base, { "test" }, env)

    -- Exit with their code and start no job
    eq(code, 1, out)
    ok(out:find("ran:fmt,style,audit\n", 1, true), out)
    ok(out:find("Ran on ci: none, since a check here failed.", 1, true), out)
    eq(log, "")
end)

test("the ci job runs only the heavy checks", function()
    -- Pass the checks that run here, then start the job
    local root, base = checked_setup()
    local out, code, log = dev(root, base, { "test" }, { DEV_AGENT = AGENT })
    eq(code, 0, out)
    ok(out:find("ran:fmt,style,audit\n", 1, true), out)

    -- Hand the job the heavy check alone
    ok(log:find("[--job] [test]", 1, true), log)
    ok(log:find("[--] [--only] [build]\n", 1, true), log)
end)

test("a caller bound check runs here even under remote", function()
    -- Send the rest to ci under the flag, and keep the bound check here
    local root, base = checked_setup()
    local out, code, log = dev(root, base, { "--remote", "test" })
    eq(code, 0, out)
    ok(out:find("ran:audit\n", 1, true), out)
    ok(log:find("[--] [--only] [fmt] [--only] [style] [--only] [build]\n", 1, true), log)
    ok(not log:find("audit", 1, true), log)

    -- Start no job when the selection holds nothing else
    out, code, log = dev(root, base, { "--remote", "test", "--only", "audit" })
    eq(code, 0, out)
    ok(out:find("ran:audit\n", 1, true), out)
    eq(log, "")
end)

test("the last line names what ran here what ran on ci and what was left out", function()
    -- Leave one light check out of a full run and find the ci run by the agent
    local root, base = checked_setup()
    local env = { DEV_AGENT = AGENT, CI_STUB_BY = AGENT }
    local out, code = dev(root, base, { "test", "--skip", "style" }, env)
    eq(code, 0, out)
    local want = "Ran here: fmt, audit. Ran on ci (run 9f2c10): build. " .. "Left out: style.\n"
    ok(out:find(want, 1, true), out)

    -- Name no job when the whole selection stays here
    out = dev(root, base, { "test", "--only", "tools" }, env)
    ok(out:find("Ran here: fmt, style. Ran on ci: none. Left out: audit, build.\n", 1, true), out)
end)

test("the ci job of a split run uses every job the verb maps to", function()
    -- Map the verb to two jobs
    local root, base = checked_setup()
    assert(fs.write(root .. "/.dev/config.toml", '[remote.jobs]\ntest = ["test", "widget-save"]\n'))
    local out, code, log = dev(root, base, { "test" }, { DEV_AGENT = AGENT })
    eq(code, 0, out)

    -- Hand each job the heavy check alone
    ok(log:find("[--job] [test] [--job] [widget-save] ", 1, true), log)
    ok(log:find("[--] [--only] [build]\n", 1, true), log)
end)

test("an explicit remote sends a light selection to ci", function()
    -- Send the light category to ci whatever the agent refusal says
    local root, base = checked_setup()
    local out, code, log = dev(root, base, { "--remote", "test", "--only", "tools" }, {
        DEV_AGENT = AGENT,
    })
    eq(code, 0, out)
    ok(not out:find("ran:", 1, true), out)
    ok(log:find("[--] [--only] [tools]\n", 1, true), log)
end)

test("--local still refuses a heavy selection under an agent name", function()
    -- Refuse the full table, which holds a heavy check, and run nothing
    local root, base = checked_setup()
    local out, code, log = dev(root, base, { "--local", "test" }, { DEV_AGENT = AGENT })
    eq(code, 2)
    ok(out:find("DEV_AGENT is set.", 1, true), out)
    ok(not out:find("ran:", 1, true), out)
    eq(log, "")
end)

local function rev_setup(): (string, string)
    -- Make the build check a heavy files check and declare the revision flag
    local source = CHECKED:gsub(
        '{ word = "build", category = "clippy", judges = "tree", heavy',
        function()
            return '{ word = "build", category = "clippy", judges = "files", '
                .. 'globs = { "*.rs" }, heavy'
        end
    )
    source = source:gsub('{ name = "skip", kind = "string", repeatable = true },', function()
        return '{ name = "skip", kind = "string", repeatable = true },\n'
            .. '        { name = "rev", kind = "string" },'
    end)
    local root, base = setup({ ["test.luau"] = source })

    -- Commit one file to leave the revision touching that file alone
    assert(fs.write(root .. "/a.rs", "x\n"))
    support.git(root, "init", "-q", "-b", "master")
    support.git(root, "add", "a.rs")
    support.git(root, "commit", "-q", "-m", "base")
    return root, base
end

test("a heavy selection under rev sends the touched paths to ci", function()
    -- Run the whole table over the committed file under an agent name
    local root, base = rev_setup()
    local out, code, log = dev(root, base, { "test", "--rev", "HEAD" }, { DEV_AGENT = AGENT })
    eq(code, 0, out)

    -- Keep the change check and the light checks here, with the revision
    ok(out:find("ran:fmt,style,audit\n", 1, true), out)

    -- Hand the job the heavy check and the touched path, with no revision
    ok(log:find("[--] [--only] [build] [a.rs]\n", 1, true), log)
    ok(not log:find("--rev", 1, true), log)
end)

test("a heavy selection under rev exits 2 when a touched file differs from the revision", function()
    -- Change the committed file in the working tree, which ci would read in place of the revision
    local root, base = rev_setup()
    assert(fs.write(root .. "/a.rs", "y\n"))
    local out, code, log = dev(root, base, { "test", "--rev", "HEAD" }, { DEV_AGENT = AGENT })

    -- Refuse before anything runs here or on ci, and name the file
    eq(code, 2, out)
    ok(out:find("The file a.rs differs between HEAD and the working tree", 1, true), out)
    ok(not out:find("ran:", 1, true), out)
    eq(log, "")
end)

test("a heavy selection under rev starts no ci job for a revision that only deletes", function()
    -- Commit the removal of the only file
    local root, base = rev_setup()
    support.git(root, "rm", "-q", "a.rs")
    support.git(root, "commit", "-q", "-m", "remove")
    local out, code, log = dev(root, base, { "test", "--rev", "HEAD" }, { DEV_AGENT = AGENT })

    -- Expect the note, a clean exit and no job
    eq(code, 0, out)
    ok(out:find("The revision leaves no file for ci.", 1, true), out)
    eq(log, "")
end)

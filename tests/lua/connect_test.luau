--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local fs = require("@dev/fs")
local support = require("./support")

local LISTING =
    [[{"ok":true,"boxes":[{"name":"b1","state":"running","target":"linux-dev","machine":"example-box","shape":"medium","projects":[],"tailnet_name":"b1"}]}]]

local CONNECTABLES =
    [[{"protocol":1,"things":[{"name":"b1","machine":"example-box","kind":"box","address":"10.0.0.1","user":"dev","state":"running"},{"name":"s1","machine":"example-box","kind":"session","address":"10.0.0.2","user":"dev","state":"running"},{"name":"vm1","machine":"example-box","kind":"host","address":"10.0.0.9","user":"dev","state":"running"},{"name":"-oProxyCommand=x","machine":"m","kind":"host","address":"a","user":"u","state":"running"}],"notes":["example-box is slow"]}]]

local HOST_LS =
    [[{"machines":[],"connectables":[{"name":"vm1","machine":"example-box","kind":"incus","address":"10.0.0.9","user":"dev","state":"running"},{"name":"-oProxyCommand=x","machine":"m","kind":"bare","address":"a","user":"u","state":"running"}],"connectable_notes":["example-box could not be read"]}]]

local function executable(path, body)
    assert(fs.write(path, body))
    assert(os.run({ "chmod", "755", path }) == 0, "chmod failed")
end

local function sandbox()
    -- Write the box listing and the connectables ci answers with
    local root = support.sandbox({}, {})
    assert(fs.write(root .. "/ls.json", LISTING))
    assert(fs.write(root .. "/ssh.ls.json", CONNECTABLES))
    assert(fs.write(root .. "/host.ls.json", HOST_LS))

    -- Stand in for ci with a script that logs its call and answers from those files
    executable(
        root .. "/bin/ci",
        table.concat({
            "#!/bin/sh",
            [[if [ "$*" = "--json --version" ]; then printf '{"protocol":%s}\n' "${CI_PROTOCOL:-147}"; exit 0; fi]],
            'echo "ci $*" >> "' .. root .. '/calls"',
            'if [ "$1" = host ] && [ "$2" = ls ]; then',
            '  [ ! -f "' .. root .. '/host.ls.err" ] || cat "' .. root .. '/host.ls.err" >&2',
            '  cat "' .. root .. '/host.ls.json"',
            '  exit "$(cat "' .. root .. '/host.ls.rc" 2>/dev/null || echo 0)"',
            "fi",
            'if [ "$1" = ssh ] && [ "$2" = config ]; then',
            '  [ ! -f "' .. root .. '/ssh.config.err" ] || cat "' .. root .. '/ssh.config.err" >&2',
            '  exit "$(cat "' .. root .. '/ssh.config.rc" 2>/dev/null || echo 0)"',
            "fi",
            'if [ "$1" = ssh ] && [ "$2" = ls ]; then',
            '  [ ! -f "' .. root .. '/ssh.ls.err" ] || cat "' .. root .. '/ssh.ls.err" >&2',
            '  cat "' .. root .. '/ssh.ls.json"',
            '  exit "$(cat "' .. root .. '/ssh.ls.rc" 2>/dev/null || echo 0)"',
            "fi",
            'cat "' .. root .. '/ls.json"',
            "",
        }, "\n")
    )

    -- Stand in for ssh with a script that logs its call
    executable(
        root .. "/bin/ssh",
        table.concat({
            "#!/bin/sh",
            'echo "ssh $*" >> "' .. root .. '/calls"',
            "",
        }, "\n")
    )
    return root
end

local function env(extra)
    -- Set the defaults of a session
    local set = {
        USER = "tester",
        NO_COLOR = "1",
        FAKE_DEV = "1",
    }

    -- Overlay the caller's values
    for name, value in pairs(extra or {}) do
        set[name] = value
    end

    -- Hand back the options
    return { env = set }
end

local function calls(root)
    return fs.read(root .. "/calls") or ""
end

test("a named connectable writes the config, lists and execs ssh ci-NAME", function()
    -- Connect to a connectable by name
    local root = sandbox()
    local out, code = support.dev(root, { "connect", "vm1" }, env())
    eq(code, 0)

    -- Write the config, list and exec ssh
    eq(calls(root), "ci box ls --json\nci ssh config\nci ssh ls --json\nssh ci-vm1\n")

    -- Relay ci's note and skip the invalid name
    ok(out:find("Ci said: example-box is slow", 1, true), out)
    ok(out:find("Skipping a connectable with an invalid name.", 1, true), out)

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("dev connect is a short form of dev machine connect", function()
    -- Connect to a box by name through each spelling
    local short = sandbox()
    local short_out, short_code = support.dev(short, { "connect", "b1", "--ssh" }, env())
    local long = sandbox()
    local long_out, long_code = support.dev(long, { "machine", "connect", "b1", "--ssh" }, env())

    -- Expect the same output, exit code and ci calls
    eq(short_code, 0)
    eq(long_code, short_code)
    eq(long_out, short_out)
    eq(calls(long), calls(short))

    -- Expect the short form's help to name the leaf it stands for
    local help = support.dev(short, { "connect", "--help" }, env())
    ok(help:find("^dev connect %(short for dev machine connect%)\n"), help)

    -- Remove the projects
    fs.remove(short, { recursive = true })
    fs.remove(long, { recursive = true })
end)

test("a named box never asks ci ssh config", function()
    -- Connect to a box by name
    local root = sandbox()
    local _, code = support.dev(root, { "connect", "b1", "--ssh" }, env())
    eq(code, 0)

    -- Skip the ssh config call
    eq(calls(root), "ci box ls --json\nci ssh b1 -- tmux new -A -s b1 -c /srv/projects\n")

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("a connectable named ci-NAME execs ssh with that name as its own alias", function()
    -- Offer one connectable that already starts with ci-
    local root = sandbox()
    assert(
        fs.write(
            root .. "/ssh.ls.json",
            [[{"protocol":1,"things":[{"name":"ci-session-x","machine":"example-box","kind":"host","address":"10.0.0.9","user":"dev","state":"running"}],"notes":[]}]]
        )
    )

    -- Connect to it by name
    local _, code = support.dev(root, { "connect", "ci-session-x" }, env())
    eq(code, 0)

    -- Exec ssh with the name as its own alias
    eq(calls(root), "ci box ls --json\nci ssh config\nci ssh ls --json\nssh ci-session-x\n")

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

local SHADOWED =
    [[{"protocol":1,"things":[{"name":"foo","machine":"m","kind":"host","address":"10.0.0.1","user":"dev","state":"running"},{"name":"ci-foo","machine":"m","kind":"host","address":"10.0.0.2","user":"dev","state":"running"}],"notes":[]}]]

test("a connectable whose alias names another is skipped by name", function()
    -- Offer two connectables whose aliases clash
    local root = sandbox()
    assert(fs.write(root .. "/ssh.ls.json", SHADOWED))

    -- Connect to the one that loses its alias
    local out, code = support.dev(root, { "connect", "foo" }, env())
    eq(code, 3)

    -- Say once why it was skipped
    local note = "Skipping foo, because its alias ci-foo is the name of another connectable."
    local first, last = out:find(note, 1, true)
    ok(first, out)
    eq(out:find(note, last + 1, true), nil)

    -- Exec no ssh
    eq(calls(root):find("ssh ci-", 1, true), nil)

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("a connectable whose alias names another leaves the other one connecting", function()
    -- Offer two connectables whose aliases clash
    local root = sandbox()
    assert(fs.write(root .. "/ssh.ls.json", SHADOWED))

    -- Connect to the one that keeps its name
    local _, code = support.dev(root, { "connect", "ci-foo" }, env())
    eq(code, 0)

    -- Exec ssh for it
    eq(calls(root), "ci box ls --json\nci ssh config\nci ssh ls --json\nssh ci-foo\n")

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("a connectable whose alias names another is not offered by the picker", function()
    -- Offer two connectables whose aliases clash
    local root = sandbox()
    assert(fs.write(root .. "/ssh.ls.json", SHADOWED))

    -- Open the picker
    local out, code = support.dev(
        root,
        { "connect", "--ssh" },
        env({ FAKE_TTY = "1", FAKE_PICK = "b1", PICK_LOG = root .. "/picks" })
    )
    eq(code, 0)
    ok(out:find("Skipping foo, because its alias ci-foo", 1, true), out)

    -- Offer the one that keeps its name and not the other
    local picks = fs.read(root .. "/picks") or ""
    eq(picks:find("\nfoo\t", 1, true), nil)
    ok(picks:find("\nci-foo\t", 1, true), picks)

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("a name that is neither a box nor a connectable exits 3", function()
    -- Connect to a name nothing has
    local root = sandbox()
    local out, code = support.dev(root, { "connect", "nope" }, env())

    -- Say no box has the name and exec no ssh
    eq(code, 3)
    ok(out:find("No box is named nope.", 1, true), out)
    eq(calls(root):find("ssh ci-", 1, true), nil)

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("a ci without ssh config lists boxes only, with one note", function()
    -- Make ci refuse ssh config
    local root = sandbox()
    assert(fs.write(root .. "/ssh.config.rc", "2\n"))

    -- Open the picker
    local out, code =
        support.dev(root, { "connect", "--ssh" }, env({ FAKE_TTY = "1", FAKE_PICK = "b1" }))
    eq(code, 0)

    -- Say once that only boxes are listed
    local note = "This ci has no ssh command, so only the boxes are listed."
    local _, count = out:gsub(note, "")
    eq(count, 1)

    -- Attach the box without asking ssh ls
    eq(
        calls(root),
        "ci box ls --json\nci ssh config\nci ssh b1 -- tmux new -A -s b1 -c /srv/projects\n"
    )

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("an older ci that reads config as a box name lists boxes only", function()
    -- Make ci read config as a box name
    local root = sandbox()
    assert(fs.write(root .. "/ssh.config.err", "error: no box config\n"))
    assert(fs.write(root .. "/ssh.config.rc", "1\n"))

    -- Open the picker
    local out, code =
        support.dev(root, { "connect", "--ssh" }, env({ FAKE_TTY = "1", FAKE_PICK = "b1" }))
    eq(code, 0)

    -- Say once that only boxes are listed and hide ci's error
    local note = "This ci has no ssh command, so only the boxes are listed."
    local _, count = out:gsub(note, "")
    eq(count, 1)
    eq(out:find("no box config", 1, true), nil)

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("a ci with ssh config but no ssh ls lists boxes only, with one note", function()
    -- Make ci refuse ssh ls
    local root = sandbox()
    assert(fs.write(root .. "/ssh.ls.rc", "2\n"))

    -- Open the picker
    local out, code =
        support.dev(root, { "connect", "--ssh" }, env({ FAKE_TTY = "1", FAKE_PICK = "b1" }))
    eq(code, 0)

    -- Say once that only boxes are listed
    local _, count = out:gsub("This ci has no ssh command, so only the boxes are listed.", "")
    eq(count, 1)

    -- Attach the box after asking both ssh calls
    eq(
        calls(root),
        "ci box ls --json\nci ssh config\nci ssh ls --json\nci ssh b1 -- tmux new -A -s b1 -c /srv/projects\n"
    )

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("a failing ci ssh ls still lets the picker attach a box", function()
    -- Make ci fail ssh ls with a message
    local root = sandbox()
    assert(fs.write(root .. "/ssh.ls.err", "hub down\n"))
    assert(fs.write(root .. "/ssh.ls.rc", "1\n"))

    -- Open the picker
    local out, code =
        support.dev(root, { "connect", "--ssh" }, env({ FAKE_TTY = "1", FAKE_PICK = "b1" }))
    eq(code, 0)

    -- Relay the message and attach the box
    ok(out:find("Ci said: hub down", 1, true), out)
    ok(calls(root):find("ci ssh b1", 1, true), calls(root))

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("another ci ssh ls failure prints ci's standard error and keeps its code", function()
    -- Make ci fail ssh ls with code 7
    local root = sandbox()
    assert(fs.write(root .. "/ssh.ls.err", "hub down\n"))
    assert(fs.write(root .. "/ssh.ls.rc", "7\n"))

    -- Connect to a connectable
    local out, code = support.dev(root, { "connect", "vm1" }, env())

    -- Keep ci's code, relay its message and exec no ssh
    eq(code, 7)
    ok(out:find("Ci said: hub down", 1, true), out)
    eq(calls(root):find("ssh ci-", 1, true), nil)

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("a failing ci ssh config prints its standard error and never asks ci ssh ls", function()
    -- Make ci fail ssh config with code 7
    local root = sandbox()
    assert(fs.write(root .. "/ssh.config.err", "hub down\n"))
    assert(fs.write(root .. "/ssh.config.rc", "7\n"))

    -- Connect to a connectable
    local out, code = support.dev(root, { "connect", "vm1" }, env())

    -- Keep ci's code, relay its message and stop before ssh ls
    eq(code, 7)
    ok(out:find("Ci said: hub down", 1, true), out)
    eq(calls(root), "ci box ls --json\nci ssh config\n")

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("a successful ci ssh ls parses its document and shows a note on standard error", function()
    -- Make ci note a refresh on standard error while succeeding
    local root = sandbox()
    assert(fs.write(root .. "/ssh.ls.err", "ci: refreshing the session list\n"))

    -- Connect to a connectable
    local out, code = support.dev(root, { "connect", "vm1" }, env())
    eq(code, 0)
    eq(calls(root), "ci box ls --json\nci ssh config\nci ssh ls --json\nssh ci-vm1\n")

    -- Show ci's note and the standard error
    ok(out:find("Ci said: example-box is slow", 1, true), out)
    ok(out:find("ci: refreshing the session list", 1, true), out)

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("a successful ci ssh config shows its warning on standard error", function()
    -- Make ci warn on standard error while succeeding
    local root = sandbox()
    assert(fs.write(root .. "/ssh.config.err", "warning: stale host key\n"))

    -- Connect to a connectable
    local out, code = support.dev(root, { "connect", "vm1" }, env())
    eq(code, 0)
    eq(calls(root), "ci box ls --json\nci ssh config\nci ssh ls --json\nssh ci-vm1\n")

    -- Show the warning
    ok(out:find("warning: stale host key", 1, true), out)

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("a temporary file that cannot be made still lets the picker list boxes", function()
    -- Open the picker with a temporary directory that does not exist
    local root = sandbox()
    local out, code = support.dev(
        root,
        { "connect", "--ssh" },
        env({ FAKE_TTY = "1", FAKE_PICK = "b1", TMPDIR = root .. "/missing" })
    )
    eq(code, 0)

    -- Say what failed and attach the box
    ok(
        out:find(
            "Cannot make a temporary path for the standard error of ci. Ci will write it to the terminal.",
            1,
            true
        ),
        out
    )
    ok(calls(root):find("ci ssh b1", 1, true), calls(root))

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("a failing ci ssh config prints the first of several error lines", function()
    -- Make ci fail ssh config with two error lines
    local root = sandbox()
    assert(
        fs.write(
            root .. "/ssh.config.err",
            table.concat({ "error: first", "error: second", "" }, "\n")
        )
    )
    assert(fs.write(root .. "/ssh.config.rc", "1\n"))

    -- Connect to a connectable
    local out, code = support.dev(root, { "connect", "vm1" }, env())
    eq(code, 1)

    -- Print the first error line only
    ok(out:find("Ci said: error: first", 1, true), out)
    ok(not out:find("error: second", 1, true), out)

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("a protocol 150 client lists hosts from host ls and makes no ssh call", function()
    -- Connect to a host by name at protocol 150
    local root = sandbox()
    local out, code = support.dev(root, { "connect", "vm1" }, env({ CI_PROTOCOL = "150" }))
    eq(code, 0)

    -- Read the boxes, then the hosts, and make no ssh or config call
    eq(calls(root), "ci machine ls --json\nci host ls --json\nssh ci-vm1\n")

    -- Relay ci's note and skip the invalid name
    ok(out:find("Ci said: example-box could not be read", 1, true), out)
    ok(out:find("Skipping a connectable with an invalid name.", 1, true), out)

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("a protocol 150 picker row holds the state, kind, machine and user of a host", function()
    -- Open the picker at protocol 150
    local root = sandbox()
    local _, code = support.dev(
        root,
        { "connect", "--ssh" },
        env({ CI_PROTOCOL = "150", FAKE_TTY = "1", FAKE_PICK = "b1", PICK_LOG = root .. "/picks" })
    )
    eq(code, 0)

    -- Offer the host with the user ci gave
    local picks = fs.read(root .. "/picks") or ""
    ok(picks:find("\nvm1\tvm1\trunning\tincus\texample-box\tdev\n", 1, true), picks)

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("a protocol 150 client keeps the old ssh config and ssh ls calls below it, at 149", function()
    -- Connect to a host by name at protocol 149
    local root = sandbox()
    local out, code = support.dev(root, { "connect", "vm1" }, env({ CI_PROTOCOL = "149" }))
    eq(code, 0)

    -- Write the config, list through ssh ls and never ask host ls
    eq(calls(root), "ci box ls --json\nci ssh config\nci ssh ls --json\nssh ci-vm1\n")

    -- Relay the note of ssh ls
    ok(out:find("Ci said: example-box is slow", 1, true), out)

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("a failing host ls prints ci message and keeps the boxes", function()
    -- Make host ls fail with a message
    local root = sandbox()
    assert(fs.write(root .. "/host.ls.err", "hub down\n"))
    assert(fs.write(root .. "/host.ls.rc", "1\n"))

    -- Open the picker at protocol 150
    local out, code = support.dev(
        root,
        { "connect", "--ssh" },
        env({ CI_PROTOCOL = "150", FAKE_TTY = "1", FAKE_PICK = "b1", PICK_LOG = root .. "/picks" })
    )
    eq(code, 0)

    -- Relay the message once and still offer the box
    local _, said = out:gsub("Ci said: hub down", "")
    eq(said, 1)
    local picks = fs.read(root .. "/picks") or ""
    ok(picks:find("\nb1\tb1\t", 1, true), picks)
    eq(picks:find("\nvm1\t", 1, true), nil)

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("a failing host ls ends a named connect with the code of ci", function()
    -- Make host ls fail with code 7
    local root = sandbox()
    assert(fs.write(root .. "/host.ls.err", "hub down\n"))
    assert(fs.write(root .. "/host.ls.rc", "7\n"))

    -- Connect to a host by name at protocol 150
    local out, code = support.dev(root, { "connect", "vm1" }, env({ CI_PROTOCOL = "150" }))

    -- Keep ci's code, relay its message and exec no ssh
    eq(code, 7)
    ok(out:find("Ci said: hub down", 1, true), out)
    eq(calls(root):find("ssh ci-", 1, true), nil)

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("a host ls that could not ask prints its notes before the miss", function()
    -- Make host ls list no host and say why
    local root = sandbox()
    assert(
        fs.write(
            root .. "/host.ls.json",
            [[{"machines":[],"connectables":[],"connectable_notes":["the hub could not list the connectable hosts"]}]]
        )
    )

    -- Connect to a name nothing has
    local out, code = support.dev(root, { "connect", "vm1" }, env({ CI_PROTOCOL = "150" }))

    -- Print ci's note, then the usual miss
    eq(code, 3)
    ok(out:find("Ci said: the hub could not list the connectable hosts", 1, true), out)
    ok(out:find("No box is named vm1.", 1, true), out)
    eq(calls(root):find("ssh ci-", 1, true), nil)

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("a host ls that prints no document ends the run with an error", function()
    -- Make host ls print a number
    local root = sandbox()
    assert(fs.write(root .. "/host.ls.json", "1"))

    -- Connect to a host by name at protocol 150
    local out, code = support.dev(root, { "connect", "vm1" }, env({ CI_PROTOCOL = "150" }))

    -- Name the call and exec no ssh
    ok(code ~= 0, tostring(code))
    ok(out:find("The `ci host ls` command printed no document.", 1, true), out)
    eq(calls(root):find("ssh ci-", 1, true), nil)

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("a failing ci ssh config prints the error line after a warning", function()
    -- Make ci fail ssh config with a warning and then an error
    local root = sandbox()
    assert(
        fs.write(
            root .. "/ssh.config.err",
            table.concat({ "warning: stale host key", "error: cannot write", "" }, "\n")
        )
    )
    assert(fs.write(root .. "/ssh.config.rc", "1\n"))

    -- Connect to a connectable
    local out, code = support.dev(root, { "connect", "vm1" }, env())

    -- Print the error line, not the warning
    eq(code, 1)
    ok(out:find("Ci said: error: cannot write", 1, true), out)

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local fs = require("@dev/fs")
local host = require("@dev/host")
local registry = require("@dev/registry")
local support = require("./support")
local version = require("@dev/version")

local REPO = os.capture({ "pwd" }):gsub("\n$", "")
local FIXTURES = REPO .. "/tests/lua/fixtures/commands/"

local OUTSIDE_COMMANDS = { ["config.toml"] = true }
local LUAURC = '{ "aliases": { "lib": "./.dev/lib" } }\n'

local function project(files)
    -- Make a project with a Luau alias for its lib folder
    local root = support.tempdir()
    assert(fs.mkdir(root .. "/.dev", { parents = true }))
    assert(fs.write(root .. "/.luaurc", LUAURC))

    -- Write each file where its kind belongs, copying a fixture when it names one
    for name, source in pairs(files) do
        local inside = OUTSIDE_COMMANDS[name] or name:find("^helpers/") or name:find("^lib/")
        local path = root .. "/.dev/" .. (inside and "" or "commands/") .. name
        assert(fs.mkdir(fs.dirname(path), { parents = true }))
        local text = source:sub(1, 1) == "@" and assert(fs.read(FIXTURES .. source:sub(2)))
            or source
        assert(fs.write(path, text))
        assert(os.run({ "chmod", "755", path }) == 0, "chmod failed")
    end

    -- Hand back the project root
    return root
end

local function luau(spec_body, run_body)
    return table.concat({
        'local command = require("@dev/command")',
        "return command({",
        spec_body,
        "    run = function(opts, args, ctx)",
        run_body,
        "    end,",
        "})",
        "",
    }, "\n")
end

local function dev(root, args, env)
    -- Put the dev binary before the words
    local argv = { support.DEV }
    for _, word in ipairs(args) do
        argv[#argv + 1] = word
    end

    -- Start from a quiet local environment and apply the caller's changes
    local merged = { CI = "", DEV_REMOTE = "0", XDG_CONFIG_HOME = support.tempdir() }
    for key, value in pairs(env or {}) do
        merged[key] = value
    end

    -- Run dev in the project with its output merged
    return os.capture(argv, { cwd = root, stderr = "stdout", env = merged })
end

test("-vv gives level 2 and a bare -v after -- stays an argument", function()
    -- Write a command that reports its verbosity
    local root = project({ ["v.luau"] = "@v.luau" })

    -- Expect level 2 for -vv
    local out = dev(root, { "-vv", "v" })
    ok(out:find("v\ttrue\t2", 1, true), out)

    -- Expect a -v after -- to stay an argument at level 0
    out = dev(root, { "v", "--", "-v" })
    ok(out:find("args\t-v", 1, true), out)
    ok(out:find("v\ttrue\t0", 1, true), out)
end)

test("a .luau command gets positional args and KEY=value vars", function()
    local out = dev(project({ ["v.luau"] = "@v.luau" }), { "v", "a", "B=1", "--", "--x" })
    ok(out:find("args\ta,--x", 1, true), out)
    ok(out:find("vars\tB=1", 1, true), out)
end)

test("a positional command keeps KEY=value words in args, and other commands split them", function()
    -- Make one command positional and keep another as it was
    local body = assert(fs.read(FIXTURES .. "v.luau"))
    local root = project({
        ["p.luau"] = body:gsub(
            "summary = ([^\n]*)\n",
            table.concat({
                "summary = %1",
                "    positional = true,",
                "",
            }, "\n"),
            1
        ),
        ["q.luau"] = body,
    })

    -- Expect the positional command to keep KEY=value words in args
    local out = dev(root, { "p", "Season=1", "a", "B=2" })
    ok(out:find("args\tSeason=1,a,B=2\n", 1, true), out)
    ok(out:find("vars\t\n", 1, true), out)

    -- Expect the other command to split them into vars
    out = dev(root, { "q", "Season=1", "a" })
    ok(out:find("args\ta\n", 1, true), out)
    ok(out:find("vars\tSeason=1\n", 1, true), out)

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("a .luau command's integer is the exit code", function()
    local root = project({ ["seven.luau"] = "@seven.luau" })
    local _, code = dev(root, { "seven" })
    eq(code, 7)
end)

test("an error in a .luau command prints one line and exits 1", function()
    local out, code = dev(project({ ["boom.luau"] = "@boom.luau" }), { "boom" })
    eq(code, 1)
    eq(out, "boom\n")
    ok(not out:find("stack traceback", 1, true), out)
end)

test("a script error prints no program prefix", function()
    local out, code = dev(project({ ["boom.luau"] = "@boom.luau" }), { "boom" })
    eq(code, 1)
    ok(not out:find("dev boom", 1, true), out)
end)

test("a syntax error in a .luau command is handled the same way", function()
    local out, code = dev(project({ ["bad.luau"] = "local = =\n" }), { "bad" })
    eq(code, 1)
    ok(out:find("The command bad did not load: ", 1, true), out)
    ok(not out:find("stack traceback", 1, true), out)
end)

test("a .luau command beats a .sh command of the same name", function()
    local out = dev(project({ ["both.luau"] = "@both.luau", ["both.sh"] = "@both.sh" }), { "both" })
    eq(out, "luau ran\n")
end)

test("a .sh command runs by exec with its arguments", function()
    -- Write a script that echoes its arguments and VERBOSE
    local script = table.concat({
        "#!/usr/bin/env bash",
        'echo "sh $* ${VERBOSE:-unset}"',
        "",
    }, "\n")
    local root = project({ ["s.sh"] = script })

    -- Run it plainly and expect no VERBOSE
    eq(dev(root, { "s", "a", "B=1" }), "sh a B=1 unset\n")

    -- Run it with -v and expect the trace line and VERBOSE set
    eq(
        dev(root, { "-v", "s" }),
        table.concat({
            "+ .dev/commands/s.sh",
            "sh  1",
            "",
        }, "\n")
    )
end)

-- Write an executable shell script that prints its name and words, and give back its folder
local function fake_program(root, folder, file, name)
    local dir = `{root}/{folder}`
    assert(fs.mkdir(dir, { parents = true }))
    assert(fs.write(`{dir}/{file}`, table.concat({ "#!/bin/sh", `echo "{name} $*"`, "" }, "\n")))
    assert(os.run({ "chmod", "755", `{dir}/{file}` }) == 0, "chmod failed")
    return dir
end

local SAY_SH = table.concat({ "#!/usr/bin/env bash", "# Say it.", "" }, "\n")
local SAY_PS1 = table.concat({ "# Say it.", "" }, "\n")

-- Make a project with an unexecutable command and the environment of a Windows host
local function windows_host(file, text, path_folders)
    local root = project({ [file] = text })
    assert(os.run({ "chmod", "644", `{root}/.dev/commands/{file}` }) == 0, "chmod failed")
    assert(fs.mkdir(`{root}/Windows`, { parents = true }))
    return root,
        {
            DEV_HOST_KERNEL = host.Kernel.WINDOWS,
            SystemRoot = `{root}/Windows/`,
            PATH = table.concat(path_folders(root), ":"),
        }
end

test(
    "on Windows a .sh command runs through the first bash.exe outside the Windows folder",
    function()
        -- Put the WSL launcher first on PATH and Git Bash after it
        local root, env = windows_host("s.sh", SAY_SH, function(base: string)
            return {
                fake_program(base, "Windows/System32", "bash.exe", "wsl"),
                fake_program(base, "git/bin", "bash.exe", "git-bash"),
                fake_program(base, "other", "bash.exe", "other-bash"),
            }
        end)

        -- Run it plainly and expect Git Bash, called by its absolute path with the script
        local out, code = dev(root, { "s", "a" }, env)
        eq(code, 0, out)
        eq(out, `git-bash {root}/.dev/commands/s.sh a\n`)

        -- Run it traced and expect the same bash to get -x
        local traced = dev(root, { "-vvv", "s" }, env)
        ok(traced:find(`git-bash -x {root}/.dev/commands/s.sh`, 1, true), traced)
    end
)

test("on Windows a .sh command is refused when only the WSL launcher is left", function()
    -- Leave the launcher in the Windows folder as the only bash.exe on PATH
    local root, env = windows_host("s.sh", SAY_SH, function(base: string)
        return { fake_program(base, "Windows/System32", "bash.exe", "wsl") }
    end)

    -- Run it and expect a refusal that names Git Bash and never starts the launcher
    local out, code = dev(root, { "s" }, env)
    eq(code, 1, out)
    ok(out:find("needs Git Bash", 1, true), out)
    ok(not out:find("wsl", 1, true), out)
end)

test("on Windows a .ps1 command runs through the absolute path of the pwsh on PATH", function()
    -- Put a pwsh on PATH and write the command
    local root, env = windows_host("p.ps1", SAY_PS1, function(base: string)
        return { fake_program(base, "ps", "pwsh", "$0") }
    end)

    -- Run it with words and expect its absolute path then -File with the script and the words
    local out, code = dev(root, { "p", "a", "b" }, env)
    eq(code, 0, out)
    eq(out, `{root}/ps/pwsh -File {root}/.dev/commands/p.ps1 a b\n`)
end)

test("a .ps1 command is refused off Windows", function()
    -- Run a .ps1 command as a Linux host
    local root = project({ ["p.ps1"] = SAY_PS1 })
    local out, code = dev(root, { "p" }, { DEV_HOST_KERNEL = host.Kernel.LINUX })

    -- Expect the refusal that names Windows
    eq(code, 1, out)
    ok(out:find("runs only on Windows", 1, true), out)
end)

test("on Windows a .ps1 command is refused when no pwsh is on PATH", function()
    -- Leave PATH with a folder that holds no pwsh
    local root, env = windows_host("p.ps1", SAY_PS1, function(base: string)
        return { fake_program(base, "ps", "other", "other") }
    end)

    -- Run it and expect a refusal that names pwsh
    local out, code = dev(root, { "p" }, env)
    eq(code, 1, out)
    ok(out:find("needs pwsh on PATH", 1, true), out)
end)

test("on Windows a sibling folder of the Windows folder still holds a usable bash.exe", function()
    -- Name the Windows folder Windows and put a bash.exe in Windows2, which is outside it
    local root, env = windows_host("s.sh", SAY_SH, function(base: string)
        return { fake_program(base, "Windows2/bin", "bash.exe", "sibling") }
    end)

    -- Run it and expect the sibling folder's bash
    local out, code = dev(root, { "s" }, env)
    eq(code, 0, out)
    eq(out, `sibling {root}/.dev/commands/s.sh\n`)
end)

test("on Windows a PATH folder that links into the Windows folder is barred", function()
    -- Link a PATH folder to the Windows folder that holds the launcher
    local root, env = windows_host("s.sh", SAY_SH, function(base: string)
        fake_program(base, "Windows/System32", "bash.exe", "wsl")
        assert(fs.symlink(`{base}/Windows/System32`, `{base}/alias`))
        return { `{base}/alias` }
    end)

    -- Run it and expect a refusal, since the link resolves into the Windows folder
    local out, code = dev(root, { "s" }, env)
    eq(code, 1, out)
    ok(out:find("needs Git Bash", 1, true), out)
    ok(not out:find("wsl", 1, true), out)
end)

test("on Windows a relative PATH folder is resolved before the Windows folder is barred", function()
    -- Name the launcher folder by a relative entry, which dev resolves from the project folder
    local root, env = windows_host("s.sh", SAY_SH, function(base: string)
        fake_program(base, "Windows/System32", "bash.exe", "wsl")
        return { "Windows/System32" }
    end)

    -- Run it and expect a refusal, since the entry resolves into the Windows folder
    local out, code = dev(root, { "s" }, env)
    eq(code, 1, out)
    ok(out:find("needs Git Bash", 1, true), out)
    ok(not out:find("wsl", 1, true), out)
end)

test("on Windows a PATH folder that does not resolve is skipped", function()
    -- Put a missing folder before Git Bash on PATH
    local root, env = windows_host("s.sh", SAY_SH, function(base: string)
        return { `{base}/missing`, fake_program(base, "git/bin", "bash.exe", "git-bash") }
    end)

    -- Run it and expect Git Bash, found past the missing folder
    local out, code = dev(root, { "s" }, env)
    eq(code, 0, out)
    eq(out, `git-bash {root}/.dev/commands/s.sh\n`)
end)

test("on Windows an empty SystemRoot refuses the command and names SystemRoot", function()
    -- Leave SystemRoot empty while a bash.exe sits on PATH
    local root, env = windows_host("s.sh", SAY_SH, function(base: string)
        return { fake_program(base, "git/bin", "bash.exe", "git-bash") }
    end)
    env.SystemRoot = ""

    -- Run it and expect a refusal that names SystemRoot and starts no bash
    local out, code = dev(root, { "s" }, env)
    eq(code, 1, out)
    ok(out:find("SystemRoot", 1, true), out)
    ok(not out:find("git-bash", 1, true), out)
end)

test("dev run -- -h reaches a command", function()
    local out = dev(project({ ["run.luau"] = "@run.luau" }), { "run", "--", "-h" })
    eq(out, "run got\t-h\n")
end)

test("a .luau command finds modules under .dev/lib", function()
    local root = project({
        ["helper.luau"] = "@helper.luau",
        ["lib/tools/shout.luau"] = "return { shout = function(s) return s:upper() end }\n",
    })
    eq(dev(root, { "helper" }), "HI\n")
end)

test("a global .luau command requires through the global .luaurc", function()
    -- Make a global config whose lib alias points at its own lib folder
    local config = support.tempdir()
    assert(fs.mkdir(config .. "/dev/lib/tools", { parents = true }))
    assert(fs.write(config .. "/dev/.luaurc", '{ "aliases": { "lib": "lib" } }\n'))

    -- Add a module under the global lib
    assert(
        fs.write(
            config .. "/dev/lib/tools/shout.luau",
            "return { shout = function(s) return s:upper() end }\n"
        )
    )

    -- Add a global command that requires it
    assert(fs.mkdir(config .. "/dev/commands", { parents = true }))
    assert(
        fs.write(config .. "/dev/commands/helper.luau", assert(fs.read(FIXTURES .. "helper.luau")))
    )

    -- Run the command from a project that has no commands of its own
    local root = project({})
    local env = { XDG_CONFIG_HOME = config }
    eq(dev(root, { "helper" }, env), "HI\n")
end)

test("dev check names no command in a project with no check of its own", function()
    -- Run check in a project that has no commands
    local root = project({})
    local out, code = dev(root, { "check" })

    -- Refuse it as an unknown command
    eq(code, 2)
    ok(out:find("dev: unknown command check\n", 1, true), out)
end)

local function dev_as(root, args, env)
    -- Load the fake root module before the words
    local words = { "-l", REPO .. "/tests/dev/fixtures/fake_root.luau" }

    -- Append the caller's words
    for _, word in ipairs(args) do
        words[#words + 1] = word
    end

    -- Run dev with the module loaded
    return dev(root, words, env)
end

test("the root gate refuses a command other than project tools install and check", function()
    -- Pretend to be root on Linux in a project with a command
    local root = project({ ["v.luau"] = "@v.luau" })
    local env = { FAKE_UID = "0", FAKE_OS = "Linux" }

    -- Refuse a project command
    local out, code = dev_as(root, { "v" }, env)
    eq(code, 2)
    eq(out, "As root, dev runs only `dev project tools install` and `dev project tools check`.\n")

    -- Refuse the old tools word as root
    out, code = dev_as(root, { "tools", "check" }, env)
    eq(code, 2)
    eq(out, "As root, dev runs only `dev project tools install` and `dev project tools check`.\n")

    -- Refuse project tools check off Linux
    env.FAKE_OS = "Darwin"
    out, code = dev_as(root, { "project", "tools", "check" }, env)
    eq(code, 2)
    eq(out, "As root, dev runs only on Linux.\n")
end)

test("as root no project command is read, even a broken one", function()
    local root = project({ ["bad.luau"] = "error('project code ran')\n" })
    local out, code = dev_as(root, { "bad" }, { FAKE_UID = "0", FAKE_OS = "Linux" })
    eq(code, 2)
    ok(not out:find("project code ran", 1, true), out)
end)

test(
    "--remote refuses a machine-local command and an unknown subcommand is a usage error",
    function()
        -- Make a project with a command
        local root = project({ ["v.luau"] = "@v.luau" })

        -- Refuse --remote on a machine-local built-in
        local out, code = dev(root, { "--remote", "fmt" })
        eq(code, 2)
        ok(out:find("dev fmt: runs on this machine only, so --remote does not apply", 1, true), out)

        -- Refuse an unknown subcommand
        out, code = dev(root, { "project", "tools", "zap" })
        eq(code, 2)
        ok(out:find("dev project tools: unknown subcommand zap", 1, true), out)
    end
)

test("a parent command runs its subcommand and lists a hidden one only in help", function()
    -- Write a visible and a hidden subcommand under one parent
    local root = project({
        ["n/x.sh"] = table.concat({
            "#!/usr/bin/env bash",
            "echo x ran",
            "",
        }, "\n"),
        ["n/h.sh"] = table.concat({
            "#!/usr/bin/env bash",
            "# Helper.",
            "# hidden",
            "echo helper",
            "",
        }, "\n"),
    })

    -- Run each subcommand by name
    eq(dev(root, { "n", "x" }), "x ran\n")
    eq(dev(root, { "n", "h" }), "helper\n")

    -- List only the visible one when the parent runs bare
    local out, code = dev(root, { "n" })
    eq(code, 2)
    ok(
        out:find(
            table.concat({
                "subcommands",
                "  x",
            }, "\n"),
            1,
            true
        ),
        out
    )
    ok(not out:find("  h", 1, true), out)
end)

test("a .luau command's children see VERBOSE only when it is on", function()
    -- Write a command that reports the VERBOSE its child sees
    local root = project({
        ["e.luau"] = luau(
            '    summary = "Show VERBOSE.",',
            table.concat({
                '        local seen = require("@dev/os").capture({ "sh", "-c", \'printf %s "${VERBOSE-unset}"\' })',
                '        require("@dev/os").stdout:write(seen, "|", tostring(ctx.verbose))',
            }, "\n")
        ),
    })

    -- Expect VERBOSE unset when the caller turns it off
    eq(dev(root, { "e" }, { VERBOSE = "no" }), "unset|0")
    eq(dev(root, { "e" }, { VERBOSE = "0" }), "unset|0")

    -- Expect VERBOSE set when the caller turns it on
    local out = dev(root, { "e" }, { VERBOSE = "yes" })
    ok(out:find("1|1", 1, true), out)
end)

test("a .luau command's exit code is taken modulo 256 like a shell's", function()
    -- Write commands that return codes outside 0 to 255
    local root = project({
        ["big.luau"] = luau('    summary = "Big.",', "        return 300"),
        ["neg.luau"] = luau('    summary = "Neg.",', "        return -1"),
        ["huge.luau"] = luau('    summary = "Huge.",', "        return 1099511627776"),
    })

    -- Reduce a code above 255
    local _, code = dev(root, { "big" })
    eq(code, 44)

    -- Wrap a negative code
    _, code = dev(root, { "neg" })
    eq(code, 255)

    -- Reduce a multiple of 256 to zero
    _, code = dev(root, { "huge" })
    eq(code, 0)
end)

test("a .luau command that cannot be read is an error", function()
    -- Skip when root can read any file
    if os.getuid() == 0 then
        return
    end

    -- Lock a command file
    local root = project({ ["locked.luau"] = "return 0\n" })
    assert(os.run({ "chmod", "000", root .. "/.dev/commands/locked.luau" }) == 0, "chmod failed")

    -- Expect a failure that names the read error
    local out, code = dev(root, { "locked" })
    eq(code, 1)
    ok(out:find("The command locked did not load: cannot read ", 1, true), out)
end)

local function echoing(text)
    return table.concat({ "#!/usr/bin/env bash", "echo " .. text, "" }, "\n")
end

local function overriding_global()
    -- Make a global config folder
    local config = support.tempdir()
    local commands = config .. "/dev/commands"

    -- Write global commands that shadow the built-in ones
    for name, text in pairs({
        ["project/init.sh"] = echoing("global init ran"),
        ["board/ls.sh"] = echoing("global ls ran"),
        ["shared.sh"] = echoing("global shared ran"),
    }) do
        local path = commands .. "/" .. name
        assert(fs.mkdir(fs.dirname(path), { parents = true }))
        assert(fs.write(path, text))
        assert(os.run({ "chmod", "755", path }) == 0, "chmod failed")
    end

    -- Hand back an environment that points at the folder
    return { XDG_CONFIG_HOME = config }
end

test("builtin:project init runs the builtin init under a global project init", function()
    -- Shadow project init with a global command
    local env = overriding_global()
    local root = project({})

    -- Expect the global command by its words
    eq(dev(root, { "project", "init" }, env), "global init ran\n")

    -- Expect the built-in help under the builtin prefix
    local out, code = dev(root, { "builtin:project", "init", "-h" }, env)
    eq(code, 0)
    ok(out:find("Set up a project's version control and remotes", 1, true), out)
    ok(not out:find("global init ran", 1, true), out)
end)

test("the setup commands answer under dev project", function()
    -- Make a project with no commands of its own
    local root = project({})

    -- Expect each setup command to answer its help under dev project
    local out, code = dev(root, { "project", "init", "-h" })
    eq(code, 0)
    ok(out:find("dev project init [flags]", 1, true), out)
    out, code = dev(root, { "project", "embed", "-h" })
    eq(code, 0)
    ok(out:find("dev project embed [flags] <dir>", 1, true), out)

    -- Expect the bare group to list both
    out, code = dev(root, { "project" })
    eq(code, 2)
    ok(out:find("Set up a project's version control and remotes", 1, true), out)
    ok(out:find("Give a repo a launcher that fetches a pinned dev release", 1, true), out)
end)

test("the old init and embed words name no command", function()
    -- Make a project with no commands of its own
    local root = project({})

    -- Refuse each old top-level word
    for _, word in ipairs({ "init", "embed" }) do
        local _, code = dev(root, { word })
        eq({ word, code }, { word, 2 })
        local out, builtin_code = dev(root, { "builtin:" .. word })
        eq(builtin_code, 2)
        eq(out, `The built-in commands have no command {word}.\n`)
    end
end)

test("the tool commands answer under dev project tools", function()
    -- Make a project with no commands of its own
    local root = project({})

    -- Expect each tool command to answer its help under dev project tools
    local out, code = dev(root, { "project", "tools", "install", "-h" })
    eq(code, 0)
    ok(out:find("dev project tools install [flags] [tool...]", 1, true), out)
    out, code = dev(root, { "project", "tools", "check", "-h" })
    eq(code, 0)
    ok(out:find("dev project tools check [flags]", 1, true), out)

    -- Expect the bare group to list both
    out, code = dev(root, { "project", "tools" })
    eq(code, 2)
    ok(out:find("Report which of the manifest's tools are missing from PATH", 1, true), out)
    ok(out:find("Install the manifest's tools, by install scope", 1, true), out)
end)

test("the old tools word names no command and exits 2", function()
    -- Make a project with no commands of its own
    local root = project({})

    -- Refuse the old top-level word and its built-in form
    local _, code = dev(root, { "tools", "check" })
    eq(code, 2)
    local out, builtin_code = dev(root, { "builtin:tools", "check" })
    eq(builtin_code, 2)
    eq(out, "The built-in commands have no command tools.\n")
end)

test("a hyphenated command word on the command line exits 2", function()
    -- Make a project with a command below a parent command
    local root = project({
        ["a/b.sh"] = "#!/usr/bin/env bash\n# B.\necho b\n",
    })

    -- Refuse a hyphenated word at the top and below a command
    local _, top_code = dev(root, { "a-b" })
    eq(top_code, 2)
    local _, sub_code = dev(root, { "a", "b-c" })
    eq(sub_code, 2)

    -- Refuse a project file whose own name holds the hyphen, and warn about it
    local hyphenated = project({ ["c-d.sh"] = "#!/usr/bin/env bash\n# C.\necho c\n" })
    local out, hyphen_code = dev(hyphenated, { "c-d" })
    eq(hyphen_code, 2)
    ok(out:find("Command words have no hyphen, so ", 1, true), out)
    ok(out:find("/.dev/commands/c-d.sh is no command.", 1, true), out)
end)

test("a hyphenated flag still parses", function()
    -- Make a project whose command declares a hyphenated flag
    local root = project({
        ["d.sh"] = table.concat({
            "#!/usr/bin/env bash",
            "# Dry.",
            "# flag: dry-run -- How many to try",
            'echo "dry=${DEV_FLAG_DRY_RUN-unset}"',
            "",
        }, "\n"),
    })

    -- Pass the flag with its value as the next word and after =, then leave it out
    eq(dev(root, { "d", "--dry-run", "3" }), "dry=3\n")
    eq(dev(root, { "d", "--dry-run=4" }), "dry=4\n")
    eq(dev(root, { "d" }), "dry=unset\n")
end)

test("builtin:board ls reaches the built-in subcommand under an override", function()
    -- Shadow board ls with a global command
    local env = overriding_global()
    local root = project({})

    -- Expect the global command by its bare name
    eq(dev(root, { "board", "ls" }, env), "global ls ran\n")

    -- Expect the built-in help under the builtin prefix
    local out, code = dev(root, { "builtin:board", "ls", "-h" }, env)
    eq(code, 0)
    ok(out:find("List the cards of the board", 1, true), out)
end)

test("global:shared answers from the global folder and skips the project script", function()
    -- Shadow a global command with a project script of the same name
    local env = overriding_global()
    local root = project({ ["shared.sh"] = echoing("project shared ran") })

    -- Expect the project script by its bare name
    eq(dev(root, { "shared" }, env), "project shared ran\n")

    -- Expect the global script by its prefix
    eq(dev(root, { "global:shared" }, env), "global shared ran\n")

    -- Expect a global subcommand by its prefix
    eq(dev(root, { "global:board", "ls" }, env), "global ls ran\n")
end)

test("an unknown source is a usage error naming it", function()
    -- Make a project and an environment with global commands
    local env = overriding_global()
    local root = project({})

    -- Refuse a source that is neither built-in nor global
    local out, code = dev(root, { "project:lint" }, env)
    eq(code, 2)
    eq(out, "The source project is not builtin or global.\n")

    -- Refuse a missing built-in command
    out, code = dev(root, { "builtin:nope" }, env)
    eq(code, 2)
    eq(out, "The built-in commands have no command nope.\n")

    -- Refuse a missing global command
    out, code = dev(root, { "global:lint" }, env)
    eq(code, 2)
    eq(out, "The global commands have no command lint.\n")
end)

local REFUSAL = ". Pass it after -- to reach the command.\n"

local function marked(root)
    return fs.is_file(root .. "/marker")
end

local function touching(flag)
    -- List the script's lines without a flag
    local lines = {
        "#!/usr/bin/env bash",
        "# Touch.",
        "# passthrough",
        "# arg: words list",
        'touch "$MARKER"',
        'echo "sh $*"',
        "",
    }

    -- Declare the flag after the summary when one is given
    if flag then
        table.insert(lines, 3, "# flag: " .. flag .. " -- A count")
    end

    -- Join the lines into the script
    return table.concat(lines, "\n")
end

local function undeclared_project()
    local root = project({
        ["s.sh"] = touching("days"),
        ["d.sh"] = table.concat({
            "#!/usr/bin/env bash",
            "# Days.",
            "# flag: days -- A count",
            'echo "days=${DEV_FLAG_DAYS-unset}|$*"',
            "",
        }, "\n"),
        ["l.luau"] = luau(
            table.concat({
                '    summary = "Touch.",',
                '    flags = { { name = "days" } },',
                '    args = { { name = "words", list = true } },',
                "    passthrough = true,",
            }, "\n"),
            table.concat({
                '        require("@dev/fs").write(require("@dev/os").getenv("MARKER"), "")',
                '        print("luau", table.concat(args.words, ","), table.concat(ctx.passthrough or {}, ","), opts.days)',
            }, "\n")
        ),
        ["n/x.sh"] = touching("days"),
        ["n/y.luau"] = luau(
            '    summary = "Touch.",',
            '        require("@dev/fs").write(require("@dev/os").getenv("MARKER"), "")'
        ),
    })
    return root, { MARKER = root .. "/marker" }
end

test("an undeclared flag is refused before a .sh command runs", function()
    local root, env = undeclared_project()
    local out, code = dev(root, { "s", "--nope" }, env)
    eq(code, 2)
    eq(out, "dev s: Unknown flag --nope" .. REFUSAL .. "usage: dev s [--days] [words...]\n")
    ok(not marked(root), "script ran")
end)

test("an undeclared flag is refused before a .luau command runs", function()
    local root, env = undeclared_project()
    local out, code = dev(root, { "l", "a", "--nope=1" }, env)
    eq(code, 2)
    eq(out, "dev l: Unknown flag --nope" .. REFUSAL .. "usage: dev l [--days] [words...]\n")
    ok(not marked(root), "script ran")
end)

test("an undeclared flag of a parent command subcommand names both words", function()
    local root, env = undeclared_project()
    for _, sub in ipairs({ "x", "y" }) do
        local out, code = dev(root, { "n", sub, "-z" }, env)
        eq(code, 2)
        ok(out:find("dev n " .. sub .. ": Unknown flag -z", 1, true), out)
        ok(not marked(root), "script ran")
    end
end)

test("a declared flag reaches the script as DEV_FLAG_NAME", function()
    -- Make a project whose commands declare a days flag
    local root, env = undeclared_project()

    -- Pass the value as the next word
    eq(dev(root, { "d", "--days", "7" }, env), "days=7|\n")

    -- Pass the value after =
    eq(dev(root, { "d", "--days=7" }, env), "days=7|\n")

    -- Pass the value to a .luau command
    ok(dev(root, { "l", "--days", "7" }, env):find("\t7\n", 1, true))

    -- Pass the value to a subcommand
    eq(dev(root, { "n", "x", "--days=7" }, env), "sh \n")
end)

test("a value that starts with a dash goes after = or as the next word", function()
    -- Make a project whose commands declare a days flag
    local root, env = undeclared_project()

    -- Pass a dash-leading value after =
    eq(dev(root, { "d", "--days=-1" }, env), "days=-1|\n")

    -- Pass a dash-leading value as the next word
    eq(dev(root, { "d", "--days", "-1" }, env), "days=-1|\n")
end)

test("everything after -- reaches the command untouched", function()
    -- Make a project whose commands declare a days flag
    local root, env = undeclared_project()

    -- Pass undeclared words to a .sh command after --
    eq(dev(root, { "s", "--", "--anything", "x" }, env), "sh --anything x\n")

    -- Pass undeclared words to a .luau command after --
    local out = dev(root, { "l", "--", "-q", "--anything" }, env)
    ok(out:find("-q,--anything", 1, true), out)
end)

test("plain words and a lone dash are not flags", function()
    local root, env = undeclared_project()
    eq(dev(root, { "s", "word", "-", "K=v" }, env), "sh word - K=v\n")
end)

test("the verbose flags work in any position", function()
    -- Make a project with a .sh command
    local root, env = undeclared_project()

    -- Trace with -v before the command
    ok(dev(root, { "-v", "s" }, env):find("+ .dev/commands/s.sh", 1, true))

    -- Trace with -v after the command
    ok(dev(root, { "s", "-v" }, env):find("+ .dev/commands/s.sh", 1, true))

    -- Trace with --verbose after the command
    ok(dev(root, { "s", "--verbose" }, env):find("+ .dev/commands/s.sh", 1, true))
end)

test("a command with globals = false takes -v as its own flag", function()
    local root = project({
        ["own.luau"] = luau(
            table.concat({
                '    summary = "Own.",',
                "    globals = false,",
                '    flags = { { name = "verbose", short = "v", kind = "boolean" } },',
            }, "\n"),
            '        print("own", tostring(opts.verbose), ctx.verbose)'
        ),
    })
    eq(dev(root, { "own", "-v" }), "own\ttrue\t0\n")
end)

test("-h after a command is help and never runs the script", function()
    local root, env = undeclared_project()
    local _, code = dev(root, { "s", "-h" }, env)
    eq(code, 0)
    ok(not marked(root), "help ran the script")
end)

test("-h and --help in a later position are help, and never run a command", function()
    -- Make a project with a .sh command
    local root, env = undeclared_project()

    -- Ask for short help after a flag
    local short, code = dev(root, { "s", "--days", "7", "-h" }, env)
    eq(code, 0)
    ok(short:find("usage", 1, true), short)

    -- Ask for long help after a flag
    local _, long_code = dev(root, { "s", "--days", "7", "--help" }, env)
    eq(long_code, 0)

    -- Expect no script to have run
    ok(not marked(root), "help ran the script")
end)

test(
    "-h in a later position is help for a parent command subcommand and a .luau command",
    function()
        -- Make a project with a subcommand and a .luau command
        local root, env = undeclared_project()

        -- Ask for help on the subcommand
        local out, code = dev(root, { "n", "x", "--days=7", "-h" }, env)
        eq(code, 0)
        ok(out:find("dev n x", 1, true), out)

        -- Ask for help on the .luau command
        out, code = dev(root, { "l", "a", "-h" }, env)
        eq(code, 0)
        ok(out:find("dev l", 1, true), out)

        -- Expect no script to have run
        ok(not marked(root), "help ran the script")
    end
)

test("-h after -- still reaches the script", function()
    local root, env = undeclared_project()
    eq(dev(root, { "s", "--", "-h" }, env), "sh -h\n")
    ok(marked(root), "script did not run")
end)

test(
    "a parent command with no subcommand or an unknown one prints its subcommands on stderr",
    function()
        -- Make a project with a parent command
        local root, env = undeclared_project()

        -- Run the parent with no subcommand
        local out, code = dev(root, { "n" }, env)
        eq(code, 2)
        ok(
            out:find(
                table.concat({
                    "dev n: needs a subcommand",
                    "",
                    "",
                }, "\n"),
                1,
                true
            ),
            out
        )
        ok(out:find("subcommands", 1, true), out)

        -- Run the parent with an unknown subcommand
        out, code = dev(root, { "n", "nope" }, env)
        eq(code, 2)
        ok(
            out:find(
                table.concat({
                    "dev n: unknown subcommand nope",
                    "",
                    "",
                }, "\n"),
                1,
                true
            ),
            out
        )

        -- Ask the parent for help after a flag
        out, code = dev(root, { "n", "--days", "-h" }, env)
        eq(code, 0)
        ok(out:find("Run `dev help n <sub>`", 1, true), out)
    end
)

test("--remote after the command word belongs to the command", function()
    local root, env = undeclared_project()
    local out, code = dev(root, { "s", "--remote" }, env)
    eq(code, 2)
    eq(out, "dev s: Unknown flag --remote" .. REFUSAL .. "usage: dev s [--days] [words...]\n")
end)

test("a project that needs a newer dev is refused", function()
    -- Write a project whose minimum is a far future version
    local config = table.concat({
        "[dev]",
        'min_version = "99.0.0"',
        "",
    }, "\n")
    local root = project({ ["v.luau"] = "@v.luau", ["config.toml"] = config })

    -- Run a command and expect a failure
    local out, code = dev(root, { "v" })
    eq(code, 1)

    -- Expect the message to name the needed and the current version
    local text = "This project needs dev 99.0.0 or newer, and this dev is "
        .. assert(version.current())
        .. ". Run dev upgrade.\n"
    ok(out:find(text, 1, true), out)

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("a project that needs a newer dev still refuses a built-in that reads the project", function()
    -- Write a project whose minimum is a far future version
    local config = table.concat({ "[dev]", 'min_version = "99.0.0"', "" }, "\n")
    local root = project({ ["config.toml"] = config })

    -- Expect lint to refuse and to end by naming dev upgrade
    local out, code = dev(root, { "lint" })
    eq(code, 1)
    ok(out:find("This project needs dev 99.0.0 or newer", 1, true), out)
    ok(out:find("Run dev upgrade.\n", 1, true), out)

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("a project that needs a newer dev never stops the commands that act on dev", function()
    -- Write a project whose minimum is a far future version
    local config = table.concat({ "[dev]", 'min_version = "99.0.0"', "" }, "\n")
    local root = project({ ["config.toml"] = config })

    -- Read the version line the binary prints with no project around it
    local printed = os.capture({ support.DEV, "--version" })

    -- Name each command with its exit code and text, and send upgrade to an unreachable address
    local calls = {
        { args = { "help" }, code = 0, marker = "Run `dev help -a` for all" },
        { args = { "help", "lint" }, code = 0, marker = "dev lint" },
        {
            args = { "self", "completion", "bash" },
            code = 0,
            marker = "complete -F _dev_complete dev",
        },
        { args = { "self", "config", "--help" }, code = 0, marker = "dev self config" },
        { args = { "doctor", "--help" }, code = 0, marker = "dev doctor" },
        { args = { "--version" }, code = 0, marker = printed },
        {
            args = { "upgrade" },
            code = 1,
            marker = "",
            env = { DEV_RELEASE_API = "http://127.0.0.1:1/latest" },
        },
    }

    -- Collect every command that was refused, got another exit code or printed the wrong text
    local failed = {}
    for _, call in ipairs(calls) do
        local out, code = dev(root, call.args, call.env)
        if
            code ~= call.code
            or not out:find(call.marker, 1, true)
            or out:find("This project needs dev", 1, true)
        then
            failed[#failed + 1] = `{table.concat(call.args, " ")} (exit {code}): {out}`
        end
    end
    eq(table.concat(failed, "\n"), "")

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("a project command named like a dev command that acts on dev is still gated", function()
    -- Write a project that overrides upgrade and needs a far future dev
    local config = table.concat({ "[dev]", 'min_version = "99.0.0"', "" }, "\n")
    local root = project({ ["upgrade.luau"] = "@v.luau", ["config.toml"] = config })

    -- Expect the override to be refused
    local out, code = dev(root, { "upgrade" })
    eq(code, 1)
    ok(out:find("This project needs dev 99.0.0 or newer", 1, true), out)

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("a project whose minimum is met or malformed", function()
    -- Write a project whose minimum is the current version
    local met = table.concat({
        "[dev]",
        'min_version = "' .. assert(version.current()) .. '"',
        "",
    }, "\n")
    local root = project({ ["v.luau"] = "@v.luau", ["config.toml"] = met })

    -- Run a command and expect it to run
    local out, code = dev(root, { "v" })
    eq(code, 0)
    ok(out:find("v\ttrue", 1, true), out)

    -- Swap in a project whose minimum is not a version
    fs.remove(root, { recursive = true })
    local malformed = table.concat({
        "[dev]",
        'min_version = "soon"',
        "",
    }, "\n")
    root = project({ ["v.luau"] = "@v.luau", ["config.toml"] = malformed })

    -- Run a command and expect a failure that names the value
    out, code = dev(root, { "v" })
    eq(code, 1)
    ok(out:find("The `dev.min_version` setting must be MAJOR.MINOR.PATCH, not soon.", 1, true), out)

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test(
    "a project command with a requires workspace line is refused in the primary checkout",
    function()
        -- Define a guarded command and an open one in a git checkout run as an implementer
        local root = project({
            ["guarded.luau"] = luau(
                table.concat({
                    '    summary = "Guarded.",',
                    '    requires = { "workspace" },',
                }, "\n"),
                "        print('guarded ran')"
            ),
            ["open.luau"] = luau('    summary = "Open.",', "        print('open ran')"),
        })
        assert(os.run({ "git", "-C", root, "init", "-q" }) == 0, "git init failed")
        local agent = { DEV_AGENT = "repo/implementer/c" }

        -- Refuse the guarded command
        local out, code = dev(root, { "guarded" }, agent)
        eq(code, 2)
        ok(
            out:find(
                "dev guarded: DEV_AGENT is the workspace role implementer, which never runs it in the primary checkout.",
                1,
                true
            ),
            out
        )
        ok(not out:find("guarded ran", 1, true), out)

        -- Run the open command
        out, code = dev(root, { "open" }, agent)
        eq(code, 0)
        ok(out:find("open ran", 1, true), out)

        -- Run the guarded command with no agent
        out, code = dev(root, { "guarded" })
        eq(code, 0)
        ok(out:find("guarded ran", 1, true), out)

        -- Remove the project
        fs.remove(root, { recursive = true })
    end
)

local LEAD_AGENT = "repo/lead/c"
local LEAD_REFUSAL = "DEV_AGENT is the lead role"

test("an override declaring inherit takes the built-in's requires and remote", function()
    -- Replace fmt and land with a spec and a header script that declare inherit
    local root = project({
        ["fmt.luau"] = luau(
            table.concat({
                '    summary = "Mine.",',
                "    inherit = true,",
                '    requires = { "workspace" },',
            }, "\n"),
            "        print('fmt ran')"
        ),
        ["vcs/land.sh"] = "#!/usr/bin/env bash\n# Mine.\n# inherit\necho land ran\n",
        ["pull.sh"] = "#!/usr/bin/env bash\n# Mine.\necho pull ran\n",
    })
    assert(os.run({ "git", "-C", root, "init", "-q" }) == 0, "git init failed")
    local reg = registry.load(root, { warn = function() end })

    -- Expect the union of the words and the built-in's remote setting
    local remote, requires = reg:declared({ "fmt" })
    eq(remote, false)
    eq(requires, { "workspace", "lead" })
    remote, requires = reg:declared({ "vcs", "land" })
    eq(remote, false)
    eq(requires, { "workspace", "lead" })

    -- Expect an override without the opt-in to keep only its own facts
    remote, requires = reg:declared({ "pull" })
    eq(remote, nil)
    eq(requires, {})

    -- Refuse both inheriting overrides to the lead role in the primary checkout
    local lead = { DEV_AGENT = LEAD_AGENT }
    for _, words in ipairs({ { "fmt" }, { "vcs", "land" } }) do
        local out, code = dev(root, words, lead)
        local name = words[#words]
        eq(code, 2)
        ok(out:find(LEAD_REFUSAL, 1, true), out)
        ok(not out:find(name .. " ran", 1, true), out)
    end

    -- Run the override with no opt-in as the lead role
    local out, code = dev(root, { "pull" }, lead)
    eq(code, 0)
    ok(out:find("pull ran", 1, true), out)

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("a script that replaces no built-in and declares inherit fails to load", function()
    -- Write one spec and one header script that name a command no layer has
    local root = project({
        ["mine.luau"] = luau(
            '    summary = "Mine.",\n    inherit = true,',
            "        print('mine ran')"
        ),
        ["other.sh"] = "#!/usr/bin/env bash\n# Other.\n# inherit\necho other ran\n",
    })

    -- Expect a sentence naming the opt-in for each
    for _, name in ipairs({ "mine", "other" }) do
        local out, code = dev(root, { name })
        ok(code ~= 0, out)
        ok(out:find("declares `inherit`, but it replaces no built-in command", 1, true), out)
        ok(not out:find(name .. " ran", 1, true), out)
    end

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("global:NAME runs a global inherit override with the built-in's requires", function()
    -- Write a global fmt override that declares inherit
    local config = support.tempdir()
    local path = config .. "/dev/commands/fmt.sh"
    assert(fs.mkdir(fs.dirname(path), { parents = true }))
    assert(fs.write(path, "#!/usr/bin/env bash\n# Mine.\n# inherit\necho global fmt ran\n"))
    assert(os.run({ "chmod", "755", path }) == 0, "chmod failed")
    local root = project({})
    assert(os.run({ "git", "-C", root, "init", "-q" }) == 0, "git init failed")
    local env = { XDG_CONFIG_HOME = config, DEV_AGENT = LEAD_AGENT }

    -- Expect the prefixed call to keep the inherited lead refusal
    local out, code = dev(root, { "global:fmt" }, env)
    eq(code, 2)
    ok(out:find(LEAD_REFUSAL, 1, true), out)
    ok(not out:find("global fmt ran", 1, true), out)

    -- Expect the bare call to match
    out, code = dev(root, { "fmt" }, env)
    eq(code, 2)
    ok(out:find(LEAD_REFUSAL, 1, true), out)

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

local function words_of(entry)
    return type(entry) == "table" and entry or { entry }
end

test("the built-in commands declare the remote and requires facts they always had", function()
    -- Load the built-in registry
    local reg = registry.load(REPO, { warn = function() end }):view(registry.Source.BUILTIN)

    -- Expect these commands to declare they never run remotely
    local never = {
        "fmt",
        "fetch",
        "help",
        { "project", "init" },
        { "project", "embed" },
        "push",
        "pull",
        { "vcs", "push" },
        { "vcs", "pull" },
        { "vcs", "follow" },
        { "vcs", "land" },
        "connect",
        { "project", "tools", "check" },
        { "machine", "ls" },
        { "machine", "connect" },
        { "board", "status" },
        { "vcs", "ws", "new" },
    }
    for _, entry in ipairs(never) do
        local words = words_of(entry)
        local remote = reg:declared(words)
        eq({ table.concat(words, " "), remote }, { table.concat(words, " "), false })
    end

    -- Expect these commands to require a workspace
    local guarded = {
        { "project", "init" },
        "push",
        "pull",
        { "vcs", "push" },
        { "vcs", "pull" },
        { "vcs", "follow" },
        { "project", "tools", "install" },
    }
    for _, entry in ipairs(guarded) do
        local words = words_of(entry)
        local _, requires = reg:declared(words)
        local name = table.concat(words, " ")
        eq({ name, requires }, { name, { "workspace" } })
    end

    -- Expect these commands to require a workspace and refuse the lead role
    local lead_guarded = { "fmt", { "vcs", "land" }, { "vcs", "abandon" }, { "board", "land" } }
    for _, entry in ipairs(lead_guarded) do
        local words = words_of(entry)
        local _, requires = reg:declared(words)
        local name = table.concat(words, " ")
        eq({ name, requires }, { name, { "workspace", "lead" } })
    end

    -- Expect board status to require nothing
    local _, requires = reg:declared({ "board", "status" })
    eq(requires, {})
end)

local function stripping_project()
    return project({
        ["p/land.luau"] = luau(
            table.concat({
                '    summary = "Land.",',
                "    globals = false,",
                '    args = { { name = "words", list = true } },',
                "    pass_unknown = true,",
                "",
            }, "\n"),
            '        print("got", table.concat(args.words, ","), ctx.verbose)'
        ),
        ["own.luau"] = luau(
            table.concat({
                '    summary = "Own.",',
                '    flags = { { name = "quick", short = "q", kind = "boolean" } },',
            }, "\n"),
            '        print("own", tostring(opts.quick), ctx.verbose)'
        ),
    })
end

local function without_trace(out)
    -- Start the kept lines
    local kept = {}

    -- Keep each line that is not a trace line
    for line in out:gmatch("[^\n]*\n") do
        if line:sub(1, 2) ~= "+ " then
            kept[#kept + 1] = line
        end
    end

    -- Join the kept lines
    return table.concat(kept)
end

test("a command that opts out of the globals gets every stripped word back in place", function()
    -- Make a project with a command that opts out of the globals
    local root = stripping_project()

    -- Put a stripped word back before the subcommand
    eq(dev(root, { "p", "-q", "land" }), "got\t-q\t0\n")

    -- Put every word back after the subcommand
    eq(dev(root, { "p", "land", "a", "-q", "-v", "b" }), "got\ta,-q,-v,b\t0\n")

    -- Put a repeated verbose word back once the trace lines are set aside
    eq(without_trace(dev(root, { "p", "-vv", "land", "a" })), "got\t-vv,a\t0\n")

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("verbosity words after -- are the command's words, stripped or not", function()
    -- Make a project with a command that opts out of the globals
    local root = stripping_project()

    -- Keep the words after -- untouched
    eq(dev(root, { "p", "land", "a", "--", "-q", "-v" }), "got\ta,-q,-v\t0\n")

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("a command that owns only -q keeps it and still counts -v", function()
    -- Make a project with a command that owns -q
    local root = stripping_project()

    -- Count -v beside the owned -q
    eq(dev(root, { "own", "-q", "-v" }), "own\ttrue\t1\n")
    eq(dev(root, { "own", "-v" }), "own\tfalse\t1\n")

    -- Give the owned -q twice as -qq
    eq(dev(root, { "own", "-qq" }), "own\ttrue\t0\n")

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("ctx.args holds the words after the path, argv keeps the dash", function()
    -- Write a command that prints its args, argv and passthrough
    local root = project({
        ["w.luau"] = luau(
            table.concat({
                '    summary = "W.",',
                '    args = { { name = "words", list = true } },',
                "    passthrough = true,",
            }, "\n"),
            '        print("ctx", table.concat(ctx.args, ","), table.concat(ctx.argv, ","), table.concat(ctx.passthrough, ","))'
        ),
    })

    -- Expect the words around -- and the passthrough after it
    eq(dev(root, { "w", "a", "--", "b" }), "ctx\ta,b\ta,--,b\tb\n")

    -- Expect an empty passthrough with no --
    eq(dev(root, { "w", "a" }), "ctx\ta\ta\t\n")

    -- Remove the project
    fs.remove(root, { recursive = true })
end)

test("a usage error prints the usage line drawn from the spec, for a user run", function()
    -- Make a project with a .luau and a .sh command
    local root, env = undeclared_project()

    -- Refuse an unknown flag on the .luau command with its usage line
    local out, code = dev(root, { "l", "--bogus" }, env)
    eq(code, 2)
    ok(out:find("dev l: Unknown flag --bogus", 1, true), out)
    ok(out:find("usage: dev l [--days] [words...]", 1, true), out)

    -- Refuse an unknown flag on the .sh command with its usage line
    out, code = dev(root, { "d", "--bogus" }, env)
    eq(code, 2)
    ok(out:find("usage: dev d [--days]", 1, true), out)
end)

local function short_form(...)
    local quoted = {}
    for _, word in ipairs({ ... }) do
        quoted[#quoted + 1] = string.format("%q", word)
    end
    return table.concat({
        'local command = require("@dev/command")',
        "return command({ short_for = { " .. table.concat(quoted, ", ") .. " } })",
        "",
    }, "\n")
end

test("a short form runs the leaf it names with the same arguments and exit code", function()
    -- Make a leaf under a folder and a top-level short form of it
    local root = project({
        ["grp/leaf.luau"] = luau(
            '    summary = "Leaf.",\n    args = { { name = "words", list = true } },',
            '        print(ctx.name, table.concat(args.words, ","))\n        return 5'
        ),
        ["go.luau"] = short_form("grp", "leaf"),
    })

    -- Expect the short form to print what the leaf does and exit as it does
    local out, code = dev(root, { "go", "a", "b" })
    eq(out, "grp leaf\ta,b\n")
    eq(code, 5)
    local direct, direct_code = dev(root, { "grp", "leaf", "a", "b" })
    eq({ out, code }, { direct, direct_code })
    fs.remove(root, { recursive = true })
end)

test("a project override of a leaf answers its short form", function()
    -- Stand a short form for a built-in leaf and override that leaf in the project
    local root = project({
        ["go.luau"] = short_form("board", "ls"),
        ["board/ls.sh"] = echoing("project ls ran"),
    })

    -- Expect the override to run under the short form
    eq(dev(root, { "go" }), "project ls ran\n")
    fs.remove(root, { recursive = true })
end)

test("a short form follows the remote facts of its leaf", function()
    -- Make a leaf that never runs on a remote runner and a short form of it
    local root = project({
        ["grp/leaf.luau"] = luau(
            '    summary = "Leaf.",\n    remote = false,',
            '        print("leaf ran")'
        ),
        ["go.luau"] = short_form("grp", "leaf"),
    })

    -- Expect the plain run to work and --remote to be refused as the leaf's own is
    eq(dev(root, { "go" }), "leaf ran\n")
    local out, code = dev(root, { "--remote", "go" })
    eq(code, 2)
    ok(
        out:find("dev grp leaf: runs on this machine only, so --remote does not apply", 1, true),
        out
    )
    fs.remove(root, { recursive = true })
end)

test("a short form keeps every argument when its leaf takes -v as its own flag", function()
    -- Make a leaf that owns -v under a folder and a top-level short form of it
    local root = project({
        ["grp/leaf.luau"] = luau(
            table.concat({
                '    summary = "Leaf.",',
                "    globals = false,",
                '    flags = { { name = "verbose", short = "v", kind = "boolean" } },',
                '    args = { { name = "words", list = true } },',
            }, "\n"),
            '        print(tostring(opts.verbose), table.concat(args.words, ","))'
        ),
        ["go.luau"] = short_form("grp", "leaf"),
    })

    -- Expect the short form to pass the flag and both words as the full path does
    eq(dev(root, { "go", "-v", "a", "b" }), "true\ta,b\n")
    eq(dev(root, { "grp", "leaf", "-v", "a", "b" }), "true\ta,b\n")
    fs.remove(root, { recursive = true })
end)

local VCS_LEAVES = {
    { "pull" },
    { "push" },
    { "follow" },
    { "abandon" },
    { "branch", "ls" },
    { "branch", "archive" },
    { "branch", "prune" },
    { "tag", "rm" },
}

local function vcs_words(leaf)
    local words = { "vcs" }
    for _, word in ipairs(leaf) do
        words[#words + 1] = word
    end
    return words
end

test("the source control commands answer under dev vcs with the facts they had", function()
    -- Load the built-in registry
    local reg = registry.load(REPO, { warn = function() end }):view(registry.Source.BUILTIN)

    -- Expect each leaf to load under vcs with a script of its own
    for _, leaf in ipairs(VCS_LEAVES) do
        local words = vcs_words(leaf)
        local name = table.concat(words, " ")
        local row = reg:find(words)
        eq({ name, row ~= nil and row.broken }, { name, nil })
        ok(row.script, name)
    end

    -- Expect the remote and requires facts the top-level words declared
    for _, leaf in ipairs({ { "pull" }, { "push" }, { "follow" } }) do
        local remote, requires = reg:declared(vcs_words(leaf))
        eq({ leaf[1], remote, requires }, { leaf[1], false, { "workspace" } })
    end
    local remote, requires = reg:declared({ "vcs", "abandon" })
    eq({ remote, requires }, { nil, { "workspace", "lead" } })

    -- Expect the flags the words always took
    ok(table.concat(reg:flags({ "vcs", "push" }), " "):find("--tag", 1, true))
    ok(table.concat(reg:flags({ "vcs", "abandon" }), " "):find("--reason", 1, true))
end)

test("the old top level source control words name no command and exit 2", function()
    -- Expect the old group and leaf words to be unknown in the registry
    local reg = registry.load(REPO, { warn = function() end }):view(registry.Source.BUILTIN)
    for _, words in ipairs({ { "follow" }, { "abandon" }, { "branch" }, { "tag" } }) do
        eq({ words[1], reg:find(words) }, { words[1], nil })
    end

    -- Expect a run of each old word to exit 2 as an unknown command
    local root = project({})
    for _, words in ipairs({
        { "follow" },
        { "abandon", "101" },
        { "branch", "ls" },
        { "tag", "rm", "x" },
    }) do
        local out, code = dev(root, words)
        eq({ words[1], code }, { words[1], 2 })
        ok(out:find("unknown command " .. words[1], 1, true), out)
    end
    fs.remove(root, { recursive = true })
end)

test("dev jj names no command and nor does its old verb, and both exit 2", function()
    -- Expect the jj group to be unknown in the registry
    local reg = registry.load(REPO, { warn = function() end }):view(registry.Source.BUILTIN)
    eq({ reg:find({ "jj" }), reg:find({ "jj", "cheat" }) }, {})

    -- Expect a run of each word to exit 2 as an unknown command
    local root = project({})
    for _, words in ipairs({ { "jj" }, { "jj", "cheat" } }) do
        local out, code = dev(root, words)
        eq({ table.concat(words, " "), code }, { table.concat(words, " "), 2 })
        ok(out:find("unknown command jj", 1, true), out)
    end
    fs.remove(root, { recursive = true })
end)

test("dev pull and dev push are short forms of their vcs leaves", function()
    -- Override the vcs leaves in a project with the flags and arguments of the built-ins
    local spec = '    summary = "Mine.",\n'
    local root = project({
        ["vcs/push.luau"] = luau(
            spec
                .. '    flags = { { name = "tag", kind = "string", repeatable = true } },\n'
                .. '    args = { { name = "remote", list = true } },',
            table.concat({
                '        local tags = table.concat(opts.tag or {}, ",")',
                '        print("push", tags, table.concat(args.remote or {}, ","))',
            }, "\n")
        ),
        ["vcs/pull.luau"] = luau(spec, '        print("pull ran")'),
    })

    -- Expect the short forms to run the overrides with the same arguments, --tag included
    eq(dev(root, { "push", "--tag", "v1", "--tag", "v2", "origin" }), "push\tv1,v2\torigin\n")
    eq(dev(root, { "vcs", "push", "--tag", "v1" }), "push\tv1\t\n")
    eq(dev(root, { "pull" }), "pull ran\n")

    -- Expect the short form of the built-in to answer with its leaf's help under its own heading
    local out = dev(REPO, { "help", "push" })
    ok(out:find("^dev push %(short for dev vcs push%)\n"), out)
    out = dev(REPO, { "pull", "--help" })
    ok(out:find("^dev pull %(short for dev vcs pull%)\n"), out)
    fs.remove(root, { recursive = true })
end)

local SELF_LEAVES = { "upgrade", "config", "completion" }

test("the commands on dev itself answer under dev self with the facts they had", function()
    -- Load the built-in registry
    local reg = registry.load(REPO, { warn = function() end }):view(registry.Source.BUILTIN)

    -- Expect each leaf to load under self with a script of its own and the remote fact it had
    for _, leaf in ipairs(SELF_LEAVES) do
        local name = "self " .. leaf
        local row = reg:find({ "self", leaf })
        eq({ name, row ~= nil and row.broken }, { name, nil })
        ok(row.script, name)
        local remote, requires = reg:declared({ "self", leaf })
        eq({ name, remote, requires }, { name, false, {} })
    end

    -- Expect the arguments the words always took
    local help = dev(REPO, { "self", "completion", "--help" })
    ok(help:find("dev self completion", 1, true), help)
end)

test("the old config and completion words name no command and exit 2", function()
    -- Expect the old leaf words to be unknown in the registry
    local reg = registry.load(REPO, { warn = function() end }):view(registry.Source.BUILTIN)
    for _, word in ipairs({ "config", "completion" }) do
        eq({ word, reg:find({ word }) }, { word, nil })
    end

    -- Expect a run of each old word to exit 2 as an unknown command
    local root = project({})
    for _, words in ipairs({ { "config" }, { "completion", "bash" } }) do
        local out, code = dev(root, words)
        eq({ words[1], code }, { words[1], 2 })
        ok(out:find("unknown command " .. words[1], 1, true), out)
    end
    fs.remove(root, { recursive = true })
end)

test("dev doctor stays at the top and dev self doctor names no command", function()
    -- Expect doctor at the top to load with the facts it had
    local reg = registry.load(REPO, { warn = function() end }):view(registry.Source.BUILTIN)
    local row = reg:find({ "doctor" })
    eq(row ~= nil and row.broken, nil)
    ok(row.script)
    local remote = reg:declared({ "doctor" })
    eq(remote, false)
    ok(table.concat(reg:flags({ "doctor" }), " "):find("--profile", 1, true))
    eq(reg:find({ "self", "doctor" }), nil)

    -- Expect dev doctor to answer its help and dev self doctor to exit 2
    local root = project({})
    local help = dev(root, { "doctor", "--help" })
    ok(help:find("dev doctor", 1, true), help)
    local out, code = dev(root, { "self", "doctor" })
    eq({ code, out:find("doctor", 1, true) ~= nil }, { 2, true })
    fs.remove(root, { recursive = true })
end)

test("dev upgrade is a short form of dev self upgrade", function()
    -- Override the self leaf in a project with a script that echoes its arguments
    local root = project({
        ["self/upgrade.luau"] = luau(
            '    summary = "Mine.",\n    args = { { name = "to", list = true } },',
            '        print("upgrade", table.concat(args.to or {}, ","))'
        ),
    })

    -- Expect the short form and the full words to run the override with the same arguments
    eq(dev(root, { "upgrade", "a", "b" }), "upgrade\ta,b\n")
    eq(dev(root, { "self", "upgrade", "a", "b" }), "upgrade\ta,b\n")

    -- Expect the short form of the built-in to answer with its leaf's help under its own heading
    local out = dev(REPO, { "upgrade", "--help" })
    ok(out:find("^dev upgrade %(short for dev self upgrade%)\n"), out)
    fs.remove(root, { recursive = true })
end)

local function unconverted_project(file, source)
    -- Write a lint that declares no checks, by default one that prints the words after --
    local lint = source
        or luau(
            table.concat({ '    summary = "Lint it.",', "    passthrough = true," }, "\n"),
            table.concat({
                '        require("@dev/fs").write(require("@dev/os").getenv("MARKER"), "")',
                '        print("ran", table.concat(ctx.passthrough or {}, ","))',
            }, "\n")
        )
    local root = project({ [file or "lint.luau"] = lint })
    return root, { MARKER = root .. "/marker" }
end

test("an unconverted lint lists as one heavy check named hook", function()
    -- List the table of a lint that declares no checks
    local root, env = unconverted_project()
    local out, code = dev(root, { "lint", "--list" }, env)
    eq(code, 0, out)
    eq(out, "hook  project  heavy  tree\n")

    -- Explain the check, which starts no lint
    out, code = dev(root, { "lint", "--explain", "hook" }, env)
    eq(code, 0, out)
    ok(
        out:find(
            "description: The project lint, run as one check until it declares its checks.",
            1,
            true
        ),
        out
    )
    ok(not marked(root), "lint ran")
end)

test("an unconverted lint still gets its own words", function()
    -- Run it bare
    local root, env = unconverted_project()
    local out, code = dev(root, { "lint" }, env)
    eq(code, 0, out)
    eq(out, "ran\t\n")
    ok(marked(root), "lint did not run")

    -- Pass a --skip of its own after --, which reaches it unchanged beside other words
    out, code = dev(root, { "lint", "--", "--skip", "x", "-q", "--anything" }, env)
    eq(code, 0, out)
    eq(out, "ran\t--skip,x,-q,--anything\n")

    -- Select the hook check by word, which runs it the same way
    out, code = dev(root, { "lint", "--only", "hook", "--", "--skip", "x" }, env)
    eq(code, 0, out)
    eq(out, "ran\t--skip,x\n")
end)

test("a selection without the hook check never starts it", function()
    -- Skip the check by its word and by its category
    local root, env = unconverted_project()
    for _, word in ipairs({ "hook", "project" }) do
        local out, code = dev(root, { "lint", "--skip", word }, env)
        eq(code, 2, out)
        ok(out:find("The selection leaves no check to run.", 1, true), out)
    end

    -- Refuse a word that names nothing
    local out, code = dev(root, { "lint", "--only", "nope" }, env)
    eq(code, 2, out)
    ok(out:find("The word nope names no check and no category.", 1, true), out)
    out, code = dev(root, { "lint", "--explain", "nope" }, env)
    eq(code, 2, out)

    -- Expect no run to have started the lint
    ok(not marked(root), "lint ran")
end)

test("a path leaves the hook check out and names it", function()
    -- Name a file beside the hook check
    local root, env = unconverted_project()
    assert(fs.write(root .. "/a.txt", "x\n"))
    local out, code = dev(root, { "lint", "a.txt" }, env)
    eq(code, 2, out)
    ok(out:find("A path leaves out the tree and change checks: hook.", 1, true), out)

    -- Name a revision beside it
    out, code = dev(root, { "lint", "--rev", "@" }, env)
    eq(code, 2, out)
    ok(out:find("A revision leaves out the tree and change checks: hook.", 1, true), out)

    -- Name the hook check beside a path, which the table refuses by name
    out, code = dev(root, { "lint", "--only", "hook", "a.txt" }, env)
    eq(code, 2, out)
    ok(out:find("The check hook judges the tree and cannot run beside a path.", 1, true), out)
    ok(not marked(root), "lint ran")
end)

test("an unconverted lint that fails fails the hook check with its code", function()
    -- Make a lint that leaves a marker and exits 3
    local root, env = unconverted_project(
        "lint.luau",
        luau(
            '    summary = "Lint it.",',
            table.concat({
                '        require("@dev/fs").write(require("@dev/os").getenv("MARKER"), "")',
                "        return 3",
            }, "\n")
        )
    )

    -- Expect its code to end the run
    local out, code = dev(root, { "lint" }, env)
    eq(code, 3, out)
    ok(marked(root), "lint did not run")
end)

test("an unconverted lint with arguments of its own keeps them and still lists hook", function()
    -- Make a lint that takes words of its own
    local root, env = unconverted_project(
        "lint.luau",
        luau(
            table.concat({
                '    summary = "Lint it.",',
                '    args = { { name = "words", list = true } },',
            }, "\n"),
            '        print("ran", table.concat(args.words or {}, ","))'
        )
    )

    -- Expect the words to reach it and no path to be read from them
    local out, code = dev(root, { "lint", "a", "b" }, env)
    eq(code, 0, out)
    eq(out, "ran\ta,b\n")

    -- Expect the table to list the hook check all the same
    out, code = dev(root, { "lint", "--list" }, env)
    eq(code, 0, out)
    eq(out, "hook  project  heavy  tree\n")
end)

test("a shell lint is not wrapped", function()
    -- Make a shell lint that declares no checks
    local root, env = unconverted_project("lint.sh", "#!/usr/bin/env bash\n# Lint it.\necho sh\n")

    -- Expect it to run as before and to refuse the flags of the table
    eq(dev(root, { "lint" }, env), "sh\n")
    local out, code = dev(root, { "lint", "--list" }, env)
    eq(code, 2, out)
    ok(out:find("Unknown flag --list", 1, true), out)
end)

test("a lint with a flag of dev's own name and another command are not wrapped", function()
    -- Make a lint with a skip flag of its own and no table
    local root = project({
        ["lint.luau"] = luau(
            '    summary = "Lint it.",\n    flags = { { name = "skip", list = true } },',
            '        print("own", table.concat(opts.skip or {}, ","))'
        ),
        ["fmt.luau"] = luau('    summary = "Format it.",', '        print("fmt")'),
    })

    -- Expect the skip flag to stay the lint's own and dev to add no other flag
    local out, code = dev(root, { "lint", "--skip", "x" })
    eq(code, 0, out)
    eq(out, "own\tx\n")
    out, code = dev(root, { "lint", "--list" })
    eq(code, 2, out)
    ok(out:find("Unknown flag --list", 1, true), out)

    -- Expect a command that is not lint to get no table either
    out, code = dev(root, { "fmt", "--list" })
    eq(code, 2, out)
    ok(out:find("Unknown flag --list", 1, true), out)
end)

test("a lint built on the table is not wrapped", function()
    -- Make a lint that declares a table and the words `only` and `skip` itself
    local root = project({
        ["lint.luau"] = luau(
            table.concat({
                '    summary = "Lint it.",',
                "    checks = {",
                '        { word = "fmt", category = "tools", judges = "tree",',
                '          description = "Fmt.", run = function() end },',
                "    },",
                '    flags = { { name = "only", list = true }, { name = "skip", list = true } },',
            }, "\n"),
            '        print("own", table.concat(opts.only or {}, ","))'
        ),
    })

    -- Expect its own table to run, with no hook check in the words it takes
    local out, code = dev(root, { "lint", "--only", "fmt" })
    eq(code, 0, out)
    eq(out, "own\tfmt\nRan here: fmt. Ran on ci: none. Left out: none.\n")
    out, code = dev(root, { "lint", "--only", "hook" })
    eq(code, 0, out)
    eq(out, "own\thook\n")

    -- Expect no flag of dev's to have been added to it
    out, code = dev(root, { "lint", "--list" })
    eq(code, 2, out)
    ok(out:find("Unknown flag --list", 1, true), out)
end)

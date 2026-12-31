--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local runtime = require("@dev/runtime")
local support = require("./support")

local function project(files)
    local root = support.tempdir()
    for name, source in pairs(files) do
        local path = root .. "/" .. (name:find("^help/") and ".dev/" or ".dev/commands/") .. name
        if name:find("^docs/") or name:find("^luau/") then
            path = root .. "/" .. name
        end
        assert(fs.mkdir(fs.dirname(path), { parents = true }))
        assert(fs.write(path, source))
        if name:find("%.sh$") then
            assert(dev_os.run({ "chmod", "755", path }) == 0, "chmod failed")
        end
    end
    return root
end

local function dev(root, args)
    local argv = { runtime.exe }
    for _, word in ipairs(args) do
        argv[#argv + 1] = word
    end
    return dev_os.capture(argv, { cwd = root, stderr = "null" })
end

local function complete(root, words)
    local args = { "__complete", "--" }
    for _, word in ipairs(words) do
        args[#args + 1] = word
    end
    return dev(root, args)
end

local function values(out)
    local list = {}
    for line in out:gmatch("[^\n]+") do
        list[#list + 1] = line:match("^[^\t]*")
    end
    return list
end

local SPEC = table.concat({
    'return require("@dev/command")({',
    '    summary = "Wait for a thing",',
    "    flags = {",
    '        { name = "wait", short = "w", kind = "number", default = 30, help = "Seconds to wait" },',
    '        { name = "mode", kind = "string", choices = { "fast", "slow" } },',
    '        { name = "label", kind = "string", complete = { "red", "green" } },',
    "    },",
    '    args = { { name = "card", required = true, complete = function() return { "alpha", "beta" } end } },',
    "    run = function() return 0 end,",
    "})",
    "",
}, "\n")

local FILE_SPEC = table.concat({
    'return require("@dev/command")({',
    '    summary = "Take a file",',
    '    args = { { name = "path", complete = "file" } },',
    "    run = function() return 0 end,",
    "})",
    "",
}, "\n")

local function has(list, word)
    for _, value in ipairs(list) do
        if value == word then
            return true
        end
    end
    return false
end

test("a command word completes with its summary and a prefix filters", function()
    -- Make a project with one command
    local root = project({
        ["a.sh"] = table.concat({ "#!/usr/bin/env bash", "# A command.", "" }, "\n"),
    })

    -- Complete the command word with its summary
    ok(dev(root, { "__complete", "--", "" }):find("\na\tA command%.\n"))

    -- Keep only the commands that start with the prefix
    local found = values(complete(root, { "a" }))
    ok(has(found, "a"), table.concat(found, ","))
    for _, value in ipairs(found) do
        eq(value:sub(1, 1), "a")
    end

    -- Complete nothing for a prefix no command has
    eq(values(complete(root, { "zz" })), {})
end)

test("hidden commands and helpers are never completed", function()
    local root = project({
        ["q.sh"] = table.concat({ "#!/usr/bin/env bash", "# Quiet.", "# hidden", "" }, "\n"),
    })
    ok(not complete(root, { "" }):find("\nq\t") and not complete(root, { "" }):find("^q\t"))
    ok(not complete(root, { "" }):find("__complete", 1, true))
end)

test("a subcommand completes after its parent command", function()
    local out = complete(project({}), { "board", "mo" })
    eq(values(out), { "move" })
end)

test("help completion offers the members of a family after its subject", function()
    -- Make a project with a folder page of two members
    local root = project({
        ["help/fam/README.md"] = "# fam: A family\n",
        ["help/fam/one.md"] = table.concat(
            { "# fam one: First guide", "<!-- kind: guide -->", "" },
            "\n"
        ),
        ["help/fam/two.md"] = table.concat(
            { "# fam two: A reference", "<!-- kind: reference -->", "" },
            "\n"
        ),
    })

    -- Offer each member with its summary after the subject
    eq(values(complete(root, { "help", "fam", "" })), { "one", "two" })
    ok(complete(root, { "help", "fam", "" }):find("^one\tFirst guide\n"))

    -- Keep only the members that start with the prefix
    eq(values(complete(root, { "help", "fam", "t" })), { "two" })

    -- Offer the subject once at the first word, and none of its members
    local first = values(complete(root, { "help", "" }))
    local seen = 0
    for _, value in ipairs(first) do
        ok(value ~= "one" and value ~= "two", value)
        seen += if value == "fam" then 1 else 0
    end
    eq(seen, 1)
end)

test("flags, choices, a list and a function complete from the spec", function()
    -- Make a project with a command that has a spec
    local root = project({ ["w.luau"] = SPEC })

    -- Complete the flag names
    local flags = values(complete(root, { "w", "--" }))
    for _, flag in ipairs({ "--wait", "-w", "--mode", "--label", "--help" }) do
        ok(table.concat(flags, " "):find(flag, 1, true), flag)
    end

    -- Complete the values of choices, a list and a function
    eq(values(complete(root, { "w", "--mode", "" })), { "fast", "slow" })
    eq(values(complete(root, { "w", "--mode", "s" })), { "slow" })
    eq(values(complete(root, { "w", "--label", "" })), { "red", "green" })
    eq(values(complete(root, { "w", "--mode=f" })), { "--mode=fast" })
    eq(values(complete(root, { "w", "" })), { "alpha", "beta" })
    eq(values(complete(root, { "w", "--wait", "5", "b" })), { "beta" })
end)

test("global flags before the command word are skipped", function()
    local root = project({ ["w.luau"] = SPEC })
    eq(values(complete(root, { "-v", "--remote", "w", "--mode", "" })), { "fast", "slow" })
end)

test("a short form completes as its leaf", function()
    -- Make a leaf under a folder and a short form of it
    local root = project({
        ["grp/w.luau"] = SPEC,
        ["go.luau"] = 'return require("@dev/command")({ short_for = { "grp", "w" } })\n',
    })

    -- Complete the short form as a command word with the leaf's summary
    ok(dev(root, { "__complete", "--", "" }):find("\ngo\tWait for a thing\n", 1, true))

    -- Complete its flags, its flag values and its arguments from the leaf's spec
    local flags = table.concat(values(complete(root, { "go", "--" })), " ")
    for _, flag in ipairs({ "--wait", "-w", "--mode", "--label", "--help" }) do
        ok(flags:find(flag, 1, true), flag)
    end
    eq(values(complete(root, { "go", "--mode", "" })), { "fast", "slow" })
    eq(values(complete(root, { "go", "" })), { "alpha", "beta" })
end)

test("a provider that fails prints nothing and the command exits 0", function()
    -- Make a command whose provider does not exist
    local root = project({
        ["w.luau"] = SPEC:gsub(
            'complete = function%(%) return { "alpha", "beta" } end',
            'complete = "nosuch"'
        ),
    })

    -- Complete its argument
    local out, code = dev_os.capture(
        { runtime.exe, "__complete", "--", "w", "" },
        { cwd = root, stderr = "null" }
    )

    -- Print nothing and exit 0
    eq(out, "")
    eq(code, 0)
end)

test("the box provider prints nothing without ci", function()
    -- Make an empty project
    local root = project({})

    -- Complete a box name with ci off the path
    local out, code = dev_os.capture(
        { runtime.exe, "__complete", "--", "box", "show", "" },
        { cwd = root, stderr = "null", env = { PATH = "/usr/bin:/bin" } }
    )

    -- Print nothing and exit 0
    eq(out, "")
    eq(code, 0)
end)

test("the card cache gives ids and a stale one is not an error", function()
    -- Point the cache at a fresh directory
    local root = project({})
    local cache = support.tempdir()
    local board_card = require("@dev/complete/board_card")
    dev_os.setenv("XDG_CACHE_HOME", cache)

    -- Write a cache with one card and one stale line
    local file = board_card.cache_file(root)
    assert(fs.mkdir(fs.dirname(file), { parents = true }))
    assert(fs.write(file, table.concat({ os.time(), "8af0e001 A card", "not a card", "" }, "\n")))

    -- Read the card and skip the line
    local items = board_card.candidates({ root = root })
    eq(items, { { value = "8af0e001", desc = "A card" } })

    -- Restore the environment
    dev_os.setenv("XDG_CACHE_HOME", nil)
end)

test("dev self completion prints a script for each shell and refuses another", function()
    -- Make an empty project
    local root = project({})

    -- Print a script for each shell
    for _, shell in ipairs({ "bash", "zsh", "fish", "powershell" }) do
        local out, code = dev_os.capture(
            { runtime.exe, "self", "completion", shell },
            { cwd = root }
        )
        eq(code, 0)
        ok(out:find("__complete", 1, true), shell)
    end

    -- Refuse another shell and list the ones that exist
    local out, code = dev_os.capture(
        { runtime.exe, "self", "completion", "tcsh" },
        { cwd = root, stderr = "stdout" }
    )
    eq(code, 2)
    ok(out:find("bash, zsh, fish, powershell", 1, true), out)
end)

test("a completion script names dev self completion as the way to load it", function()
    -- Make an empty project
    local root = project({})

    -- Print each script and expect its load line to name dev self completion
    for _, shell in ipairs({ "bash", "zsh", "fish", "powershell" }) do
        local out = dev_os.capture({ runtime.exe, "self", "completion", shell }, { cwd = root })
        ok(out:find("dev self completion " .. shell, 1, true) ~= nil, shell)
    end
end)

test("help --check-topics reports a spec that declares -h and exits 1", function()
    -- Declare -h in a spec
    local root = project({
        ["a.luau"] = SPEC:gsub('name = "mode"', 'name = "x", short = "h"'),
    })

    -- Check the topics
    local out, code = dev_os.capture(
        { runtime.exe, "help", "--check-topics" },
        { cwd = root, stderr = "stdout" }
    )

    -- Report the spec and exit 1
    eq(code, 1)
    eq(
        out,
        ".dev/commands/a.luau:1: the spec declares -h or --help, which dev reserves before --\n"
    )
end)

test("the built-in topics are checked from disk when the project is dev itself", function()
    -- Make a project with a topic that names no command
    local root = project({
        ["luau/dev/cli.luau"] = "return {}\n",
        ["docs/bad.md"] = table.concat({ "# bad: A topic", "", "`dev nope`", "" }, "\n"),
    })

    -- Check the topics
    local out, code = dev_os.capture(
        { runtime.exe, "help", "--check-topics" },
        { cwd = root, stderr = "stdout" }
    )

    -- Report the bad topic and exit 1
    eq(code, 1)
    ok(out:find("docs/bad.md:3: `dev nope`: no command nope", 1, true), out)

    -- Flag only that one topic
    local flagged = 0
    for line in out:gmatch("[^\n]+") do
        if line:find("docs/", 1, true) then
            flagged = flagged + 1
        end
    end
    eq(flagged, 1, out)
end)

test("a project topic named like a built-in topic is reported", function()
    -- Name a project topic like a built-in one
    local root = project({
        ["help/commands.md"] = table.concat({ "# commands: Clash", "", "Text.", "" }, "\n"),
    })

    -- Check the topics
    local out, code = dev_os.capture(
        { runtime.exe, "help", "--check-topics" },
        { cwd = root, stderr = "stdout" }
    )

    -- Report the clash and exit 1
    eq(code, 1)
    ok(
        out:find(
            ".dev/help/commands.md:1: help page commands is also a built-in help page",
            1,
            true
        ),
        out
    )
end)

local function shim(root)
    -- Make a directory for the shim
    local bin = root .. "/shim"
    assert(fs.mkdir(bin, { parents = true }))

    -- Write a dev script that runs the real binary
    local path = bin .. "/dev"
    assert(
        fs.write(path, table.concat({ "#!/bin/sh", 'exec "' .. runtime.exe .. '" "$@"', "" }, "\n"))
    )
    assert(dev_os.run({ "chmod", "755", path }) == 0, "chmod failed")
    return bin
end

local function bash_words(root, script, words, cword, home)
    -- Quote each word for bash
    local bin = shim(root)
    local quoted = {}
    for _, word in ipairs(words) do
        quoted[#quoted + 1] = "'" .. word:gsub("'", "'\\''") .. "'"
    end

    -- Build a program that completes the words
    local program = table.concat({
        "source '" .. script .. "'",
        "COMP_WORDS=(" .. table.concat(quoted, " ") .. ")",
        "COMP_CWORD=" .. cword,
        "_dev_complete",
        'printf "%s\\n" "${COMPREPLY[@]}"',
    }, "\n")

    -- Run it with the shim first on the path
    return dev_os.capture({ "bash", "-c", program }, {
        cwd = root,
        env = { PATH = bin .. ":" .. dev_os.getenv("PATH"), HOME = home or root },
        stderr = "null",
    })
end

local function bash_script(root)
    local path = root .. "/dev-completion.bash"
    assert(fs.write(path, require("@dev/complete/scripts").for_shell("bash")))
    return path
end

test("the bash script joins a flag value split at the equals sign", function()
    local root = project({ ["w.luau"] = SPEC })
    local out = bash_words(root, bash_script(root), { "dev", "w", "--mode", "=", "f" }, 4)
    eq(values(out), { "fast" })
end)

local function script_for(root: string, shell: string): string
    local path = `{root}/dev-completion.{shell}`
    assert(fs.write(path, require("@dev/complete/scripts").for_shell(shell)))
    return path
end

local function shell_run(root: string, argv: { string }): (string, number)
    local bin = shim(root)
    return dev_os.capture(argv, {
        cwd = root,
        env = { PATH = `{bin}:{dev_os.getenv("PATH")}`, HOME = root },
        stderr = "stdout",
    })
end

test("the zsh script completes board mo to move after compinit", function()
    -- Load the script under zsh with compinit and stub the menu to print the candidates
    local root = project({})
    local program = table.concat({
        "autoload -Uz compinit && compinit -u -D",
        "_describe() { print -l -- ${(P)4%%:*} }",
        "words=(dev board mo)",
        "CURRENT=3",
        `source '{script_for(root, "zsh")}'`,
    }, "\n")
    local out, code = shell_run(root, { "zsh", "-f", "-c", program })

    -- Offer move
    eq(code, 0, out)
    ok(values(out)[1] == "move", out)
end)

test("the fish script completes board mo to move", function()
    -- Source the script under fish and complete the line
    local root = project({})
    local program = `source '{script_for(root, "fish")}'; complete -C 'dev board mo'`
    local out, code = shell_run(root, { "fish", "--no-config", "-c", program })

    -- Offer move
    eq(code, 0, out)
    ok(values(out)[1] == "move", out)
end)

test("the powershell script calls dev __complete and is not loaded", function()
    -- No ci image has pwsh, so the script is checked by its text only
    local script = require("@dev/complete/scripts").for_shell("powershell")
    ok(script:find("dev __complete", 1, true), script)
    ok(script:find("Register-ArgumentCompleter -Native -CommandName dev", 1, true), script)
end)

test("the bash script quotes a candidate that holds a space", function()
    -- Make a file with a space in its name
    local root = project({ ["w.luau"] = FILE_SPEC })
    assert(fs.write(root .. "/with space", ""))

    -- Complete a path prefix in bash
    local out = bash_words(root, bash_script(root), { "dev", "w", "wi" }, 2)

    -- Offer the file
    ok(out:find("with space", 1, true) ~= nil, out)
end)

test("the bash script expands a tilde after -C", function()
    -- Put a project with one command under the home
    local root = project({ ["w.luau"] = SPEC })
    local home = support.tempdir()
    assert(fs.mkdir(home .. "/x/.dev/commands", { parents = true }))
    assert(
        fs.write(
            home .. "/x/.dev/commands/zed.sh",
            table.concat({ "#!/usr/bin/env bash", "# Zed.", "" }, "\n")
        )
    )
    assert(dev_os.run({ "chmod", "755", home .. "/x/.dev/commands/zed.sh" }) == 0)

    -- Complete a command of that project through -C and a tilde
    local out = bash_words(root, bash_script(root), { "dev", "-C", "~/x", "z" }, 3, home)

    -- Offer the command
    eq(values(out), { "zed" })
end)

test("-C through the leading flags completes with that project's commands", function()
    local root = project({})
    local other = project({
        ["zed.sh"] = table.concat({ "#!/usr/bin/env bash", "# Zed.", "" }, "\n"),
    })
    ok(values(complete(root, { "-C", other, "z" }))[1] == "zed")
end)

test("a fresh refresh lock keeps a second Tab from starting another refresh", function()
    -- Point the cache at a fresh directory
    local board_card = require("@dev/complete/board_card")
    local root = support.tempdir()
    local cache = support.tempdir()
    dev_os.setenv("XDG_CACHE_HOME", cache)

    -- Hold a fresh refresh lock
    local file = board_card.cache_file(root)
    assert(fs.mkdir(fs.dirname(file), { parents = true }))
    assert(fs.write(file .. ".lock", tostring(os.time())))

    -- Complete a card and start no second refresh
    board_card.candidates({ root = root })
    eq(fs.read(file), nil)
    eq(fs.list(fs.dirname(file)), { fs.basename(file) .. ".guard", fs.basename(file) .. ".lock" })
end)

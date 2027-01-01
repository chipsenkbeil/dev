--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local fs = require("@dev/fs")
local host = require("@dev/host")
local project = require("@dev/project")
local registry = require("@dev/registry")
local support = require("./support")

local function scripted(dir, rel, text, mode)
    local path = fs.join(dir, rel)
    assert(fs.mkdir(fs.dirname(path), { parents = true }))
    assert(fs.write(path, text))
    assert(os.run({ "chmod", mode or "755", path }) == 0, "chmod failed")
    return path
end

local function words(rows)
    local names = {}
    for _, row in ipairs(rows) do
        names[#names + 1] = row.name
    end
    return names
end

local function described(text)
    return table.concat({ "#!/usr/bin/env bash", "# " .. text, "" }, "\n")
end

local SPEC_A = table.concat({
    'local command = require("@dev/command")',
    "return command({",
    '    summary = "From the Luau command.",',
    '    flags = { { name = "lua", kind = "boolean" } },',
    "    run = function() end,",
    "})",
    "",
}, "\n")

local function make_project()
    local root = support.tempdir()
    scripted(root, ".dev/commands/a.sh", described("From the shell script."))
    scripted(root, ".dev/commands/a.luau", SPEC_A, "644")
    scripted(
        root,
        ".dev/commands/n/x.sh",
        table.concat({ "#!/usr/bin/env bash", "# Sub x.", "# group: Mine", "" }, "\n")
    )
    scripted(
        root,
        ".dev/commands/n/y.sh",
        table.concat({ "#!/usr/bin/env bash", "# Hidden sub.", "# hidden", "" }, "\n")
    )
    scripted(
        root,
        ".dev/commands/h.sh",
        table.concat({ "#!/usr/bin/env bash", "# Helper.", "# hidden", "" }, "\n")
    )
    scripted(
        root,
        ".dev/commands/quiet.sh",
        table.concat({ "#!/usr/bin/env bash", "# Quiet one.", "# hidden", "" }, "\n")
    )
    scripted(root, ".dev/commands/off.sh", described("Not executable."), "644")
    return root
end

test(".luau beats .sh and needs no exec bit, while an unexecutable .sh is no command", function()
    local root = make_project()
    scripted(root, ".dev/commands/a.ps1", "# From powershell.\n", "644")
    local reg = registry.load(root)
    local row = reg:find({ "a" })
    eq(row.lang, "luau")
    eq(row.desc, "From the Luau command.")
    eq(row.kind, "local")
    eq(reg:find({ "off" }), nil)
    eq(reg:flags({ "a" }), { "--lua" })
    fs.remove(root, { recursive = true })
end)

test("on Windows an unexecutable .sh command lists, and on Linux it still does not", function()
    -- Load the project as Linux does and expect the unexecutable script to be skipped
    local root = make_project()
    eq(registry.load(root):find({ "off" }), nil)

    -- Load it as Windows does and expect the script to list with no exec bit
    local saved = os.getenv("DEV_HOST_KERNEL")
    os.setenv("DEV_HOST_KERNEL", host.Kernel.WINDOWS)
    local ok_load, row = pcall(function()
        return registry.load(root):find({ "off" })
    end)
    os.setenv("DEV_HOST_KERNEL", saved)
    assert(ok_load, row)
    eq(row and row.lang, registry.Lang.SH)
    fs.remove(root, { recursive = true })
end)

test("a .sh command beats a .ps1 command and a .lua file is refused", function()
    -- Shadow and mislabel commands with lower-priority and wrongly named files
    local root = make_project()
    scripted(root, ".dev/commands/b.ps1", "# Powershell b.\n", "644")
    scripted(root, ".dev/commands/b.sh", described("Shell b."))
    scripted(root, ".dev/commands/c.lua", "return {}\n", "644")

    -- Load the project while collecting every warning it raises
    local warned = {}
    local reg = registry.load(root, {
        warn = function(message: string)
            warned[#warned + 1] = message
        end,
    })

    -- Check the shell script wins and the .lua file is refused with a warning
    eq(reg:find({ "b" }).lang, "sh")
    eq(reg:find({ "c" }), nil)
    eq(warned, {
        "Command files end in .luau, not .lua: " .. root .. "/.dev/commands/c.lua.",
    })
    fs.remove(root, { recursive = true })
end)

test(
    "a directory with commands is a parent command whose subs leave out the hidden ones",
    function()
        local root = make_project()
        local reg = registry.load(root)
        ok(reg:is_parent("n"), "n should be a parent command")
        eq(words(reg:subs("n")), { "n x" })
        eq(reg:find({ "n", "y" }).desc, "Hidden sub.")
        eq(reg:find({ "n", "y" }).hidden, true)
        eq(reg:find({ "n" }).group, "Mine")
        eq(reg:find({ "n" }).desc, "x")
        eq(reg:is_parent("a"), false)
        eq(reg:subs("a"), {})
        fs.remove(root, { recursive = true })
    end
)

test("verbose_count counts the v letters and --verbose, and nothing else", function()
    eq(registry.verbose_count("-v"), 1)
    eq(registry.verbose_count("-vv"), 2)
    eq(registry.verbose_count("-vvv"), 3)
    eq(registry.verbose_count("--verbose"), 1)
    eq(registry.verbose_count("plain"), nil)
end)

test("DESCRIPTION supplies a parent command's description", function()
    local root = make_project()
    assert(
        fs.write(
            root .. "/.dev/commands/n/DESCRIPTION",
            table.concat({ "The n parent command", "second line", "" }, "\n")
        )
    )
    eq(registry.load(root):find({ "n" }).desc, "The n parent command")
    fs.remove(root, { recursive = true })
end)

test("commands lists builtins, then project commands, and lists hidden ones", function()
    -- Load every command the registry lists
    local root = make_project()
    local rows = registry.load(root):commands()
    local names = words(rows)

    -- Check builtins come first and project commands follow, hidden ones included
    eq(rows[1].source, registry.Source.BUILTIN)
    eq({ table.unpack(names, #names - 3) }, { "a", "h", "quiet", "n" })
    eq(registry.load(root):find({ "h" }).desc, "Helper.")

    -- Check the unexecutable script is not listed
    local seen = {}
    for _, name in ipairs(names) do
        seen[name] = true
    end
    eq(seen.off, nil)
    fs.remove(root, { recursive = true })
end)

test("a hidden header and a group header place a local command", function()
    local root = make_project()
    local reg = registry.load(root)
    eq(reg:find({ "quiet" }).hidden, true)
    eq(reg:find({ "quiet" }).group, fs.basename(root))
    eq(reg:find({ "a" }).hidden, false)
    eq(reg:find({ "lint" }).group, "Check your work")
    fs.remove(root, { recursive = true })
end)

local function with_global(files, run)
    -- Make a config home to hold the global commands
    local home = support.tempdir()
    local dir = home .. "/dev/commands"

    -- Write each global script under it
    for rel, text in pairs(files) do
        scripted(dir, rel, text)
    end

    -- Run the body with that home as the config directory
    support.with_env("XDG_CONFIG_HOME", home, function()
        run(dir)
    end)

    -- Remove the home again
    fs.remove(home, { recursive = true })
end

test("a global script answers a command the project lacks", function()
    local root = make_project()
    with_global({
        ["hello.sh"] = described("Say hello."),
        ["g/sub.sh"] = described("Global sub."),
    }, function(dir: string)
        local reg = registry.load(root)
        local row = reg:find({ "hello" })
        eq(row.source, registry.Source.GLOBAL)
        eq(row.kind, "local")
        eq(row.script, dir .. "/hello.sh")
        eq(row.desc, "Say hello.")
        eq(reg:find({ "g", "sub" }).source, registry.Source.GLOBAL)
        eq(reg:is_parent("g"), true)
        eq(reg:find({ "a" }).source, registry.Source.PROJECT)
        eq(reg:find({ "lint" }).source, registry.Source.BUILTIN)
        eq(registry.relative(row, root), "hello.sh")
    end)
    fs.remove(root, { recursive = true })
end)

test("a project script beats a global script", function()
    local root = make_project()
    scripted(root, ".dev/commands/lint.sh", described("Project lint."))
    scripted(root, ".dev/commands/both.sh", described("Project both."))
    with_global({
        ["lint.sh"] = described("Global lint."),
        ["both.sh"] = described("Global both."),
        ["n/x.sh"] = described("Global x."),
        ["n/more.sh"] = described("Global more."),
    }, function()
        local reg = registry.load(root)
        eq(reg:find({ "both" }).desc, "Project both.")
        eq(reg:find({ "both" }).source, registry.Source.PROJECT)
        eq(reg:find({ "lint" }).desc, "Project lint.")
        eq(reg:find({ "n", "x" }).desc, "Sub x.")
        eq(reg:find({ "n", "x" }).source, registry.Source.PROJECT)
        eq(reg:find({ "n", "more" }).source, registry.Source.GLOBAL)
        eq(words(reg:subs("n")), { "n x", "n more" })
    end)
    fs.remove(root, { recursive = true })
end)

test("a global script replaces a built-in subcommand", function()
    local root = make_project()
    with_global({
        ["project/tools/install.sh"] = table.concat({
            "#!/usr/bin/env bash",
            "# Global install.",
            "# flag: mine kind=boolean",
            "",
        }, "\n"),
    }, function()
        local reg = registry.load(root)
        local row = reg:find({ "project", "tools", "install" })
        eq(row.kind, "override")
        eq(row.source, registry.Source.GLOBAL)
        eq(row.desc, "Global install.")
        eq(reg:flags({ "project", "tools", "install" }), { "--mine" })
        eq(reg:shadowed_flags({ "project", "tools", "install" })[1], "--dry-run")
        scripted(root, ".dev/commands/project/tools/install.sh", described("Project install."))
        local project_row = registry.load(root):find({ "project", "tools", "install" })
        eq(project_row.source, registry.Source.PROJECT)
        eq(project_row.desc, "Project install.")
    end)
    fs.remove(root, { recursive = true })
end)

test("a builtin word answers from the built-ins under an override", function()
    local root = make_project()
    scripted(root, ".dev/commands/lint.sh", described("Project lint."))
    with_global({
        ["board/ls.sh"] = described("Global ls."),
    }, function()
        -- Reach a built-in command that a project script overrides
        local reg = registry.load(root)
        eq(reg:find({ "lint" }).kind, "override")
        local row = reg:find({ "builtin:lint" })
        eq(row.kind, registry.Kind.BUILTIN)
        eq(row.words, { "lint" })

        -- Reach a built-in subcommand that a global script overrides
        eq(reg:find({ "board", "ls" }).kind, "override")
        local sub = reg:find({ "builtin:board", "ls" })
        eq(sub.kind, registry.Kind.BUILTIN)
        eq(sub.words, { "board", "ls" })

        -- Report a word the built-ins lack, with the reason
        local missing, reason = reg:find({ "builtin:a" })
        eq(missing, nil)
        eq(reason, "no builtin command a")

        -- Read the built-in flags and subcommands past the override
        eq(reg:flags({ "builtin:board", "ls" })[1], "--column")
        local listed = {}
        for _, name in ipairs(words(reg:subs({ "builtin:board" }))) do
            listed[name] = true
        end
        eq(listed["board status"], true)
        eq(listed["board ls"], true)
    end)
    fs.remove(root, { recursive = true })
end)

test("a command file and a folder of one name in two layers refuse", function()
    local root = make_project()
    scripted(root, ".dev/commands/g.sh", described("Project g."))
    scripted(root, ".dev/commands/machine.sh", described("Project machine."))
    scripted(root, ".dev/commands/p/sub.sh", described("Project sub."))
    with_global({
        ["g/sub.sh"] = described("Global sub."),
        ["p.sh"] = described("Global p."),
    }, function(dir: string)
        -- Load the project while collecting every warning it raises
        local warned = {}
        local reg = registry.load(root, {
            warn = function(message: string)
                warned[#warned + 1] = message
            end,
        })

        -- Refuse a project file over a global folder
        local row = reg:find({ "g" })
        eq(
            row.broken,
            "The name g is both the command file "
                .. root
                .. "/.dev/commands/g.sh and the folder "
                .. dir
                .. "/g. A name is a command or a group, never both, so rename one."
        )
        eq({ reg:spec(row) }, { nil, row.broken, nil })
        eq(reg:find({ "g", "sub" }), nil)

        -- Refuse a global file under a project folder
        eq(
            reg:find({ "p" }).broken,
            "The name p is both the command file "
                .. dir
                .. "/p.sh and the folder "
                .. root
                .. "/.dev/commands/p. A name is a command or a group, never both, so rename one."
        )

        -- Refuse a project file over a built-in group, and warn of no shadowed folder
        local machine = reg:find({ "machine" })
        ok(
            machine.broken
                and machine.broken:find("The name machine is both the command file ", 1, true),
            tostring(machine.broken)
        )
        eq(machine.parent, false)
        eq(reg:find({ "machine", "ls" }), nil)
        eq(warned, {})
    end)
    fs.remove(root, { recursive = true })
end)

test("a global word skips the project script of its name", function()
    local root = make_project()
    scripted(root, ".dev/commands/both.sh", described("Project both."))
    scripted(root, ".dev/commands/lint.sh", described("Project lint."))
    with_global({
        ["both.sh"] = described("Global both."),
        ["n/more.sh"] = described("Global more."),
    }, function(dir: string)
        -- Reach the global script that a project script shadows
        local reg = registry.load(root)
        local row = reg:find({ "global:both" })
        eq(row.source, registry.Source.GLOBAL)
        eq(row.script, dir .. "/both.sh")
        eq(row.desc, "Global both.")
        eq(reg:find({ "both" }).source, registry.Source.PROJECT)

        -- List only the global subcommands of a parent
        eq(words(reg:subs({ "global:n" })), { "n more" })

        -- Report words the global commands lack, with the reason
        local missing, reason = reg:find({ "global:a" })
        eq(missing, nil)
        eq(reason, "no global command a")
        _, reason = reg:find({ "global:lint" })
        eq(reason, "no global command lint")
    end)
    fs.remove(root, { recursive = true })
end)

test("another prefix is an unknown source and the sentence names it", function()
    -- Look up a word under a source that does not exist
    local reg = registry.load(make_project())
    local row, reason = reg:find({ "project:a" })
    eq(row, nil)
    eq(reason, "unknown source project")

    -- Phrase each reason as a sentence naming the source or command
    eq(registry.sentence(reason), "The source project is not builtin or global.")
    eq(registry.sentence("no builtin command x y"), "The built-in commands have no command x y.")
    eq(registry.sentence("no global command x"), "The global commands have no command x.")

    -- Split a prefixed word into its source and name
    eq({ registry.split("builtin:lint") }, { registry.Source.BUILTIN, "lint" })
    eq({ registry.split("lint") }, {})
end)

test("the override row names the replaced source", function()
    local root = make_project()
    scripted(root, ".dev/commands/lint.sh", described("My lint."))
    scripted(root, ".dev/commands/project/tools/install.sh", described("Project install."))
    scripted(root, ".dev/commands/shared.sh", described("Project shared."))
    scripted(root, ".dev/commands/own.sh", described("Own."))
    with_global({
        ["fmt.sh"] = described("Global fmt."),
        ["shared.sh"] = described("Global shared."),
        ["project/tools/check.sh"] = described("Global check."),
    }, function()
        local reg = registry.load(root)
        eq(reg:find({ "lint" }).replaces, registry.Source.BUILTIN)
        eq(reg:find({ "fmt" }).replaces, registry.Source.BUILTIN)
        eq(reg:find({ "fmt" }).source, registry.Source.GLOBAL)
        eq(reg:find({ "project", "tools", "install" }).replaces, registry.Source.BUILTIN)
        eq(reg:find({ "project", "tools", "check" }).replaces, registry.Source.BUILTIN)
        eq(reg:find({ "shared" }).replaces, registry.Source.GLOBAL)
        eq(reg:find({ "shared" }).source, registry.Source.PROJECT)
        eq(reg:find({ "own" }).replaces, nil)
        eq(reg:find({ "test" }).replaces, nil)
    end)
    fs.remove(root, { recursive = true })
end)

test("a script in a built-in group's folder replaces a subcommand and adds one", function()
    local root = make_project()
    scripted(
        root,
        ".dev/commands/project/tools/install.sh",
        table.concat({
            "#!/usr/bin/env bash",
            "# Fake install.",
            "# flag: fake kind=boolean",
            "",
        }, "\n")
    )
    scripted(root, ".dev/commands/project/tools/extra.sh", described("Extra tool."))
    local reg = registry.load(root)
    eq(reg:is_parent({ "project", "tools" }), true)
    eq(reg:find({ "project", "tools", "install" }).kind, "override")
    eq(reg:flags({ "project", "tools", "install" }), { "--fake" })
    eq(reg:flags({ "project", "tools" }), {})
    local remote, requires = reg:declared({ "project", "tools", "install" })
    eq(remote, nil)
    eq(requires, {})
    eq(reg:find({ "project", "tools", "extra" }).kind, "local")
    eq(reg:find({ "project", "tools" }).desc, "Install and check the tools in .dev/tools.tsv")
    fs.remove(root, { recursive = true })
end)

test("a script named like a builtin command overrides it and keeps its place", function()
    local root = make_project()
    scripted(
        root,
        ".dev/commands/lint.sh",
        table.concat({
            "#!/usr/bin/env bash",
            "# My lint.",
            "# flag: mine kind=boolean",
            "# remote: false",
            "# requires: workspace",
            "",
        }, "\n")
    )
    scripted(
        root,
        ".dev/commands/deploy.sh",
        table.concat({ "#!/usr/bin/env bash", "# My deploy.", "# group: Elsewhere", "" }, "\n")
    )
    local reg = registry.load(root)
    local lint = reg:find({ "lint" })
    eq(lint.kind, "override")
    eq(lint.desc, "My lint.")
    eq(lint.group, "Check your work")
    eq(reg:flags({ "lint" }), { "--mine" })
    local remote, requires = reg:declared({ "lint" })
    eq(remote, false)
    eq(requires, { "workspace" })
    eq(reg:find({ "deploy" }).group, "Elsewhere")
    local deploy_remote, deploy_requires = reg:declared({ "deploy" })
    eq(deploy_remote, nil)
    eq(deploy_requires, {})
    fs.remove(root, { recursive = true })
end)

test("a command file and a folder of one name in one layer refuse", function()
    -- Add a command file beside the folder of the same name
    local root = make_project()
    scripted(root, ".dev/commands/n.sh", described("Flat n."))

    -- Load the project while collecting every warning it raises
    local warned = {}
    local reg = registry.load(root, {
        warn = function(message: string)
            warned[#warned + 1] = message
        end,
    })

    -- Check the name is a broken row, no word below it is a command and no warning is raised
    local row = reg:find({ "n" })
    eq(
        row.broken,
        "The name n is both the command file "
            .. root
            .. "/.dev/commands/n.sh and the folder "
            .. root
            .. "/.dev/commands/n. A name is a command or a group, never both, so rename one."
    )
    eq(row.parent, false)
    eq({ reg:spec(row) }, { nil, row.broken, nil })
    eq(reg:is_parent("n"), false)
    eq(reg:find({ "n", "x" }), nil)
    eq(warned, {})

    -- Check the listing keeps the row and every other command
    local listed = {}
    for _, listed_row in ipairs(reg:commands()) do
        listed[listed_row.name] = listed_row
    end
    eq(listed["n"].broken, row.broken)
    eq(listed["a"].broken, nil)
    fs.remove(root, { recursive = true })
end)

test("an empty folder beside a command file of its name is no clash", function()
    local root = make_project()
    scripted(root, ".dev/commands/e.sh", described("Flat e."))
    scripted(root, ".dev/commands/e/DESCRIPTION", "Nothing in here.\n", "644")
    local warned = {}
    local reg = registry.load(root, {
        warn = function(message: string)
            warned[#warned + 1] = message
        end,
    })
    local row = reg:find({ "e" })
    eq(row.broken, nil)
    eq(row.desc, "Flat e.")
    eq(row.parent, false)
    eq(warned, {})
    fs.remove(root, { recursive = true })
end)

test("a directory with no flat script of the same name gives no warning", function()
    local root = make_project()
    local warned = {}
    local reg = registry.load(root, {
        warn = function(message: string)
            warned[#warned + 1] = message
        end,
    })
    eq(reg:is_parent("n"), true)
    eq(warned, {})
    fs.remove(root, { recursive = true })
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

test("a short form answers with the summary, group and flags of its leaf", function()
    -- Make a top-level short form of a command file
    local root = make_project()
    scripted(root, ".dev/commands/go.luau", short_form("a"), "644")
    local reg = registry.load(root)

    -- Check the row answers as the leaf does and the spec is the leaf's
    local row = reg:find({ "go" })
    eq(row.broken, nil)
    eq(row.short_for, { "a" })
    eq(row.desc, "From the Luau command.")
    eq(row.group, reg:find({ "a" }).group)
    eq(reg:flags({ "go" }), { "--lua" })
    local spec = reg:spec(row)
    eq(spec.summary, "From the Luau command.")
    fs.remove(root, { recursive = true })
end)

test("a short form that names no leaf fails to load", function()
    local root = make_project()
    local path = scripted(root, ".dev/commands/go.luau", short_form("n", "nope"), "644")
    local reg = registry.load(root)
    local row = reg:find({ "go" })
    eq(row.broken, "The short form " .. path .. " names n nope, which is no command.")
    eq({ reg:spec(row) }, { nil, row.broken, nil })
    fs.remove(root, { recursive = true })
end)

test("a short form that names a group fails to load", function()
    local root = make_project()
    local path = scripted(root, ".dev/commands/go.luau", short_form("n"), "644")
    local row = registry.load(root):find({ "go" })
    eq(row.broken, "The short form " .. path .. " names n, which is a group, not one command.")
    fs.remove(root, { recursive = true })
end)

test("a short form that names another short form fails to load", function()
    -- Chain a second short form onto the first and point a third at itself
    local root = make_project()
    scripted(root, ".dev/commands/first.luau", short_form("a"), "644")
    local second = scripted(root, ".dev/commands/second.luau", short_form("first"), "644")
    local selfish = scripted(root, ".dev/commands/selfish.luau", short_form("selfish"), "644")
    local reg = registry.load(root)

    -- Check the first still loads and the other two refuse, with no loop
    eq(reg:find({ "first" }).broken, nil)
    eq(
        reg:find({ "second" }).broken,
        "The short form " .. second .. " names first, which is a short form itself."
    )
    eq(
        reg:find({ "selfish" }).broken,
        "The short form " .. selfish .. " names selfish, which is a short form itself."
    )
    fs.remove(root, { recursive = true })
end)

test("two short forms that name each other fail to load", function()
    local root = make_project()
    scripted(root, ".dev/commands/ping.luau", short_form("pong"), "644")
    scripted(root, ".dev/commands/pong.luau", short_form("ping"), "644")
    local reg = registry.load(root)
    ok(reg:find({ "ping" }).broken:find("a short form itself", 1, true))
    ok(reg:find({ "pong" }).broken:find("a short form itself", 1, true))
    fs.remove(root, { recursive = true })
end)

test("a short form below the top level fails to load", function()
    local root = make_project()
    local path = scripted(root, ".dev/commands/n/go.luau", short_form("a"), "644")
    local row = registry.load(root):find({ "n", "go" })
    eq(
        row.broken,
        "The short form "
            .. path
            .. " sits below the top level, and a short form is a top-level file."
    )
    fs.remove(root, { recursive = true })
end)

test("a short form spec with another field fails to load", function()
    local root = make_project()
    local source = table.concat({
        'local command = require("@dev/command")',
        'return command({ summary = "Mine.", short_for = { "a" } })',
        "",
    }, "\n")
    local path = scripted(root, ".dev/commands/go.luau", source, "644")
    local row = registry.load(root):find({ "go" })
    eq(
        row.broken,
        "the short form "
            .. path
            .. " sets `summary` beside `short_for`, and a short form sets no other field"
    )
    fs.remove(root, { recursive = true })
end)

test("a short form takes the remote facts of its leaf and the commands above it", function()
    -- Make a leaf that never runs remote under a folder that requires a workspace
    local root = make_project()
    scripted(root, ".dev/commands/grp/DESCRIPTION", "A group.\n", "644")
    scripted(
        root,
        ".dev/commands/grp/leaf.luau",
        table.concat({
            'local command = require("@dev/command")',
            'return command({ summary = "Leaf.", remote = false, requires = { "workspace" },',
            "    run = function() end })",
            "",
        }, "\n"),
        "644"
    )
    scripted(root, ".dev/commands/go.luau", short_form("grp", "leaf"), "644")
    local reg = registry.load(root)

    -- Check the row and the declared facts both follow the leaf
    local row = reg:find({ "go" })
    eq(row.remote, false)
    eq(row.requires, { "workspace" })
    local never_remote, requires = reg:declared({ "go" })
    eq(never_remote, false)
    eq(requires, { "workspace" })
    fs.remove(root, { recursive = true })
end)

local function hyphen_warning(path: string): string
    return `Command words have no hyphen, so {path} is no command. `
        .. "Rename it, and make a longer idea a subcommand."
end

test("a command file named with a hyphen is skipped with a warning", function()
    -- Add a hyphenated file of each command extension at the top and under a folder
    local root = make_project()
    scripted(root, ".dev/commands/install-tools.sh", described("Hyphenated top."))
    scripted(root, ".dev/commands/run-it.luau", SPEC_A, "644")
    scripted(root, ".dev/commands/n/listen-build.sh", described("Hyphenated sub."))
    scripted(root, ".dev/commands/README-x.md", "Notes.\n", "644")

    -- Load the project while collecting every warning it raises
    local warned = {}
    local reg = registry.load(root, {
        warn = function(message: string)
            warned[#warned + 1] = message
        end,
    })

    -- Read every command so a second read would repeat its warning
    reg:find({ "install-tools" })
    reg:find({ "n", "listen-build" })
    reg:commands()
    reg:subs("n")

    -- Check no word names the files and each one drew one warning, the notes file none
    eq(reg:find({ "install-tools" }), nil)
    eq(reg:find({ "run-it" }), nil)
    eq(reg:find({ "n", "listen-build" }), nil)
    eq(reg:find({ "install", "tools" }), nil)
    eq(reg:is_parent("install"), false)
    table.sort(warned)
    eq(warned, {
        hyphen_warning(root .. "/.dev/commands/install-tools.sh"),
        hyphen_warning(root .. "/.dev/commands/n/listen-build.sh"),
        hyphen_warning(root .. "/.dev/commands/run-it.luau"),
    })
    fs.remove(root, { recursive = true })
end)

test("a folder named with a hyphen is skipped with a warning", function()
    -- Add a hyphenated folder of commands at the top and under a folder
    local root = make_project()
    scripted(root, ".dev/commands/deep-dive/x.sh", described("Below a hyphen."))
    scripted(root, ".dev/commands/n/side-room/y.sh", described("Below a hyphen."))

    -- Load the project while collecting every warning it raises
    local warned = {}
    local reg = registry.load(root, {
        warn = function(message: string)
            warned[#warned + 1] = message
        end,
    })

    -- Check neither folder gives a group or a command, and each drew one warning
    eq(reg:find({ "deep-dive" }), nil)
    eq(reg:find({ "deep-dive", "x" }), nil)
    eq(reg:find({ "n", "side-room", "y" }), nil)
    eq(reg:is_parent("deep-dive"), false)
    eq(reg:find({ "n", "x" }).desc, "Sub x.")
    table.sort(warned)
    eq(warned, {
        hyphen_warning(root .. "/.dev/commands/deep-dive"),
        hyphen_warning(root .. "/.dev/commands/n/side-room"),
    })
    fs.remove(root, { recursive = true })
end)

test("a global file and folder named with a hyphen are skipped with a warning", function()
    local root = make_project()
    with_global({
        ["g-file.sh"] = described("Global hyphen."),
        ["g-dir/x.sh"] = described("Below a hyphen."),
        ["ok.sh"] = described("Fine."),
    }, function(dir: string)
        -- Load the project while collecting every warning it raises
        local warned = {}
        local reg = registry.load(root, {
            warn = function(message: string)
                warned[#warned + 1] = message
            end,
        })

        -- Check the hyphenated names are no command, the plain one is, and each drew one warning
        eq(reg:find({ "g-file" }), nil)
        eq(reg:find({ "g-dir", "x" }), nil)
        eq(reg:find({ "ok" }).source, registry.Source.GLOBAL)
        table.sort(warned)
        eq(warned, {
            hyphen_warning(dir .. "/g-dir"),
            hyphen_warning(dir .. "/g-file.sh"),
        })
    end)
    fs.remove(root, { recursive = true })
end)

test("a flag named help makes the command's spec fail to load", function()
    local root = make_project()
    scripted(
        root,
        ".dev/commands/w.sh",
        table.concat({ "#!/usr/bin/env bash", "# W.", "# flag: help", "" }, "\n")
    )
    local reg = registry.load(root)
    local row = reg:find({ "w" })
    ok(row.broken and row.broken:find("reserved", 1, true), tostring(row.broken))
    eq(reg:flags({ "w" }), {})
    fs.remove(root, { recursive = true })
end)

test("a parent command with no description file lists its subcommand names", function()
    local root = make_project()
    scripted(root, ".dev/commands/n/z.sh", described("Sub z."))
    eq(registry.load(root):find({ "n" }).desc, "x, z")
    fs.remove(root, { recursive = true })
end)

test("helpers, lib and topics beside commands are never commands", function()
    -- Put scripts in folders that are not command folders
    local root = make_project()
    scripted(root, ".dev/helpers/remote.luau", "return function() end\n", "644")
    scripted(root, ".dev/lib/tools/shout.luau", "return {}\n", "644")
    scripted(root, ".dev/help/guide.sh", described("Not a command."))
    scripted(root, ".dev/own.sh", described("Not in commands."))

    -- Check none of them resolves to a command
    local reg = registry.load(root)
    eq(reg:find({ "helpers" }), nil)
    eq(reg:find({ "remote" }), nil)
    eq(reg:find({ "lib" }), nil)
    eq(reg:find({ "help" }).source, registry.Source.BUILTIN)
    eq(reg:find({ "own" }), nil)

    -- Check no reserved folder shows up in the command list
    for _, row in ipairs(reg:commands()) do
        ok(
            row.source == registry.Source.BUILTIN
                or (row.name ~= "helpers" and row.name ~= "lib" and row.name ~= "help"),
            "reserved folder listed as " .. row.name
        )
    end
    fs.remove(root, { recursive = true })
end)

test("a command has the flags its spec declares and an unknown command has none", function()
    local reg = registry.load(support.tempdir())
    eq(reg:flags({ "nope" }), {})
    eq(reg:find({ "bad word" }), nil)
end)

test("detect_type follows the existing order", function()
    -- Detect no type in an empty directory
    local root = support.tempdir()
    eq(project.detect_type(root), nil)

    -- Detect make from a Makefile
    assert(fs.write(root .. "/Makefile", ""))
    eq(project.detect_type(root), "make")

    -- Detect node over make once package.json appears alone
    assert(fs.write(root .. "/package.json", "{}"))
    eq(project.detect_type(root), "node")

    -- Detect lua over node once a nested Lua file appears beside package.json
    scripted(root, "src/deep/x.lua", "", "644")
    eq(project.detect_type(root), "lua")

    -- Detect godot over lua once project.godot appears
    assert(fs.write(root .. "/project.godot", ""))
    eq(project.detect_type(root), "godot")

    -- Detect love2d over godot once main.lua and conf.lua appear
    assert(fs.write(root .. "/main.lua", ""))
    assert(fs.write(root .. "/conf.lua", ""))
    eq(project.detect_type(root), "love2d")

    -- Detect rust over everything once Cargo.toml appears
    assert(fs.write(root .. "/Cargo.toml", ""))
    eq(project.detect_type(root), "rust")
    fs.remove(root, { recursive = true })
end)

test("detect_type ignores Lua files in hidden, node_modules and target directories", function()
    local root = support.tempdir()
    for _, dir in ipairs({ ".hidden", "node_modules", "target" }) do
        scripted(root, dir .. "/x.lua", "", "644")
    end
    scripted(root, ".dot.lua", "", "644")
    eq(project.detect_type(root), nil)
    fs.remove(root, { recursive = true })
end)

local function root_from(dir, opts)
    local code = (opts.uid0 and "require('@dev/os').getuid = function() return 0 end; " or "")
        .. "print(require('@dev/project').root())"
    return os.capture(support.eval(code), { cwd = dir, env = opts.env })
end

test("root finds the nearest .dev from a subdirectory", function()
    local root = support.tempdir()
    assert(fs.mkdir(root .. "/.dev"))
    assert(fs.mkdir(root .. "/sub/deep", { parents = true }))
    eq(root_from(root .. "/sub/deep", {}), assert(fs.realpath(root)) .. "\n")
    fs.remove(root, { recursive = true })
end)

test("as uid 0, root only tests for .jj, .git and .dev and runs no VCS command", function()
    -- Mark a root with .git and put VCS stubs that record any run on PATH
    local root = support.tempdir()
    local bin = support.tempdir()
    local marker = bin .. "/ran"
    local stub = table.concat({ "#!/bin/sh", "touch %s", "echo /wrong", "" }, "\n")
    scripted(bin, "jj", string.format(stub, marker))
    scripted(bin, "git", string.format(stub, marker))
    assert(fs.write(root .. "/.git", ""))
    assert(fs.mkdir(root .. "/sub/deep", { parents = true }))

    -- Resolve the root as uid 0 from a nested directory
    local env = { PATH = bin .. ":" .. os.getenv("PATH") }
    eq(
        root_from(root .. "/sub/deep", { uid0 = true, env = env }),
        assert(fs.realpath(root)) .. "\n"
    )

    -- Check no stub ran
    eq(fs.exists(marker), false)
    fs.remove(root, { recursive = true })
    fs.remove(bin, { recursive = true })
end)

test("dotfile scripts and dot directories are neither commands nor parent commands", function()
    -- Add scripts under dot names
    local root = make_project()
    scripted(root, ".dev/commands/.hid.sh", described("Hidden file."))
    scripted(root, ".dev/commands/.dd/x.sh", described("In a dot dir."))
    scripted(root, ".dev/commands/n/.dot.sh", described("Dot sub."))

    -- Check no listed command has a dot name
    local reg = registry.load(root)
    for _, row in ipairs(reg:commands()) do
        ok(row.name:sub(1, 1) ~= ".", "dot name listed as " .. row.name)
    end

    -- Check a dot sub is not found or listed
    eq(reg:find({ "n", ".dot" }), nil)
    eq(words(reg:subs("n")), { "n x" })
    fs.remove(root, { recursive = true })
end)

test("a parent command with a hidden-group sub and a visible one stays visible", function()
    local root = make_project()
    scripted(
        root,
        ".dev/commands/m/a.sh",
        table.concat({ "#!/usr/bin/env bash", "# A.", "# group: hidden", "" }, "\n")
    )
    scripted(root, ".dev/commands/m/b.sh", described("B."))
    local reg = registry.load(root)
    eq(reg:find({ "m" }).hidden, false)
    eq(reg:find({ "m" }).desc, "b")
    eq(words(reg:subs("m")), { "m b" })
    fs.remove(root, { recursive = true })
end)

test("local commands come in byte order", function()
    local root = support.tempdir()
    for _, name in ipairs({ "UP", "a", "B", "b_c", "Zed" }) do
        scripted(root, ".dev/commands/" .. name .. ".sh", described(name .. "."))
    end
    local want = { "B", "UP", "Zed", "a", "b_c" }
    local got = words(registry.load(root):commands())
    eq({ table.unpack(got, #got - #want + 1) }, want)
    fs.remove(root, { recursive = true })
end)

local function git_repo(root)
    return os.run({ "git", "init", "-q", root }, { stdout = "null" }) == 0
end

test("root asks git for the toplevel when no jj answers", function()
    -- Skip when git is not installed
    if not os.which("git") then
        print("skip - git is not installed")
        return
    end

    -- Make a git repository with a nested directory
    local root = support.tempdir()
    assert(git_repo(root), "git init failed")
    assert(fs.mkdir(root .. "/sub/deep", { parents = true }))

    -- Resolve the root with only git reachable on PATH
    local env = { PATH = "/usr/bin:/bin:" .. fs.dirname(os.which("git")) }
    eq(root_from(root .. "/sub/deep", { env = env }), assert(fs.realpath(root)) .. "\n")
    fs.remove(root, { recursive = true })
end)

test("root asks jj for the workspace root first", function()
    -- Skip when jj or git is not installed
    if not (os.which("jj") and os.which("git")) then
        print("skip - jj or git is not installed")
        return
    end

    -- Make a jj repository with a nested directory
    local root = support.tempdir()
    assert(
        os.run({ "jj", "git", "init", root }, { stdout = "null", stderr = "null" }) == 0,
        "jj init failed"
    )
    assert(fs.mkdir(root .. "/sub/deep", { parents = true }))

    -- Resolve the root from the nested directory
    eq(root_from(root .. "/sub/deep", {}), assert(fs.realpath(root)) .. "\n")
    fs.remove(root, { recursive = true })
end)

local function quiet(argv, dir)
    return os.run(argv, { cwd = dir, stdout = "null", stderr = "null" }) == 0
end

local function have_vcs()
    if os.which("jj") and os.which("git") then
        return true
    end
    print("skip - jj or git is not installed")
    return false
end

test("root is a git worktree nested under a colocated jj checkout", function()
    -- Skip when jj or git is not installed
    if not have_vcs() then
        return
    end

    -- Make a colocated jj checkout with one commit
    local root = support.tempdir()
    assert(quiet({ "jj", "git", "init", "--colocate", root }), "jj init failed")
    assert(
        quiet({
            "jj",
            "--config=user.name=t",
            "--config=user.email=t@example.com",
            "commit",
            "-m",
            "x",
        }, root),
        "jj commit failed"
    )

    -- Nest a git worktree with a deeper directory inside it
    assert(quiet({ "git", "worktree", "add", "--detach", root .. "/wt/tree" }, root))
    assert(fs.mkdir(root .. "/wt/tree/sub/deep", { parents = true }))

    -- Check the worktree is its own root and the checkout above it stays its own
    local want = assert(fs.realpath(root .. "/wt/tree")) .. "\n"
    eq(root_from(root .. "/wt/tree", {}), want)
    eq(root_from(root .. "/wt/tree/sub/deep", {}), want)
    eq(root_from(root, {}), assert(fs.realpath(root)) .. "\n")
    fs.remove(root, { recursive = true })
end)

test("root keeps the jj checkout over an unrelated git clone nested in it", function()
    -- Skip when jj or git is not installed
    if not have_vcs() then
        return
    end

    -- Nest an unrelated git clone with a subdirectory in a jj checkout
    local root = support.tempdir()
    assert(quiet({ "jj", "git", "init", "--colocate", root }), "jj init failed")
    assert(git_repo(root .. "/clone"), "git init failed")
    assert(fs.mkdir(root .. "/clone/sub", { parents = true }))

    -- Check the jj checkout stays the root from inside the clone
    local want = assert(fs.realpath(root)) .. "\n"
    eq(root_from(root .. "/clone", {}), want)
    eq(root_from(root .. "/clone/sub", {}), want)
    fs.remove(root, { recursive = true })
end)

test("root keeps a jj workspace nested in a foreign git repo", function()
    -- Skip when jj or git is not installed
    if not have_vcs() then
        return
    end

    -- Put a jj repository inside a foreign git repository
    local outer = support.tempdir()
    assert(git_repo(outer), "git init failed")
    assert(fs.mkdir(outer .. "/main", { parents = true }))
    assert(quiet({ "jj", "git", "init", outer .. "/main" }), "jj init failed")

    -- Add a jj workspace with a subdirectory beside it
    assert(
        quiet({ "jj", "workspace", "add", outer .. "/ws" }, outer .. "/main"),
        "workspace failed"
    )
    assert(fs.mkdir(outer .. "/ws/sub", { parents = true }))

    -- Check the workspace stays the root over the foreign git repository
    local want = assert(fs.realpath(outer .. "/ws")) .. "\n"
    eq(root_from(outer .. "/ws", {}), want)
    eq(root_from(outer .. "/ws/sub", {}), want)
    fs.remove(outer, { recursive = true })
end)

test("detect_type finds a nested Lua file within the search depth only", function()
    -- Start from a Makefile project
    local root = support.tempdir()
    assert(fs.write(root .. "/Makefile", ""))

    -- Add one Lua file within the search depth and one beyond it
    scripted(root, "a/b/c/deep.lua", "", "644")
    scripted(root, "a/b/c/d/e/too_deep.lua", "", "644")

    -- Check only the shallow file makes the project lua
    eq(project.detect_type(root), "lua")

    -- Check the project falls back to make without it
    fs.remove(root .. "/a/b/c/deep.lua")
    eq(project.detect_type(root), "make")
    fs.remove(root, { recursive = true })
end)

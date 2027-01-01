--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local fs = require("@dev/fs")
local registry = require("@dev/registry")
local runtime = require("@dev/runtime")
local support = require("./support")

local RAN = table.concat({
    "#!/usr/bin/env bash",
    "# summary: Run x.",
    "# flag: now kind=boolean -- Right away",
    "# arg: words list",
    'echo ran-x "$@"',
    "",
}, "\n")
local RAN_Y = table.concat({
    'local command = require("@dev/command")',
    'return command({ summary = "Run y.", run = function() print("ran-y") return 0 end })',
    "",
}, "\n")

local function project(files)
    local root = support.tempdir()
    assert(fs.mkdir(root .. "/.dev/commands", { parents = true }))
    for name, source in pairs(files) do
        local path = root .. "/.dev/commands/" .. name
        assert(fs.mkdir(fs.dirname(path), { parents = true }))
        assert(fs.write(path, source))
        assert(os.run({ "chmod", "755", path }) == 0, "chmod failed")
    end
    return root
end

local function dev(root, args)
    local argv = { support.DEV }
    for _, word in ipairs(args) do
        argv[#argv + 1] = word
    end
    return os.capture(argv, {
        cwd = root,
        stderr = "stdout",
        env = { DEV_SELF = support.DEV, XDG_CONFIG_HOME = root .. "/config" },
    })
end

local function nested()
    return project({
        ["n/m/x.sh"] = RAN,
        ["n/m/h.sh"] = table.concat({
            "#!/usr/bin/env bash",
            "# summary: Hidden.",
            "# hidden",
            "",
        }, "\n"),
        ["n/m/o/y.luau"] = RAN_Y,
        ["n/m/DESCRIPTION"] = "The m parent command\n",
    })
end

test("a command three words deep runs with its arguments", function()
    local root = nested()
    local out, code = dev(root, { "n", "m", "x", "--now", "a b" })
    eq({ out, code }, { "ran-x a b\n", 0 })
    out, code = dev(root, { "n", "m", "o", "y" })
    eq({ out, code }, { "ran-y\n", 0 })
    fs.remove(root, { recursive = true })
end)

test("a parent command that holds only a parent command is a parent command", function()
    -- Run the outer parent and see it list its child
    local root = project({ ["n/m/x.sh"] = RAN })
    local out, code = dev(root, { "n" })
    eq(code, 2)
    ok(out:find("dev n: needs a subcommand", 1, true), out)
    ok(out:find("\n  m ", 1, true), out)

    -- Run the inner parent and see it ask for a subcommand
    out, code = dev(root, { "n", "m" })
    eq(code, 2)
    ok(out:find("dev n m: needs a subcommand", 1, true), out)

    -- Run an unknown word under it and see it refused
    out, code = dev(root, { "n", "m", "nope" })
    eq(code, 2)
    ok(out:find("dev n m: unknown subcommand nope", 1, true), out)
    fs.remove(root, { recursive = true })
end)

test("dev help lists the subcommands at each depth and shows a leaf", function()
    -- List the subcommands at each depth
    local root = nested()
    local out = dev(root, { "help", "n" })
    ok(out:find("\n  m +The m parent command\n"), out)
    out = dev(root, { "help", "n", "m" })
    ok(out:find("\n  x +Run x%.\n"), out)
    ok(out:find("\n  o ", 1, true), out)

    -- Show a leaf through help and through the help flags
    out = dev(root, { "help", "n", "m", "x" })
    ok(out:find("dev n m x", 1, true) and out:find("--now", 1, true), out)
    out = dev(root, { "n", "m", "--help" })
    ok(out:find("\n  x +Run x%.\n"), out)
    out = dev(root, { "n", "m", "x", "-h" })
    ok(out:find("usage\n  dev n m x", 1, true), out)

    -- Refuse help for an unknown word
    local _, code = dev(root, { "help", "n", "m", "zap" })
    eq(code, 2)
    fs.remove(root, { recursive = true })
end)

test("the registry answers one word per level", function()
    -- List the names one level below a parent
    local root = nested()
    local reg = registry.load(root, { warn = function() end })
    local names = {}
    for _, row in ipairs(reg:subs({ "n", "m" })) do
        names[#names + 1] = row.name
    end
    table.sort(names)
    eq(names, { "n m o", "n m x" })

    -- Look up a hidden and a visible leaf and its flags
    eq(reg:find({ "n", "m", "h" }).hidden, true)
    eq(reg:find({ "n", "m", "x" }).hidden, false)
    eq(reg:flags({ "n", "m", "x" }), { "--now" })
    fs.remove(root, { recursive = true })
end)

test("the topic check follows a parent command to any depth", function()
    -- Check a topic that names real commands and flags
    local root = nested()
    assert(fs.mkdir(root .. "/.dev/help", { parents = true }))
    assert(fs.write(
        root .. "/.dev/help/t.md",
        table.concat({
            "# t: A topic",
            "",
            "`dev n m x --now` and `dev n m o y`.",
            "",
            "```",
            "dev n m x",
            "```",
            "",
        }, "\n")
    ))
    eq({ dev(root, { "help", "--check-topics" }) }, { "", 0 })

    -- Check a topic that names a missing command and flag
    assert(fs.write(
        root .. "/.dev/help/t.md",
        table.concat({
            "# t: A topic",
            "",
            "`dev n m nope`",
            "",
            "`dev n m x --bogus`",
            "",
            "`dev n m o frob`",
            "",
        }, "\n")
    ))
    local out, code = dev(root, { "help", "--check-topics" })
    eq(code, 1)

    -- Expect one problem per bad reference
    ok(out:find(".dev/help/t.md:3: `dev n m nope`: dev n m has no subcommand nope", 1, true), out)
    ok(out:find("dev n m x takes no flag --bogus", 1, true), out)
    ok(out:find("dev n m o has no subcommand frob", 1, true), out)
    fs.remove(root, { recursive = true })
end)

test("the old hyphenated words are gone", function()
    -- Run the old hyphenated word and see it refused
    local root = project({})
    local out, code = dev(root, { "machine", "install-tools", "b" })
    eq(code, 2)
    ok(out:find("dev machine: unknown subcommand install-tools", 1, true), out)

    -- Run the new nested words and see them reach the picker
    out, code = dev(root, { "machine", "tools", "install" })
    eq(code, 2)
    ok(out:find("No box given and no terminal to pick one", 1, true), out)
    fs.remove(root, { recursive = true })
end)

local function names_below(reg, words, found)
    for _, row in ipairs(reg:subs(words)) do
        found[#found + 1] = row.name
        if row.parent then
            names_below(reg, row.words, found)
        end
    end
end

test("no command word of this repository has a hyphen, at any depth", function()
    -- Collect every builtin command name at every depth
    local root = support.tempdir()
    local reg = registry.load(root, { warn = function() end }):view(registry.Source.BUILTIN)
    local found = {}
    for _, row in ipairs(reg:commands()) do
        found[#found + 1] = row.name
        if row.parent then
            names_below(reg, row.words, found)
        end
    end

    -- Check the walk reached the deep commands
    ok(#found > 20, "too few commands found: " .. #found)
    ok(
        table.concat(found, "\n"):find("machine tools install", 1, true),
        "machine tools install missing"
    )

    -- Check no name holds a hyphen
    for _, name in ipairs(found) do
        ok(not name:find("-", 1, true), "hyphenated command " .. name)
    end
    fs.remove(root, { recursive = true })
end)

local function asset_names_below(path, found)
    for _, name in ipairs(runtime.assets(path)) do
        found[#found + 1] = `{path}/{name}`
        asset_names_below(`{path}/{name}`, found)
    end
end

test("no builtin command file or folder is named with a hyphen", function()
    -- Collect the path of every embedded command file and folder
    local found = {}
    asset_names_below("luau/dev/commands", found)
    ok(#found > 20, `too few assets found: {#found}`)

    -- Check no name holds a hyphen, since the registry would skip it with no warning
    for _, path in ipairs(found) do
        ok(not path:match("([^/]*)$"):find("-", 1, true), `hyphenated builtin {path}`)
    end
end)

local function clashes_below(reg, rows, found)
    for _, row in ipairs(rows) do
        if row.broken and row.broken:find(" is both the command file ", 1, true) then
            found[#found + 1] = row.broken
        end
        if row.parent then
            clashes_below(reg, reg:subs(row.words, { all = true }), found)
        end
    end
end

test("no built-in name is both a command file and a folder at any depth", function()
    -- Walk every builtin row, hidden ones included, collecting each clash sentence
    local root = support.tempdir()
    local reg = registry.load(root, { warn = function() end }):view(registry.Source.BUILTIN)
    local found = {}
    clashes_below(reg, reg:commands(), found)

    -- Check the walk reached the deep commands and met no clash
    ok(#reg:subs({ "machine", "tools" }, { all = true }) > 0, "machine tools has no subcommand")
    eq(found, {})
    fs.remove(root, { recursive = true })
end)

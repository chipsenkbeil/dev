--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local fs = require("@dev/fs")
local help = require("@dev/help")
local registry = require("@dev/registry")
local support = require("./support")
local topics = require("@dev/topics")

local function project(files)
    local root = support.tempdir()
    for name, source in pairs(files) do
        local path = root .. "/.dev/" .. (name:find("^help/") and "" or "commands/") .. name
        assert(fs.mkdir(fs.dirname(path), { parents = true }))
        assert(fs.write(path, source))
        if name:find("%.sh$") then
            assert(os.run({ "chmod", "755", path }) == 0, "chmod failed")
        end
    end
    return root
end

local NAME_MESSAGE = "the help page name must use only lowercase letters and digits, from a letter"
local KIND_MESSAGE = 'the kind line must be "<!-- kind: guide -->" or "<!-- kind: reference -->"'

local function problems(root)
    local out = {}
    local reg = registry.load(root, { warn = function() end })
    for _, found in ipairs(topics.check(reg)) do
        if found.file:sub(1, 5) == ".dev/" then
            out[#out + 1] = found.file .. ":" .. found.line .. ": " .. found.message
        end
    end
    return out
end

local function page(...)
    return table.concat({ ... }, "\n") .. "\n"
end

local function sorted(list)
    local copy = table.clone(list)
    table.sort(copy)
    return copy
end

test("a topic naming a missing command is reported at its line", function()
    local root = project({
        ["help/a.md"] = table.concat({ "# a: A topic", "", "See `dev nope` here.", "" }, "\n"),
    })
    eq(problems(root), { ".dev/help/a.md:3: `dev nope`: no command nope" })
    fs.remove(root, { recursive = true })
end)

test("a fenced command is checked, a placeholder and a global flag are not", function()
    local root = project({
        ["help/a.md"] = table.concat({
            "# a: A topic",
            "",
            "```",
            "dev -vv --remote lint",
            "dev -C some/dir lint",
            "dev <command> --x",
            "dev nope",
            "```",
            "",
        }, "\n"),
    })
    eq(problems(root), { ".dev/help/a.md:7: no command nope" })
    fs.remove(root, { recursive = true })
end)

test("a flag the command does not list and a missing subcommand are reported", function()
    local root = project({
        ["help/a.md"] = table.concat({
            "# a: A topic",
            "",
            "`dev help --nope`",
            "`dev project tools nope`",
            "`dev help -a`",
            "`dev machine ls [--all] --x=1`",
            "",
        }, "\n"),
    })
    eq(problems(root), {
        ".dev/help/a.md:3: `dev help --nope`: dev help takes no flag --nope",
        ".dev/help/a.md:4: `dev project tools nope`: dev project tools has no subcommand nope",
        ".dev/help/a.md:6: `dev machine ls [--all] --x=1`: dev machine ls takes no flag --x",
    })
    fs.remove(root, { recursive = true })
end)

test("a bad first line and a topic named like a command are reported", function()
    local root = project({
        ["help/a.md"] = "# b: Wrong name\n",
        ["help/lint.md"] = "# lint: A topic\n",
        ["help/c.md"] = "# c: \n",
    })
    eq(problems(root), {
        '.dev/help/a.md:1: the first line must be "# a: <summary>"',
        '.dev/help/c.md:1: the first line must be "# c: <summary>"',
        ".dev/help/lint.md:1: help page lint is also a command",
    })
    fs.remove(root, { recursive = true })
end)

test("a script that declares -h or --help is reported", function()
    local root = project({
        ["a.sh"] = table.concat({
            "#!/usr/bin/env bash",
            "# A.",
            "# flag: help short=h -- Bad",
            "# flag: ok -- Fine",
            "",
        }, "\n"),
        ["n/x.sh"] = table.concat({
            "#!/usr/bin/env bash",
            "# X.",
            "# flag: help -- Bad",
            "",
        }, "\n"),
        ["fine.sh"] = table.concat({
            "#!/usr/bin/env bash",
            "# Fine.",
            "# flag: ok -- Fine",
            "",
        }, "\n"),
    })
    local message = "the spec declares -h or --help, which dev reserves before --"
    eq(
        problems(root),
        { ".dev/commands/a.sh:1: " .. message, ".dev/commands/n/x.sh:1: " .. message }
    )
    fs.remove(root, { recursive = true })
end)

test("a project command's declared flags are accepted in a topic", function()
    local root = project({
        ["a.sh"] = table.concat({
            "#!/usr/bin/env bash",
            "# A.",
            "# flag: ok -- Fine",
            "",
        }, "\n"),
        ["help/b.md"] = table.concat({
            "# b: A topic",
            "",
            "`dev a --ok` and `dev a --bad`",
            "",
        }, "\n"),
    })
    eq(problems(root), { ".dev/help/b.md:3: `dev a --bad`: dev a takes no flag --bad" })
    fs.remove(root, { recursive = true })
end)

test("a topic accepts a flag of the built-in command a project script replaces", function()
    local root = project({
        ["push.sh"] = table.concat({ "#!/usr/bin/env bash", "# Push.", "" }, "\n"),
        ["help/b.md"] = table.concat({
            "# b: A topic",
            "",
            "`dev push --tag` and `dev push --bad`",
            "",
        }, "\n"),
    })
    eq(problems(root), { ".dev/help/b.md:3: `dev push --bad`: dev push takes no flag --bad" })
    fs.remove(root, { recursive = true })
end)

test("a see_also name that is no help page is reported", function()
    local root = project({
        ["a.sh"] = table.concat({
            "#!/usr/bin/env bash",
            "# A.",
            "# see_also: boards nope mine",
            "",
        }, "\n"),
        ["help/mine.md"] = "# mine: A topic\n",
    })
    eq(problems(root), {
        ".dev/commands/a.sh:1: the spec's see_also names nope, which is no help page",
    })
    fs.remove(root, { recursive = true })
end)

test("a see also entry may name a family member", function()
    -- Make a folder page and a spec that points at one member and one that is missing
    local root = project({
        ["a.luau"] = 'return require("@dev/command")({ summary = "A.", '
            .. 'see_also = { "fam one", "fam nope", "fam" }, run = function() return 0 end })\n',
        ["help/fam/README.md"] = "# fam: A family\n",
        ["help/fam/one.md"] = table.concat(
            { "# fam one: First guide", "<!-- kind: guide -->", "" },
            "\n"
        ),
    })

    -- Expect only the missing member to be reported, and the folder page to pass its own check
    eq(problems(root), {
        ".dev/commands/a.luau:1: the spec's see_also names fam nope, which is no help page",
    })
    fs.remove(root, { recursive = true })
end)

test("a folder page lists its members with their kind and keeps the kind line out", function()
    -- Make a folder page whose members declare each kind, none and an unknown one
    local root = project({
        ["help/fam/README.md"] = "# fam: A family\n",
        ["help/fam/one.md"] = table.concat({
            "# fam one: First guide",
            "<!-- kind: guide -->",
            "",
            "Body.",
            "",
        }, "\n"),
        ["help/fam/two.md"] = table.concat(
            { "# fam two: A reference", "<!-- kind: reference -->", "" },
            "\n"
        ),
        ["help/fam/none.md"] = "# fam none: No kind\n",
        ["help/fam/bad.md"] = table.concat(
            { "# fam bad: Bad kind", "<!-- kind: essay -->", "" },
            "\n"
        ),
        ["help/lone.md"] = "# lone: A page\n",
    })

    -- Expect each file to carry its member word and its kind
    local listed = {}
    for _, file in ipairs(topics.files(root)) do
        if not file.builtin then
            listed[#listed + 1] = `{file.name}/{file.member or "-"}/{file.kind or "-"}`
        end
    end
    eq(
        listed,
        { "fam/-/-", "fam/bad/-", "fam/none/-", "fam/one/guide", "fam/two/reference", "lone/-/-" }
    )

    -- Expect the text of a member to leave out its kind line only when the kind is known
    local texts = {}
    for _, file in ipairs(topics.files(root)) do
        if file.member == "one" or file.member == "bad" then
            texts[file.member] = topics.text(file)
        end
    end
    eq(texts.one, table.concat({ "# fam one: First guide", "", "Body.", "" }, "\n"))
    eq(texts.bad, table.concat({ "# fam bad: Bad kind", "<!-- kind: essay -->", "" }, "\n"))
    eq(problems(root), { ".dev/help/fam/bad.md:2: " .. KIND_MESSAGE })
    fs.remove(root, { recursive = true })
end)

test("the topic check holds a member to its title, its name and the built-in names", function()
    -- Make members with a wrong title, no summary and a bad name, and a built-in clash
    local root = project({
        ["help/fam/README.md"] = "# fam: A family\n",
        ["help/fam/one.md"] = "# one: Missing the subject\n",
        ["help/fam/two.md"] = "# fam two:\n",
        ["help/fam/bad name.md"] = "# fam bad name: Spaced\n",
        ["help/boards/README.md"] = "# boards: Clash\n",
    })

    -- Expect one problem for each rule
    eq(problems(root), {
        ".dev/help/boards/README.md:1: help page boards is also a built-in help page",
        ".dev/help/fam/bad name.md:1: " .. NAME_MESSAGE,
        '.dev/help/fam/one.md:1: the first line must be "# fam one: <summary>"',
        '.dev/help/fam/two.md:1: the first line must be "# fam two: <summary>"',
    })
    fs.remove(root, { recursive = true })
end)

test("a .luau spec that declares -h is reported", function()
    local root = project({
        ["a.luau"] = 'return require("@dev/command")({ summary = "A.", flags = { { name = "ok", kind = "boolean" }, { name = "x", short = "h", kind = "boolean" } }, run = function() return 0 end })\n',
    })
    eq(problems(root), {
        ".dev/commands/a.luau:1: the spec declares -h or --help, which dev reserves before --",
    })
    fs.remove(root, { recursive = true })
end)

test("built-in topics are not checked against another project's commands", function()
    -- Make a project whose own topic names a missing command
    local root = project({
        ["help/b.md"] = table.concat({ "# b: A topic", "", "`dev nope`", "" }, "\n"),
    })

    -- Check only the project's files are reported
    local reg = registry.load(root, { warn = function() end })
    for _, found in ipairs(topics.check(reg)) do
        ok(found.file:sub(1, 5) == ".dev/", found.file .. ": " .. found.message)
    end

    -- Check exactly one problem remains
    eq(#problems(root), 1)
    fs.remove(root, { recursive = true })
end)

test("a project overview page is not refused as a built-in clash", function()
    local root = project({
        ["help/overview.md"] = "# overview: What this project is\n",
    })
    eq(problems(root), {})
    fs.remove(root, { recursive = true })
end)

test("a project page named after another built-in help page is refused", function()
    local root = project({
        ["help/boards.md"] = "# boards: A topic\n",
    })
    eq(problems(root), {
        ".dev/help/boards.md:1: help page boards is also a built-in help page",
    })
    fs.remove(root, { recursive = true })
end)

test("the topic check gives the same problems with and without global commands", function()
    -- Make a project whose topic names a command only a global script holds
    local root = project({
        ["help/a.md"] = table.concat({ "# a: A topic", "", "`dev only`", "" }, "\n"),
    })
    local expected = { ".dev/help/a.md:3: `dev only`: no command only" }

    -- Make a config home with that command and a command that declares -h in its flags line
    local home = support.tempdir()
    local dir = home .. "/dev/commands"
    assert(fs.mkdir(dir, { parents = true }))
    for name, text in pairs({
        ["only.sh"] = "#!/usr/bin/env bash\n# Only global.\n",
        ["bad.sh"] = "#!/usr/bin/env bash\n# Bad.\n# flag: help short=h -- Bad\n",
    }) do
        assert(fs.write(dir .. "/" .. name, text))
        assert(os.run({ "chmod", "755", dir .. "/" .. name }) == 0, "chmod failed")
    end

    -- Check the global commands change nothing, neither a hit nor a miss
    local function found()
        local out = {}
        for _, problem in ipairs(help.topic_problems(root)) do
            out[#out + 1] = problem.file .. ":" .. problem.line .. ": " .. problem.message
        end
        return out
    end
    eq(found(), expected)
    support.with_env("XDG_CONFIG_HOME", home, function()
        eq(registry.load(root):find({ "only" }).source, registry.Source.GLOBAL)
        eq(found(), expected)
    end)
    fs.remove(home, { recursive = true })
    fs.remove(root, { recursive = true })
end)

test("a docs page the lint sync manages is left to the template", function()
    -- Make dev's own tree with one synced page and one page of dev's own, both in the wrong format
    local root = project({})
    for name, text in pairs({
        ["luau/dev/cli.luau"] = "",
        ["docs/synced.md"] = "# Synced\n",
        ["docs/own.md"] = "# Own\n",
        [".dev/sync-base/docs/synced.md.base"] = "# Synced\n",
    }) do
        assert(fs.mkdir(fs.dirname(`{root}/{name}`), { parents = true }))
        assert(fs.write(`{root}/{name}`, text))
    end

    -- Check only the page dev owns is reported
    local reg = registry.load(root, { warn = function() end })
    local files = {}
    for _, found in ipairs(topics.check(reg)) do
        files[#files + 1] = found.file
    end
    eq(files, { "docs/own.md" })
    fs.remove(root, { recursive = true })
end)

test("the page check reports each naming rule a help family breaks", function()
    -- Make a project that breaks each rule once
    local root = project({
        ["help/a-b.md"] = page("# a-b: A hyphen"),
        ["help/pair.md"] = page("# pair: A file"),
        ["help/pair/README.md"] = page("# pair: A folder"),
        ["help/nofront/one.md"] = page("# nofront one: A member"),
        ["help/deep/README.md"] = page("# deep: A family"),
        ["help/deep/inner/README.md"] = page("# deep inner: A folder inside a folder"),
        ["help/projects/README.md"] = page("# projects: A family"),
        ["help/projects/init.md"] = page("# projects init: Named like dev project init"),
        ["help/faxes/README.md"] = page("# faxes: A family"),
        ["help/faxes/send.md"] = page("# faxes send: Named like dev fax send"),
        ["help/lint/README.md"] = page("# lint: A folder named like a command"),
        ["fax/send.sh"] = page("#!/usr/bin/env bash", "# Send."),
    })

    -- Expect one problem for each rule
    eq(sorted(problems(root)), {
        ".dev/help/a-b.md:1: " .. NAME_MESSAGE,
        ".dev/help/deep/inner:1: a help folder may not hold a folder",
        ".dev/help/faxes/send.md:1: help member send is also a subcommand of dev fax",
        ".dev/help/lint/README.md:1: help page lint is also a command",
        ".dev/help/nofront:1: the help folder nofront holds no README.md front page",
        ".dev/help/pair:1: help page pair is both a file and a folder",
        ".dev/help/projects/init.md:1: help member init is also a subcommand of dev project",
    })
    fs.remove(root, { recursive = true })
end)

test("a help name may hold a digit after its first letter", function()
    -- Make a member named base64 and a subject that starts with a digit
    local root = project({
        ["help/codec/README.md"] = page("# codec: A family"),
        ["help/codec/base64.md"] = page("# codec base64: A member"),
        ["help/9lives.md"] = page("# 9lives: Starts with a digit"),
    })

    -- Expect only the subject that starts with a digit
    eq(problems(root), { ".dev/help/9lives.md:1: " .. NAME_MESSAGE })
    fs.remove(root, { recursive = true })
end)

test("a kind line that names neither kind is reported", function()
    -- Make pages with each shape of kind line and of first line
    local root = project({
        ["help/a.md"] = page("# a: Unknown kind", "<!-- kind: essay -->"),
        ["help/d.md"] = page("# d: Text after the comment", "<!-- kind: guide --> tail"),
        ["help/e.md"] = page("# e: No kind word", "<!-- kind: -->"),
        ["help/g.md"] = page("# g: A guide", "<!-- kind: guide -->"),
        ["help/r.md"] = page("# r: A reference", "<!-- kind: reference -->"),
        ["help/b.md"] = page("# wrong: Another name"),
        ["help/c.md"] = page("# c:"),
        ["help/fam/README.md"] = page("# fam: A family"),
        ["help/fam/one.md"] = page("# fam two: Another member"),
        ["help/n.md"] = page("Plain text"),
    })

    -- Expect each bad line reported and the two good kinds left alone
    eq(sorted(problems(root)), {
        ".dev/help/a.md:2: " .. KIND_MESSAGE,
        '.dev/help/b.md:1: the first line must be "# b: <summary>"',
        '.dev/help/c.md:1: the first line must be "# c: <summary>"',
        ".dev/help/d.md:2: " .. KIND_MESSAGE,
        ".dev/help/e.md:2: " .. KIND_MESSAGE,
        '.dev/help/fam/one.md:1: the first line must be "# fam one: <summary>"',
        '.dev/help/n.md:1: the first line must be "# n: <summary>"',
    })
    fs.remove(root, { recursive = true })
end)

test("a dev help line that names no command and no page is reported", function()
    -- Make a page of help lines, spans and fenced, that resolve and that do not
    local lines = {
        "# a: A topic",
        "",
        "`dev help nosuchpage`",
        "`dev help <name>`",
        "`dev help [page]`",
        "`dev help lint`",
        "`dev help board ls`",
        "`dev help fam one`",
        "`dev help fam`",
        "`dev help boards`",
        "`dev help -k fam`",
        "`dev help lint # nosuchpage`",
        "`dev help board nope`",
        "`dev help fam two`",
        "`dev help lint now`",
        "`dev help fam one two`",
        "`dev help PAGE`",
        "```",
        "dev help gone",
        "dev help boards # gone",
        "```",
    }
    local root = project({
        ["help/a.md"] = page(table.unpack(lines)),
        ["help/fam/README.md"] = page("# fam: A family"),
        ["help/fam/one.md"] = page("# fam one: A member"),
    })

    -- Expect each line that names nothing, and none that names a command, a subject or a member
    local holder = "holds a placeholder, not a command or a page"
    eq(problems(root), {
        ".dev/help/a.md:3: `dev help nosuchpage`: dev help nosuchpage names no command and no page",
        ".dev/help/a.md:4: `dev help <name>`: dev help <name> " .. holder,
        ".dev/help/a.md:5: `dev help [page]`: dev help [page] " .. holder,
        ".dev/help/a.md:13: `dev help board nope`: dev board has no subcommand nope",
        ".dev/help/a.md:14: `dev help fam two`: help page fam has no member two",
        ".dev/help/a.md:15: `dev help lint now`: dev lint has no subcommand now",
        ".dev/help/a.md:16: `dev help fam one two`: dev help fam takes at most one member word",
        ".dev/help/a.md:17: `dev help PAGE`: dev help PAGE " .. holder,
        ".dev/help/a.md:19: dev help gone names no command and no page",
    })
    fs.remove(root, { recursive = true })
end)

test("a page with no kind line is held to the names and the links only", function()
    -- Make a plain page with no kind line and a page with a bad name and a bad link
    local root = project({
        ["help/plain.md"] = page("# plain: A plain page", "", "Some text.", "```", "x", "```"),
        ["help/Bad.md"] = page("# Bad: A bad name", "", "`dev help nosuchpage`"),
    })

    -- Expect only the name and the link of the second page
    local gone = "`dev help nosuchpage`: dev help nosuchpage names no command and no page"
    eq(sorted(problems(root)), {
        ".dev/help/Bad.md:1: " .. NAME_MESSAGE,
        ".dev/help/Bad.md:3: " .. gone,
    })
    fs.remove(root, { recursive = true })
end)

test("the page check holds the docs folder of dev itself to the folder rules", function()
    -- Make dev's own tree with a docs folder that has no front page and one that holds a folder
    local root = project({})
    for name, text in pairs({
        ["luau/dev/cli.luau"] = "",
        ["docs/x/one.md"] = page("# x one: A member"),
        ["docs/y/README.md"] = page("# y: A family"),
        ["docs/y/inner/README.md"] = page("# y inner: A folder inside a folder"),
    }) do
        assert(fs.mkdir(fs.dirname(`{root}/{name}`), { parents = true }))
        assert(fs.write(`{root}/{name}`, text))
    end

    -- Expect one problem for each folder
    local reg = registry.load(root, { warn = function() end })
    local found = {}
    for _, problem in ipairs(topics.check(reg)) do
        found[#found + 1] = `{problem.file}:{problem.line}: {problem.message}`
    end
    eq(sorted(found), {
        "docs/x:1: the help folder x holds no README.md front page",
        "docs/y/inner:1: a help folder may not hold a folder",
    })
    fs.remove(root, { recursive = true })
end)

test("the pages of dev pass the page check", function()
    -- Check the pages of this repo against the commands of this repo
    local repo = arg[0]:match("^(.*)/tests/lua/") or "."
    local found = {}
    for _, problem in ipairs(help.topic_problems(repo)) do
        found[#found + 1] = `{problem.file}:{problem.line}: {problem.message}`
    end

    -- Expect no problem
    eq(found, {})
end)

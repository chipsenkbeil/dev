--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local fs = require("@dev/fs")
local support = require("./support")
local help = require("@dev/help")
local runtime = require("@dev/runtime")
local ui = require("@dev/ui")

local function project(files)
    local root = support.tempdir()
    assert(fs.mkdir(root .. "/.dev/help", { parents = true }))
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

local function dev(root, args, env)
    local argv = { runtime.exe }
    for _, word in ipairs(args) do
        argv[#argv + 1] = word
    end
    env = env or {}
    return os.capture(argv, { cwd = root, stderr = "stdout", env = env })
end

local function described(text)
    return table.concat({ "#!/usr/bin/env bash", "# " .. text, "" }, "\n")
end

test("help prints no escape under NO_COLOR or into a pipe", function()
    local root = project({ ["a.sh"] = described("A command.") })
    for _, args in ipairs({ {}, { "help", "-a" }, { "help", "a" }, { "a", "-h" } }) do
        local out = dev(root, args, { NO_COLOR = "1" })
        ok(not out:find("\27", 1, true), out)
        out = dev(root, args, { NO_COLOR = "" })
        ok(not out:find("\27", 1, true), out)
    end
end)

test("dev help | head -1 ends without a traceback", function()
    local root = project({ ["a.sh"] = described("A command.") })
    local out, code = os.capture(
        { "sh", "-c", '"$1" help | head -1', "sh", runtime.exe },
        { cwd = root, stderr = "stdout" }
    )
    eq(code, 0)
    ok(out:find("^dev: [^\n]*project at "), out)
    ok(not out:find("traceback", 1, true), out)
end)

test("the curated view lists a project command and its topics, and -a adds the helpers", function()
    -- Make a project with a command, a hidden command and a topic
    local topic = table.concat({ "# t: A topic: with a colon", "", "body", "" }, "\n")
    local root = project({
        ["a.sh"] = described("A command."),
        ["q.sh"] = table.concat({ "#!/usr/bin/env bash", "# Quiet.", "# hidden", "" }, "\n"),
        ["help/t.md"] = topic,
    })

    -- Expect the curated view to list the command and the topic but not the hidden command
    local out = dev(root, { "help" })
    ok(out:find("\n  a +A command%.\n"), out)
    ok(not out:find("  q ", 1, true), out)
    ok(out:find("\nHelp pages\n", 1, true), out)
    ok(out:find("\n  t +A topic: with a colon\n"), out)

    -- Expect -a to add the hidden commands and name each source
    out = dev(root, { "help", "-a" })
    ok(out:find("\nHidden\n", 1, true), out)
    ok(out:find("\n  help +builtin +"), out)
    ok(out:find("\n  q +project +Quiet%.\n"), out)

    -- Expect the topic to print its body and list by name
    eq(dev(root, { "help", "-k", "t" }), topic)
    eq(dev(root, { "help", "--topics" }):find("\nt\tA topic: with a colon\n", 1, true) ~= nil, true)
end)

test("a usage error of dev help names the command and exits 2", function()
    -- Reject an argument given to -a
    local root = project({})
    local out, code = dev(root, { "help", "-a", "x" })
    eq(out, "dev help: The -a flag takes no arguments, but got x.\n")
    eq(code, 2)

    -- Reject a target that is neither a command nor a topic
    out, code = dev(root, { "help", "nosuch" })
    eq(out, "dev help: Unknown command nosuch, and no help page has that name.\n")
    eq(code, 2)

    -- Reject a flag that needs a value
    out, code = dev(root, { "help", "-k" })
    eq(
        out,
        table.concat({
            "dev help: The flag `-k` needs a value.",
            "usage: dev help [--all] [--topics] [--topic NAME] [--no-pager] "
                .. "[--check-topics] [target...]",
            "",
        }, "\n")
    )
    eq(code, 2)

    -- Reject a subcommand of a command that has none
    out, code = dev(root, { "help", "lint", "x" })
    eq(out, "dev help: The command lint has no subcommands.\n")
    eq(code, 2)
end)

test("dev help takes a source prefix and names a bad one", function()
    -- Accept a built-in parent command through its prefix
    local root = project({})
    local out, code = dev(root, { "help", "builtin:board" })
    eq(code, 0)
    ok(out:find("dev builtin:board", 1, true), out)

    -- Accept a built-in subcommand through its prefix
    out, code = dev(root, { "help", "builtin:board", "ls" })
    eq(code, 0)
    ok(out:find("List the cards of the board", 1, true), out)

    -- Refuse an unknown source, with and without a subcommand
    out, code = dev(root, { "help", "project:x" })
    eq(out, "dev help: The source project is not builtin or global.\n")
    eq(code, 2)
    out, code = dev(root, { "help", "project:x", "y" })
    eq(out, "dev help: The source project is not builtin or global.\n")
    eq(code, 2)

    -- Refuse a command the built-ins lack
    out, code = dev(root, { "help", "builtin:nosuch" })
    eq(out, "dev help: The built-in commands have no command nosuch.\n")
    eq(code, 2)
end)

test("a project overview page follows dev's overview", function()
    -- Read dev's own page and keep color out of the output
    local builtin = assert(runtime.asset("docs/overview.md"))
    local env = { NO_COLOR = "1" }

    -- Expect dev's page alone when the project has none
    local out, code = dev(project({}), { "help", "overview" }, env)
    eq(out, builtin)
    eq(code, 0)

    -- Expect the project's page after dev's
    local page = "# overview: What this project is for\n\nIt builds the thing.\n"
    local root = project({ ["help/overview.md"] = page })
    out, code = dev(root, { "help", "overview" }, env)
    eq(out, builtin .. "\n" .. page)
    eq(code, 0)

    -- Expect the page to pass the topic check and show in the topic list
    out, code = dev(root, { "help", "--check-topics" }, env)
    eq(code, 0, out)
    eq(dev(root, { "help", "--topics" }, env):find("overview\tWhat dev is", 1, true) ~= nil, true)
end)

test("a project page named like another built-in page is still refused", function()
    local root = project({ ["help/flags.md"] = "# flags: Clash\n" })
    local out, code = dev(root, { "help", "--check-topics" })
    eq(code, 1)
    ok(out:find("help page flags is also a built-in help page", 1, true), out)
end)

test("no help page comes from the design folder", function()
    -- Put a design file in the project root, beside the .dev folder
    local root = project({})
    assert(fs.mkdir(root .. "/design", { parents = true }))
    assert(fs.write(root .. "/design/record.md", "# record: A design record\n"))

    -- Expect the page list and the topic check to leave it out
    local out, code = dev(root, { "help", "--topics" })
    eq(code, 0, out)
    ok(not out:find("\nrecord\t", 1, true), out)
    ok(not out:find("\noutput-contract\t", 1, true), out)
    out, code = dev(root, { "help", "--check-topics" })
    eq(code, 0, out)

    -- Expect no page named for the record to open
    out, code = dev(root, { "help", "record" })
    eq(out, "dev help: Unknown command record, and no help page has that name.\n")
    eq(code, 2)
end)

test("a source prefix is refused with --remote", function()
    local env = { CI = "", DEV_BOX_MARKER = "/nonexistent/box-marker" }
    local out, code = dev(project({}), { "--remote", "builtin:lint" }, env)
    eq(out, "The flag `--remote` does not take a command with a source prefix.\n")
    eq(code, 2)
end)

test("a topic that shares a command's name is reported by the topic check", function()
    local root = project({
        ["a.sh"] = described("A command."),
        ["help/a.md"] = "# a: A topic named like a command\n",
    })
    local out, code = dev(root, { "help", "--check-topics" })
    eq(code, 1)
    ok(out:find("help page a is also a command", 1, true), out)
end)

test("see_also ends the help with one pointer per listed page", function()
    -- Make commands that list the pages to point at
    local root = project({
        ["one.sh"] = table.concat(
            { "#!/usr/bin/env bash", "# One.", "# see_also: boards", "" },
            "\n"
        ),
        ["two.sh"] = table.concat(
            { "#!/usr/bin/env bash", "# Two.", "# see_also: boards flags", "" },
            "\n"
        ),
        ["three.luau"] = 'return require("@dev/command")({ summary = "Three.", '
            .. 'see_also = { "boards", "flags", "remote" }, run = function() return 0 end })\n',
    })

    -- Expect one page to read as a single pointer
    local out = dev(root, { "help", "one" })
    ok(out:find("\nSee `dev help boards`.\n", 1, true), out)

    -- Expect two pages to join with "and"
    out = dev(root, { "help", "two" })
    ok(out:find("\nSee `dev help boards` and `dev help flags`.\n", 1, true), out)

    -- Expect three pages to join with commas and a final "and"
    out = dev(root, { "three", "--help" })
    ok(out:find("See `dev help boards`, `dev help flags` and `dev help remote`.", 1, true), out)
end)

test("--no-pager is accepted by help and changes nothing off a terminal", function()
    local topic = table.concat({ "# t: A topic", "", "body", "" }, "\n")
    local root = project({ ["help/t.md"] = topic })
    eq(dev(root, { "help", "--no-pager", "-k", "t" }), topic)
    eq(dev(root, { "help", "t", "--no-pager" }), topic)
    eq(dev(root, { "help", "-k", "t" }, { DEV_PAGER = "0" }), topic)
end)

local function styled(root, width)
    local reg = require("@dev/registry").load(root)
    local c = ui.context({ color = true, interactive = false, width = width })
    return help.overview_text({ root = root, args = {}, name = "help" }, reg, c)
end

test(
    "the curated view on a terminal has bold commands, dim headings and one cut line per command",
    function()
        -- Make a command and a topic whose summaries overflow a narrow screen
        local root = project({
            ["a.sh"] = table.concat({
                "#!/usr/bin/env bash",
                "# A command with a description that is far too long for a narrow screen.",
                "",
            }, "\n"),
            ["help/t.md"] = "# t: A topic with a summary that is also far too long for a narrow screen\n",
        })

        -- Expect bold commands and dim headings
        local out = styled(root, 40)
        ok(out:find("\27[2mHelp pages\27[0m\n", 1, true), out)
        ok(out:find("  \27[1ma", 1, true), out)
        ok(out:find("  \27[1mt", 1, true), out)

        -- Expect every line to fit the width
        local text = require("@dev/text")
        for line in out:gmatch("[^\n]+") do
            ok(text.width((line:gsub("\27%[[%d;]*m", ""))) <= 40, line)
        end

        -- Expect the pointer to dev help -a, and cut lines only on a narrow screen
        ok(out:find("\27[36mdev help -a\27[0m", 1, true), out)
        ok(not styled(root, 200):find("`", 1, true))
        ok(out:find("…\n", 1, true), out)
        ok(not styled(root, 200):find("…", 1, true))
    end
)

test("the filter hint is dim and follows the text", function()
    local out = help.hinted("body\n", ui.context({ color = true, interactive = false }))
    eq(
        out,
        table.concat({ "body", "", "\27[2m& filters · / searches · q quits\27[0m", "" }, "\n")
    )
    out = help.hinted("body\n", ui.context({ color = false, interactive = false }))
    eq(out, table.concat({ "body", "", "& filters · / searches · q quits", "" }, "\n"))
end)

test(
    "the curated view pages at any height, less gets -R and -+F, topics keep the height rule",
    function()
        -- Page the curated view at any height
        local plan = help.page_plan({ curated = true }, nil, nil)
        eq(plan.page.rows, 0)
        eq(plan.page.allowed, true)
        eq(plan.page.pager, nil)
        eq(plan.hint, false)

        -- Add -+F and -R to a less pager
        eq(help.page_plan({ curated = true }, "less -FRX", nil).page.pager, "less -FRX -+F -R")
        eq(
            help.page_plan({ curated = true }, "/usr/bin/less", nil).page.pager,
            "/usr/bin/less -+F -R"
        )
        eq(help.page_plan({ curated = true }, "less", nil).hint, true)

        -- Add only -R to a less pager for a topic
        plan = help.page_plan(nil, "less", nil)
        eq(plan.page.pager, "less -R")
        eq(plan.page.rows, nil)
        eq(plan.hint, false)

        -- Leave any other pager as it is
        plan = help.page_plan({ curated = true }, "bat", nil)
        eq(plan.page.rows, 0)
        eq(plan.page.pager, nil)
        eq(plan.hint, false)

        -- Keep the height rule for topics
        plan = help.page_plan(nil, nil, nil)
        eq(plan.page.rows, nil)
        eq(plan.page.pager, nil)
        eq(plan.hint, false)

        -- Refuse to page when paging is switched off
        eq(help.page_plan({ curated = true, no_pager = true }, nil, nil).page.allowed, false)
        eq(help.page_plan({ curated = true }, nil, "0").page.allowed, false)
        eq(help.page_plan({}, nil, "0").page.allowed, false)
    end
)

test("the hint is for less only", function()
    ok(not help.uses_less(nil))
    ok(not help.uses_less(""))
    ok(help.uses_less("less -R"))
    ok(help.uses_less("/usr/bin/less"))
    ok(help.uses_less("  /opt/homebrew/bin/less -FRX"))
    ok(not help.uses_less("more"))
    ok(not help.uses_less("bat --paging=always"))
    ok(not help.uses_less("/usr/bin/lessfilter"))
end)

local function parent_fixture()
    return project({
        ["n/DESCRIPTION"] = "The n parent command\n",
        ["n/a.sh"] = table.concat({
            "#!/usr/bin/env bash",
            "# Run a with a description that is far too long for one line of a narrow screen.",
            "",
        }, "\n"),
        ["n/bb.sh"] = described("Short."),
    })
end

test("parent command help wraps a long subcommand description under its column", function()
    -- Render the parent command help on a narrow screen without escapes
    local text = require("@dev/text")
    local reg = require("@dev/registry").load(parent_fixture())
    local c = ui.context({ color = true, interactive = false, width = 40 })
    local plain = help.parent_text(reg, c, { "n" }):gsub("\27%[[%d;]*m", "")

    -- Expect the long description to wrap under its column
    ok(
        plain:find(
            table.concat({
                "",
                "  a   Run a with a description that is",
                "      far too long for one line of a",
                "      narrow screen.",
                "",
            }, "\n"),
            1,
            true
        ),
        plain
    )

    -- Expect every line to fit the width
    for line in plain:gmatch("\n(  [^\n]+)") do
        ok(text.width(line) <= 40, line)
    end
end)

test("parent command help keeps a short subcommand description on one line", function()
    -- Render the parent command help on a narrow screen without escapes
    local reg = require("@dev/registry").load(parent_fixture())
    local c = ui.context({ color = true, interactive = false, width = 40 })
    local plain = help.parent_text(reg, c, { "n" }):gsub("\27%[[%d;]*m", "")

    -- Expect the short description on one line
    ok(plain:find("\n  bb  Short.\n", 1, true), plain)

    -- Expect a render without color not to wrap the long description
    local bare = ui.context({ color = false, interactive = false, width = 40 })
    local out = help.parent_text(reg, bare, { "n" })
    ok(
        out:find(
            "\n  a   Run a with a description that is far too long for one line of a narrow screen.\n",
            1,
            true
        ),
        out
    )
end)

test("every global flag description starts at one column", function()
    -- Print the help of a command
    local root = project({ ["a.sh"] = described("A command.") })
    local out = dev(root, { "a", "--help" })

    -- Walk the global flags and check each description starts at the same column
    local column, seen, inside = nil, 0, false
    for line in out:gmatch("([^\n]*)\n") do
        if line == "Global flags:" then
            inside = true
        elseif inside and line:sub(1, 2) == "  " then
            local _, stop = line:find("  +", 3)
            ok(stop ~= nil, line)
            column = column or stop + 1
            ok(stop + 1 == column, line)
            seen = seen + 1
        elseif inside then
            break
        end
    end

    -- Expect at least one global flag to have been seen
    ok(seen > 0, out)
end)

local function global_config(files)
    local home = support.tempdir()
    for name, source in pairs(files) do
        local path = home .. "/dev/commands/" .. name
        assert(fs.mkdir(fs.dirname(path), { parents = true }))
        assert(fs.write(path, source))
        assert(os.run({ "chmod", "755", path }) == 0, "chmod failed")
    end
    return home
end

local function sourced_fixture()
    local root = project({
        ["a.sh"] = described("A command."),
        ["lint.sh"] = described("My lint."),
        ["shared.sh"] = described("Project shared."),
    })
    local home = global_config({
        ["hello.sh"] = described("Say hello."),
        ["fmt.sh"] = described("Global fmt."),
        ["shared.sh"] = described("Global shared."),
    })
    return root, { XDG_CONFIG_HOME = home }
end

test("help -a names the source of each command", function()
    local root, env = sourced_fixture()
    local out = dev(root, { "help", "-a" }, env)
    ok(out:find("\n  a +project +A command%.\n"), out)
    ok(out:find("\n  hello +global +Say hello%.\n"), out)
    ok(out:find("\n  test +builtin +"), out)
    ok(out:find("\n  help +builtin +"), out)
    ok(not out:find("(override)", 1, true), out)
    ok(dev(root, { "help" }, env):find("\n  lint +%(override%) +My lint%.\n"))
end)

test("help -a names the source an override replaces", function()
    local root, env = sourced_fixture()
    local out = dev(root, { "help", "-a" }, env)
    ok(out:find("\n  lint +project over builtin +My lint%.\n"), out)
    ok(out:find("\n  fmt +global over builtin +Global fmt%.\n"), out)
    ok(out:find("\n  shared +project over global +Project shared%.\n"), out)
end)

test("help of one command names its source and the one it replaces", function()
    local root, env = sourced_fixture()
    ok(dev(root, { "help", "lint" }, env):find("^dev lint %(project over builtin%)\n"))
    ok(dev(root, { "lint", "-h" }, env):find("^dev lint %(project over builtin%)\n"))
    ok(dev(root, { "help", "fmt" }, env):find("^dev fmt %(global over builtin%)\n"))
    ok(dev(root, { "help", "shared" }, env):find("^dev shared %(project over global%)\n"))
    ok(dev(root, { "help", "hello" }, env):find("^dev hello\n"))
end)

test("help of an override names the prefix that runs the command it replaces", function()
    local root, env = sourced_fixture()
    local line = "\n  the replaced command runs as `dev builtin:lint`\n"
    ok(dev(root, { "help", "lint" }, env):find(line, 1, true), "help lint")
    ok(dev(root, { "lint", "-h" }, env):find(line, 1, true), "lint -h")
    local global = dev(root, { "help", "fmt" }, env)
    ok(global:find("\n  the replaced command runs as `dev builtin:fmt`\n", 1, true), global)
end)

test("help of a global override names dev global and the builtin below it", function()
    local root, env = sourced_fixture()
    local only = dev(root, { "help", "shared" }, env)
    ok(not only:find("dev builtin:", 1, true), only)
    ok(only:find("\n  the replaced command runs as `dev global:shared`\n", 1, true), only)
    local chain = project({ ["fmt.sh"] = described("Project fmt.") })
    local out = dev(chain, { "help", "fmt" }, env)
    local line = "\n  the replaced command runs as `dev global:fmt` and `dev builtin:fmt`\n"
    ok(out:find(line, 1, true), out)
end)

test("help of a command that replaces nothing names no prefix", function()
    local root, env = sourced_fixture()
    ok(not dev(root, { "help", "a" }, env):find("replaced command", 1, true))
    ok(not dev(root, { "help", "hello" }, env):find("replaced command", 1, true))
    ok(not dev(root, { "help", "test" }, env):find("replaced command", 1, true))
end)

test("help of a nested override names every word after the prefix", function()
    local root, env = sourced_fixture()
    assert(fs.mkdir(root .. "/.dev/commands/board", { parents = true }))
    assert(fs.write(root .. "/.dev/commands/board/ls.sh", described("My ls.")))
    assert(os.run({ "chmod", "755", root .. "/.dev/commands/board/ls.sh" }) == 0, "chmod failed")
    local out = dev(root, { "help", "board", "ls" }, env)
    ok(out:find("\n  the replaced command runs as `dev builtin:board ls`\n", 1, true), out)
end)

local WAIT_SPEC = table.concat({
    'return require("@dev/command")({',
    '    summary = "Wait for a card",',
    '    group = "Check your work",',
    "    flags = {",
    '        { name = "wait", short = "w", kind = "number", default = 30, help = "Seconds to wait" },',
    '        { name = "mode", kind = "string", choices = { "fast", "slow" }, repeatable = true, help = "How" },',
    "    },",
    '    args = { { name = "card", required = true, help = "The card" }, { name = "rest", list = true } },',
    "    run = function() return 0 end,",
    "})",
    "",
}, "\n")

test("-h lists flag names and --help draws every flag and argument from the spec", function()
    -- Make a command whose spec declares flags and arguments
    local root = project({ ["w.luau"] = WAIT_SPEC })

    -- Expect -h to list the flag names without their descriptions
    local short = dev(root, { "w", "-h" })
    ok(short:find(table.concat({ "^dev w", "  Wait for a card", "" }, "\n")), short)
    ok(short:find("dev w [flags] <card> [rest...]", 1, true), short)
    ok(short:find("\n  -w, --wait <number>\n", 1, true), short)
    ok(not short:find("Seconds to wait", 1, true), short)

    -- Expect --help to draw every flag and argument from the spec
    local long = dev(root, { "w", "--help" })
    ok(long:find("Seconds to wait (default 30)", 1, true), long)
    ok(long:find("(repeatable; one of fast, slow)", 1, true), long)
    ok(long:find("\n  <card>  +The card %(required%)\n"), long)
    ok(long:find("[rest...]  ", 1, true) and long:find("(list)", 1, true), long)
end)

test("a hidden spec is listed by -a only, and the layer shows", function()
    local root = project({
        ["w.luau"] = WAIT_SPEC:gsub("group = ", "hidden = true, group = "),
    })
    ok(not dev(root, { "help" }):find("\n  w ", 1, true))
    ok(dev(root, { "help", "-a" }):find("\n  w +project +Wait for a card\n"))
end)

test("a hidden subcommand is listed by -a under its parent only", function()
    local root = project({
        ["n/x.sh"] = described("Shown."),
        ["n/y.sh"] = table.concat({ "#!/usr/bin/env bash", "# Secret.", "# hidden", "" }, "\n"),
    })
    ok(not dev(root, { "help" }):find("n y", 1, true))
    ok(not dev(root, { "help", "n" }):find("\n  y ", 1, true))
    ok(dev(root, { "help", "-a" }):find("\n  n y +.-Secret%.\n"))
    fs.remove(root, { recursive = true })
end)

test("dev fetch is hidden from help and still answers", function()
    -- Make a project with no commands of its own
    local root = project({})

    -- Expect the curated view to leave fetch out and -a to list it
    ok(not dev(root, { "help" }):find("\n  fetch ", 1, true))
    ok(dev(root, { "help", "-a" }):find("\n  fetch +builtin +"))

    -- Expect its own help to print
    local out, code = dev(root, { "fetch", "-h" })
    fs.remove(root, { recursive = true })
    eq(code, 0)
    ok(out:find("dev fetch [rest...]", 1, true), out)
end)

test("help modules lists @dev/forge and its resolve function", function()
    local root = project({})
    local out = dev(root, { "help", "modules" })
    fs.remove(root, { recursive = true })
    ok(out:find("- `@dev/forge`: `resolve`.", 1, true), "the @dev/forge entry is missing")
end)

test("the board link, unlink and links help name the other two commands", function()
    local root = project({})
    local link = dev(root, { "board", "link", "--help" })
    local unlink = dev(root, { "board", "unlink", "--help" })
    local links = dev(root, { "board", "links", "--help" })
    fs.remove(root, { recursive = true })
    ok(link:find("`dev board unlink`", 1, true), link)
    ok(link:find("`dev board links`", 1, true), link)
    ok(unlink:find("`dev board link`", 1, true), unlink)
    ok(unlink:find("`dev board links`", 1, true), unlink)
    ok(links:find("`dev board link`", 1, true), links)
    ok(links:find("`dev board unlink`", 1, true), links)
end)

test("the board questions help names how a question is asked and answered", function()
    local root = project({})
    local questions = dev(root, { "board", "questions", "--help" })
    fs.remove(root, { recursive = true })
    ok(questions:find("`dev board ask`", 1, true), questions)
    ok(questions:find("`dev board answer`", 1, true), questions)
end)

test("-a lists a hidden command two levels down", function()
    local root = project({
        ["n/m/x.sh"] = described("Shown."),
        ["n/m/h.sh"] = table.concat({ "#!/usr/bin/env bash", "# Secret.", "# hidden", "" }, "\n"),
    })
    ok(not dev(root, { "help" }):find("n m h", 1, true))
    ok(dev(root, { "help", "-a" }):find("\n  n m h +.-Secret%.\n"))
    fs.remove(root, { recursive = true })
end)

local SHORT_W = table.concat({
    'return require("@dev/command")({ short_for = { "grp", "w" } })',
    "",
}, "\n")

test("help lists a short form in the group of its leaf", function()
    -- Make a leaf with a group and a short form of it
    local root = project({ ["grp/w.luau"] = WAIT_SPEC, ["go.luau"] = SHORT_W })

    -- Expect the short form in the leaf's group with the leaf's summary
    local out = dev(root, { "help" })
    local block = out:match("\nCheck your work\n(.-)\n\n")
    ok(block and block:find("\n?  go +Wait for a card\n"), out)
    ok(block and block:find("  grp ", 1, true), out)
    fs.remove(root, { recursive = true })
end)

test("help of a short form prints the help of its leaf", function()
    -- Make a leaf with flags and a short form of it
    local root = project({ ["grp/w.luau"] = WAIT_SPEC, ["go.luau"] = SHORT_W })

    -- Expect the help of the leaf under the short form's own heading, by both routes
    for _, args in ipairs({ { "help", "go" }, { "go", "--help" } }) do
        local out = dev(root, args)
        ok(out:find("^dev go %(short for dev grp w%)\n  Wait for a card\n"), out)
        ok(out:find("dev go [flags] <card> [rest...]", 1, true), out)
        ok(out:find("Seconds to wait (default 30)", 1, true), out)
    end

    -- Expect the short help to list the leaf's flag names
    local short = dev(root, { "go", "-h" })
    ok(short:find("^dev go %(short for dev grp w%)\n"), short)
    ok(short:find("\n  -w, --wait <number>\n", 1, true), short)
    fs.remove(root, { recursive = true })
end)

test("a short form passes the topic check", function()
    -- Quote a flag of the leaf through the short form in a topic
    local root = project({
        ["grp/w.luau"] = WAIT_SPEC,
        ["go.luau"] = SHORT_W,
        ["help/t.md"] = "# t: A topic\n\nRun `dev go --wait 5` to wait.\n",
    })
    local out, code = dev(root, { "help", "--check-topics" })
    eq({ out, code }, { "", 0 })

    -- Expect a flag the leaf lacks to fail the same check
    assert(fs.write(root .. "/.dev/help/t.md", "# t: A topic\n\nRun `dev go --bogus` to wait.\n"))
    out, code = dev(root, { "help", "--check-topics" })
    eq(code, 1)
    ok(out:find("dev go takes no flag --bogus", 1, true), out)
    fs.remove(root, { recursive = true })
end)

local FRONT = table.concat({ "# fam: A family", "", "Front text.", "" }, "\n")

local function family(): string
    return project({
        ["help/fam/README.md"] = FRONT,
        ["help/fam/one.md"] = table.concat({
            "# fam one: First guide",
            "<!-- kind: guide -->",
            "",
            "Body one.",
            "",
        }, "\n"),
        ["help/fam/alpha.md"] = table.concat({
            "# fam alpha: Alpha guide",
            "<!-- kind: guide -->",
            "",
            "Body alpha.",
            "",
        }, "\n"),
        ["help/fam/two.md"] = table.concat({
            "# fam two: A reference",
            "<!-- kind: reference -->",
            "",
            "Body two.",
            "",
        }, "\n"),
        ["help/fam/three.md"] = table.concat(
            { "# fam three: No kind", "", "Body three.", "" },
            "\n"
        ),
    })
end

local function count(text: string, needle: string): number
    local found, at = 0, 1
    while true do
        local start, stop = text:find(needle, at, true)
        if not start then
            return found
        end
        found, at = found + 1, stop + 1
    end
end

test("a two word help page prints the member of its family", function()
    -- Make a project with a folder page
    local root = family()

    -- Expect the member page without its kind line
    local out, code = dev(root, { "help", "fam", "one" })
    eq(out, table.concat({ "# fam one: First guide", "", "Body one.", "" }, "\n"))
    eq(code, 0)

    -- Expect a member with no kind line to print as it is
    out, code = dev(root, { "help", "fam", "three" })
    eq(out, table.concat({ "# fam three: No kind", "", "Body three.", "" }, "\n"))
    eq(code, 0)
    fs.remove(root, { recursive = true })
end)

test("an unknown member of a help family exits 2 and names the members", function()
    -- Make a project with a folder page
    local root = family()

    -- Expect every member named, whatever its kind
    local out, code = dev(root, { "help", "fam", "nope" })
    eq(out, "dev help: Unknown member nope of fam. The members are alpha, one, three, two.\n")
    eq(code, 2)

    -- Expect an unknown member to win over a third word
    out, code = dev(root, { "help", "fam", "nope", "more" })
    eq(out, "dev help: Unknown member nope of fam. The members are alpha, one, three, two.\n")
    eq(code, 2)

    -- Expect a third word after a member to be a usage error
    out, code = dev(root, { "help", "fam", "one", "more" })
    eq(out, "dev help: A subject takes one member, but got more.\n")
    eq(code, 2)
    fs.remove(root, { recursive = true })
end)

test("the front page of a help family lists each member once by kind", function()
    local root = family()
    local out, code = dev(root, { "help", "fam" })
    eq(code, 0)
    eq(out, FRONT .. table.concat({
        "",
        "Guides",
        "  dev help fam alpha  Alpha guide",
        "  dev help fam one    First guide",
        "",
        "Reference",
        "  dev help fam two  A reference",
        "",
        "Pages",
        "  dev help fam three  No kind",
        "",
    }, "\n"))
    for _, member in ipairs({ "alpha", "one", "two", "three" }) do
        eq(count(out, `dev help fam {member}`), 1, out)
    end
    fs.remove(root, { recursive = true })
end)

test("a page with no kind line prints as it did", function()
    -- Make one-file pages, one with a second line that is no kind line
    local plain = table.concat({ "# plain: A page", "", "Body.", "" }, "\n")
    local noted = table.concat({ "# noted: A page", "<!-- kind: essay -->", "", "Body.", "" }, "\n")
    local root = project({ ["help/plain.md"] = plain, ["help/noted.md"] = noted })

    -- Expect each to print byte for byte, and no member list after it
    eq({ dev(root, { "help", "plain" }) }, { plain, 0 })
    eq({ dev(root, { "help", "noted" }) }, { noted, 0 })
    eq({ dev(root, { "help", "-k", "plain" }) }, { plain, 0 })

    -- Expect a second word after a one-file page to keep its old refusal
    eq(
        { dev(root, { "help", "plain", "x" }) },
        { "dev help: The command plain has no subcommands.\n", 2 }
    )
    fs.remove(root, { recursive = true })
end)

test("the page listing names a family once by its front page", function()
    -- Make a project with a folder page
    local root = family()

    -- Expect the list of pages to hold the front page and no member
    local out = dev(root, { "help", "--topics" })
    eq(count(out, "fam\t"), 1, out)
    ok(out:find("\nfam\tA family\n", 1, true), out)
    ok(not out:find("First guide", 1, true), out)

    -- Expect the curated view to name the family once as well
    out = dev(root, { "help" })
    eq(count(out, "A family"), 1, out)
    ok(out:find("\n  fam +A family\n"), out)
    ok(not out:find("First guide", 1, true), out)
    fs.remove(root, { recursive = true })
end)

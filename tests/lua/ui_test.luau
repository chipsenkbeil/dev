--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local fs = require("@dev/fs")
local support = require("./support")
local term = require("@dev/term")
local text = require("@dev/text")
local ui = require("@dev/ui")

local plain = ui.context({ color = false, interactive = true, width = 80 })

local function column_of(lines, word)
    for _, line in ipairs(lines) do
        local at = line:find(word, 1, true)
        if at then
            return text.width(line:sub(1, at - 1))
        end
    end
end

test("table lines up columns by display width", function()
    local lines = ui.table(
        plain,
        { "NAME", "STATE" },
        { { "é-box", "running" }, { "ci-abc", "stopped" } }
    )
    eq(#lines, 3)
    eq(column_of(lines, "running"), column_of(lines, "stopped"))
    eq(column_of(lines, "STATE"), column_of(lines, "running"))
end)

test("table cuts every line to the width", function()
    local ctx = ui.context({ color = false, interactive = true, width = 10 })
    local lines = ui.table(ctx, { "NAME", "STATE" }, { { "a-very-long-name", "running" } })
    for _, line in ipairs(lines) do
        ok(text.width(line) <= 10)
    end
    ok(lines[2]:find("…", 1, true) ~= nil)
end)

test("table paints styled cells and the header", function()
    local ctx = ui.context({ color = true, interactive = true, width = 80 })
    local lines = ui.table(ctx, { "A" }, { { { text = "x", style = { ui.Style.RED } } } })
    eq(lines[1], "\27[2m\27[1mA\27[0m")
    eq(lines[2], "\27[31mx\27[0m")
end)

test("bar is fill then rest", function()
    eq(
        ui.bar(plain, { used = 2, total = 3, width = 21 }),
        string.rep("█", 14) .. string.rep("░", 7)
    )
end)

test("bar never draws past full or below empty", function()
    local full = string.rep("█", 21)
    eq(ui.bar(plain, { used = 24, total = 9, width = 21 }), full)
    eq(ui.bar(plain, { used = 5, total = 0, width = 21 }), string.rep("░", 21))
    eq(ui.bar(plain, { used = -3, total = 9, width = 21 }), string.rep("░", 21))
end)

test("bar is empty when not interactive", function()
    local ctx = ui.context({ color = false, interactive = false, width = 80 })
    eq(ui.bar(ctx, { used = 2, total = 3, width = 21 }), "")
end)

test("paint wraps in SGR when color is on and passes through when off", function()
    local on = ui.context({ color = true, interactive = true, width = 80 })
    eq(ui.paint(on, "x", ui.Style.GREEN), "\27[32mx\27[0m")
    eq(ui.paint(plain, "x", ui.Style.GREEN), "x")
end)

test("mark draws the glyphs", function()
    local on = ui.context({ color = true, interactive = true, width = 80 })
    eq(ui.mark(on, ui.Mark.RUNNING), "\27[32m●\27[0m")
    eq(ui.mark(on, ui.Mark.STOPPED), "\27[2m○\27[0m")
    eq(ui.mark(on, ui.Mark.OK), "\27[32m✓\27[0m")
    eq(ui.mark(on, ui.Mark.FAIL), "\27[31m✗\27[0m")
    eq(ui.mark(plain, ui.Mark.FAIL), "✗")
end)

local function env_of(vars)
    return function(name: string)
        return vars[name]
    end
end

local function tty(...)
    local set = {}
    for _, fd in ipairs({ ... }) do
        set[fd] = true
    end
    return function(fd: number)
        return set[fd] == true
    end
end

local function size()
    return 30, 100
end

test("context turns color off for NO_COLOR, but not for an empty one", function()
    local function ctx(vars)
        return ui.context({ getenv = env_of(vars), isatty = tty(0, 1), size = size })
    end
    eq(ctx({ NO_COLOR = "1", TERM = "xterm" }).color, false)
    eq(ctx({ NO_COLOR = "", TERM = "xterm" }).color, true)
    eq(ctx({ TERM = "xterm" }).color, true)
    eq(ctx({ TERM = "dumb" }).color, false)
end)

test("context takes width from the terminal", function()
    eq(ui.context({ getenv = env_of({}), isatty = tty(0, 1), size = size }).width, 100)
end)

test("headless context uses the default width without reading the size", function()
    local function size_raises()
        error("size was read")
    end
    local ctx = ui.context({ getenv = env_of({}), isatty = tty(), size = size_raises })
    eq(ctx.width, term.DEFAULT_COLS)
end)

test("context is not interactive unless stdin and stdout are terminals", function()
    local function ctx(isatty)
        return ui.context({ getenv = env_of({ TERM = "xterm" }), isatty = isatty, size = size })
    end
    eq(ctx(tty(0, 1)).interactive, true)
    eq(ctx(tty(0)).interactive, false)
    eq(ctx(tty(1)).interactive, false)
    eq(ctx(tty(0)).color, false)
end)

test("explicit options win over the environment", function()
    local ctx = ui.context({
        color = true,
        interactive = false,
        width = 40,
        getenv = env_of({ NO_COLOR = "1" }),
    })
    eq(ctx.color, true)
    eq(ctx.interactive, false)
    eq(ctx.width, 40)
end)

test("context decides stderr color from fd 2, not stdout", function()
    local function ctx(isatty)
        return ui.context({ getenv = env_of({ TERM = "xterm" }), isatty = isatty, size = size })
    end
    local out_only = ctx(tty(1))
    eq(out_only.color, true)
    eq(out_only.stderr_color, false)
    eq(ctx(tty(2)).stderr_color, true)
    eq(
        ui.context({ getenv = env_of({ TERM = "dumb" }), isatty = tty(2), size = size }).stderr_color,
        false
    )
end)

local function lines_of(count)
    return string.rep("row\n", count)
end

test("should_page pages only text taller than the screen on a terminal", function()
    local tall = { interactive = true, rows = 24 }
    eq(ui.should_page(lines_of(25), tall), true)
    eq(ui.should_page(lines_of(24), tall), false)
    eq(ui.should_page(string.rep("row\n", 24) .. "last", tall), true)
    eq(ui.should_page("", tall), false)
end)

test("should_page prints directly when output is piped or paging is off", function()
    eq(ui.should_page(lines_of(100), { interactive = false, rows = 24 }), false)
    eq(ui.should_page(lines_of(100), { interactive = true, rows = 24, allowed = false }), false)
end)

local function fake_pager(body)
    local dir = assert(fs.mktemp({ dir = true }))
    assert(fs.write(dir .. "/fakepager", table.concat({ "#!/bin/sh", body }, "\n")))
    assert(os.run({ "chmod", "755", dir .. "/fakepager" }) == 0, "chmod failed")
    return dir
end

test("page sends a tall text to the pager command on PATH", function()
    -- Make a pager that records its input and put it on PATH
    local dir = fake_pager('cat >"$1"\n')
    local record = dir .. "/record"
    local content = lines_of(50)
    local path = os.getenv("PATH")
    os.setenv("PATH", dir .. ":" .. path)

    -- Page a tall text through it
    local paged = ui.page(content, {
        pager = "fakepager " .. record,
        interactive = true,
        rows = 24,
    })
    os.setenv("PATH", path)

    -- Check it paged and received the whole text
    eq(paged, true)
    eq(fs.read(record), content)
    fs.remove(dir, { recursive = true })
end)

local function page_output(rows, opts)
    local code = string.format(
        'local ui = require("@dev/ui"); '
            .. "local paged = ui.page(string.rep('row\\n', %d), "
            .. "{ pager = %q, interactive = true, rows = 24, fallback = %s }); "
            .. "require('@dev/os').stdout:write(tostring(paged))",
        rows,
        opts.pager,
        opts.fallback and string.format("%q", opts.fallback) or "nil"
    )
    return os.capture(support.eval(code), { stderr = "stdout" })
end

test("page prints a short text without starting the pager", function()
    local dir = fake_pager('cat >"$1"\n')
    local record = dir .. "/record"
    local out = page_output(3, { pager = dir .. "/fakepager " .. os.quote(record) })
    eq(out, lines_of(3) .. "false")
    eq(fs.exists(record), false)
    fs.remove(dir, { recursive = true })
end)

test("page survives a pager that quits before it reads the text", function()
    local dir = fake_pager("exit 0\n")
    local paged = ui.page(string.rep("a long line of text\n", 200000), {
        pager = dir .. "/fakepager",
        interactive = true,
        rows = 24,
    })
    eq(paged, true)
    fs.remove(dir, { recursive = true })
end)

local WARNING = "The pager failed, so the text follows without it.\n"

test("page prints the text and a warning when the pager command is missing", function()
    local out = page_output(30, { pager = "no-such-pager-command-xyz" })
    ok(out:find(WARNING, 1, true), out)
    ok(out:find(lines_of(30) .. "false", 1, true), out)
end)

test("page prints the text and a warning when the pager exits non-zero", function()
    local dir = fake_pager(table.concat({ "cat >/dev/null", "exit 3", "" }, "\n"))
    local out = page_output(30, { pager = dir .. "/fakepager" })
    ok(out:find(WARNING, 1, true), out)
    ok(out:find(lines_of(30) .. "false", 1, true), out)
    fs.remove(dir, { recursive = true })
end)

test("page prints nothing but the pager's own output when the pager succeeds", function()
    local dir = fake_pager("cat\n")
    local out = page_output(30, { pager = dir .. "/fakepager" })
    eq(out, lines_of(30) .. "true")
    fs.remove(dir, { recursive = true })
end)

test("page prints the fallback text when the pager fails", function()
    local dir = fake_pager(table.concat({ "cat >/dev/null", "exit 3", "" }, "\n"))
    local out = page_output(30, { pager = dir .. "/fakepager", fallback = "plain\n" })
    ok(out:find(WARNING .. "plain\n", 1, true), out)
    ok(not out:find(lines_of(30), 1, true), out)
    fs.remove(dir, { recursive = true })
end)

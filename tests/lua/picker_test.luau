--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local text = require("@dev/text")
local ui = require("@dev/ui")
local picker = require("@dev/ui/picker")
local term = require("@dev/term")

local Key = term.Key
local plain = ui.context({ color = false, interactive = true, width = 80 })

local function items()
    return {
        { value = "one", cells = { "One", "first" } },
        { value = "two", cells = { "Two", "second" } },
        { value = "three", cells = { "Three", "third" } },
    }
end

local function names(values)
    local list = {}
    for i, value in ipairs(values) do
        list[i] = { value = value, cells = { value } }
    end
    return list
end

local function press(model, keys)
    local last
    for _, name in ipairs(keys) do
        last = model:key(name)
    end
    return last
end

test("down then enter picks the second item", function()
    local model = picker.new(items(), { title = "Pick" })
    eq(press(model, { Key.DOWN, Key.ENTER }), picker.Outcome.PICK)
    eq(model:result(), "two")
end)

test("up from the first item stays on the first", function()
    local model = picker.new(items(), { title = "Pick" })
    press(model, { Key.UP, Key.ENTER })
    eq(model:result(), "one")
end)

test("initial puts the cursor on that value", function()
    local model = picker.new(items(), { title = "Pick", initial = "three" })
    press(model, { Key.ENTER })
    eq(model:result(), "three")
end)

test("down skips a disabled item", function()
    local list = items()
    list[2].disabled = "needs 8 GiB more"
    local model = picker.new(list, { title = "Pick" })
    press(model, { Key.DOWN, Key.ENTER })
    eq(model:result(), "three")
end)

test("a disabled first item is skipped and a lone disabled item cannot be picked", function()
    local list = items()
    list[1].disabled = "needs 8 GiB more"
    local model = picker.new(list, { title = "Pick" })
    press(model, { Key.ENTER })
    eq(model:result(), "two")
    list = { { value = "x", cells = { "X" }, disabled = "no" } }
    model = picker.new(list, { title = "Pick" })
    eq(model:key(Key.ENTER), nil)
    eq(model:result(), nil)
end)

test("esc and ctrl-c cancel with no result", function()
    for _, name in ipairs({ Key.ESC, Key.CTRL_C, Key.EOF }) do
        local model = picker.new(items(), { title = "Pick" })
        eq(model:key(name), picker.Outcome.CANCEL)
        eq(model:result(), nil)
    end
end)

test("j, k, q and a go into the query and do not move or cancel", function()
    local model = picker.new(items(), { title = "Pick", multi = true })
    eq(press(model, { "j", "k", "q", "a" }), nil)
    eq(model:lines(plain)[2], "> jkqa")
    eq(model:result(), nil)
end)

test("multi mode: space then ctrl-a then enter returns every value", function()
    local model = picker.new(items(), { title = "Pick", multi = true })
    press(model, { Key.SPACE, "ctrl-a", Key.ENTER })
    eq(model:result(), { "one", "two", "three" })
end)

test("multi mode: ctrl-a twice clears every box", function()
    local model = picker.new(items(), { title = "Pick", multi = true })
    press(model, { "ctrl-a", "ctrl-a", Key.ENTER })
    eq(model:result(), {})
end)

test("multi mode: ctrl-a leaves disabled items unchecked", function()
    local list = items()
    list[2].disabled = "no"
    local model = picker.new(list, { title = "Pick", multi = true })
    press(model, { "ctrl-a", Key.ENTER })
    eq(model:result(), { "one", "three" })
end)

test("multi mode: ctrl-a checks only the rows the query keeps", function()
    local model = picker.new(items(), { title = "Pick", multi = true })
    press(model, { "T", "h", "ctrl-a" })
    press(model, { Key.BACKSPACE, Key.BACKSPACE, Key.ENTER })
    eq(model:result(), { "three" })
end)

test("multi mode: a check made under a query stays when the query changes", function()
    local model = picker.new(names({ "foo", "bar" }), { title = "Pick", multi = true })
    press(model, { "b", "a", Key.SPACE, Key.BACKSPACE, Key.BACKSPACE, Key.ENTER })
    eq(model:result(), { "bar" })
end)

test("multi mode: a row marked checked starts checked", function()
    local list = items()
    list[1].checked = true
    list[3].checked = true
    local model = picker.new(list, { title = "Pick", multi = true })
    press(model, { Key.ENTER })
    eq(model:result(), { "one", "three" })
end)

test("a checked row is ignored outside multi mode and when disabled", function()
    -- Mark two rows checked, one of them disabled
    local list = items()
    list[1].checked = true
    list[2].checked = true
    list[2].disabled = "no"

    -- Expect only the enabled checked row in a multi picker's result
    local model = picker.new(list, { title = "Pick", multi = true })
    press(model, { Key.ENTER })
    eq(model:result(), { "one" })

    -- Expect no checked rows to matter outside multi mode
    model = picker.new(items(), { title = "Pick" })
    press(model, { Key.ENTER })
    eq(model:result(), "one")
end)

test("required multi mode: enter waits until a row is checked", function()
    -- Start a picker that needs one row checked
    local model = picker.new(items(), { title = "Pick", multi = true, required = true })

    -- Expect enter to wait while nothing is checked
    eq(press(model, { Key.ENTER }), nil)
    eq(model:result(), nil)

    -- Expect enter to pick once a row is checked
    eq(press(model, { Key.SPACE, Key.ENTER }), picker.Outcome.PICK)
    eq(model:result(), { "one" })
end)

test("required multi mode: clearing every box blocks enter, and ctrl-c still cancels", function()
    -- Start a required picker with one row checked
    local list = items()
    list[1].checked = true
    local model = picker.new(list, { title = "Pick", multi = true, required = true })

    -- Expect unchecking that row to block enter
    eq(press(model, { Key.SPACE, Key.ENTER }), nil)

    -- Expect ctrl-c to cancel regardless
    eq(press(model, { Key.CTRL_C }), picker.Outcome.CANCEL)
    eq(model:result(), nil)
end)

test("a toggle flips its value in the result on ctrl and its letter", function()
    -- Offer a dry-run toggle
    local toggles = { { key = "d", value = "--dry-run", label = "Dry run" } }

    -- Expect one press to turn it on in the result
    local model = picker.new(items(), { title = "Pick", toggles = toggles })
    press(model, { "ctrl-d", Key.ENTER })
    eq(model:result(), { values = "one", toggles = { "--dry-run" } })

    -- Expect a second press to turn it off again
    model = picker.new(items(), { title = "Pick", toggles = toggles })
    press(model, { "ctrl-d", "ctrl-d", Key.ENTER })
    eq(model:result(), { values = "one", toggles = {} })
end)

test("a toggle's letter alone goes into the query", function()
    local toggles = { { key = "d", value = "--dry-run", label = "Dry run" } }
    local model = picker.new(items(), { title = "Pick", toggles = toggles })
    press(model, { "d" })
    eq(model:lines(plain)[2], "> d")
    press(model, { Key.BACKSPACE, Key.ENTER })
    eq(model:result(), { values = "one", toggles = {} })
end)

test("a toggle that starts on is on in the result", function()
    local toggles = { { key = "d", value = "--dry-run", label = "Dry run", on = true } }
    local model = picker.new(items(), { title = "Pick", toggles = toggles })
    press(model, { Key.ENTER })
    eq(model:result().toggles, { "--dry-run" })
end)

test("lines stay within the width", function()
    -- Make a narrow screen and a list with long cells and a long disabled reason
    local ctx = ui.context({ color = false, interactive = true, width = 30 })
    local list = items()
    list[1].cells = { "A-very-long-name-with-é", "and a long description" }
    list[2].disabled = "needs 8 GiB more than this box has"

    -- Add a toggle with a long label and a long note
    local toggles = { { key = "d", value = "--dry-run", label = "Dry run with a long label" } }
    local model =
        picker.new(list, { title = "Pick a box", note = "a long note here", toggles = toggles })

    -- Expect every drawn line to fit the width
    for _, line in ipairs(model:lines(ctx)) do
        ok(text.width(line) <= 30, line)
    end
end)

test("the last line is the hint", function()
    local lines = picker.new(items(), { title = "Pick" }):lines(plain)
    eq(lines[#lines], "type to filter · ↑/↓ move · enter pick · esc cancel")
end)

test("the query line sits under the title", function()
    local model = picker.new(items(), { title = "Pick" })
    eq(model:lines(plain)[2], "> ")
    press(model, { "o", "n" })
    eq(model:lines(plain)[2], "> on")
end)

test("the title is bold with a dim note and the cursor row has the cursor", function()
    local ctx = ui.context({ color = true, interactive = true, width = 80 })
    local lines = picker.new(items(), { title = "Pick", note = "note" }):lines(ctx)
    eq(lines[1], "\27[1mPick\27[0m \27[2mnote\27[0m")
    ok(lines[3]:find("❯", 1, true))
    ok(not lines[4]:find("❯", 1, true))
end)

test("a disabled row shows its reason", function()
    local list = items()
    list[2].disabled = "needs 8 GiB more"
    local lines = picker.new(list, { title = "Pick" }):lines(plain)
    ok(lines[4]:find("needs 8 GiB more", 1, true))
end)

test("letters filter the rows to the matches, best match first", function()
    -- Type a query that matches a prefix and a scattered run
    local model = picker.new(names({ "bar", "a-f-o", "foo" }), { title = "Pick" })
    press(model, { "f", "o" })

    -- Expect the prefix match first and the row with no match gone
    local lines = model:lines(plain)
    eq(#lines, 5)
    eq(lines[3], "❯ foo")
    eq(lines[4], "  a-f-o")
end)

test("enter picks the cursor row of the filtered rows and down moves among them", function()
    -- Expect enter to pick the best match
    local model = picker.new(names({ "bar", "a-f-o", "foo" }), { title = "Pick" })
    press(model, { "f", "o", Key.ENTER })
    eq(model:result(), "foo")

    -- Expect down to reach the second match, skipping the row the query dropped
    model = picker.new(names({ "bar", "a-f-o", "foo" }), { title = "Pick" })
    press(model, { "f", "o", Key.DOWN, Key.ENTER })
    eq(model:result(), "a-f-o")

    -- Expect down at the last match to stay on it
    model = picker.new(names({ "bar", "a-f-o", "foo" }), { title = "Pick" })
    press(model, { "f", "o", Key.DOWN, Key.DOWN, Key.ENTER })
    eq(model:result(), "a-f-o")
end)

test("backspace edits the query and brings the rows back", function()
    local model = picker.new(names({ "bar", "a-f-o", "foo" }), { title = "Pick" })
    press(model, { "f", "o", "x" })
    eq(#model:lines(plain), 4)
    press(model, { Key.BACKSPACE })
    eq(model:lines(plain)[2], "> fo")
    eq(#model:lines(plain), 5)
    press(model, { Key.BACKSPACE, Key.BACKSPACE, Key.BACKSPACE })
    eq(model:lines(plain)[2], "> ")
    eq(#model:lines(plain), 6)
end)

test("backspace on an empty query changes nothing and removes a whole character", function()
    local model = picker.new(names({ "é", "e" }), { title = "Pick" })
    press(model, { Key.BACKSPACE })
    eq(model:lines(plain)[2], "> ")
    press(model, { "é", Key.BACKSPACE })
    eq(model:lines(plain)[2], "> ")
end)

test("space goes into the query outside multi mode and ranks each word apart", function()
    local model = picker.new(names({ "foo bar", "foo" }), { title = "Pick" })
    press(model, { "b", Key.SPACE, "f" })
    eq(model:lines(plain)[2], "> b f")
    local lines = model:lines(plain)
    eq(#lines, 4)
    eq(lines[3], "❯ foo bar")
end)

test("ctrl-a outside multi mode and an unbound ctrl key are ignored", function()
    local model = picker.new(items(), { title = "Pick" })
    press(model, { "ctrl-a", "ctrl-x" })
    eq(model:lines(plain)[2], "> ")
    eq(model:result(), nil)
end)

test("with no match a dim no match line shows and enter does nothing", function()
    local ctx = ui.context({ color = true, interactive = true, width = 80 })
    local model = picker.new(items(), { title = "Pick" })
    eq(press(model, { "z", "z", "z", Key.ENTER }), nil)
    eq(model:result(), nil)
    local lines = model:lines(ctx)
    eq(lines[3], "\27[2mno match\27[0m")
    eq(#lines, 4)
    press(model, { Key.UP, Key.DOWN, Key.PGDN, Key.PGUP, Key.HOME, Key.END, Key.ENTER })
    eq(model:result(), nil)
end)

test("the cursor lands on the first enabled row the query keeps", function()
    local list = names({ "foo", "a-f-o" })
    list[1].disabled = "no"
    local model = picker.new(list, { title = "Pick" })
    press(model, { "f", "o", Key.ENTER })
    eq(model:result(), "a-f-o")
end)

test("matched characters are bold cyan with color on", function()
    local ctx = ui.context({ color = true, interactive = true, width = 80 })
    local model = picker.new(names({ "a-f-o", "foo" }), { title = "Pick" })
    press(model, { "f", "o" })
    local lines = model:lines(ctx)
    eq(lines[3], "\27[36m❯\27[0m \27[1m\27[36mfo\27[0mo")
    eq(lines[4], "  a-\27[1m\27[36mf\27[0m-\27[1m\27[36mo\27[0m")
end)

test("matched characters are plain with color off", function()
    local model = picker.new(names({ "a-f-o", "foo" }), { title = "Pick" })
    press(model, { "f", "o" })
    local lines = model:lines(plain)
    eq(lines[3], "❯ foo")
    eq(lines[4], "  a-f-o")
end)

test("a query matches across the cells of a row and paints the cell it falls in", function()
    local ctx = ui.context({ color = true, interactive = true, width = 80 })
    local model = picker.new(items(), { title = "Pick" })
    press(model, { "f", "i", "r" })
    local lines = model:lines(ctx)
    eq(#lines, 4)
    ok(lines[3]:find("\27[1m\27[36mfir\27[0mst", 1, true), lines[3])
end)

test("a wide character in an earlier cell does not shift the painted match", function()
    local ctx = ui.context({ color = true, interactive = true, width = 80 })
    local model = picker.new({ { value = "w", cells = { "日本", "zed" } } }, { title = "Pick" })
    press(model, { "z", "e", "d" })
    ok(model:lines(ctx)[3]:find("\27[1m\27[36mzed\27[0m", 1, true), model:lines(ctx)[3])
end)

test("a disabled row that matches is dim with no matched characters painted", function()
    local ctx = ui.context({ color = true, interactive = true, width = 80 })
    local list = names({ "foo" })
    list[1].disabled = "no"
    local model = picker.new(list, { title = "Pick" })
    press(model, { "f" })
    eq(model:lines(ctx)[3], "\27[2m❯ foo  (no)\27[0m")
end)

test("multi rows show boxes and the toggle line shows its key", function()
    -- Make a multi picker with a toggle
    local toggles = { { key = "d", value = "--dry-run", label = "Dry run" } }
    local model = picker.new(items(), { title = "Pick", multi = true, toggles = toggles })

    -- Check the first row
    press(model, { Key.SPACE })

    -- Expect boxes on the rows and the toggle's key on its line
    local lines = model:lines(plain)
    ok(lines[3]:find("[x]", 1, true))
    ok(lines[4]:find("[ ]", 1, true))
    eq(lines[#lines - 1], "[ ] ctrl-d Dry run")
end)

test("run with auto returns the only enabled item without drawing", function()
    local list = items()
    list[1].disabled = "no"
    list[3].disabled = "no"
    eq(picker.run(plain, list, { title = "Pick", auto = true }), "two")
    eq(picker.run(plain, list, { title = "Pick", auto = true, multi = true }), { "two" })
end)

local function many(n)
    local list = {}
    for i = 1, n do
        list[i] = { value = "v" .. i, cells = { "Row " .. i } }
    end
    return list
end

local function tall(height)
    return ui.context({ color = false, interactive = true, width = 80, height = height })
end

local function cursor_row(lines)
    for i, line in ipairs(lines) do
        if line:find("❯", 1, true) then
            return i
        end
    end
end

test("a list that fits draws with no indicator whatever the height", function()
    local lines = picker.new(items(), { title = "Pick" }):lines(tall(6))
    eq(#lines, 6)
    for _, line in ipairs(lines) do
        ok(not line:find("more", 1, true), line)
    end
end)

test("a tall list never draws more lines than the height", function()
    local model = picker.new(many(30), { title = "Pick" })
    for _ = 1, 40 do
        ok(#model:lines(tall(10)) <= 10)
        model:key(Key.DOWN)
    end
end)

test("a tall list keeps the cursor row in the window as it moves", function()
    -- Start a tall list at the top
    local model = picker.new(many(30), { title = "Pick" })

    -- Expect the cursor row to stay in view moving down
    for _ = 1, 12 do
        model:key(Key.DOWN)
        ok(cursor_row(model:lines(tall(10))), "cursor row missing")
    end

    -- Expect it to stay in view moving back up
    for _ = 1, 12 do
        model:key(Key.UP)
        ok(cursor_row(model:lines(tall(10))), "cursor row missing")
    end
end)

test("the first draw of a tall list shows only a down indicator", function()
    local lines = picker.new(many(30), { title = "Pick" }):lines(tall(10))
    eq(lines[#lines - 1], "↓ 24 more")
    for _, line in ipairs(lines) do
        ok(not line:find("^↑ %d+ more"), line)
    end
end)

test("at the end of a tall list only an up indicator shows", function()
    -- Jump to the end of a tall list
    local model = picker.new(many(30), { title = "Pick" })
    press(model, { Key.END })

    -- Expect the window to end on the last row under an up indicator
    local lines = model:lines(tall(10))
    eq(#lines, 10)
    eq(lines[3], "↑ 24 more")
    ok(lines[#lines - 1]:find("Row 30", 1, true))

    -- Expect no down indicator
    for _, line in ipairs(lines) do
        ok(not line:find("^↓ %d+ more"), line)
    end
end)

test("in the middle both indicators count the rows cut off", function()
    -- Move a tall list's cursor to the middle
    local model = picker.new(many(30), { title = "Pick" })
    for _ = 1, 12 do
        model:key(Key.DOWN)
    end

    -- Read the counts the two indicators show
    local lines = model:lines(tall(10))
    local up = tonumber(lines[3]:match("^↑ (%d+) more$"))
    local down = tonumber(lines[#lines - 1]:match("^↓ (%d+) more$"))

    -- Expect the counts and the visible rows to cover every row
    eq(up + down + (#lines - 5), 30)
end)

test("toggles take one line from the window", function()
    local toggles = { { key = "d", value = "--dry-run", label = "Dry run" } }
    local lines = picker.new(many(30), { title = "Pick", toggles = toggles }):lines(tall(10))
    eq(#lines, 10)
    eq(lines[#lines - 1], "[ ] ctrl-d Dry run")
end)

test("pgdn and pgup move by a window and home and end by the list", function()
    -- Expect a page down to move by one window
    local model = picker.new(many(30), { title = "Pick" })
    model:lines(tall(10))
    press(model, { Key.PGDN, Key.ENTER })
    eq(model:result(), "v8")

    -- Expect a page up to come back to the first row
    model = picker.new(many(30), { title = "Pick" })
    model:lines(tall(10))
    press(model, { Key.PGDN, Key.PGUP, Key.ENTER })
    eq(model:result(), "v1")

    -- Expect end to jump to the last row
    model = picker.new(many(30), { title = "Pick" })
    press(model, { Key.END, Key.ENTER })
    eq(model:result(), "v30")

    -- Expect home to jump back to the first row
    model = picker.new(many(30), { title = "Pick" })
    press(model, { Key.END, Key.HOME, Key.ENTER })
    eq(model:result(), "v1")
end)

test("paging and the ends skip disabled rows", function()
    -- Disable the last row and the row a page down would land on
    local list = many(30)
    list[30].disabled = "no"
    list[8].disabled = "no"

    -- Expect end to land on the last enabled row
    local model = picker.new(list, { title = "Pick" })
    model:lines(tall(10))
    press(model, { Key.END, Key.ENTER })
    eq(model:result(), "v29")

    -- Expect a page down to skip past the disabled row
    model = picker.new(list, { title = "Pick" })
    model:lines(tall(10))
    press(model, { Key.PGDN, Key.ENTER })
    eq(model:result(), "v9")
end)

test("paging goes past a run of disabled rows", function()
    -- Disable a run of rows after the first
    local list = many(30)
    for i = 2, 11 do
        list[i].disabled = "no"
    end

    -- Expect a page down to land past the run
    local model = picker.new(list, { title = "Pick" })
    model:lines(tall(10))
    press(model, { Key.PGDN, Key.ENTER })
    eq(model:result(), "v12")

    -- Disable a run of rows before the last
    list = many(30)
    for i = 20, 29 do
        list[i].disabled = "no"
    end

    -- Expect a page up from the last row to land before the run
    model = picker.new(list, { title = "Pick", initial = "v30" })
    model:lines(tall(10))
    press(model, { Key.PGUP, Key.ENTER })
    eq(model:result(), "v19")
end)

test("paging and the ends stay put when the cursor row is the only enabled one", function()
    for _, key in ipairs({ Key.PGUP, Key.PGDN, Key.HOME, Key.END }) do
        local list = many(30)
        for i = 1, 30 do
            list[i].disabled = i ~= 15 and "no" or nil
        end
        local model = picker.new(list, { title = "Pick" })
        model:lines(tall(10))
        press(model, { key, Key.ENTER })
        eq(model:result(), "v15")
    end
end)

test("an empty list draws at any height without looping", function()
    for _, height in ipairs({ 0, 1, 10 }) do
        eq(#picker.new({}, { title = "P" }):lines(tall(height)), 3)
    end
end)

test("a tall list at a tiny height draws the 3-line minimum window", function()
    for _, height in ipairs({ 0, 1, 4 }) do
        local model = picker.new(many(30), { title = "P" })
        eq(#model:lines(tall(height)), 6)
        press(model, { Key.END })
        eq(#model:lines(tall(height)), 6)
    end
    local toggles = { { key = "d", value = "--dry-run", label = "Dry run" } }
    eq(#picker.new(many(30), { title = "P", toggles = toggles }):lines(tall(0)), 7)
end)

test("with no height every row is drawn", function()
    eq(#picker.new(many(30), { title = "P" }):lines(plain), 33)
end)

test("a query that keeps a long list scrolls over the rows it keeps", function()
    local model = picker.new(many(30), { title = "Pick" })
    press(model, { "1" })
    local lines = model:lines(tall(10))
    ok(#lines <= 10)
    ok(lines[#lines - 1]:find("^↓ %d+ more$"), lines[#lines - 1])
    press(model, { Key.END })
    ok(cursor_row(model:lines(tall(10))), "cursor row missing")
    press(model, { Key.ENTER })
    ok(model:result():find("1", 1, true), model:result())
end)

test("building a context never reads the height and with_height copies it", function()
    local asked = 0
    local ctx = ui.context({
        color = false,
        interactive = true,
        width = 80,
        size = function()
            asked = asked + 1
            return 10, 80
        end,
    })
    eq(ctx.height, nil)
    eq(ctx:with_height(7).height, 7)
    eq(asked, 0)
end)

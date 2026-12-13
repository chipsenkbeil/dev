--!strict
local fuzzy = require("@dev/fuzzy")
local term = require("@dev/term")
local text = require("@dev/text")
local ui = require("@dev/ui")

local Key = term.Key
local Style = ui.Style

export type Item = {
    ---handed back when the row is picked
    value: string,
    ---column texts, lined up with the other rows
    cells: { string },
    ---why the row cannot be picked
    disabled: string?,
    ---whether the row starts checked in multi mode
    checked: boolean?,
}

export type Toggle = {
    ---letter that flips it with ctrl held
    key: string,
    ---handed back in `toggles` while it is on
    value: string,
    ---text after the box
    label: string,
    ---whether it starts on
    on: boolean?,
}

export type Opts = {
    ---line above the rows
    title: string,
    ---dim text after the title
    note: string?,
    ---value of the row that starts under the cursor
    initial: string?,
    ---whether several rows can be checked
    multi: boolean?,
    ---whether enter waits until a row is checked in multi mode
    required: boolean?,
    ---skip the screen when exactly one row is enabled
    auto: boolean?,
    ---on and off choices below the rows
    toggles: { Toggle }?,
}

export type Result = {
    ---the picked value, or the checked values in multi mode
    values: string | { string },
    ---values of the toggles that are on
    toggles: { string },
}

---What a pick gives back: a value, the checked values, or a result table when there are toggles.
export type Picked = string | { string } | Result

---What `Model:key` returns once the user is done.
export type Outcome = "pick" | "cancel"

type OutcomeSet = {
    ---the user picked
    PICK: Outcome,
    ---the user cancelled
    CANCEL: Outcome,
}

local Outcome: OutcomeSet = {
    PICK = "pick",
    CANCEL = "cancel",
}

local M = {
    Outcome = Outcome,
}

export type Model = {
    ---rows in display order
    __items: { Item },
    ---options the picker was made with
    __opts: Opts,
    ---whether several rows can be checked
    __multi: boolean,
    ---mapping of row index -> checked
    __checked: { [number]: boolean },
    ---whether the options list toggles
    __has_toggles: boolean,
    ---toggles with their current `on`
    __toggles: { Toggle },
    ---text typed to filter the rows
    __query: string,
    ---each row's cells joined by a space, which the query is ranked against
    __haystack: { string },
    ---indices of the rows the query keeps, best match first
    __visible: { number },
    ---mapping of row index -> positions of the matched characters in its joined cells
    __matches: { [number]: { number } },
    ---index of the row under the cursor, 0 when no row is shown
    __cursor: number,
    ---place in `__visible` of the first row in the window
    __top: number,
    ---rows `pgup` and `pgdn` move by
    __page: number,
    ---`Outcome` value once the user is done
    __outcome: Outcome?,
    ---pick row `index` as if the user had chosen it
    __pick_only: (self: Model, index: number) -> (),
    ---move the cursor to the next enabled row in a direction
    __move: (self: Model, step: number) -> (),
    ---move the cursor to the first enabled row at or past place `target` in a direction
    __jump: (self: Model, target: number, step: number) -> (),
    ---rank the rows against the query and put the cursor on the best enabled one
    __refilter: (self: Model) -> (),
    ---check every enabled row shown, or clear them all when they are all checked
    __flip_all: (self: Model) -> (),
    ---tell whether enter may finish
    __may_finish: (self: Model) -> boolean,
    ---handle one key
    key: (self: Model, name: string) -> Outcome?,
    ---collect what the user picked
    result: (self: Model) -> Picked?,
    ---measure the columns across all rows
    __widths: (self: Model) -> { number },
    ---draw one row
    __row: (self: Model, ctx: ui.Context, i: number, widths: { number }) -> string,
    ---find the last row shown for a window that starts at `top`
    __last_shown: (self: Model, top: number, window: number) -> number,
    ---slide the window so the cursor is in it
    __scroll: (self: Model, window: number) -> number,
    ---draw the picker as lines, each cut to the context's width
    lines: (self: Model, ctx: ui.Context) -> { string },
}

local HINT = "type to filter · ↑/↓ move · enter pick · esc cancel"
local NO_MATCH = "no match"
local PROMPT = "> "
local CURSOR = "❯"
local TOGGLE_PREFIX = "ctrl-"
local ENTER_SCREEN = "\27[?1049h\27[?25l"
local LEAVE_SCREEN = "\27[?25h\27[?1049l"
local CLEAR = "\27[H\27[J"
local DEFAULT_PAGE = 10
local MIN_WINDOW = 3

---Find where the cursor row stands among the rows shown.
---@return place in `__visible`, 0 when no row is shown
local function cursor_place(self: Model): number
    for place, index in ipairs(self.__visible) do
        if index == self.__cursor then
            return place
        end
    end
    return 0
end

---Pick row `index` as if the user had chosen it.
---@param index row to pick
local function pick_only(self: Model, index: number)
    self.__cursor = index
    self.__checked[index] = true
    self.__outcome = Outcome.PICK
end

---Move the cursor to the next enabled row shown in a direction.
---@param step -1 to move up, 1 to move down
local function move(self: Model, step: number)
    local visible = self.__visible
    local at = cursor_place(self) + step
    while visible[at] do
        if not self.__items[visible[at]].disabled then
            self.__cursor = visible[at]
            return
        end
        at = at + step
    end
end

---Move the cursor to the first enabled row shown at or past a place in a direction.
---
---With none before the end of the rows shown, it takes the nearest enabled row between `target`
---and the cursor, and stays put when there is none.
---@param target place among the rows shown to aim for, cut to them
---@param step 1 to look further down from there, -1 to look further up
local function jump(self: Model, target: number, step: number)
    local items, visible = self.__items, self.__visible
    local from = math.max(1, math.min(#visible, target))
    local at = from
    while visible[at] and items[visible[at]].disabled do
        at = at + step
    end
    if not visible[at] then
        at = from
        while visible[at] and items[visible[at]].disabled and visible[at] ~= self.__cursor do
            at = at - step
        end
    end
    if visible[at] and not items[visible[at]].disabled then
        self.__cursor = visible[at]
    end
end

---Rank the rows against the query and put the cursor on the best enabled one.
---
---With no enabled row among the ones shown the cursor takes the first of them, and with none shown
---it is 0. The window goes back to the top.
local function refilter(self: Model)
    local visible: { number } = {}
    local matches: { [number]: { number } } = {}
    if self.__query == "" then
        for i = 1, #self.__items do
            visible[i] = i
        end
    else
        for _, found in fuzzy.rank(self.__query, self.__haystack) do
            visible[#visible + 1] = found.index
            matches[found.index] = found.positions
        end
    end
    self.__visible = visible
    self.__matches = matches
    self.__top = 1
    self.__cursor = visible[1] or 0
    for _, index in ipairs(visible) do
        if not self.__items[index].disabled then
            self.__cursor = index
            break
        end
    end
end

---Check every enabled row shown, or clear them all when they are all checked.
local function flip_all(self: Model)
    local all = true
    for _, index in ipairs(self.__visible) do
        all = all and (self.__items[index].disabled ~= nil or self.__checked[index] == true)
    end
    for _, index in ipairs(self.__visible) do
        if not self.__items[index].disabled then
            self.__checked[index] = not all
        end
    end
end

---Tell whether enter may finish, which a required multi picker allows once a row is checked.
---@return whether enter may finish, never while a required multi picker has no row checked
local function may_finish(self: Model): boolean
    if not (self.__multi and self.__opts.required) then
        return true
    end
    for i, item in ipairs(self.__items) do
        if self.__checked[i] and not item.disabled then
            return true
        end
    end
    return false
end

---Take off the last character of `query`.
---@param query text typed so far
---@return the text without its last character
local function drop_last(query: string): string
    local last = utf8.offset(query, -1)
    return if last then query:sub(1, last - 1) else ""
end

---Handle one key.
---
---Esc, ctrl-c and end of input cancel. Any single character is typed into the query, and
---backspace takes the last one off, except that space checks the cursor row in multi mode. The
---arrows, ctrl-p, ctrl-n, pgup, pgdn, home and end move the cursor. Ctrl-a flips every row shown
---in multi mode, and ctrl and a toggle's letter flips the toggle. Enter picks the row under the
---cursor unless it is disabled, or a required multi picker has no row checked.
---@param name key name from `dev.term`
---@return the `Outcome` value once the user is done, nil while the picker goes on
local function handle_key(self: Model, name: string): Outcome?
    if name == Key.ESC or name == Key.CTRL_C or name == Key.EOF then
        self.__outcome = Outcome.CANCEL
        return Outcome.CANCEL
    end
    for _, toggle in ipairs(self.__toggles) do
        if name == TOGGLE_PREFIX .. toggle.key then
            toggle.on = not toggle.on
            return nil
        end
    end
    if name == Key.UP then
        self:__move(-1)
    elseif name == Key.DOWN then
        self:__move(1)
    elseif name == Key.PGUP then
        self:__jump(cursor_place(self) - self.__page, -1)
    elseif name == Key.PGDN then
        self:__jump(cursor_place(self) + self.__page, 1)
    elseif name == Key.HOME then
        self:__jump(1, -1)
    elseif name == Key.END then
        self:__jump(#self.__visible, 1)
    elseif name == Key.SPACE and self.__multi then
        local item = self.__items[self.__cursor]
        if item and not item.disabled then
            self.__checked[self.__cursor] = not self.__checked[self.__cursor]
        end
    elseif name == Key.CTRL_A and self.__multi then
        self:__flip_all()
    elseif name == Key.ENTER then
        local item = self.__items[self.__cursor]
        if item and not item.disabled and self:__may_finish() then
            self.__outcome = Outcome.PICK
            return Outcome.PICK
        end
    elseif name == Key.BACKSPACE then
        if self.__query ~= "" then
            self.__query = drop_last(self.__query)
            self:__refilter()
        end
    elseif name == Key.SPACE or utf8.len(name) == 1 then
        self.__query ..= if name == Key.SPACE then " " else name
        self:__refilter()
    end
    return nil
end

---Collect what the user picked.
---@return the picked value or checked values, a result table with toggles, nil unless picked
local function collect(self: Model): Picked?
    if self.__outcome ~= Outcome.PICK then
        return nil
    end
    local picked: string | { string }
    if self.__multi then
        local values: { string } = {}
        for i, item in ipairs(self.__items) do
            if self.__checked[i] then
                values[#values + 1] = item.value
            end
        end
        picked = values
    else
        picked = self.__items[self.__cursor].value
    end
    if not self.__has_toggles then
        return picked
    end
    local on: { string } = {}
    for _, toggle in ipairs(self.__toggles) do
        if toggle.on then
            on[#on + 1] = toggle.value
        end
    end
    return { values = picked, toggles = on }
end

---Measure the columns across all rows.
---@return width of each column
local function column_widths(self: Model): { number }
    local widths: { number } = {}
    for _, item in ipairs(self.__items) do
        for c, cell in ipairs(item.cells) do
            widths[c] = math.max(widths[c] or 0, text.width(cell))
        end
    end
    return widths
end

---Paint the matched characters of one cell bold cyan.
---@param ctx drawing settings
---@param cell the cell's text
---@param before characters of the row before this cell, its separators included
---@param matched mapping of character position in the row -> true
---@return the cell with each run of matched characters painted
local function mark_matches(
    ctx: ui.Context,
    cell: string,
    before: number,
    matched: { [number]: boolean }
): string
    local out: { string } = {}
    local run: { string } = {}
    local function close()
        if #run > 0 then
            out[#out + 1] = ui.paint(ctx, table.concat(run), Style.BOLD, Style.CYAN)
            run = {}
        end
    end
    local at = before
    for _, code in utf8.codes(cell) do
        at += 1
        if matched[at] then
            run[#run + 1] = utf8.char(code)
        else
            close()
            out[#out + 1] = utf8.char(code)
        end
    end
    close()
    return table.concat(out)
end

---Draw one row.
---
---A row that can be picked gets its matched characters painted when the context has color.
---@param ctx drawing settings
---@param i index of the row to draw
---@param widths width of each column
---@return the row as shown, before it is cut to the width
local function draw_row(self: Model, ctx: ui.Context, i: number, widths: { number }): string
    local item = self.__items[i]
    local positions = self.__matches[i]
    local matched: { [number]: boolean } = {}
    for _, position in ipairs(if positions and ctx.color then positions else {}) do
        matched[position] = true
    end
    local cells: { string } = {}
    local before = 0
    for c, cell in ipairs(item.cells) do
        local pad = c < #item.cells and string.rep(" ", widths[c] - text.width(cell)) or ""
        local shown = cell
        if next(matched) and not item.disabled then
            shown = mark_matches(ctx, cell, before, matched)
        end
        cells[c] = shown .. pad
        before += (utf8.len(cell) or 0) + 1
    end
    local row = table.concat(cells, text.GAP)
    local box = ""
    if self.__multi then
        box = self.__checked[i] and "[x] " or "[ ] "
    end
    local marker = i == self.__cursor and CURSOR or " "
    if item.disabled then
        return ui.paint(
            ctx,
            marker .. " " .. box .. row .. text.GAP .. "(" .. item.disabled .. ")",
            Style.DIM
        )
    end
    if i == self.__cursor then
        return ui.paint(ctx, marker, Style.CYAN) .. " " .. box .. row
    end
    return marker .. " " .. box .. row
end

---Find the last row shown for a window that starts at `top`.
---@param top place in `__visible` of the first row in the window
---@param window lines the window has, indicators included
---@return place in `__visible` of the last row shown
local function last_shown(self: Model, top: number, window: number): number
    local count = #self.__visible
    local room = window - (top > 1 and 1 or 0)
    if top + room - 1 >= count then
        return count
    end
    return top + room - 2
end

---Slide the window so the cursor is in it.
---@param window lines the window has, indicators included
---@return place in `__visible` of the last row shown
local function scroll(self: Model, window: number): number
    local place = cursor_place(self)
    local top = math.min(self.__top, place)
    while self:__last_shown(top, window) < place and top < place do
        top = top + 1
    end
    self.__top = top
    return self:__last_shown(top, window)
end

---Draw the picker as lines, each cut to the context's width.
---
---When `ctx.height` is set and the rows do not fit, the rows shown are a window that follows the
---cursor, with a dim `↑ n more` and `↓ n more` line standing in for the rows cut off. The window
---is never under 3 lines, so below 6 lines of rows and frame (7 with toggles) the picker draws more
---than the height. With no `ctx.height` every row is drawn.
---@param ctx drawing settings
---@return the title, the query, the rows or `no match`, the toggles when there are any, the hint
local function draw_lines(self: Model, ctx: ui.Context): { string }
    -- Put the title, with its note, on the first line and the query under it
    local out: { string } = {}
    local title = ui.paint(ctx, self.__opts.title, Style.BOLD)
    if self.__opts.note then
        title = title .. " " .. ui.paint(ctx, self.__opts.note, Style.DIM)
    end
    out[1] = text.fit(title, ctx.width)
    out[2] = text.fit(PROMPT .. self.__query, ctx.width)

    -- Show only the window of rows around the cursor when the height cuts them off
    local widths = self:__widths()
    local count = #self.__visible
    local first, last = 1, count
    local window = (ctx.height or 0) - 3 - (self.__has_toggles and 1 or 0)
    if ctx.height and count > 0 and count > window then
        window = math.max(window, MIN_WINDOW)
        self.__page = window
        last = self:__scroll(window)
        first = self.__top
    end
    if first > 1 then
        out[#out + 1] =
            text.fit(ui.paint(ctx, "↑ " .. (first - 1) .. " more", Style.DIM), ctx.width)
    end
    for place = first, last do
        out[#out + 1] = text.fit(self:__row(ctx, self.__visible[place], widths), ctx.width)
    end
    if last < count then
        out[#out + 1] =
            text.fit(ui.paint(ctx, "↓ " .. (count - last) .. " more", Style.DIM), ctx.width)
    end
    if count == 0 and #self.__items > 0 then
        out[#out + 1] = text.fit(ui.paint(ctx, NO_MATCH, Style.DIM), ctx.width)
    end

    -- Close with the toggles and the key hint
    if self.__has_toggles then
        local parts: { string } = {}
        for i, toggle in ipairs(self.__toggles) do
            parts[i] =
                `{if toggle.on then "[x] " else "[ ] "}{TOGGLE_PREFIX}{toggle.key} {toggle.label}`
        end
        out[#out + 1] = text.fit(table.concat(parts, text.GAP), ctx.width)
    end
    out[#out + 1] = text.fit(ui.paint(ctx, HINT, Style.DIM), ctx.width)
    return out
end

---Make a picker over `items`.
---@param items rows in display order
---@param opts how to show and what to allow
---@return a picker with an empty query and the cursor on the first enabled row
function M.new(items: { Item }, opts: Opts): Model
    local haystack: { string } = {}
    for i, item in ipairs(items) do
        haystack[i] = table.concat(item.cells, " ")
    end
    local model: Model = {
        __items = items,
        __opts = opts,
        __multi = opts.multi == true,
        __checked = {},
        __has_toggles = opts.toggles ~= nil,
        __toggles = {},
        __query = "",
        __haystack = haystack,
        __visible = {},
        __matches = {},
        __cursor = 0,
        __top = 1,
        __page = DEFAULT_PAGE,
        __outcome = nil,
        __pick_only = pick_only,
        __move = move,
        __jump = jump,
        __refilter = refilter,
        __flip_all = flip_all,
        __may_finish = may_finish,
        key = handle_key,
        result = collect,
        __widths = column_widths,
        __row = draw_row,
        __last_shown = last_shown,
        __scroll = scroll,
        lines = draw_lines,
    }
    model:__refilter()
    for i, item in ipairs(items) do
        if model.__multi and item.checked and not item.disabled then
            model.__checked[i] = true
        end
        if item.value == opts.initial and not item.disabled then
            model.__cursor = i
            break
        end
    end
    for i, toggle in ipairs(opts.toggles or {}) do
        model.__toggles[i] = {
            key = toggle.key,
            value = toggle.value,
            label = toggle.label,
            on = toggle.on == true,
        }
    end
    return model
end

local function only_enabled(items: { Item }): number?
    local found: number?
    for i, item in ipairs(items) do
        if not item.disabled then
            if found then
                return nil
            end
            found = i
        end
    end
    return found
end

local function interact(ctx: ui.Context, model: Model, screen: { fd: number }): Picked?
    while true do
        local drawn = if ctx.height then ctx else ctx:with_height((ctx.size()))
        term.write(screen.fd, CLEAR .. table.concat(model:lines(drawn), "\r\n"))
        if model:key(term.read_key(screen.fd)) then
            return model:result()
        end
    end
end

---Show the picker on the controlling terminal and wait for the user.
---
---The terminal is restored on every way out, including an error while drawing. With `auto` set
---and exactly one enabled row, we return that row at once and draw nothing.
---@param ctx drawing settings
---@param items rows in display order
---@param opts how to show and what to allow
---@return what `Model:result` gives, nil when the user cancelled
function M.run(ctx: ui.Context, items: { Item }, opts: Opts): Picked?
    local model = M.new(items, opts)
    local only = if opts.auto then only_enabled(items) else nil
    if only then
        model:__pick_only(only)
        return model:result()
    end
    local fd = assert(term.open_tty())
    local ok, restore = pcall(term.raw, fd)
    if not ok then
        term.close(fd)
        error(restore, 0)
    end
    term.write(fd, ENTER_SCREEN)
    local done, result = pcall(interact, ctx, model, { fd = fd })
    term.write(fd, LEAVE_SCREEN)
    restore()
    term.close(fd)
    if not done then
        error(result, 0)
    end
    return result
end

return M

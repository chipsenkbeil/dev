--!strict
local core = require("@dev/board/core")
local text = require("@dev/text")
local ui = require("@dev/ui")

---The terminal table and summary the `board ls` command prints.
local M = {}

local DOT = "●"
local HOLLOW = "○"
local UNSIZED_CELLS = 3
local METER_CELLS = 4
local GROUP_INDENT = "  "
---The size colors from smallest to largest.
local SIZE_ORDER = { core.SIZES["1"], core.SIZES["2"], core.SIZES["3"], core.SIZES["3+"] }
---How many dots each size color draws.
local SIZE_DOTS = {
    [core.SIZES["1"]] = 1,
    [core.SIZES["2"]] = 2,
    [core.SIZES["3"]] = 3,
    [core.SIZES["3+"]] = 4,
}
---The word the legend gives each size color.
local SIZE_WORDS = {
    [core.SIZES["1"]] = "1",
    [core.SIZES["2"]] = "2",
    [core.SIZES["3"]] = "3",
    [core.SIZES["3+"]] = ">3",
}
---The style each size color paints with.
local SIZE_STYLES = {
    [core.SIZES["1"]] = ui.Style.YELLOW,
    [core.SIZES["2"]] = ui.Style.GREEN,
    [core.SIZES["3"]] = ui.Style.BLUE,
    [core.SIZES["3+"]] = ui.Style.RED,
}
---The table headers, before a column is left out.
local HEADERS = { "ID", "COLUMN", "LANE", "SIZE", "LABELS", "DONE", "HELD BY", "NAME" }

local function column_style(stages: core.Stages, column: string): string
    if column == stages.progress then
        return ui.Style.GREEN
    elseif column == stages.blocked then
        return ui.Style.YELLOW
    end
    return ui.Style.DIM
end

local function size_cell(screen: ui.Context, card: core.Card): string
    local color = card.color or core.SIZES.unsized
    local dots = SIZE_DOTS[color]
    if not dots then
        return ui.paint(screen, HOLLOW:rep(UNSIZED_CELLS), ui.Style.DIM)
    end
    return ui.paint(screen, DOT:rep(dots), SIZE_STYLES[color])
end

local function paint_run(screen: ui.Context, glyph: string, count: number, style: string): string
    if count == 0 then
        return ""
    end
    return ui.paint(screen, glyph:rep(count), style)
end

local function meter_cell(screen: ui.Context, card: core.Card): string
    local total = #card.outcomes
    if total == 0 then
        return ui.paint(screen, "-", ui.Style.DIM)
    end
    local ticked = 0
    for _, outcome in ipairs(card.outcomes) do
        if outcome.done then
            ticked = ticked + 1
        end
    end
    local filled = math.floor(METER_CELLS * ticked / total + 0.5)
    return paint_run(screen, "▰", filled, ui.Style.GREEN)
        .. paint_run(screen, "▱", METER_CELLS - filled, ui.Style.DIM)
        .. " "
        .. ticked
        .. "/"
        .. total
end

type View = {
    ---whether a claimant column is drawn
    holders: boolean,
    ---whether each row names its column
    with_column: boolean,
    ---whether each row names its lane
    lanes: boolean,
    ---the board's stages
    stages: core.Stages,
}

local function terminal_cells(screen: ui.Context, card: core.Card, view: View): { ui.Cell }
    local labels = if #card.labels > 0 then table.concat(card.labels, ",") else "-"
    local cells: { ui.Cell } = { card.id:sub(1, core.MIN_PREFIX) }
    if view.with_column then
        local style = column_style(view.stages, card.column)
        cells[#cells + 1] = ui.paint(screen, card.column, style)
    end
    if view.lanes then
        cells[#cells + 1] = ui.paint(screen, card.lane or "-", ui.Style.DIM)
    end
    cells[#cells + 1] = size_cell(screen, card)
    cells[#cells + 1] =
        ui.paint(screen, labels, #card.labels > 0 and ui.Style.YELLOW or ui.Style.DIM)
    cells[#cells + 1] = meter_cell(screen, card)
    if view.holders then
        local held = core.holder_text(card, view.stages)
        cells[#cells + 1] = if not held
            then ui.paint(screen, "-", ui.Style.DIM)
            elseif card.claimant then held
            else ui.paint(screen, held, ui.Style.DIM)
    end
    cells[#cells + 1] = core.epic_mark(card) .. card.name
    return cells
end

local function terminal_table(screen: ui.Context, cards: { core.Card }, view: View): { string }
    local headers: { string } = {}
    for _, header in ipairs(HEADERS) do
        local shown = (header ~= "COLUMN" or view.with_column)
            and (header ~= "LANE" or view.lanes)
            and (header ~= "HELD BY" or view.holders)
        if shown then
            headers[#headers + 1] = header
        end
    end
    local rows: { { ui.Cell } } = {}
    for _, card in ipairs(cards) do
        rows[#rows + 1] = terminal_cells(screen, card, view)
    end
    return ui.table(screen, headers, rows)
end

local function summary_lines(
    screen: ui.Context,
    cards: { core.Card },
    stages: core.Stages
): { string }
    local counts: { [string]: number } = {}
    for _, card in ipairs(cards) do
        counts[card.column] = (counts[card.column] or 0) + 1
    end
    local parts = { ui.paint(screen, text.count(#cards, "card"), ui.Style.BOLD) }
    local shown: { string } = {}
    for _, column in ipairs(stages.list) do
        shown[#shown + 1] = column
    end
    for _, column in ipairs(stages.finished) do
        shown[#shown + 1] = column
    end
    local seen: { [string]: boolean } = {}
    for _, column in ipairs(shown) do
        if counts[column] and not seen[column] then
            seen[column] = true
            parts[#parts + 1] =
                ui.paint(screen, counts[column] .. " " .. column:lower(), ui.Style.DIM)
        end
    end
    local legend = { ui.paint(screen, "size", ui.Style.DIM) }
    for _, color in ipairs(SIZE_ORDER) do
        legend[#legend + 1] = ui.paint(screen, DOT:rep(SIZE_DOTS[color]), SIZE_STYLES[color])
            .. " "
            .. SIZE_WORDS[color]
    end
    legend[#legend + 1] = ui.paint(screen, HOLLOW:rep(UNSIZED_CELLS), ui.Style.DIM) .. " unsized"
    return { table.concat(parts, " · "), table.concat(legend, "  ") }
end

type FlatOpts = {
    ---whether a claimant column is drawn
    holders: boolean,
    ---whether a lane column is drawn
    lanes: boolean,
    ---the board's stages
    stages: core.Stages,
}

type GroupedOpts = {
    ---whether a claimant column is drawn
    holders: boolean,
    ---whether a lane column is drawn
    lanes: boolean,
    ---whether the finished column is listed
    shows_done: boolean,
    ---the board's stages
    stages: core.Stages,
}

local function terminal_flat(screen: ui.Context, cards: { core.Card }, opts: FlatOpts): { string }
    return terminal_table(
        screen,
        cards,
        { holders = opts.holders, with_column = true, lanes = opts.lanes, stages = opts.stages }
    )
end

local function terminal_grouped(
    screen: ui.Context,
    cards: { core.Card },
    opts: GroupedOpts
): { string }
    local inner = screen:with_height(screen.height or 0)
    inner.height = screen.height
    inner.width = screen.width - #GROUP_INDENT
    local lines = terminal_table(
        inner,
        cards,
        { holders = opts.holders, with_column = false, lanes = opts.lanes, stages = opts.stages }
    )
    local groups: { [string]: { string } } = {}
    local order: { string } = {}
    for at, card in ipairs(cards) do
        if not groups[card.column] then
            groups[card.column] = {}
            order[#order + 1] = card.column
        end
        table.insert(groups[card.column], lines[at + 1])
    end
    local out: { string } = {}
    for _, column in ipairs(order) do
        if #out > 0 then
            out[#out + 1] = ""
        end
        out[#out + 1] = ui.paint(screen, column, ui.Style.BOLD)
            .. "  "
            .. ui.paint(screen, text.count(#groups[column], "card"), ui.Style.DIM)
        for _, line in ipairs(groups[column]) do
            out[#out + 1] = GROUP_INDENT .. line
        end
    end
    if not opts.shows_done then
        out[#out + 1] = ""
        out[#out + 1] = ui.paint(
            screen,
            opts.stages:done_column()
                .. " is left out unless --column "
                .. opts.stages:done_column():lower(),
            ui.Style.DIM
        )
    end
    return out
end

export type Opts = {
    ---whether a claimant column is drawn
    holders: boolean,
    ---whether a lane column is drawn
    lanes: boolean,
    ---whether the rows sit under a heading per column
    grouped: boolean,
    ---the column the listing was asked for
    want: string?,
    ---the board's stages
    stages: core.Stages,
}

---Draw the summary lines and the card table for a color terminal.
---@param screen the terminal to draw for
---@param cards the cards to show
---@param opts how to draw them
---@return the lines to print
function M.ls(screen: ui.Context, cards: { core.Card }, opts: Opts): { string }
    local lines = summary_lines(screen, cards, opts.stages)
    local finished: { [string]: boolean } = {}
    for _, name in ipairs(opts.stages.finished) do
        finished[name] = true
    end
    lines[#lines + 1] = ""
    local body: { string } = if opts.grouped
        then terminal_grouped(screen, cards, {
            holders = opts.holders,
            lanes = opts.lanes,
            shows_done = opts.want ~= nil and finished[opts.want],
            stages = opts.stages,
        })
        else terminal_flat(
            screen,
            cards,
            { holders = opts.holders, lanes = opts.lanes, stages = opts.stages }
        )
    for _, line in ipairs(body) do
        lines[#lines + 1] = line
    end
    return lines
end

---Format a card's history as aligned rows, one per event.
---@param events the events, newest first
---@return the rows, or `no history` when there are none
function M.history(events: { core.HistoryEvent }): string
    if #events == 0 then
        return "no history"
    end
    local rows: { { string } } = {}
    for index, event in ipairs(events) do
        local change = "-"
        if event.from or event.to then
            change = (event.from or "-") .. " -> " .. (event.to or "-")
        end
        local stamp = event.at:sub(1, 16):gsub("T", " ")
        rows[index] = { stamp, event.kind, change, event.actor, event.token or "-" }
    end
    return table.concat(core.table_lines(rows), "\n")
end

return M

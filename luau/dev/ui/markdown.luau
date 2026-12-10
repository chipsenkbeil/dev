--!strict
local text = require("@dev/text")
local ui = require("@dev/ui")

local Style = ui.Style
local INDENT = "  "
local MIN_CELL = 8
local BULLET = "•"
local DEFAULT_WIDTH = 80

export type Opts = {
    ---columns a line may fill, DEFAULT_WIDTH when absent
    width: number?,
    ---whether to paint the text, false when absent
    color: boolean?,
}

type Segment = {
    ---the text of the run
    body: string,
    ---the styles to paint it with, none for plain text
    styles: { string },
}

local function styled(body: string, ...: string?): Segment
    local styles: { string } = {}
    for _, style in { ... } do
        styles[#styles + 1] = style
    end
    return { body = body, styles = styles }
end

local function inline_words(ctx: ui.Context, source: string, base: string?): { string }
    local segments: { Segment } = {}
    local i = 1
    local plain: { string } = {}
    local function flush()
        if #plain > 0 then
            segments[#segments + 1] = styled(table.concat(plain), base)
            plain = {}
        end
    end
    while i <= #source do
        local ch = source:sub(i, i)
        local close: number?
        if ch == "`" then
            close = source:find("`", i + 1, true)
            if close then
                flush()
                segments[#segments + 1] = styled(source:sub(i + 1, close - 1), Style.CYAN, base)
                i = close + 1
            end
        elseif source:sub(i, i + 1) == "**" then
            close = source:find("**", i + 2, true)
            if close then
                flush()
                local body = source:sub(i + 2, close - 1)
                local at = 1
                while at <= #body do
                    local open = body:find("`", at, true)
                    local shut = if open then body:find("`", open + 1, true) else nil
                    if not open or not shut then
                        segments[#segments + 1] = styled(body:sub(at), Style.BOLD, base)
                        break
                    end
                    if open > at then
                        segments[#segments + 1] = styled(body:sub(at, open - 1), Style.BOLD, base)
                    end
                    segments[#segments + 1] =
                        styled(body:sub(open + 1, shut - 1), Style.CYAN, Style.BOLD, base)
                    at = shut + 1
                end
                i = close + 2
            end
        end
        if not close then
            plain[#plain + 1] = ch
            i = i + 1
        end
    end
    flush()

    local words: { string } = {}
    local word: { string } = {}
    local function end_word()
        if #word > 0 then
            words[#words + 1] = table.concat(word)
            word = {}
        end
    end
    for _, segment in ipairs(segments) do
        for gap, run in segment.body:gmatch("(%s*)(%S*)") do
            if gap ~= "" then
                end_word()
            end
            if run and run ~= "" then
                word[#word + 1] = ui.paint(ctx, run, table.unpack(segment.styles))
            end
        end
    end
    end_word()
    return words
end

local function split_row(row: string): { string }
    local cells: { string } = {}
    local cell: { string } = {}
    local in_code, i = false, 1
    local line = text.trim(row:match("^%s*(.*)$") or "")
    if line:sub(1, 1) == "|" then
        line = line:sub(2)
    end
    if line:sub(-1) == "|" and line:sub(-2, -2) ~= "\\" then
        line = line:sub(1, -2)
    end
    while i <= #line do
        local ch = line:sub(i, i)
        if ch == "\\" and line:sub(i + 1, i + 1) == "|" then
            cell[#cell + 1] = "|"
            i = i + 1
        elseif ch == "`" then
            in_code = not in_code
            cell[#cell + 1] = ch
        elseif ch == "|" and not in_code then
            cells[#cells + 1] = text.trim(table.concat(cell):match("^%s*(.*)$") or "")
            cell = {}
        else
            cell[#cell + 1] = ch
        end
        i = i + 1
    end
    cells[#cells + 1] = text.trim(table.concat(cell):match("^%s*(.*)$") or "")
    return cells
end

local function is_rule(cells: { string }): boolean
    for _, cell in ipairs(cells) do
        if not cell:match("^:?%-+:?$") then
            return false
        end
    end
    return #cells > 0
end

local function shrink(natural: { number }, longest: { number }, budget: number): { number }
    local widths: { number } = {}
    for i, w in ipairs(natural) do
        widths[i] = w
    end
    local function total(): number
        local sum = #widths > 0 and (#widths - 1) * #text.GAP or 0
        for _, w in ipairs(widths) do
            sum = sum + w
        end
        return sum
    end
    while total() > budget do
        local pick: number?
        for i, w in ipairs(widths) do
            if w > math.max(MIN_CELL, longest[i]) and (not pick or w > widths[pick]) then
                pick = i
            end
        end
        if not pick then
            break
        end
        widths[pick] = widths[pick] - 1
    end
    return widths
end

local function render_table(ctx: ui.Context, rows: { { string } }, width: number, out: { string })
    -- Drop the rule row under the header so only content rows remain
    local header = rows[1]
    local body: { { string } } = {}
    for i = 2, #rows do
        if not (i == 2 and is_rule(rows[i])) then
            body[#body + 1] = rows[i]
        end
    end
    local all: { { string } } = { header }
    for _, row in ipairs(body) do
        all[#all + 1] = row
    end

    -- Measure each column so the widths can shrink to fit the terminal
    local columns = 0
    for _, row in ipairs(all) do
        columns = math.max(columns, #row)
    end
    local cells: { { { string } } } = {}
    local natural: { number } = {}
    local longest: { number } = {}
    for r, row in ipairs(all) do
        cells[r] = {}
        for c = 1, columns do
            local words = inline_words(ctx, row[c] or "", if r == 1 then Style.BOLD else nil)
            cells[r][c] = words
            local w = text.width(table.concat(words, " "))
            natural[c] = math.max(natural[c] or 0, w)
            for _, word in ipairs(words) do
                longest[c] = math.max(longest[c] or 0, text.width(word))
            end
        end
    end
    local widths = shrink(natural, longest, width - #INDENT)

    -- Wrap a row's cells to the column widths and draw its lines
    local function emit(r: number)
        local wrapped: { { string } } = {}
        local height = 1
        for c = 1, columns do
            local words = cells[r][c]
            wrapped[c] = text.wrap(words, widths[c])
            height = math.max(height, #wrapped[c])
        end
        for h = 1, height do
            local parts: { string } = {}
            for c = 1, columns do
                local s = wrapped[c][h] or ""
                local pad = c < columns and string.rep(" ", widths[c] - text.width(s)) or ""
                parts[#parts + 1] = s .. pad
            end
            out[#out + 1] = INDENT .. text.trim(table.concat(parts, text.GAP))
        end
    end
    emit(1)
    for r = 2, #all do
        emit(r)
    end
end

local function is_fence(line: string): boolean
    return line:match("^%s*```") ~= nil
end

local function list_item(line: string): (string?, string?, string?)
    local lead, marker, rest = line:match("^(%s*)([-*+])%s+(.*)$")
    if not lead then
        lead, marker, rest = line:match("^(%s*)(%d+[.)])%s+(.*)$")
    end
    return lead, marker, rest
end

local function starts_block(line: string): boolean
    return line:match("^%s*$") ~= nil
        or is_fence(line)
        or line:match("^#+%s") ~= nil
        or line:match("^%s*|") ~= nil
        or list_item(line) ~= nil
end

---Turn Markdown into text for a terminal.
---
---Headings and bold become bold, inline code cyan with no backticks, lists keep
---their indent, pipe tables line up to their widest cells and wrap inside a
---cell when the terminal is narrower, prose wraps at the width and fenced code
---never does. With `color` off the markers still go and nothing is painted.
---@param source the Markdown text
---@param opts the width and whether to paint
---@return the styled text, ending in a newline unless empty
local function render(source: string, opts: Opts?): string
    -- Split the source into lines without a trailing blank one
    local given: Opts = opts or {}
    local width = given.width or DEFAULT_WIDTH
    local ctx = ui.context({
        color = given.color == true,
        interactive = false,
        width = width,
    })
    local lines: { string } = {}
    for line in (source .. "\n"):gmatch("(.-)\r?\n") do
        lines[#lines + 1] = line
    end
    if lines[#lines] == "" then
        lines[#lines] = nil
    end

    -- Group the lines into blocks by their Markdown kind
    local blocks: { { string } } = {}
    local i = 1
    local function add(block_lines: { string })
        blocks[#blocks + 1] = block_lines
    end
    while i <= #lines do
        local line = lines[i]
        local out: { string } = {}
        if line:match("^%s*$") then
            i = i + 1
        elseif is_fence(line) then
            i = i + 1
            while i <= #lines and not is_fence(lines[i]) do
                out[#out + 1] = INDENT .. ui.paint(ctx, lines[i], Style.CYAN)
                i = i + 1
            end
            i = i + 1
            if #out > 0 then
                add(out)
            end
        elseif line:match("^#+%s") then
            local title = line:match("^#+%s+(.-)%s*$") or ""
            local words = inline_words(ctx, title, Style.BOLD)
            out[1] = table.concat(words, " ")
            i = i + 1
            add(out)
        elseif line:match("^%s*|") then
            local rows: { { string } } = {}
            while i <= #lines and lines[i]:match("^%s*|") do
                rows[#rows + 1] = split_row(lines[i])
                i = i + 1
            end
            render_table(ctx, rows, width, out)
            add(out)
        elseif list_item(line) then
            while i <= #lines and list_item(lines[i]) do
                local item_lead, item_marker, item_rest = list_item(lines[i])
                local lead, marker, rest = item_lead or "", item_marker or "", item_rest or ""
                i = i + 1
                while i <= #lines and not starts_block(lines[i]) and lines[i]:match("^%s") do
                    rest = rest .. " " .. (lines[i]:match("^%s*(.-)$") or "")
                    i = i + 1
                end
                local glyph = marker:match("^%d") and marker or BULLET
                local prefix = INDENT .. lead .. glyph .. " "
                local hang = string.rep(" ", text.width(prefix))
                local wrapped = text.wrap(inline_words(ctx, rest, nil), math.max(width - #hang, 1))
                for n, piece in ipairs(wrapped) do
                    out[#out + 1] = (n == 1 and prefix or hang) .. piece
                end
                if #wrapped == 0 then
                    out[#out + 1] = text.trim(prefix)
                end
            end
            add(out)
        else
            local joined: { string } = {}
            while i <= #lines and not starts_block(lines[i]) do
                joined[#joined + 1] = lines[i]
                i = i + 1
            end
            add(text.wrap(inline_words(ctx, table.concat(joined, " "), nil), width))
        end
    end

    -- Join the blocks with one blank line between them
    local rendered: { string } = {}
    for _, block in ipairs(blocks) do
        if #rendered > 0 then
            rendered[#rendered + 1] = ""
        end
        for _, line in ipairs(block) do
            rendered[#rendered + 1] = line
        end
    end
    if #rendered == 0 then
        return ""
    end
    return table.concat(rendered, "\n") .. "\n"
end

return render

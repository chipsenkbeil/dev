--!strict
local markdown = require("@dev/markdown")
local text = require("@dev/text")
local ui = require("@dev/ui")

local Style = ui.Style
local INDENT = "  "
local MIN_CELL_COLS = 8
local BULLET = "•"
local QUOTE = "> "
local DEFAULT_WIDTH_COLS = 80

export type Opts = {
    ---columns a line may fill, DEFAULT_WIDTH_COLS when absent
    width: number?,
    ---whether to paint the text, false when absent
    color: boolean?,
}

type Event = typeof(markdown.parse("")[1])

type Segment = {
    ---the text of the run
    body: string,
    ---the styles to paint it with, none for plain text
    styles: { string },
}

type Reader = {
    ---the events of the whole document
    events: { Event },
    ---the index of the next event to read
    at: number,
}

type Open = {
    ---the construct that is open
    tag: string,
    ---where a link or image goes
    url: string,
    ---the index of the first segment inside it
    first: number,
}

type Span = {
    ---the text of the run
    text: string,
    ---what the run is, nil for plain text
    class: string?,
}

type Highlighter = {
    ---the lines of a source text as spans, nil for a language it does not know
    lines: (lang: string, source: string) -> { { Span } }?,
}

---The styles that paint each class of highlighted code
local CLASS_STYLE: { [string]: string } = {
    keyword = Style.MAGENTA,
    string = Style.GREEN,
    comment = Style.DIM,
    number = Style.YELLOW,
    constant = Style.YELLOW,
    type = Style.BLUE,
}

---The native highlighter, which only a build with the highlight feature has
local loaded, native = pcall(require, "@dev/highlight")
local highlighter: Highlighter? = if loaded then native :: Highlighter else nil

---The constructs that sit inside a line of text
local INLINE: { [string]: boolean } = {
    strong = true,
    emphasis = true,
    link = true,
    image = true,
}

local function styles_of(first: string?, strong: boolean, base: string?): { string }
    local styles: { string } = {}
    if first then
        styles[#styles + 1] = first
    end
    if strong then
        styles[#styles + 1] = Style.BOLD
    end
    if base and not text.contains(styles, base) then
        styles[#styles + 1] = base
    end
    return styles
end

local function collect(reader: Reader, base: string?): { Segment }
    local segments: { Segment } = {}
    local open: { Open } = {}
    local strong = 0
    while reader.at <= #reader.events do
        local event = reader.events[reader.at]
        local kind, tag = event.kind, event.tag
        if kind == "text" or kind == "html" then
            segments[#segments + 1] =
                { body = event.text or "", styles = styles_of(nil, strong > 0, base) }
        elseif kind == "code" then
            segments[#segments + 1] =
                { body = event.text or "", styles = styles_of(Style.CYAN, strong > 0, base) }
        elseif kind == "soft_break" or kind == "hard_break" then
            segments[#segments + 1] = { body = " ", styles = {} }
        elseif kind == "start" and tag and INLINE[tag] then
            open[#open + 1] = { tag = tag, url = event.url or "", first = #segments + 1 }
            if tag == "strong" then
                strong += 1
            end
        elseif kind == "end" and tag and INLINE[tag] and #open > 0 then
            local closed = table.remove(open) :: Open
            if closed.tag == "strong" then
                strong -= 1
            elseif closed.tag == "link" or closed.tag == "image" then
                local label: { string } = {}
                for i = closed.first, #segments do
                    label[#label + 1] = segments[i].body
                end
                if closed.url ~= "" and table.concat(label) ~= closed.url then
                    segments[#segments + 1] = { body = " ", styles = {} }
                    segments[#segments + 1] = { body = `({closed.url})`, styles = { Style.DIM } }
                end
            end
        else
            break
        end
        reader.at += 1
    end
    return segments
end

local function words_of(ctx: ui.Context, segments: { Segment }): { string }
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

local function shrink(natural: { number }, longest: { number }, budget: number): { number }
    local widths: { number } = {}
    for i, w in ipairs(natural) do
        widths[i] = w
    end
    local function total(): number
        local sum = #widths > 0 and (#widths - 1) * #text.GAP or 0
        for _, w in ipairs(widths) do
            sum += w
        end
        return sum
    end
    while total() > budget do
        local pick: number?
        for i, w in ipairs(widths) do
            if w > math.max(MIN_CELL_COLS, longest[i]) and (not pick or w > widths[pick]) then
                pick = i
            end
        end
        if not pick then
            break
        end
        widths[pick] -= 1
    end
    return widths
end

local function render_table(rows: { { { string } } }, width: number): { string }
    -- Measure each column so the widths can shrink to fit the terminal
    local columns = 0
    for _, row in ipairs(rows) do
        columns = math.max(columns, #row)
    end
    local natural: { number } = {}
    local longest: { number } = {}
    for _, row in ipairs(rows) do
        for c = 1, columns do
            local words = row[c] or {}
            natural[c] = math.max(natural[c] or 0, text.width(table.concat(words, " ")))
            longest[c] = longest[c] or 0
            for _, word in ipairs(words) do
                longest[c] = math.max(longest[c] or 0, text.width(word))
            end
        end
    end
    local widths = shrink(natural, longest, width - #INDENT)

    -- Wrap each row's cells to the column widths and draw its lines
    local out: { string } = {}
    for _, row in ipairs(rows) do
        local wrapped: { { string } } = {}
        local height = 1
        for c = 1, columns do
            wrapped[c] = text.wrap(row[c] or {}, widths[c])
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
    return out
end

local function read_cells(reader: Reader, ctx: ui.Context, base: string?): { { string } }
    local cells: { { string } } = {}
    while reader.at <= #reader.events do
        local event = reader.events[reader.at]
        reader.at += 1
        if event.kind == "end" then
            break
        elseif event.kind == "start" and event.tag == "table_cell" then
            cells[#cells + 1] = words_of(ctx, collect(reader, base))
            reader.at += 1
        end
    end
    return cells
end

local function read_table(reader: Reader, ctx: ui.Context, width: number): { string }
    local rows: { { { string } } } = {}
    reader.at += 1
    while reader.at <= #reader.events do
        local event = reader.events[reader.at]
        reader.at += 1
        if event.kind == "end" then
            break
        elseif event.kind == "start" and event.tag == "table_head" then
            rows[#rows + 1] = read_cells(reader, ctx, Style.BOLD)
        elseif event.kind == "start" and event.tag == "table_row" then
            rows[#rows + 1] = read_cells(reader, ctx, nil)
        end
    end
    return render_table(rows, width)
end

---Paint the lines of a fence in the language it names.
---@param ctx drawing settings
---@param lang the first word of the fence's info string
---@param body the code between the fences
---@return the indented lines, or nil when nothing here can highlight the fence
local function highlight_code(ctx: ui.Context, lang: string?, body: string): { string }?
    if not highlighter or not lang or not ctx.color then
        return nil
    end
    local lines = highlighter.lines(lang, body)
    if not lines then
        return nil
    end
    local out: { string } = {}
    for _, spans in ipairs(lines) do
        local painted: { string } = {}
        for _, span in ipairs(spans) do
            local style = if span.class then CLASS_STYLE[span.class] else nil
            painted[#painted + 1] = if style then ui.paint(ctx, span.text, style) else span.text
        end
        out[#out + 1] = INDENT .. table.concat(painted)
    end
    return out
end

local function read_code(reader: Reader, ctx: ui.Context): { string }
    local parts: { string } = {}
    local lang = reader.events[reader.at].lang
    reader.at += 1
    while reader.at <= #reader.events and reader.events[reader.at].kind ~= "end" do
        parts[#parts + 1] = reader.events[reader.at].text or ""
        reader.at += 1
    end
    reader.at += 1
    local body = table.concat(parts):gsub("\r\n", "\n"):gsub("\n$", "")
    local out: { string } = {}
    if table.concat(parts) == "" then
        return out
    end
    local colored = highlight_code(ctx, lang, body)
    if colored then
        return colored
    end
    for line in (body .. "\n"):gmatch("(.-)\n") do
        out[#out + 1] = INDENT .. ui.paint(ctx, line, Style.CYAN)
    end
    return out
end

local read_block: (reader: Reader, ctx: ui.Context, width: number, depth: number) -> { string }

local function read_item(
    reader: Reader,
    ctx: ui.Context,
    width: number,
    depth: number,
    glyph: string
): { string }
    local prefix = `{INDENT}{string.rep(INDENT, depth)}{glyph} `
    local hang = string.rep(" ", text.width(prefix))
    local inner = math.max(width - #hang, 1)
    local lines: { string } = {}
    local function emit(pieces: { string })
        for _, piece in ipairs(pieces) do
            lines[#lines + 1] = (#lines == 0 and prefix or hang) .. piece
        end
    end
    local paragraphs = 0
    reader.at += 1
    while reader.at <= #reader.events and reader.events[reader.at].kind ~= "end" do
        local event = reader.events[reader.at]
        if event.kind == "start" and event.tag == "list" then
            for _, line in ipairs(read_block(reader, ctx, width, depth + 1)) do
                lines[#lines + 1] = line
            end
        elseif
            event.kind == "rule"
            or (
                event.kind == "start"
                and event.tag ~= nil
                and not INLINE[event.tag]
                and event.tag ~= "paragraph"
            )
        then
            emit(read_block(reader, ctx, inner, depth))
        else
            local is_paragraph = event.kind == "start" and event.tag == "paragraph"
            if is_paragraph then
                reader.at += 1
            end
            local pieces = text.wrap(words_of(ctx, collect(reader, nil)), inner)
            if is_paragraph then
                reader.at += 1
                if paragraphs > 0 and #pieces > 0 then
                    lines[#lines + 1] = ""
                end
                paragraphs += 1
            end
            emit(pieces)
            if not is_paragraph and reader.events[reader.at] == event then
                reader.at += 1
            end
        end
    end
    reader.at += 1
    if #lines == 0 then
        lines[1] = text.trim(prefix)
    end
    return lines
end

local function read_list(reader: Reader, ctx: ui.Context, width: number, depth: number): { string }
    local count = reader.events[reader.at].first
    local out: { string } = {}
    reader.at += 1
    while reader.at <= #reader.events and reader.events[reader.at].kind ~= "end" do
        local glyph = BULLET
        if count then
            glyph = `{count}.`
            count += 1
        end
        if #out > 0 and reader.events[reader.at].spaced then
            out[#out + 1] = ""
        end
        for _, line in ipairs(read_item(reader, ctx, width, depth, glyph)) do
            out[#out + 1] = line
        end
    end
    reader.at += 1
    return out
end

local function read_blocks(reader: Reader, ctx: ui.Context, width: number): { string }
    local lines: { string } = {}
    local after_list = false
    while reader.at <= #reader.events and reader.events[reader.at].kind ~= "end" do
        local event = reader.events[reader.at]
        local is_list = event.kind == "start" and event.tag == "list"
        local block = read_block(reader, ctx, width, 0)
        if #block > 0 then
            if #lines > 0 and not (is_list and after_list) then
                lines[#lines + 1] = ""
            end
            for _, line in ipairs(block) do
                lines[#lines + 1] = line
            end
            after_list = is_list
        end
    end
    return lines
end

function read_block(reader: Reader, ctx: ui.Context, width: number, depth: number): { string }
    local event = reader.events[reader.at]
    local tag = event.tag
    if event.kind == "start" and tag == "list" then
        return read_list(reader, ctx, width, depth)
    elseif event.kind == "start" and tag == "table" then
        return read_table(reader, ctx, width)
    elseif event.kind == "start" and tag == "code_block" then
        return read_code(reader, ctx)
    elseif event.kind == "start" and tag == "heading" then
        reader.at += 1
        local words = words_of(ctx, collect(reader, Style.BOLD))
        reader.at += 1
        return { table.concat(words, " ") }
    elseif event.kind == "start" and tag == "blockquote" then
        reader.at += 1
        local inner = read_blocks(reader, ctx, math.max(width - #QUOTE, 1))
        reader.at += 1
        local quoted: { string } = {}
        for _, line in ipairs(inner) do
            quoted[#quoted + 1] = text.trim(QUOTE .. line)
        end
        return quoted
    elseif event.kind == "rule" then
        reader.at += 1
        return { "---" }
    elseif event.kind == "start" and tag ~= nil and not INLINE[tag] then
        reader.at += 1
        local words = words_of(ctx, collect(reader, nil))
        reader.at += 1
        return text.wrap(words, width)
    end
    local words = words_of(ctx, collect(reader, nil))
    if reader.events[reader.at] == event then
        reader.at += 1
    end
    return text.wrap(words, width)
end

---Turn Markdown into text for a terminal.
---
---Headings and bold become bold, inline code cyan with no backticks, lists keep
---their indent, tables line up to their widest cells and wrap inside a cell
---when the terminal is narrower, prose wraps at the width and fenced code
---never does. A link shows its target after its text. With `color` off the
---markers still go and nothing is painted.
---@param source the Markdown text
---@param opts the width and whether to paint
---@return the styled text, ending in a newline unless empty
local function render(source: string, opts: Opts?): string
    -- Resolve the width and the painting context
    local given: Opts = opts or {}
    local width = given.width or DEFAULT_WIDTH_COLS
    local ctx = ui.context({
        color = given.color == true,
        interactive = false,
        width = width,
    })

    -- Read the events into blocks of lines with a blank line between them
    local reader: Reader = { events = markdown.parse(source), at = 1 }
    local rendered = read_blocks(reader, ctx, width)
    if #rendered == 0 then
        return ""
    end
    return table.concat(rendered, "\n") .. "\n"
end

return render

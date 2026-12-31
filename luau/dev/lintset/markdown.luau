--!strict
local fs = require("@dev/fs")
local text = require("@dev/text")

---A fenced code block that is open.
type Fence = {
    ---the fence character
    char: string,
    ---how many of them opened the block
    size: number,
}

---A block that runs on untouched until its stop text or, with no stop, until a blank line.
type Html = {
    ---the lowercase text of the line that ends the block
    stop: string?,
}

---A run of prose lines that the reflow may refill.
type Para = {
    ---the number of the first line in the file
    first: number,
    ---the block quote prefix of the first line
    quote: string,
    ---the prefix of the first line, with its quote, indent and list marker
    lead: string,
    ---the prefix of every later line
    hang: string,
    ---the lines as the file has them
    lines: { string },
    ---the text of each line without its prefix
    body: { string },
    ---whether each line ends in a hard break
    breaks: { boolean },
    ---whether the paragraph stays as written, for a tab or the head of a table
    frozen: boolean,
}

local M = {}

local function split_lines(source: string): { string }
    local lines: { string } = {}
    for line in source:gmatch("([^\n]*)\n") do
        lines[#lines + 1] = line
    end
    local rest = source:match("([^\n]+)$")
    if rest then
        lines[#lines + 1] = rest
    end
    return lines
end

local function split_quote(line: string): (string, string)
    local quote, rest = "", line
    while true do
        local mark, after = rest:match("^( ? ? ?>)(.*)$")
        if not mark or not after then
            break
        end
        if after:sub(1, 1) == " " then
            mark ..= " "
            after = after:sub(2)
        end
        quote ..= mark
        rest = after
    end
    return quote, rest
end

local function depth(quote: string): number
    local _, count = quote:gsub(">", "")
    return count
end

local function fence_in(content: string): Fence?
    local ticks, info = content:match("^%s*(```+)([^`]*)$")
    if ticks and info then
        return { char = "`", size = #ticks }
    end
    local tildes = content:match("^%s*(~~~+)")
    if tildes then
        return { char = "~", size = #tildes }
    end
    return nil
end

local function opening(line: string): Fence?
    -- Strip every quote prefix and list marker the line opens with
    local content = line
    while true do
        local _, rest = split_quote(content)
        local item = rest:match("^%s*[-+*]%s+(.*)$") or rest:match("^%s*%d+[.)]%s+(.*)$")
        local inner = item or rest
        if inner == content then
            break
        end
        content = inner
    end
    return fence_in(content)
end

local function closes(line: string, fence: Fence): boolean
    local _, rest = split_quote(line)
    local run = rest:match(`^%s*({fence.char}+)%s*$`)
    return run ~= nil and #run >= fence.size
end

---Find the prose lines wider than a limit.
---
---Fenced code, table rows and lines that hold a URL are skipped. A line is as wide as the code
---points it shows, which is how `text.wrap` measures it.
---@param source the contents of a Markdown file
---@param limit the widest a prose line may be, in columns
---@return the numbers of the lines past the limit
function M.long_lines(source: string, limit: number): { number }
    local found: { number } = {}
    local fence: Fence? = nil
    for number, line in ipairs(split_lines(source)) do
        if fence then
            if closes(line, fence) then
                fence = nil
            end
        else
            fence = opening(line)
            if
                not fence
                and not line:match("^%s*|")
                and not line:find("://", 1, true)
                and text.width(line) > limit
            then
                found[#found + 1] = number
            end
        end
    end
    return found
end

---Tell whether a file is left out of the width check and the reflow.
---
---A file that `dev sync` writes from a template and a file under `docs/commands` are skipped.
---@param root the project root
---@param file the path relative to the root
---@return whether the file is skipped
function M.skipped(root: string, file: string): boolean
    return file:find("^docs/commands/") ~= nil
        or fs.is_file(fs.join(fs.join(root, ".dev/sync-base"), `{file}.base`))
end

local function code_span_end(source: string, at: number): number?
    local size = #(source:match("^`+", at) or "`")
    local from = at + size
    while true do
        local start, stop = source:find("`+", from)
        if not start or not stop then
            return nil
        end
        if stop - start + 1 == size then
            return stop
        end
        from = stop + 1
    end
end

local function bracket_end(source: string, at: number, open: string, close: string): number?
    local level, i = 0, at
    while i <= #source do
        local char = source:sub(i, i)
        if char == "\\" then
            i += 1
        elseif char == "`" and open == "[" then
            i = code_span_end(source, i) or i + #(source:match("^`+", i) or "`") - 1
        elseif char == open then
            level += 1
        elseif char == close then
            level -= 1
            if level == 0 then
                return i
            end
        end
        i += 1
    end
    return nil
end

local function link_end(source: string, at: number): number?
    local close = bracket_end(source, at, "[", "]")
    if not close then
        return nil
    end
    local after = source:sub(close + 1, close + 1)
    if after == "(" then
        return bracket_end(source, close + 1, "(", ")")
    elseif after == "[" then
        return bracket_end(source, close + 1, "[", "]")
    end
    return nil
end

local function atoms(source: string): { string }
    local words: { string } = {}
    local word = ""
    local i = 1
    while i <= #source do
        local char = source:sub(i, i)
        local stop: number? = nil
        if char == " " then
            if word ~= "" then
                words[#words + 1] = word
                word = ""
            end
            i += 1
            continue
        elseif char == "\\" then
            stop = if source:sub(i + 1, i + 1) == " " then i else math.min(i + 1, #source)
        elseif char == "`" then
            stop = code_span_end(source, i) or i + #(source:match("^`+", i) or "`") - 1
        elseif char == "[" then
            stop = link_end(source, i)
        elseif char == "!" and source:sub(i + 1, i + 1) == "[" then
            stop = link_end(source, i + 1)
        elseif char == "<" then
            local auto = source:match("^<%a[%w+.-]*:[^%s<>]*>", i)
            if auto then
                stop = i + #auto - 1
            end
        end
        local last = stop or i
        word ..= source:sub(i, last)
        i = last + 1
    end
    if word ~= "" then
        words[#words + 1] = word
    end
    return words
end

local function opens_block(word: string): boolean
    return word:match("^[-+*]$") ~= nil
        or word:match("^[-*_]+$") ~= nil
        or word:match("^#+$") ~= nil
        or word:match("^=+$") ~= nil
        or word:match("^%d+[.)]$") ~= nil
        or word:match("^[>|<]") ~= nil
        or word:match("^```") ~= nil
        or word:match("^~~~") ~= nil
end

local function glue(words: { string }): { string }
    local joined: { string } = {}
    for _, word in ipairs(words) do
        local trailing = if #joined > 0 then joined[#joined]:match("\\+$") or "" else ""
        if #joined > 0 and (opens_block(word) or #trailing % 2 == 1) then
            joined[#joined] ..= ` {word}`
        else
            joined[#joined + 1] = word
        end
    end
    return joined
end

local function is_thematic(rest: string): boolean
    local bare = rest:gsub("%s", "")
    return #bare >= 3 and (bare:match("^%-+$") or bare:match("^%*+$") or bare:match("^_+$")) ~= nil
end

local function is_underline(rest: string): boolean
    return rest:match("^ ? ? ?=+ *$") ~= nil or rest:match("^ ? ? ?%-+ *$") ~= nil
end

local function is_heading(rest: string): boolean
    return rest:match("^ ? ? ?#+$") ~= nil or rest:match("^ ? ? ?#+[ \t]") ~= nil
end

local function is_html(rest: string): boolean
    return rest:match("^ ? ? ?<[%a/!?]") ~= nil
end

local function is_item(rest: string): boolean
    return rest:match("^ *[-+*] +%S") ~= nil or rest:match("^ *%d+[.)] +%S") ~= nil
end

local function starts_block(rest: string): boolean
    return is_html(rest)
        or is_item(rest)
        or is_heading(rest)
        or is_thematic(rest)
        or rest:match("^%s*|") ~= nil
        or fence_in(rest) ~= nil
end

local function html_state(rest: string): Html?
    local lower = rest:lower()
    local stop: string? = nil
    if lower:match("^ ? ? ?<!%-%-") then
        stop = "-->"
    else
        local tag = lower:match("^ ? ? ?<(%a+)")
        if tag == "pre" or tag == "script" or tag == "style" or tag == "textarea" then
            stop = `</{tag}>`
        end
    end
    if stop and lower:find(stop, 4, true) then
        return nil
    end
    return { stop = stop }
end

local function is_delimiter(line: string): boolean
    return line:match("^[%s|:%-]+$") ~= nil
        and line:find("|", 1, true) ~= nil
        and line:find("-", 1, true) ~= nil
end

local function has_table(para: Para): boolean
    for _, line in ipairs(para.lines) do
        if is_delimiter(line) then
            return true
        end
    end
    return false
end

local function fill(para: Para, from: number, to: number, limit: number): { string }?
    -- Split the run into words that keep a code span or a link whole
    local pieces: { string } = {}
    for i = from, to do
        pieces[#pieces + 1] = para.body[i]
    end
    local joined = table.concat(pieces, " ")
    local words = glue(atoms(joined))
    if #words == 0 or table.concat(words):gsub("%s", "") ~= joined:gsub("%s", "") then
        return nil
    end

    -- Fill under the prefix, which every line of the group repeats at the same width
    local lead = if from == 1 then para.lead else para.hang
    local rows = text.wrap(words, math.max(1, limit - text.width(lead)))
    local lines: { string } = {}
    for i, row in ipairs(rows) do
        lines[i] = (if i == 1 then lead else para.hang) .. row
    end

    -- Keep the fill only when each line the width check still flags is one unbreakable word
    local whole: { [string]: boolean } = {}
    for _, word in ipairs(words) do
        whole[word] = true
    end
    for _, number in ipairs(M.long_lines(table.concat(lines, "\n"), limit)) do
        if not whole[rows[number]] then
            return nil
        end
    end
    return lines
end

local function refill(para: Para, long: { [number]: boolean }, limit: number): { string }
    local count = #para.lines
    local flagged = false
    for i = 1, count do
        flagged = flagged or long[para.first + i - 1] == true
    end
    if not flagged or para.frozen or has_table(para) then
        return para.lines
    end

    -- Refill each run of lines between hard breaks that holds a line past the limit
    local out: { string } = {}
    local i = 1
    while i <= count do
        if para.breaks[i] then
            out[#out + 1] = para.lines[i]
            i += 1
            continue
        end
        local last = i
        while last < count and not para.breaks[last + 1] do
            last += 1
        end
        local wide = false
        for j = i, last do
            wide = wide or long[para.first + j - 1] == true
        end
        local filled = if wide then fill(para, i, last, limit) else nil
        if filled then
            for _, line in ipairs(filled) do
                out[#out + 1] = line
            end
        else
            for j = i, last do
                out[#out + 1] = para.lines[j]
            end
        end
        i = last + 1
    end
    return out
end

---Refill each paragraph that holds a line past the limit.
---
---Only a paragraph with a line that `long_lines` reports is touched, so a file with none comes
---back as it is. A code span or a link counts as one word and never splits, and a line that holds
---only such a word stays long. Fenced and indented code, tables, headings, link definitions, HTML
---blocks and a line that ends in a hard break are left as they are. A block quote repeats its
---prefix and a list item hangs its lines under its text.
---@param source the contents of a Markdown file
---@param limit the widest a prose line may be, in columns
---@return the contents with the paragraphs refilled
function M.reflow(source: string, limit: number): string
    -- Return a file with no line past the limit as it is
    local long: { [number]: boolean } = {}
    for _, number in ipairs(M.long_lines(source, limit)) do
        long[number] = true
    end
    if next(long) == nil or source:find("\r", 1, true) then
        return source
    end

    -- Hold the state of the walk over the lines
    local lines = split_lines(source)
    local out: { string } = {}
    local para: Para? = nil
    local fence: Fence? = nil
    local html: Html? = nil
    local cols: { number } = {}
    local last_quote = ""

    -- Write out the open paragraph, refilled
    local function close()
        if para then
            for _, line in ipairs(refill(para, long, limit)) do
                out[#out + 1] = line
            end
            para = nil
        end
    end

    -- Walk the lines, collecting each paragraph and passing every other block through
    for number, line in ipairs(lines) do
        -- Pass through what a fence or an HTML block holds
        if fence then
            out[#out + 1] = line
            if closes(line, fence) then
                fence = nil
            end
            continue
        end
        if html then
            if html.stop then
                out[#out + 1] = line
                if line:lower():find(html.stop, 1, true) then
                    html = nil
                end
                continue
            elseif line:match("%S") then
                out[#out + 1] = line
                continue
            end
            html = nil
        end

        -- Pass a blank line through and end the paragraph there
        local quote, rest = split_quote(line)
        if not rest:match("%S") then
            close()
            out[#out + 1] = line
            continue
        end
        if depth(quote) ~= depth(last_quote) then
            cols = {}
        end
        last_quote = quote

        -- Take the line into the open paragraph unless it starts another block
        if para then
            local same = depth(quote) == depth(para.quote) or (quote == "" and para.quote ~= "")
            if same and is_delimiter(rest) and para.lines[#para.lines]:find("|", 1, true) then
                para.frozen = true
            end
            if same and is_underline(rest) then
                for _, held in ipairs(para.lines) do
                    out[#out + 1] = held
                end
                para = nil
                out[#out + 1] = line
                continue
            end
            if same and not starts_block(rest) then
                local count = #para.lines
                para.lines[count + 1] = line
                para.body[count + 1] = (rest:gsub("^%s+", ""):gsub("%s+$", ""))
                para.breaks[count + 1] = line:find("  +$") ~= nil or line:find("\\$") ~= nil
                para.frozen = para.frozen or line:find("\t", 1, true) ~= nil
                continue
            end
            close()
        end

        -- Close the list items that this line is indented too little to belong to
        local shift = #(rest:match("^ *") or "")
        while #cols > 0 and cols[#cols] > shift do
            table.remove(cols)
        end

        -- Pass a block that is not prose through
        local opened = opening(line)
        if opened then
            out[#out + 1] = line
            fence = opened
            continue
        end
        if is_html(rest) then
            out[#out + 1] = line
            html = html_state(rest)
            continue
        end
        if rest:match("^ ? ? ?%[[^%]]*%]:") then
            out[#out + 1] = line
            html = { stop = nil }
            continue
        end
        if is_heading(rest) or is_thematic(rest) or rest:match("^%s*|") then
            out[#out + 1] = line
            continue
        end

        -- Start a paragraph on a list item or on a line of prose
        local indent, marker, gap, content = rest:match("^( *)([-+*])( +)(%S.*)$")
        if not marker then
            indent, marker, gap, content = rest:match("^( *)(%d+[.)])( +)(%S.*)$")
        end
        if rest:match("^ *[-+*] *$") or rest:match("^ *%d+[.)] *$") then
            out[#out + 1] = line
        elseif marker and indent and gap and content then
            local width = #indent + #marker + #gap
            local code = #indent - (cols[#cols] or 0) >= 4
            if not code then
                cols[#cols + 1] = width
            end
            if
                code
                or #gap >= 5
                or #marker > 10
                or starts_block(content)
                or content:match("^>")
            then
                out[#out + 1] = line
            else
                para = {
                    first = number,
                    quote = quote,
                    lead = `{quote}{indent}{marker}{gap}`,
                    hang = quote .. (" "):rep(width),
                    lines = { line },
                    body = { (content:gsub("%s+$", "")) },
                    breaks = { line:find("  +$") ~= nil or line:find("\\$") ~= nil },
                    frozen = line:find("\t", 1, true) ~= nil,
                }
            end
        else
            local ind = shift
            if ind - (cols[#cols] or 0) >= 4 then
                out[#out + 1] = line
            else
                para = {
                    first = number,
                    quote = quote,
                    lead = quote .. (" "):rep(ind),
                    hang = quote .. (" "):rep(ind),
                    lines = { line },
                    body = { (rest:gsub("^%s+", ""):gsub("%s+$", "")) },
                    breaks = { line:find("  +$") ~= nil or line:find("\\$") ~= nil },
                    frozen = line:find("\t", 1, true) ~= nil,
                }
            end
        end
    end
    close()
    return table.concat(out, "\n") .. (if source:sub(-1) == "\n" then "\n" else "")
end

---Rewrite a file with its long paragraphs refilled.
---@param root the project root
---@param file the path relative to the root
---@param limit the widest a prose line may be, in columns
---@return nil with the reason when the file cannot be read or written
function M.fix_reflow(root: string, file: string, limit: number): (boolean?, string?)
    local path = fs.join(root, file)
    local source, err = fs.read(path)
    if not source then
        return nil, err
    end
    local fixed = M.reflow(source, limit)
    if fixed == source then
        return true, nil
    end
    return fs.write(path, fixed)
end

return M

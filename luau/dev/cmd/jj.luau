--!strict
local command = require("@dev/command")
local fs = require("@dev/fs")
local os = require("@dev/os")
local term = require("@dev/term")

local M = {}

---The long name of the flag that pages the whole sheet.
M.PAGE_FLAG = "page"
---The short name of that flag.
M.PAGE_SHORT = "p"

local SHEET_UNDER_HOME = "/.config/jj/cheatsheet.md"
local HEADING_COLOR = "\27[1;36m"
local COLOR_OFF = "\27[0m"
local INDENT_COLS = 2
local GAP_COLS = 2
local MIN_WRAP_COLS = 20
local MAX_HEADING_HASHES = 6
local OWN_WORDS = { jj = true, git = true, sl = true, hg = true }
local STDOUT = 1

type Flags = {
    ---whether to show the whole sheet in a pager
    page: boolean?,
    ---whether to print the completion words
    complete: boolean?,
}

type Args = {
    ---the words of the query
    query: { string }?,
}

type SyncFlags = {
    ---whether to start a change on trunk in place of rebasing
    new: boolean?,
}

type SyncArgs = {
    ---the words for `jj new`
    rest: { string }?,
}

type Table = {
    ---the heading above the table
    heading: string,
    ---the header row, then the body rows
    rows: { { string } },
}

type Match = {
    ---where the match starts
    from: number,
    ---where the match ends
    to: number,
    ---the subcommand word it captured
    word: string,
}

type RenderOpts = {
    ---the column limit, 0 for none
    cols: number,
    ---whether to color the headings
    color: boolean,
}

local function width(text: string): number
    return utf8.len(text) or #text
end

local function strip(cell: string): string
    return (cell:gsub("[`*]", ""):gsub("^ +", ""):gsub(" +$", ""))
end

local function split_row(line: string): { string }
    local fields: { string } = {}
    for field in (line .. "|"):gmatch("([^|]*)|") do
        fields[#fields + 1] = field
    end
    local cells: { string } = {}
    for i = 2, #fields - 1 do
        cells[#cells + 1] = strip(fields[i])
    end
    return cells
end

local function extract(text: string): { Table }
    local tables: { Table } = {}
    local current: Table? = nil
    local heading = ""
    for line in (text .. "\n"):gmatch("(.-)\n") do
        local hashes = line:match("^(#+) ")
        if hashes and #hashes <= MAX_HEADING_HASHES then
            heading = (line:gsub("^#+ +", ""):gsub("[`*]", ""))
            current = nil
        elseif line:match("^|.*|$") then
            if not line:match("^|[ :|%-]+|$") then
                local open: Table = current or { heading = heading, rows = {} }
                if not current then
                    tables[#tables + 1] = open
                end
                current = open
                open.rows[#open.rows + 1] = split_row(line)
            end
        else
            current = nil
        end
    end
    return tables
end

local function wrap(text: string, avail: number): { string }
    local lines: { string } = {}
    local current = ""
    for word in text:gmatch("%S+") do
        local candidate = if current == "" then word else current .. " " .. word
        if width(candidate) > avail and current ~= "" then
            lines[#lines + 1] = current
            current = word
        else
            current = candidate
        end
    end
    if current ~= "" then
        lines[#lines + 1] = current
    end
    return lines
end

local function kept_rows(tbl: Table, query: string): ({ { string } }, boolean)
    local kept = { tbl.rows[1] }
    local matched = query == ""
    for i = 2, #tbl.rows do
        local joined = ""
        for _, cell in ipairs(tbl.rows[i]) do
            joined ..= " " .. cell:lower()
        end
        if query == "" or joined:find(query:lower(), 1, true) then
            kept[#kept + 1] = tbl.rows[i]
            matched = true
        end
    end
    return kept, matched
end

local function render_table(lines: { string }, tbl: Table, kept: { { string } }, opts: RenderOpts)
    local widths: { number } = {}
    for _, row in ipairs(kept) do
        for c, cell in ipairs(row) do
            widths[c] = math.max(widths[c] or 0, width(cell))
        end
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] = if opts.color
        then `{HEADING_COLOR}{tbl.heading}{COLOR_OFF}`
        else tbl.heading
    for _, row in ipairs(kept) do
        local head = string.rep(" ", INDENT_COLS)
        local offset = INDENT_COLS
        for c = 1, #row - 1 do
            head ..= row[c] .. string.rep(" ", widths[c] - width(row[c]) + GAP_COLS)
            offset += widths[c] + GAP_COLS
        end
        local last = row[#row] or ""
        local avail = math.max(opts.cols - offset, MIN_WRAP_COLS)
        if opts.cols <= 0 or width(last) <= avail then
            lines[#lines + 1] = head .. last
        else
            local pad = string.rep(" ", offset)
            for n, piece in ipairs(wrap(last, avail)) do
                lines[#lines + 1] = (if n == 1 then head else pad) .. piece
            end
        end
    end
end

local function render(tables: { Table }, query: string, opts: RenderOpts): { string }
    local lines: { string } = {}
    for _, tbl in ipairs(tables) do
        local kept, matched = kept_rows(tbl, query)
        if matched then
            render_table(lines, tbl, kept, opts)
        end
    end
    if #lines == 0 and query ~= "" then
        lines[1] = `No rows match "{query}".`
    end
    return lines
end

local function keep_word(word: string): boolean
    return word:match("^%l[%l%-]+$") ~= nil and not OWN_WORDS[word]
end

local function add_words(found: { [string]: boolean }, text: string)
    for piece in text:gsub("[^%a%-]", " "):gmatch("%S+") do
        local word = piece:gsub("^%-+", ""):gsub("%-+$", ""):lower()
        if keep_word(word) then
            found[word] = true
        end
    end
end

local function add_subcommands(found: { [string]: boolean }, text: string)
    while true do
        local first: Match? = nil
        for _, lead in ipairs({ "jj", "git", "sl" }) do
            local from, to, word = text:find("%f[%l]" .. lead .. " +(%l[%l%-]+)")
            if from and to and word and (not first or from < first.from) then
                first = { from = from, to = to, word = word }
            end
        end
        if not first then
            return
        end
        if keep_word(first.word) then
            found[first.word] = true
        end
        text = text:sub(first.to + 1)
    end
end

local function complete_words(tables: { Table }): { string }
    local found: { [string]: boolean } = {}
    for _, tbl in ipairs(tables) do
        for i = 2, #tbl.rows do
            local row = tbl.rows[i]
            add_words(found, row[1] or "")
            for _, cell in ipairs(row) do
                add_subcommands(found, cell)
            end
        end
    end
    local words: { string } = {}
    for word in pairs(found) do
        words[#words + 1] = word
    end
    table.sort(words)
    table.insert(words, 1, "--" .. M.PAGE_FLAG)
    table.insert(words, 1, "-" .. M.PAGE_SHORT)
    return words
end

local function page(path: string): number
    local argv: { string }
    if os.which("glow") then
        argv = { "glow", "-p", path }
    elseif os.which("bat") then
        argv = { "bat", "--style=plain", "-l", "md", path }
    else
        local pager = os.getenv("PAGER")
        argv = { if pager == nil or pager == "" then "less" else pager, path }
    end
    return os.run(argv)
end

local function sheet_path(): string
    local path = os.getenv("JJ_CHEAT_FILE")
    if path == nil or path == "" then
        return (os.getenv("HOME") or "") .. SHEET_UNDER_HOME
    end
    return path
end

local function column_limit(tty: boolean): number
    local cols = math.floor(tonumber(os.getenv("JJ_CHEAT_COLS")) or 0)
    if cols == 0 and tty then
        local _, width_now = term.size()
        cols = width_now or 0
    end
    return cols
end

local function jj_step(ctx: command.Ctx, argv: { string }, cwd: string?): number
    command.show(ctx, argv)
    return os.run(argv, { cwd = cwd }) or 1
end

local function jj_read(ctx: command.Ctx, argv: { string }, cwd: string?): (string, number)
    command.show(ctx, argv)
    local out, code = os.capture(argv, { cwd = cwd })
    return out, code or 1
end

---Fetch every remote, move the trunk bookmark to its origin bookmark, then rebase onto trunk.
---
---With `new` it starts a change on trunk and passes the words after the flag to it. It acts on
---the repo `JJ_WORKSPACE_ROOT` names when that is set.
---@param opts the parsed flags
---@param args the parsed arguments
---@param ctx the command's context
---@return the exit code
function M.sync(opts: SyncFlags, args: SyncArgs, ctx: command.Ctx): number
    -- The revsets and templates the steps read with
    local OTHERS_REVSET =
        "((roots(trunk()..@) ~ (children(trunk()) ~ merges())):: & working_copies()) ~ @"
    local OTHERS_TEMPLATE = 'working_copies.map(|w| w.name()).join(", ") ++ "\\n"'
    local TRUNK_REFS_TEMPLATE =
        'remote_bookmarks.filter(|x| x.remote() == "origin").map(|x| x.name() ++ "@" ++ x.remote()).join("\\n")'

    -- Refuse an argument without --new before anything runs
    local rest = args.rest or {}
    if not opts.new and #rest > 0 then
        command.usage_error(
            ctx,
            "Sync takes no arguments except --new, which passes the rest to jj new."
        )
    end

    -- Run every call in the repo JJ_WORKSPACE_ROOT names, when it is set
    local given = os.getenv("JJ_WORKSPACE_ROOT")
    local cwd = if given == nil or given == "" then nil else given

    -- Fetch every remote, falling back to the default remote with a warning
    if jj_step(ctx, { "jj", "git", "fetch", "--all-remotes" }, cwd) ~= 0 then
        command.note("Fetching every remote failed, so sync fetches only the default remote.")
        local fetched = jj_step(ctx, { "jj", "git", "fetch" }, cwd)
        if fetched ~= 0 then
            return fetched
        end
    end

    -- Move the trunk bookmark to its origin bookmark, warning when jj refuses
    local refs, refs_code = jj_read(ctx, {
        "jj",
        "log",
        "--no-graph",
        "-r",
        "trunk()",
        "-T",
        TRUNK_REFS_TEMPLATE,
    }, cwd)
    if refs_code ~= 0 then
        return refs_code
    end
    local ref = refs:match("^[^\n]+")
    if ref then
        local name = ref:gsub("@[^@]*$", "")
        if jj_step(ctx, { "jj", "bookmark", "set", name, "-r", ref }, cwd) ~= 0 then
            command.note(`Could not move {name} to {ref}.`)
        end
    end

    -- Start a change on trunk when asked, with the words after the flag
    if opts.new then
        local argv = { "jj", "new", "trunk()" }
        for _, word in ipairs(rest) do
            argv[#argv + 1] = word
        end
        return jj_step(ctx, argv, cwd)
    end

    -- Refuse while another workspace holds a change the rebase would move
    local others, others_code = jj_read(ctx, {
        "jj",
        "log",
        "--no-graph",
        "-r",
        OTHERS_REVSET,
        "-T",
        OTHERS_TEMPLATE,
    }, cwd)
    if others_code ~= 0 then
        return others_code
    end
    local held = others:gsub("\n+$", ""):gsub("\n", ", ")
    if held ~= "" then
        return command.die(
            `Sync would move the working copy of workspace {held}. Move that workspace off this branch, or rebase the branch by hand, first.`
        )
    end

    -- Rebase the branch onto trunk
    return jj_step(ctx, { "jj", "rebase", "-b", "@", "-o", "trunk()", "--skip-emptied" }, cwd)
end

---Print the cheatsheet's mapping tables, filtered by a query.
---
---With `page` it shows the whole sheet through a pager, and with `complete` it prints the
---completion words.
---@param opts the parsed flags
---@param args the parsed arguments
function M.cheat(opts: Flags, args: Args): number
    local path = sheet_path()
    local text = fs.read(path)
    if text == nil then
        command.note(`The cheatsheet {path} was not found.`)
        return 1
    end
    if opts.page then
        return page(path)
    end
    local tables = extract(text)
    local lines: { string }
    if opts.complete then
        lines = complete_words(tables)
    else
        local tty = os.isatty(STDOUT)
        local color = tty and (os.getenv("NO_COLOR") or "") == ""
        local query = table.concat(args.query or {}, " ")
        lines = render(tables, query, { cols = column_limit(tty), color = color })
    end
    if #lines > 0 then
        command.say(table.concat(lines, "\n"))
    end
    return 0
end

return M

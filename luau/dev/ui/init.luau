--!strict
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local term = require("@dev/term")
local text = require("@dev/text")

type StyleSet = {
    ---bold weight
    BOLD: string,
    ---faint intensity
    DIM: string,
    ---red foreground
    RED: string,
    ---green foreground
    GREEN: string,
    ---yellow foreground
    YELLOW: string,
    ---blue foreground
    BLUE: string,
    ---magenta foreground
    MAGENTA: string,
    ---cyan foreground
    CYAN: string,
}

type MarkSet = {
    ---a running thing, a green dot
    RUNNING: string,
    ---a stopped thing, a dim hollow dot
    STOPPED: string,
    ---a success, a green check
    OK: string,
    ---a failure, a red cross
    FAIL: string,
}

local Style: StyleSet = {
    BOLD = "bold",
    DIM = "dim",
    RED = "red",
    GREEN = "green",
    YELLOW = "yellow",
    BLUE = "blue",
    MAGENTA = "magenta",
    CYAN = "cyan",
}

local Mark: MarkSet = {
    RUNNING = "running",
    STOPPED = "stopped",
    OK = "ok",
    FAIL = "fail",
}

local SGR: { [string]: number } = {
    [Style.BOLD] = 1,
    [Style.DIM] = 2,
    [Style.RED] = 31,
    [Style.GREEN] = 32,
    [Style.YELLOW] = 33,
    [Style.BLUE] = 34,
    [Style.MAGENTA] = 35,
    [Style.CYAN] = 36,
}
local MARKS: { [string]: { string } } = {
    [Mark.RUNNING] = { "●", Style.GREEN },
    [Mark.STOPPED] = { "○", Style.DIM },
    [Mark.OK] = { "✓", Style.GREEN },
    [Mark.FAIL] = { "✗", Style.RED },
}
local FRAMES = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }
local ERASE_LINE = "\r\27[K"
local HIDE_CURSOR = "\27[?25l"
local SHOW_CURSOR = "\27[?25h"
local POLL_INTERVAL_SECS = 0.1
local SIGINT = 2
local INTERRUPTED = dev_os.SIGNAL_EXIT_BASE + SIGINT
local stderr = dev_os.stderr

local M = {
    Style = Style,
    Mark = Mark,
}

export type Context = {
    ---whether standard output takes color
    color: boolean,
    ---whether standard error takes color
    stderr_color: boolean,
    ---whether standard input and output are terminals
    interactive: boolean,
    ---columns a line may fill
    width: number,
    ---rows the screen has, or nil to draw every row outside the picker
    height: number?,
    ---terminal rows and columns
    size: () -> (number, number),
    ---environment lookup
    getenv: (name: string) -> string?,
    ---derive a context that has `rows` rows
    with_height: (self: Context, rows: number) -> Context,
    ---derive the context for drawing on standard error
    stderr: (self: Context) -> Context,
}

---Derive a context that has `rows` rows.
---@param rows rows the screen has
---@return a copy whose `height` is `rows`
local function with_height(self: Context, rows: number): Context
    local copy = table.clone(self)
    copy.height = rows
    return copy
end

---Derive the context for drawing on standard error.
---@return a copy whose `color` is `stderr_color`
local function for_stderr(self: Context): Context
    local copy = table.clone(self)
    copy.color = self.stderr_color
    return copy
end

export type ContextOpts = {
    ---color for both streams, instead of asking the environment
    color: boolean?,
    ---whether a user is at the terminal, instead of asking the terminal
    interactive: boolean?,
    ---columns a line may fill, instead of asking the terminal
    width: number?,
    ---rows the screen has, left nil to draw every row outside the picker
    height: number?,
    ---environment lookup, defaulting to `dev.os.getenv`
    getenv: ((name: string) -> string?)?,
    ---terminal check, defaulting to `dev.os.isatty`
    isatty: ((fd: number) -> boolean)?,
    ---terminal size, defaulting to `dev.term.size`
    size: (() -> (number, number))?,
}

---Read the terminal and the environment once into a context.
---@param opts overrides for what would be read
---@return the settings every drawing function takes
function M.context(opts: ContextOpts?): Context
    local given: ContextOpts = opts or {}
    local getenv = given.getenv or dev_os.getenv
    local isatty = given.isatty or dev_os.isatty
    local size = given.size or term.size
    local function color_for(fd: number): boolean
        local no_color = getenv("NO_COLOR")
        return (no_color == nil or no_color == "") and getenv("TERM") ~= "dumb" and isatty(fd)
    end
    local color: boolean, stderr_color: boolean
    if given.color == nil then
        color, stderr_color = color_for(1), color_for(2)
    else
        color, stderr_color = given.color, given.color
    end
    local interactive: boolean
    if given.interactive == nil then
        interactive = isatty(0) and isatty(1)
    else
        interactive = given.interactive
    end
    local width: number
    if given.width == nil then
        width = term.DEFAULT_COLS
        if isatty(1) then
            local _, cols = size()
            width = cols
        end
    else
        width = given.width
    end
    return {
        color = color,
        stderr_color = stderr_color,
        interactive = interactive,
        width = width,
        height = given.height,
        size = size,
        getenv = getenv,
        with_height = with_height,
        stderr = for_stderr,
    }
end

---Wrap `s` in the escapes for `...`, or return it as it is when color is off.
---@param ctx drawing settings
---@param s text to color
---@param ... style names from `Style`
---@return painted text ending in a reset when it was colored
function M.paint(ctx: Context, s: string, ...: string): string
    local styles = { ... }
    if not ctx.color or #styles == 0 then
        return s
    end
    local out = {}
    for _, style in ipairs(styles) do
        out[#out + 1] = "\27[" .. SGR[style] .. "m"
    end
    return table.concat(out) .. s .. "\27[0m"
end

---Draw the glyph for a kind of mark in its color.
---@param ctx drawing settings
---@param kind kind from `Mark`
---@return the painted glyph
function M.mark(ctx: Context, kind: string): string
    local mark = MARKS[kind]
    return M.paint(ctx, mark[1], mark[2])
end

export type StyledCell = {
    ---text shown in the cell
    text: string,
    ---style names from `Style` to paint the text with
    style: { string }?,
}

export type Cell = string | StyledCell

export type TableOpts = {
    ---index of the column to draw bold
    bold_column: number?,
}

local function cell_text(cell: Cell): string
    if type(cell) == "table" then
        return cell.text
    end
    return cell
end

---Lay out `rows` under `headers` with every column padded to its widest cell.
---
---Each line is cut to the context's width. The header is dim and bold.
---@param ctx drawing settings
---@param headers column titles
---@param rows one list of cells per row
---@param opts how to draw the table
---@return the header line, then one line per row
function M.table(
    ctx: Context,
    headers: { string },
    rows: { { Cell } },
    opts: TableOpts?
): { string }
    -- Size each column to its widest cell, header included
    local bold_column = opts and opts.bold_column
    local widths: { number } = {}
    local function measure(cells: { Cell })
        for i, cell in ipairs(cells) do
            widths[i] = math.max(widths[i] or 0, text.width(cell_text(cell)))
        end
    end
    local head: { Cell } = {}
    for i, title in ipairs(headers) do
        head[i] = title
    end
    measure(head)
    for _, row in ipairs(rows) do
        measure(row)
    end

    -- Pad and style one row, letting a forced style win over a cell's own
    local function line(cells: { Cell }, forced: { string }?): string
        local parts = {}
        for i, cell in ipairs(cells) do
            local s = cell_text(cell)
            local styles: { string } = {}
            if type(cell) == "table" and cell.style then
                styles = cell.style
            end
            if forced then
                styles = forced
            elseif i == bold_column then
                styles = { Style.BOLD }
            end
            local pad = i < #cells and string.rep(" ", widths[i] - text.width(s)) or ""
            parts[#parts + 1] = M.paint(ctx, s, table.unpack(styles)) .. pad
        end
        return text.fit(table.concat(parts, text.GAP), ctx.width)
    end

    -- Style the header apart from the rows so it reads as a title
    local lines = { line(head, { Style.DIM, Style.BOLD }) }
    for _, row in ipairs(rows) do
        lines[#lines + 1] = line(row)
    end
    return lines
end

export type BarOpts = {
    ---amount filled
    used: number,
    ---amount that fills the bar
    total: number,
    ---cells the bar spans
    width: number,
}

---Draw a bar of `opts.width` cells that is `opts.used` of `opts.total` full.
---@param ctx drawing settings
---@param opts how full the bar is and how wide
---@return the painted bar, or an empty string when the context is not interactive
function M.bar(ctx: Context, opts: BarOpts): string
    if not ctx.interactive then
        return ""
    end
    local width = opts.width
    local filled = opts.total > 0 and math.floor(width * opts.used / opts.total + 0.5) or 0
    filled = math.max(0, math.min(width, filled))
    return M.paint(ctx, string.rep("█", filled), Style.GREEN)
        .. M.paint(ctx, string.rep("░", width - filled), Style.DIM)
end

export type RequireTerminalOpts = {
    ---name of the command that needs the terminal
    command: string,
    ---what the user did not give
    missing: string,
    ---how to give it without a terminal
    hint: string,
}

---Exit with status 2 and a message on standard error unless a user is at the terminal.
---@param ctx drawing settings
---@param opts what to say when there is no terminal
function M.require_terminal(ctx: Context, opts: RequireTerminalOpts)
    if ctx.interactive then
        return
    end
    stderr:write(
        M.mark(ctx:stderr(), Mark.FAIL),
        " ",
        opts.command,
        ": No ",
        opts.missing,
        " given and no terminal to pick one. Pass ",
        opts.hint,
        ".\n"
    )
    dev_os.exit(2)
end

---Ask a yes or no question on the controlling terminal, where no is the default.
---
---The consequence is wrapped to the context's width on lines of its own, and the question
---comes last, on the line that takes the answer. Exits with status 2 and a message on standard
---error when no user is at the terminal. Ctrl-C ends the line, closes the terminal and exits
---with status 130.
---@param ctx drawing settings
---@param question the question, drawn in yellow
---@param consequence what saying yes does
---@return whether the answer was y or yes in any case
function M.confirm(ctx: Context, question: string, consequence: string): boolean
    M.require_terminal(ctx, { command = "dev", missing = "confirmation", hint = "-y" })
    local fd, open_err = term.open_tty()
    if not fd then
        error(open_err, 0)
    end
    local lines = {}
    for _, line in ipairs(text.wrap(text.words(consequence), ctx.width)) do
        lines[#lines + 1] = line .. "\n"
    end
    lines[#lines + 1] = M.paint(ctx, question, Style.YELLOW)
        .. " [y/"
        .. M.paint(ctx, "N", Style.BOLD)
        .. "] "
    term.write(fd, table.concat(lines))
    local ok, answer, why = pcall(term.read_line, fd)
    if not ok or why == "interrupted" then
        term.write(fd, "\n")
    end
    term.close(fd)
    if not ok then
        if tostring(answer):find("interrupted!", 1, true) then
            dev_os.exit(INTERRUPTED)
        end
        error(answer, 0)
    end
    if why == "interrupted" then
        dev_os.exit(INTERRUPTED)
    end
    local reply = if type(answer) == "string" then answer:lower():match("^%s*(.-)%s*$") else nil
    return reply == "y" or reply == "yes"
end

export type SpinnerLineOpts = {
    ---which frame of the spinner to draw, counting from 1
    frame: number,
    ---what is running
    label: string,
    ---extra dim text after the label, or an empty string
    detail: string,
    ---time elapsed
    seconds: number,
}

---Draw one line of the spinner: glyph, label, detail and elapsed time.
---@param ctx drawing settings
---@param opts what the line shows
---@return the painted line
function M.spinner_line(ctx: Context, opts: SpinnerLineOpts): string
    local glyph = FRAMES[(opts.frame - 1) % #FRAMES + 1]
    local parts = { M.paint(ctx, glyph, Style.GREEN), " ", opts.label }
    if opts.detail ~= "" then
        parts[#parts + 1] = " " .. M.paint(ctx, "· " .. opts.detail, Style.DIM)
    end
    local clock = string.format("%d:%02d", math.floor(opts.seconds / 60), opts.seconds % 60)
    parts[#parts + 1] = " " .. M.paint(ctx, clock, Style.DIM)
    return table.concat(parts)
end

local STOP_POLLS = 40

local SPIN_PREFIX = "dev-spin"

local function read_all(path: string): string
    return fs.read(path) or ""
end

local function was_interrupted(reason: unknown): boolean
    return tostring(reason):find("interrupted!", 1, true) ~= nil
end

local function report(err: Context, label: string, code: number, captured: string)
    if code == 0 then
        stderr:write(M.mark(err, Mark.OK), " ", label, "\n")
        return
    end
    stderr:write(M.mark(err, Mark.FAIL), " ", label, "\n", captured)
    if captured ~= "" and captured:sub(-1) ~= "\n" then
        stderr:write("\n")
    end
end

---Ask the command to stop and wait a moment for it to go.
---
---A second interrupt while waiting, or a command that outlasts the wait, gets KILL.
local function stop(proc: dev_os.Process)
    local ok, gone = pcall(function(): boolean
        proc:kill("TERM")
        for _ = 1, STOP_POLLS do
            if proc:wait(POLL_INTERVAL_SECS) ~= nil then
                return true
            end
        end
        return false
    end)
    if ok and gone then
        return
    end
    pcall(function()
        proc:kill("KILL")
        proc:wait(POLL_INTERVAL_SECS)
    end)
end

type Job = {
    ---settings for drawing on standard error
    err: Context,
    ---what is running
    label: string,
    ---the running command, from `dev.os.spawn`
    proc: dev_os.Process,
}

---Draw the spinner until the command ends, returning its exit status.
local function watch(job: Job): number
    local started, frame = os.time(), 0
    while true do
        frame = frame + 1
        stderr:write(
            ERASE_LINE,
            M.spinner_line(
                job.err,
                { frame = frame, label = job.label, detail = "", seconds = os.time() - started }
            )
        )
        stderr:flush()
        local code = job.proc:wait(POLL_INTERVAL_SECS)
        if code ~= nil then
            return code
        end
    end
end

local function discard(path: string?)
    if path then
        fs.remove(path)
    end
end

type TempFiles = {
    ---the file standard output goes to
    out: string?,
    ---the file standard error goes to
    err: string?,
}

type SpinRun = {
    ---drawing settings
    ctx: Context,
    ---what is running
    label: string,
    ---command and its arguments
    argv: { string },
    ---whether standard output is kept apart
    capture: boolean,
    ---filled in with the paths of the temp files
    files: TempFiles,
}

---Run the job under the spinner and return its code and standard output.
---
---Each temp file goes into `run.files` as soon as it exists, so the caller can remove them
---whatever happens here.
---@param run the job and where its temp files are recorded
---@return exit status of the command
---@return standard output of the command, only with `run.capture`
local function run_job(run: SpinRun): (number, string)
    local err = run.ctx:stderr()
    local files = run.files
    local out_file = fs.mktemp({ prefix = SPIN_PREFIX })
    files.out = out_file
    local err_file = if run.capture then fs.mktemp({ prefix = SPIN_PREFIX }) else nil
    files.err = err_file
    if not out_file or (run.capture and not err_file) then
        error("spin could not create a temp file", 0)
    end
    local proc, spawn_err = dev_os.spawn(run.argv, {
        stdin = "null",
        stdout = out_file,
        stderr = if run.capture and err_file then err_file else "stdout",
    })
    if not proc then
        stderr:write(M.mark(err, Mark.FAIL), " ", run.label, "\n", tostring(spawn_err), "\n")
        return dev_os.EXEC_FAILED, ""
    end
    local ok, code = pcall(function(): number
        stderr:write(HIDE_CURSOR)
        return watch({ err = err, label = run.label, proc = proc })
    end)
    stderr:write(ERASE_LINE, SHOW_CURSOR)
    if not ok then
        stop(proc)
        error(code, 0)
    end
    report(err, run.label, code, read_all(if run.capture and err_file then err_file else out_file))
    return code, if run.capture then read_all(out_file) else ""
end

export type SpinOpts = {
    ---keep standard output apart and return it, showing only standard error on failure
    capture: boolean?,
}

---Run `argv` with a spinner on standard error, then show a check or a cross and its output.
---
---Without a terminal on both ends, or when TERM is dumb, the command just runs with the
---terminal's streams. Otherwise its output is held back and shown only when it fails. Ctrl-C
---stops the command and every process it started. With `opts.capture`, standard output is
---returned as a second value and never shown, and standard error is what a failure shows.
---@param ctx drawing settings
---@param label what is running
---@param argv command and its arguments, with at least one word
---@param opts `capture`
---@return exit status of the command, or 130 when the user interrupted it
---@return standard output of the command, only with `opts.capture`
function M.spin(ctx: Context, label: string, argv: { string }, opts: SpinOpts?): (number, string?)
    local capture = opts ~= nil and opts.capture == true
    if not (ctx.interactive and dev_os.isatty(2) and ctx.getenv("TERM") ~= "dumb") then
        if capture then
            local out, code = dev_os.capture(argv)
            return code, out
        end
        return dev_os.run(argv), nil
    end
    local files: TempFiles = {}
    local run: SpinRun = {
        ctx = ctx,
        label = label,
        argv = argv,
        capture = capture,
        files = files,
    }
    local ok, code, output = pcall(run_job, run)
    discard(files.out)
    discard(files.err)
    if not ok then
        if was_interrupted(code) then
            return INTERRUPTED, ""
        end
        error(code, 0)
    end
    if capture then
        return code, output
    end
    return code, nil
end

export type PageOpts = {
    ---command to run instead of `$PAGER`
    pager: string?,
    ---false to print directly, true by default
    allowed: boolean?,
    ---whether standard output is a terminal, instead of asking the terminal
    interactive: boolean?,
    ---most lines that print without a pager, instead of the terminal rows
    rows: number?,
    ---the text to print when the pager fails, instead of `content`
    fallback: string?,
}

---Decide whether `content` goes through a pager.
---
---It does when paging is allowed, standard output is a terminal and the text
---has more lines than the screen has rows.
---@param content the text to show
---@param opts `allowed`, `interactive` and `rows`, each read from the terminal when nil
---@return whether the pager should show the text
function M.should_page(content: string, opts: PageOpts?): boolean
    local given: PageOpts = opts or {}
    if given.allowed == false then
        return false
    end
    local interactive = given.interactive
    if interactive == nil then
        interactive = dev_os.isatty(1)
    end
    if not interactive then
        return false
    end
    local _, newlines = content:gsub("\n", "")
    local lines = newlines + (content:find("\n$") and 0 or 1)
    local rows = given.rows or term.size()
    return lines > rows
end

---Show `content` through a pager when it is taller than the screen, else print it.
---
---A pager that quits early is not an error.
---A pager that is missing or exits non-zero gets one warning line and the text printed directly.
---@param content the text to show
---@param opts the pager command, and the settings `should_page` reads
---@return whether the pager showed the text
function M.page(content: string, opts: PageOpts?): boolean
    local given: PageOpts = opts or {}
    if not M.should_page(content, given) then
        dev_os.stdout:write(content)
        return false
    end
    local shown = term.page(content, { pager = given.pager, rows = given.rows, interactive = true })
    if shown ~= nil then
        return shown
    end
    stderr:write("The pager failed, so the text follows without it.\n")
    dev_os.stdout:write(given.fallback or content)
    return false
end

return M

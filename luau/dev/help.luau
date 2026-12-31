--!strict
local command = require("@dev/command")
local os = require("@dev/os")
local fs = require("@dev/fs")
local follow = require("@dev/cmd/follow")
local markdown = require("@dev/ui/markdown")
local project = require("@dev/project")
local pull = require("@dev/cmd/pull")
local push = require("@dev/cmd/push")
local registry = require("@dev/registry")
local term = require("@dev/term")
local text = require("@dev/text")
local topics = require("@dev/topics")
local types = require("@dev/cmd/types")
local ui = require("@dev/ui")

local Style = ui.Style
local NAME = "^[A-Za-z0-9_-]+$"
local GROUPS = { "Check your work", "Share it", "Set up a machine or project", "Machines" }
local PAGES_DIR = "generated/commands"
local HIDDEN = "Hidden"
local OVERRIDE = "(override)"
---The built-in commands whose help lists the commands they run.
local LISTED: { [string]: { commands: (root: string) -> { string } } } =
    { ["vcs push"] = push, ["vcs pull"] = pull, ["vcs follow"] = follow }
local TOPIC_WIDTH = 100
local LESS_FILTER = " -+F"
local LESS_RAW = " -R"
local FILTER_HINT = "& filters · / searches · q quits"
local HELP_CTX: command.Ctx = {
    name = "help",
    words = { "help" },
    root = "",
    argv = {},
    args = {},
    vars = {},
    passthrough = {},
    verbose = 0,
}
local ONE_COMMAND = "`dev help <command>` for one command and `dev help <page>` for a help page."
local GLOBAL_FLAG_HELP = {
    { "-v", "print each command before it runs, and debug log lines" },
    { "-vv", "also log every spawn with its folder, exit code and time" },
    {
        "-vvv",
        "also trace every native dev call, and run a .sh command under bash -x "
            .. "(that script only, not the scripts or tools it starts)",
    },
    { "-vvvv", "also trace calls between dev's Luau modules" },
    { "-q", "show errors only, and print the notes held back when a command fails with none" },
    { "--quiet", "the same as -q" },
    { "-qq", "print nothing on either stream, whatever -v or VERBOSE say" },
    { "--silent", "the same as -qq" },
    { "--remote", "run this command on a remote runner, see `dev help remote`" },
    {
        "--local",
        "run this command here, whatever the default is "
            .. "(refused for a ci command under DEV_AGENT)",
    },
    { "--detach", "with --remote, start the job and return" },
    { "--priority", "with --remote, start the job ahead of normal ci jobs" },
    { "--job-timeout DURATION", "with --remote, give the ci run a time limit" },
    { "-C DIR", "run as if dev started in DIR" },
    { "--version", "print dev's version and exit" },
    { "-V", "the same as --version" },
    { "--agent NAME", "export DEV_AGENT=NAME to the command" },
    { "--agent-key HANDLE", "export DEV_AGENT_KEY=HANDLE to the command" },
}

export type CommandOpts = {
    ---one word for a command, two for a subcommand
    words: { string },
    ---true for the usage and flags `dev <command> -h` shows
    short: boolean?,
}

type Page = {
    ---the command's name
    name: string,
    ---the markdown page
    text: string,
}

type ParentOpts = {
    ---print on standard error, for a usage error
    stderr: boolean?,
}

type PageArgs = {
    ---whether the text is the curated view
    curated: boolean?,
    ---whether paging is off
    no_pager: boolean?,
}

type OverviewOpts = {
    ---whether the hidden commands are listed too
    all: boolean?,
}

type HelpSpec = {
    ---the flags in help order
    flags: { command.Flag },
    ---the positional arguments in order
    args: { command.Arg },
    ---whether the command runs here under the remote default
    runs_local: boolean?,
    ---the markdown a command's long help prints
    long: string?,
    ---the help pages the command points at
    see_also: { string }?,
}

type NoteDef = {
    ---whether it must be given
    required: boolean?,
    ---whether it may repeat
    repeatable: boolean?,
    ---whether it takes the rest
    list: boolean?,
    ---the value when it is absent
    default: unknown?,
    ---the words it may take
    choices: { string }?,
}

type SectionOpts = {
    ---the heading
    title: string,
    ---the rows under it
    rows: { Row },
    ---whether the section draws in the compact style
    compact: boolean?,
    ---the width of the name column at least
    width: number?,
    ---the width of the mark column at least
    markw: number?,
}

local M = {}

local function fail(message: string): never
    return command.usage_error(HELP_CTX, message)
end

local function screen(): ui.Context
    return ui.context({ interactive = false })
end

local function pad(s: string, width: number): string
    return s .. string.rep(" ", width - text.width(s))
end

local function widths(rows: { Row }): (number, number)
    local width, markw = 0, 0
    for _, row in ipairs(rows) do
        width = math.max(width, text.width(row.name))
        markw = math.max(markw, text.width(row.mark or ""))
    end
    return width, markw
end

local function fit_line(c: ui.Context, line: string): string
    return c.color and text.fit(line, c.width) or line
end

local function row_text(c: ui.Context, lead: string, desc: string): string
    local line = lead .. desc
    if not c.color or text.width(line) <= c.width then
        return line
    end
    local indent = string.rep(" ", text.width(lead))
    local lines = text.wrap(text.words(desc), c.width - text.width(lead))
    return lead .. table.concat(lines, "\n" .. indent)
end

type Row = {
    ---the command, subcommand or topic
    name: string,
    ---the text of the mark column, `(override)` or the source
    mark: string?,
    ---the description
    desc: string,
    ---the heading it is listed under
    group: string?,
}

local function pointer(c: ui.Context, line: string): string
    local styled = line:gsub("`([^`]+)`", function(span: string): string
        return c.color and ui.paint(c, span, Style.CYAN) or "`" .. span .. "`"
    end)
    return fit_line(c, styled) .. "\n"
end

local function section(c: ui.Context, out: { string }, spec: SectionOpts)
    local title, rows, compact = spec.title, spec.rows, spec.compact
    if #rows == 0 then
        return
    end
    local own_width, own_markw = widths(rows)
    local width = math.max(spec.width or 0, own_width)
    local markw = math.max(spec.markw or 0, own_markw)
    local heading = ui.paint(c, title, compact and Style.DIM or Style.BOLD)
    out[#out + 1] = "\n" .. heading .. "\n"
    for _, row in ipairs(rows) do
        local name = pad(row.name, width)
        local line = "  " .. ui.paint(c, name, compact and Style.BOLD or Style.CYAN) .. text.GAP
        if markw > 0 then
            line = line .. ui.paint(c, pad(row.mark or "", markw), Style.DIM) .. text.GAP
        end
        if compact then
            out[#out + 1] = fit_line(c, line .. row.desc) .. "\n"
        else
            out[#out + 1] = row_text(c, line, row.desc) .. "\n"
        end
    end
end

local function topic_rows(ctx: command.Ctx): { Row }
    local seen: { [string]: boolean } = {}
    local rows: { Row } = {}
    for _, file in ipairs(topics.files(ctx.root)) do
        if not seen[file.name] and not file.member then
            seen[file.name] = true
            rows[#rows + 1] = { name = file.name, desc = topics.summary(file) }
        end
    end
    table.sort(rows, function(a: Row, b: Row): boolean
        return a.name < b.name
    end)
    return rows
end

local function topic_file(ctx: command.Ctx, name: string): topics.File?
    if not name:find(NAME) then
        return nil
    end
    for _, file in ipairs(topics.files(ctx.root)) do
        if file.name == name and not file.member then
            return file
        end
    end
    return nil
end

local function member_list(members: { topics.File }): string
    local titles: { [string]: string } = {
        [topics.Kind.GUIDE] = "Guides",
        [topics.Kind.REFERENCE] = "Reference",
    }
    local rows: { [string]: { Row } } = { Guides = {}, Reference = {}, Pages = {} }
    for _, file in ipairs(members) do
        local title = titles[file.kind or ""] or "Pages"
        table.insert(rows[title], {
            name = `dev help {file.name} {file.member}`,
            desc = topics.summary(file),
        })
    end
    local out: { string } = {}
    local c = screen()
    for _, title in ipairs({ "Guides", "Reference", "Pages" }) do
        section(c, out, { title = title, rows = rows[title] })
    end
    return table.concat(out)
end

local function render_markdown(source: string): string
    if ui.context({ width = TOPIC_WIDTH }).color then
        local _, cols = term.size()
        return markdown(source, { width = math.min(cols, TOPIC_WIDTH), color = true })
    end
    return source
end

local function topic_source(ctx: command.Ctx, file: topics.File): string
    local body = topics.text(file)
    local files = topics.files(ctx.root)
    if file.builtin and file.name == topics.OVERVIEW then
        for _, other in ipairs(files) do
            if not other.builtin and other.name == topics.OVERVIEW and not other.member then
                body = body .. "\n" .. topics.text(other)
            end
        end
    end
    local shown = render_markdown(body)
    local members = if file.member then {} else topics.members(files, file.name)
    return if #members > 0 then shown .. member_list(members) else shown
end

local function page(content: string, opts: PageArgs?)
    local plan = M.page_plan(opts, os.getenv("PAGER"), os.getenv("DEV_PAGER"))
    local shown = content
    if plan.hint and ui.should_page(shown, plan.page) then
        plan.page.fallback = shown
        shown = M.hinted(shown, screen())
    end
    ui.page(shown, plan.page)
end

local function print_topic(ctx: command.Ctx, name: string, opts: PageArgs?)
    local file = topic_file(ctx, name)
    if not file then
        fail("Unknown help page " .. name .. ". Run `dev help --topics` to list them.")
        return
    end
    page(topic_source(ctx, file), opts)
end

local function print_member(ctx: command.Ctx, args: { string }, opts: PageArgs?)
    local name, word = args[1], args[2]
    local words: { string } = {}
    local found: topics.File? = nil
    for _, file in ipairs(topics.members(topics.files(ctx.root), name)) do
        words[#words + 1] = file.member or ""
        if file.member == word then
            found = file
        end
    end
    if not found then
        fail(`Unknown member {word} of {name}. The members are {table.concat(words, ", ")}.`)
        return
    end
    if args[3] then
        fail(`A subject takes one member, but got {args[3]}.`)
        return
    end
    page(topic_source(ctx, found), opts)
end

local function project_type(ctx: command.Ctx): string
    return project.detect_type(ctx.root) or project.Kind.NONE
end

local function source_label(row: registry.Row): string
    return row.replaces and row.source .. " over " .. row.replaces or row.source
end

local function hidden_subs(
    reg: registry.Registry,
    name: string | { string },
    mark: string,
    rows: { Row }
)
    for _, sub in ipairs(reg:subs(name, { all = true })) do
        if sub.hidden then
            rows[#rows + 1] = { group = HIDDEN, name = sub.name, mark = mark, desc = sub.desc }
        end
        if sub.parent then
            hidden_subs(reg, sub.words, mark, rows)
        end
    end
end

local function command_rows(reg: registry.Registry, opts: OverviewOpts): { Row }
    local all = opts.all
    local rows: { Row } = {}
    for _, row in ipairs(reg:commands()) do
        local mark = all and source_label(row) or row.replaces and OVERRIDE or ""
        if not row.hidden then
            rows[#rows + 1] = { group = row.group, name = row.name, mark = mark, desc = row.desc }
        elseif all then
            rows[#rows + 1] = { group = HIDDEN, name = row.name, mark = mark, desc = row.desc }
        end
        if all and row.parent then
            hidden_subs(reg, row.name, mark, rows)
        end
    end
    return rows
end

local function in_group(rows: { Row }, group: string): { Row }
    local out: { Row } = {}
    for _, row in ipairs(rows) do
        if row.group == group then
            out[#out + 1] = row
        end
    end
    return out
end

local function group_order(rows: { Row }): { string }
    local order: { string } = {}
    local seen: { [string]: boolean } = { [HIDDEN] = true }
    for _, group in ipairs(GROUPS) do
        seen[group] = true
        order[#order + 1] = group
    end
    for _, row in ipairs(rows) do
        local group = row.group
        if group and not seen[group] then
            seen[group] = true
            order[#order + 1] = group
        end
    end
    return order
end

local function overview(
    ctx: command.Ctx,
    reg: registry.Registry,
    c: ui.Context,
    opts: OverviewOpts
): string
    local all = opts.all
    local out: { string } = {}
    local rows, listed = command_rows(reg, opts), topic_rows(ctx)
    local width, markw = widths(rows)
    width = math.max(width, (widths(listed)))
    local kind = project_type(ctx)
    local top = ui.paint(c, "dev", Style.BOLD)
        .. ": "
        .. (kind == project.Kind.NONE and "" or kind .. " ")
        .. "project at "
        .. ctx.root
    out[#out + 1] = fit_line(c, top) .. "\n"
    for _, group in ipairs(group_order(rows)) do
        section(c, out, {
            title = group,
            rows = in_group(rows, group),
            width = width,
            markw = markw,
            compact = true,
        })
    end
    if all then
        section(c, out, {
            title = HIDDEN,
            rows = in_group(rows, HIDDEN),
            width = width,
            markw = markw,
            compact = true,
        })
    end
    section(
        c,
        out,
        { title = "Help pages", rows = listed, width = width, markw = markw, compact = true }
    )
    if all then
        out[#out + 1] = "\n" .. pointer(c, "Run " .. ONE_COMMAND)
    else
        out[#out + 1] = "\n" .. pointer(c, "Run `dev help -a` for all, " .. ONE_COMMAND)
    end
    return table.concat(out)
end

---Return a command's description and subcommands as `dev help <command>` prints them.
---@param reg the project's registry
---@param c the drawing settings
---@param words the command's words
---@return the command's help
function M.parent_text(reg: registry.Registry, c: ui.Context, words: { string }): string
    local out: { string } = {}
    local name = table.concat(words, " ")
    local row = reg:find(words)
    local desc = if row then row.desc else ""
    out[#out + 1] = ui.paint(c, "dev " .. name, Style.BOLD) .. "\n  " .. desc .. "\n"
    local subs: { Row } = {}
    for _, sub in ipairs(reg:subs(words)) do
        subs[#subs + 1] = {
            name = sub.words[#sub.words],
            mark = sub.replaces and OVERRIDE or "",
            desc = sub.desc,
        }
    end
    section(c, out, { title = "subcommands", rows = subs })
    out[#out + 1] = "\nRun `dev help "
        .. name
        .. " <sub>` for a subcommand's flags and arguments.\n"
    return table.concat(out)
end

local function flag_label(flag: command.Flag): string
    local label = "--" .. flag.name
    if flag.short then
        label = "-" .. flag.short .. ", " .. label
    end
    if flag.kind and flag.kind ~= "boolean" then
        label = label .. " <" .. flag.kind .. ">"
    end
    return label
end

local function notes_text(def: NoteDef): string
    local notes: { string } = {}
    if def.required then
        notes[#notes + 1] = "required"
    end
    if def.repeatable then
        notes[#notes + 1] = "repeatable"
    end
    if def.list then
        notes[#notes + 1] = "list"
    end
    if def.default ~= nil then
        notes[#notes + 1] = "default " .. tostring(def.default)
    end
    if def.choices then
        notes[#notes + 1] = "one of " .. table.concat(def.choices, ", ")
    end
    return #notes > 0 and " (" .. table.concat(notes, "; ") .. ")" or ""
end

local function arg_label(arg: command.Arg): string
    local name = arg.name .. (arg.list and "..." or "")
    return arg.required and "<" .. name .. ">" or "[" .. name .. "]"
end

local function usage_line(name: string, spec: HelpSpec): string
    local parts: { string } = { "dev " .. name }
    if #spec.flags > 0 then
        parts[#parts + 1] = "[flags]"
    end
    for _, arg in ipairs(spec.args) do
        parts[#parts + 1] = arg_label(arg)
    end
    return table.concat(parts, " ")
end

local function load_spec(reg: registry.Registry, row: registry.Row): (command.Spec?, string?)
    local ok, loaded, why = pcall(reg.spec, reg, row)
    local spec: command.Spec? = if ok then loaded else nil
    local reason = if ok then why else loaded
    if spec or not reason then
        return spec, nil
    end
    return nil, `The spec of {row.name} does not load. {text.sentence(tostring(reason))}`
end

local function help_spec(spec: command.Spec?): HelpSpec
    return {
        flags = if spec then spec.flags or {} else {},
        args = if spec then spec.args or {} else {},
        runs_local = if spec then spec.runs_local else nil,
        long = if spec then spec.long else nil,
        see_also = if spec then spec.see_also else nil,
    }
end

local function spec_of(reg: registry.Registry, row: registry.Row): HelpSpec
    local spec, problem = load_spec(reg, row)
    if problem then
        command.note(problem)
    end
    return help_spec(spec)
end

local function flag_entries(spec: HelpSpec): { { string } }
    local entries: { { string } } = {}
    for _, flag in ipairs(spec.flags) do
        local notes = notes_text({
            required = flag.required,
            repeatable = flag.repeatable,
            list = flag.list,
            default = flag.default,
            choices = flag.choices,
        })
        entries[#entries + 1] = { flag_label(flag), (flag.help or "") .. notes }
    end
    return entries
end

local function arg_entries(spec: HelpSpec): { { string } }
    local entries: { { string } } = {}
    for _, arg in ipairs(spec.args) do
        entries[#entries + 1] = {
            arg_label(arg),
            (arg.help or "") .. notes_text({ required = arg.required, list = arg.list }),
        }
    end
    return entries
end

local function entry_line(entry: { string }, width: number): string
    if entry[2] == "" then
        return `  {entry[1]}\n`
    end
    return `  {pad(entry[1], width)}{text.GAP}{entry[2]}\n`
end

local function pad_all(entries: { { string } }): number
    local width = 0
    for _, entry in ipairs(entries) do
        width = math.max(width, text.width(entry[1]))
    end
    return width
end

local function built_in_runs(ctx: command.Ctx, c: ui.Context, row: registry.Row): string
    if row.source ~= registry.Source.BUILTIN then
        return ""
    end
    local scope = ""
    local lines: { string }?
    if types.COMMANDS[row.name] then
        local kind = project_type(ctx)
        scope = ` ({kind} project)`
        lines = types.commands(ctx.root, kind, row.name)
    else
        local listed = LISTED[row.name]
        if listed then
            lines = listed.commands(ctx.root)
        end
    end
    if not lines then
        return ""
    end
    local out: { string } = { `\n{ui.paint(c, "the built-in runs", Style.BOLD)}{scope}\n` }
    for _, line in ipairs(lines) do
        out[#out + 1] = `  {line}\n`
    end
    return table.concat(out)
end

local function command_text(
    ctx: command.Ctx,
    reg: registry.Registry,
    c: ui.Context,
    opts: CommandOpts
): string
    local words, short = opts.words, opts.short
    local name = table.concat(words, " ")
    local row = reg:find(words)
    if not row or row.parent then
        return fail("Unknown command " .. name .. ". Run `dev help -a` to list them.")
    end
    local spec = spec_of(reg, row)
    local out: { string } = {}
    out[#out + 1] = ui.paint(c, "dev " .. name, Style.BOLD)
        .. (row.replaces and " (" .. source_label(row) .. ")" or "")
        .. (row.short_for and ` (short for dev {table.concat(row.short_for, " ")})` or "")
        .. "\n  "
        .. row.desc
        .. "\n"
    local prefixed: { string } = {}
    if row.replaces == registry.Source.GLOBAL then
        prefixed[#prefixed + 1] = `\`dev global:{name}\``
    end
    if row.kind == registry.Kind.OVERRIDE then
        prefixed[#prefixed + 1] = `\`dev builtin:{name}\``
    end
    if #prefixed > 0 then
        out[#out + 1] = `  the replaced command runs as {table.concat(prefixed, " and ")}\n`
    end
    if spec.runs_local then
        out[#out + 1] = "  runs here under the remote default, see `dev help remote`\n"
    end
    out[#out + 1] = "\n"
        .. ui.paint(c, "usage", Style.BOLD)
        .. "\n  "
        .. usage_line(name, spec)
        .. "\n"
    if #spec.flags > 0 then
        out[#out + 1] = "\n" .. ui.paint(c, "flags", Style.BOLD) .. "\n"
        local entries = flag_entries(spec)
        local width = pad_all(entries)
        for _, entry in ipairs(entries) do
            if short then
                out[#out + 1] = "  " .. entry[1] .. "\n"
            else
                out[#out + 1] = entry_line(entry, width)
            end
        end
    end
    if not short and #spec.args > 0 then
        out[#out + 1] = "\n" .. ui.paint(c, "arguments", Style.BOLD) .. "\n"
        local entries = arg_entries(spec)
        local width = pad_all(entries)
        for _, entry in ipairs(entries) do
            out[#out + 1] = entry_line(entry, width)
        end
    end
    if short then
        out[#out + 1] = "\nRun `dev " .. name .. " --help` for every flag and argument.\n"
        return table.concat(out)
    end
    local long = spec.long
    if long and long ~= "" then
        out[#out + 1] = "\n" .. (render_markdown(long):gsub("\n*$", "\n"))
    end
    local leaf = if row.short_for then reg:find(row.short_for) or row else row
    out[#out + 1] = built_in_runs(ctx, c, leaf)
    local see_also = spec.see_also
    if see_also and #see_also > 0 then
        local pages: { string } = {}
        for _, name_of_page in ipairs(see_also) do
            pages[#pages + 1] = `\`dev help {name_of_page}\``
        end
        local last = table.remove(pages) or ""
        local listed = if #pages > 0 then `{table.concat(pages, ", ")} and {last}` else last
        out[#out + 1] = `\nSee {listed}.\n`
    end
    out[#out + 1] = "\nGlobal flags:\n"
    local width = 0
    for _, flag in ipairs(GLOBAL_FLAG_HELP) do
        width = math.max(width, #flag[1])
    end
    for _, flag in ipairs(GLOBAL_FLAG_HELP) do
        out[#out + 1] = "  " .. flag[1] .. string.rep(" ", width - #flag[1] + 2) .. flag[2] .. "\n"
    end
    return table.concat(out)
end

local function markdown_entries(out: { string }, label: string, entries: { { string } })
    out[#out + 1] = `**{label}**\n\n`
    for _, entry in ipairs(entries) do
        local detail = entry[2]:gsub("^%s+", "")
        local joiner = if detail:sub(1, 1) == "(" then " " else ": "
        out[#out + 1] = `- \`{entry[1]}\`{if detail == "" then "" else joiner .. detail}\n`
    end
    out[#out + 1] = "\n"
end

local function markdown_section(
    reg: registry.Registry,
    row: registry.Row,
    level: number,
    out: { string }
): string?
    out[#out + 1] = `{string.rep("#", level)} dev {row.name}\n\n{row.desc}\n\n`
    if row.parent then
        for _, sub in ipairs(reg:subs(row.words)) do
            local failed = markdown_section(reg, sub, level + 1, out)
            if failed then
                return failed
            end
        end
        return nil
    end
    local loaded, problem = load_spec(reg, row)
    if not loaded then
        return problem or `The spec of {row.name} does not load.`
    end
    local spec = help_spec(loaded)
    if spec.runs_local then
        out[#out + 1] = "Runs here under the remote default, see `dev help remote`.\n\n"
    end
    out[#out + 1] = `**Usage**\n\n\`\`\`\n{usage_line(row.name, spec)}\n\`\`\`\n\n`
    if #spec.flags > 0 then
        markdown_entries(out, "Flags", flag_entries(spec))
    end
    if #spec.args > 0 then
        markdown_entries(out, "Arguments", arg_entries(spec))
    end
    local long = spec.long
    if long and long ~= "" then
        out[#out + 1] = long:gsub("\n+$", "") .. "\n\n"
    end
    local see_also = spec.see_also
    if see_also and #see_also > 0 then
        local pages: { string } = {}
        for _, page in ipairs(see_also) do
            pages[#pages + 1] = `\`dev help {page}\``
        end
        out[#out + 1] = `See {table.concat(pages, ", ")}.\n\n`
    end
    return nil
end

---Return one command's help as a markdown page.
---
---A parent command's page holds a section for each visible subcommand, nested ones included.
---@param reg the registry that answers for the command
---@param words the command's words
---@return page the markdown, nil for an unknown, hidden or short-form command, or a spec that fails to load
---@return reason why a spec failed to load, nil when the page is made or the command has none
function M.markdown(reg: registry.Registry, words: { string }): (string?, string?)
    local row = reg:find(words)
    if not row or row.hidden or row.short_for then
        return nil, nil
    end
    local out: { string } = {}
    local failed = markdown_section(reg, row, 1, out)
    if failed then
        return nil, failed
    end
    return (table.concat(out):gsub("\n+$", "\n")), nil
end

---Return the markdown page of every visible built-in command.
---
---A command whose spec, or a subcommand's, fails to load stops the run with its name and the
---failure, so no page is written for it.
---@param reg the project's registry, whose project and global layers are left out
---@return pages the command's name and its page, in name order
function M.markdown_pages(reg: registry.Registry): { Page }
    local builtin = reg:view(registry.Source.BUILTIN)
    local pages: { Page } = {}
    for _, row in ipairs(builtin:commands()) do
        local page, why = M.markdown(builtin, row.words)
        if why then
            command.die(`Cannot render the page of dev {row.name}. {why}`)
        end
        if page then
            pages[#pages + 1] = { name = row.name, text = page }
        end
    end
    table.sort(pages, function(a: Page, b: Page)
        return a.name < b.name
    end)
    return pages
end

---Compare the pages in a project's `generated/commands` folder with rendered ones.
---
---A page that differs or has no command is stale. With `apply` set it also writes each differing
---page and deletes each page that has no command. A page it cannot write or delete stops the run.
---@param root the project root
---@param pages the rendered pages from `markdown_pages`
---@param apply whether to write the differing pages and delete the leftover ones
---@return files the stale pages as paths under the root, the rendered ones first
function M.sync_pages(root: string, pages: { Page }, apply: boolean): { string }
    local dir = fs.join(root, PAGES_DIR)
    if apply then
        local made, why = fs.mkdir(dir, { parents = true })
        if not made then
            command.die(`Cannot make {PAGES_DIR}. {why}`)
        end
    end
    local stale: { string } = {}
    local wanted: { [string]: boolean } = {}
    for _, page in ipairs(pages) do
        local file = `{page.name}.md`
        wanted[file] = true
        local path = fs.join(dir, file)
        if fs.read(path) ~= page.text then
            stale[#stale + 1] = `{PAGES_DIR}/{file}`
            if apply then
                local ok, why = fs.write(path, page.text)
                if not ok then
                    command.die(`Cannot write {PAGES_DIR}/{file}. {why}`)
                end
            end
        end
    end
    for _, file in ipairs(fs.list(dir) or {}) do
        if file:find("%.md$") and not wanted[file] then
            stale[#stale + 1] = `{PAGES_DIR}/{file}`
            if apply then
                local removed, why = fs.remove(fs.join(dir, file))
                if not removed then
                    command.die(`Cannot delete {PAGES_DIR}/{file}. {why}`)
                end
            end
        end
    end
    return stale
end

---Print the details of one command or subcommand.
---
---An unknown name is a usage error of `dev help`, exit 2.
---@param ctx the context of the command
---@param reg the project's registry
---@param opts which command, and whether to print the short form
---@return code 0
function M.command(ctx: command.Ctx, reg: registry.Registry, opts: CommandOpts): number
    os.stdout:write(command_text(ctx, reg, screen(), opts))
    return 0
end

---Print the curated view, as `dev help` does with no argument.
---
---On a terminal it always goes through the pager, with a hint line on filtering at its end when
---the pager is less.
---@param ctx the context of the command
---@param reg the project's registry
---@param opts whether paging is off
---@return code 0
function M.overview(ctx: command.Ctx, reg: registry.Registry, opts: PageArgs?): number
    page(M.overview_text(ctx, reg), { no_pager = opts and opts.no_pager, curated = true })
    return 0
end

---Tell whether the pager `$PAGER` names is less.
---@param pager the value of `PAGER`
---@return whether its first word has the basename `less`
function M.uses_less(pager: string?): boolean
    local first = pager and pager:match("^%s*(%S+)")
    return first ~= nil and first:match("[^/]*$") == "less"
end

type PagePlan = {
    ---the options for `dev.ui.page`
    page: ui.PageOpts,
    ---whether a paged text ends in the filter hint
    hint: boolean,
}

---Decide how a text is paged.
---
---A set `PAGER` wins over the built-in pager. A `PAGER` that names less gets `-R`, so colour shows,
---and on the curated view the filter hint and `-+F`, which cancels a `-F`.
---@param opts whether it is the curated view, and whether paging is off
---@param pager the value of `PAGER`
---@param dev_pager the value of `DEV_PAGER`
---@return the pager options, a curated view paging at any height
function M.page_plan(opts: PageArgs?, pager: string?, dev_pager: string?): PagePlan
    local given: PageArgs = opts or {}
    local plan: PagePlan = {
        page = { allowed = not given.no_pager and dev_pager ~= "0" },
        hint = false,
    }
    local less = M.uses_less(pager)
    if given.curated then
        plan.page.rows = 0
        if less and pager then
            plan.hint = true
            plan.page.pager = pager .. LESS_FILTER
        end
    end
    if less and pager then
        plan.page.pager = (plan.page.pager or pager) .. LESS_RAW
    end
    return plan
end

---Append the line that tells a pager's reader how to filter and search.
---@param content the text a pager will show
---@param c the drawing settings, which decide the dim style
---@return `content` and a blank line and the hint
function M.hinted(content: string, c: ui.Context): string
    return content .. "\n" .. ui.paint(c, FILTER_HINT, Style.DIM) .. "\n"
end

---Refuse a flag or argument a command does not take.
---
---It prints the message and the curated view on standard error, then exits 2.
---@param ctx the context of the command
---@param reg the project's registry
---@param arg the argument that is not taken
function M.bad_argument(ctx: command.Ctx, reg: registry.Registry, arg: string): never
    local message = "Unknown flag " .. arg .. "."
    if arg:sub(1, 1) ~= "-" then
        message = "Unknown argument " .. arg .. "."
    end
    os.stderr:write("dev ", ctx.name, ": ", message, "\n\n")
    os.stderr:write(overview(ctx, reg, screen():stderr(), {}))
    return os.exit(2)
end

---Refuse a combination of arguments a command does not take.
---
---It prints `dev: <message>` and the curated view on standard error, then exits 2.
---@param ctx the context of the command
---@param reg the project's registry
---@param message what is wrong
function M.usage_error(ctx: command.Ctx, reg: registry.Registry, message: string): never
    os.stderr:write("dev: ", message, "\n\n")
    os.stderr:write(overview(ctx, reg, screen():stderr(), {}))
    return os.exit(2)
end

---Return the topic called `name`, rendered as `dev help <topic>` prints it.
---@param ctx the context of the command
---@param name the topic name
---@return the topic, or nil when the project and dev have none
function M.topic_text(ctx: command.Ctx, name: string): string?
    local file = topic_file(ctx, name)
    return file and topic_source(ctx, file)
end

---Return the curated view as `dev help` prints it.
---@param ctx the context of the command
---@param reg the project's registry
---@param c the drawing settings, read from the terminal when nil
---@return the curated view
function M.overview_text(ctx: command.Ctx, reg: registry.Registry, c: ui.Context?): string
    return overview(ctx, reg, c or screen(), {})
end

---Print `content` through the pager.
---
---It pages when it is taller than the screen, and `DEV_PAGER=0` prints it directly. With
---`curated` it pages on any terminal, and with less as the pager it ends in the filter hint and
---cancels a `-F`.
---@param content the text to show
---@param opts whether the text is the curated view
function M.page(content: string, opts: PageArgs?)
    page(content, opts)
end

---Print a command's description and its subcommands.
---@param reg the project's registry
---@param name the command's words, or its name when it is one word
---@param opts where to print
---@return code 0
function M.parent(reg: registry.Registry, name: string | { string }, opts: ParentOpts?): number
    local c = screen()
    local words: { string } = if type(name) == "string" then { name } else name
    if opts and opts.stderr then
        os.stderr:write(M.parent_text(reg, c:stderr(), words))
    else
        os.stdout:write(M.parent_text(reg, c, words))
    end
    return 0
end

---Find the problems of the topics of a project.
---
---It loads its own registry with the header warnings silenced, and checks the project and builtin
---layers alone so the problems match on a machine with global commands and on ci.
---@param root project root
---@return the problems in the order they were found
function M.topic_problems(root: string): { topics.Problem }
    local reg = registry.load(root, { warn = function() end }):without_global()
    return topics.check(reg)
end

---Print each problem the topic check finds as `file:line: message` on standard error.
---@param ctx the context of the command
---@return code 1 when there is a problem, else 0
function M.check_topics(ctx: command.Ctx): number
    local problems = M.topic_problems(ctx.root)
    for _, found in ipairs(problems) do
        os.stderr:write(found.file, ":", found.line, ": ", found.message, "\n")
    end
    return #problems > 0 and 1 or 0
end

---Run `dev help`.
---
---With no argument it prints the curated view. `-a` adds the hidden commands, `--topics` lists
---the topics, `-k TOPIC` prints one, `--check-topics` checks them, and a command or topic name
---prints its details. A topic goes through the pager when it is taller than the screen, unless
---`--no-pager` is given or `DEV_PAGER` is `0`.
---@param ctx the context, whose `args` are the arguments after `help`
---@param reg the project's registry, loaded when nil
---@return code 0, or the process exits 2 on a usage error
function M.run(ctx: command.Ctx, reg: registry.Registry?): number
    reg = reg or registry.load(ctx.root)
    local args: { string } = {}
    local no_pager = false
    for _, arg in ipairs(ctx.args) do
        if arg == "--no-pager" then
            no_pager = true
        else
            args[#args + 1] = arg
        end
    end
    local first = args[1]
    if first == "-h" then
        return M.command(ctx, reg, { words = { "help" }, short = true })
    elseif first == "--help" then
        return M.command(ctx, reg, { words = { "help" } })
    elseif first == "-a" then
        if #args ~= 1 then
            fail("The -a flag takes no arguments, but got " .. args[2] .. ".")
        end
        os.stdout:write(overview(ctx, reg, screen(), { all = true }))
        return 0
    elseif first == "--topics" then
        if #args ~= 1 then
            fail("The --topics flag takes no arguments, but got " .. args[2] .. ".")
        end
        for _, row in ipairs(topic_rows(ctx)) do
            os.stdout:write(row.name, "\t", row.desc, "\n")
        end
        return 0
    elseif first == "--check-topics" then
        if #args ~= 1 then
            fail("The --check-topics flag takes no arguments, but got " .. args[2] .. ".")
        end
        return M.check_topics(ctx)
    elseif first == "-k" then
        if #args ~= 2 then
            fail("The -k flag needs one help page name.")
        end
        print_topic(ctx, args[2], { no_pager = no_pager })
        return 0
    elseif first and first:sub(1, 1) == "-" then
        fail("Unknown flag " .. first .. ".")
    end
    if #args == 0 then
        return M.overview(ctx, reg, { no_pager = no_pager })
    elseif #args == 1 then
        local row, reason = reg:find({ first })
        if row and row.parent then
            return M.parent(reg, first)
        elseif row then
            return M.command(ctx, reg, { words = { first } })
        elseif reason then
            fail(registry.sentence(reason))
        elseif topic_file(ctx, first) then
            print_topic(ctx, first, { no_pager = no_pager })
        else
            fail("Unknown command " .. first .. ", and no help page has that name.")
        end
    else
        local row, reason = reg:find({ first })
        if reason then
            fail(registry.sentence(reason))
        end
        if not row and #topics.members(topics.files(ctx.root), first) > 0 then
            print_member(ctx, args, { no_pager = no_pager })
            return 0
        end
        local parent: { string } = { first }
        for i = 2, #args do
            if not reg:is_parent(parent) then
                fail("The command " .. table.concat(parent, " ") .. " has no subcommands.")
            end
            parent[#parent + 1] = args[i]
            if not reg:find(parent) then
                parent[#parent] = nil
                fail("Unknown subcommand " .. args[i] .. " of " .. table.concat(parent, " ") .. ".")
            end
        end
        if reg:is_parent(args) then
            return M.parent(reg, args)
        end
        return M.command(ctx, reg, { words = args })
    end
    return 0
end

return M

--!strict
local command = require("@dev/command")
local common = require("@dev/board/cli/common")
local core = require("@dev/board/core")
local fs = require("@dev/fs")
local gates = require("@dev/board/cli/gates")
local guards = require("@dev/board/guards")
local lint = require("@dev/board/lint")
local shape = require("@dev/shape")

---The subcommands that read or change what a board holds around its cards: links, files, boards,
---columns and limits, and the lint of its cards.
local M = {}

local FAILURE = guards.FAILURE
local usage = guards.usage
local failure = guards.failure
local find_card = common.find_card
local listed = common.listed
local lint_rows = gates.lint_rows
local stages_of = common.stages_of

local OWNER_MARK = " (owner)"
local WARNING_MARK = " (warning)"
local DONE_MARK = " (done)"
local CLEARS_BLOCKERS_MARK = " (clears blockers)"
local BLOCKED_MARK = " (blocked)"
local GATE_PENDING_MARK = " (gate pending)"

type Result = common.Result

---Draw the links of a card as aligned rows.
---@param list the card's links
---@param columns the column of each linked card, left nil for rows without one
---@return rows one line per link
function M.link_rows(list: { core.Link }, columns: { string }?): string
    local rows: { { string } } = {}
    for at, link in ipairs(list) do
        local row = { link.kind, link.id:sub(1, core.MIN_PREFIX), link.board or "-" }
        if columns then
            table.insert(row, columns[at])
        end
        rows[#rows + 1] = row
    end
    return table.concat(core.table_lines(rows), "\n")
end

---Read the column each linked card sits in, on its own board.
---@param backend the board the card is on
---@param list the card's links
---@return columns the column name of each link, `-` when the card cannot be read
local function link_columns(backend: core.Backend, list: { core.Link }): { string }
    local columns: { string } = {}
    local others: { [string]: core.Backend } = {}
    local tried: { [string]: boolean } = {}
    for at, link in ipairs(list) do
        local reader: core.Backend? = backend
        local board = link.board
        if board then
            if not tried[board] then
                tried[board] = true
                local opened = backend:other_board(board)
                if opened then
                    others[board] = opened
                end
            end
            reader = others[board]
        end
        local linked = if reader then reader:card(link.id) else nil
        columns[at] = if linked then linked.column else "-"
    end
    return columns
end

---Fail a board edit, naming the lead token when Pomb refused it.
---@param backend the board that refused
---@param message the backend's reason
---@return result the failure
function M.board_edit_failure(backend: core.Backend, message: string?): Result
    if core.forbidden(backend:failure(message)) then
        return failure(
            "Pomb refused the change. This token may not edit the board, "
                .. "so use a lead token, which holds columns.edit."
        )
    end
    return failure(message)
end

---List the links a card holds.
---@param backend the board
---@param _opts the flags, which `links` has none of
---@param args the named arguments, `card`
---@return result the link rows
function M.links(backend: core.Backend, _opts: command.Opts, args: command.Args): Result
    local word = shape.text(args.card)
    if word == nil then
        return usage("Needs a card.")
    end
    local card, err = find_card(backend, word)
    if not card then
        return err or failure(nil)
    end
    local list, message = backend:links(card.id)
    if not list then
        return failure(message)
    end
    if #list == 0 then
        return { output = "No links." }
    end
    return { output = M.link_rows(list, link_columns(backend, list)) }
end

---Upload files to a card, skipping a name the card already holds.
---@param backend the board
---@param _opts the flags, which `attach` has none of
---@param args the named arguments, `card` and `files`
---@return result one line per file
function M.attach(backend: core.Backend, _opts: command.Opts, args: command.Args): Result
    local files = shape.words(args.files)
    local word = shape.text(args.card)
    if word == nil or #files < 1 then
        return usage("Needs a card and one or more files.")
    end
    for _, file in ipairs(files) do
        if not fs.is_file(file) then
            return failure(`{file} is not a file.`)
        end
    end
    local card, err = find_card(backend, word)
    if not card then
        return err or failure(nil)
    end
    local held, message = backend:attachments(card.id)
    if not held then
        return failure(message)
    end
    local names: { [string]: boolean } = {}
    for _, attachment in ipairs(held) do
        names[attachment.name] = true
    end
    local lines: { string } = {}
    local refused = false
    for _, file in ipairs(files) do
        local name = fs.basename(file)
        if names[name] then
            lines[#lines + 1] = `skipped {name}`
        else
            local made, why = backend:attach(card.id, file)
            if made then
                names[name] = true
                lines[#lines + 1] = `attached {made.id:sub(1, core.MIN_PREFIX)} {made.name}`
            else
                refused = true
                lines[#lines + 1] = `{name}: {why}`
            end
        end
    end
    if refused then
        return failure(table.concat(lines, "\n"))
    end
    return { output = table.concat(lines, "\n") }
end

---List the boards the token sees.
---@param backend the board
---@return result one board name per line
function M.boards(backend: core.Backend): Result
    local names, message = backend:boards()
    if not names then
        return failure(message)
    end
    return { output = table.concat(names, "\n") }
end

---List the columns of a board with the flags each holds.
---@param backend the board
---@param _opts the flags, which `columns` has none of
---@param args the named arguments, `board`
---@return result one column per line
function M.columns(backend: core.Backend, _opts: command.Opts, args: command.Args): Result
    local rows, message = backend:columns(shape.text(args.board))
    if not rows then
        return failure(message)
    end
    local lines: { string } = {}
    for i, column in ipairs(rows) do
        lines[i] = column.name
            .. (if column.is_done then DONE_MARK else "")
            .. (if column.clears_blockers then CLEARS_BLOCKERS_MARK else "")
            .. (if column.is_blocked then BLOCKED_MARK else "")
            .. (if column.gate_pending then GATE_PENDING_MARK else "")
    end
    return { output = table.concat(lines, "\n") }
end

---Set the limit the In Progress and Review columns share.
---@param backend the board
---@param value the `--set` flag
---@param board_name the board the command names, which must be nil
---@return result the confirmation
local function set_limit(backend: core.Backend, value: string, board_name: string?): Result
    local limit = if value:match("^%d+$") then tonumber(value) else nil
    if not limit or limit < 1 then
        return usage("The --set flag needs a whole number of at least 1.")
    end
    if board_name ~= nil then
        return usage("The --set flag changes only this project's board.")
    end
    local stages = stages_of(backend)
    local done, message = backend:set_limit_group({ stages.progress, stages.review }, limit)
    if not done then
        return M.board_edit_failure(backend, message)
    end
    return {
        output = string.format(
            "Set the limit of %s and %s to %d.",
            stages.progress,
            stages.review,
            limit
        ),
    }
end

---Set whether a full column refuses a move or only warns.
---@param backend the board
---@param value the `--mode` flag
---@param board_name the board the command names, which must be nil
---@return result the confirmation
local function set_limit_mode(backend: core.Backend, value: string, board_name: string?): Result
    if value ~= core.LimitMode.REFUSE and value ~= core.LimitMode.WARN then
        return usage("The --mode flag takes refuse or warn.")
    end
    if board_name ~= nil then
        return usage("The --mode flag changes only this project's board.")
    end
    local done, message = backend:set_limit_mode(value)
    if not done then
        if value == core.LimitMode.WARN and core.forbidden(backend:failure(message)) then
            return failure(
                "Pomb refused the change. Setting the mode to warn needs an admin token "
                    .. "that holds boards.configure."
            )
        end
        return M.board_edit_failure(backend, message)
    end
    return { output = `Set the limit mode to {value}.` }
end

---Show the limits of a board and the cards in flight, or set the group limit or the mode.
---@param backend the board
---@param opts the flags, `set` and `mode`
---@param args the named arguments, `board`
---@return result the limits, failing when the board holds no limit group
function M.limits(backend: core.Backend, opts: command.Opts, args: command.Args): Result
    local set = shape.text(opts.set)
    local mode = shape.text(opts.mode)
    local board_name = shape.text(args.board)
    if set and mode then
        return usage("The --set and --mode flags do not combine.")
    end
    if set then
        return set_limit(backend, set, board_name)
    end
    if mode then
        return set_limit_mode(backend, mode, board_name)
    end
    local limits, message = backend:limits(board_name)
    if not limits then
        return failure(message)
    end
    local lines: { string } = {}
    if limits.mode then
        lines[1] = `mode: {limits.mode}`
    end
    local names: { string } = {}
    for name in pairs(limits.columns) do
        names[#names + 1] = name
    end
    table.sort(names)
    for _, name in ipairs(names) do
        lines[#lines + 1] = `{name}: {limits.columns[name]} {limits.units[name]}`
    end
    for _, group in ipairs(limits.groups) do
        local flight = if group.count then ` ({group.count} in flight)` else ""
        lines[#lines + 1] = `{table.concat(group.columns, ", ")}: {group.limit}{flight}`
    end
    if #limits.groups == 0 then
        lines[#lines + 1] = "The board has no limit group."
        return { output = table.concat(lines, "\n"), code = FAILURE }
    end
    return { output = table.concat(lines, "\n") }
end

---Read the rule names a lint run is limited to.
---@param opts the flags, `rule`
---@return wanted the named rules, nil when the run reports every rule
---@return refused the usage error naming the rules when one is unknown
local function wanted_rules(opts: command.Opts): ({ [string]: boolean }?, Result?)
    local known: { [string]: boolean } = {}
    for _, rule in pairs(lint.RULE) do
        known[rule] = true
    end
    local wanted: { [string]: boolean } = {}
    for _, name in ipairs(listed(opts.rule) or {}) do
        if not known[name] then
            return nil,
                usage(
                    string.format(
                        "No lint rule is named %s. The rules are %s.",
                        name,
                        table.concat(lint.names(), ", ")
                    )
                )
        end
        wanted[name] = true
    end
    return (if next(wanted) ~= nil then wanted else nil), nil
end

---Build the lazy readers a lint run gives the rules of one card.
---@param backend the board
---@param card the card the rules judge
---@param known the cards read so far, by full id, plus each blocker read by id unless `whole`
---@param stalled the columns whose open cards are not in flight
---@param whole whether `known` holds every card of the board
---@return facts the readers of its comments, links, children and blockers
local function facts_of(
    backend: core.Backend,
    card: core.Card,
    known: { [string]: core.Card },
    stalled: { [string]: boolean },
    whole: boolean
): lint.Facts
    local held: core.Family?
    local function family(): (core.Family?, string?)
        if not held then
            local read, why = backend:family(card.id)
            if not read then
                return nil, `Could not read the family of {card.id}. {why}`
            end
            held = read
        end
        return held, nil
    end
    return {
        siblings = function()
            local own, why = family()
            if not own then
                return nil, why
            end
            local parent = own.parent
            if not parent then
                return {}, nil
            end
            local list, links_why = backend:links(card.id)
            if not list then
                return nil, `Could not read the links of {card.id}. {links_why}`
            end
            local found: { lint.Sibling } = {}
            for _, link in ipairs(list) do
                if link.kind ~= core.LinkKind.BLOCKED_BY or link.board then
                    continue
                end
                local other = known[link.id]
                if other == nil and not whole then
                    local read = backend:card(link.id)
                    if read and read.column ~= common.UNKNOWN_COLUMN then
                        other = read
                        known[link.id] = read
                    end
                end
                if other == nil or other.done then
                    continue
                end
                local kin = backend:family(link.id)
                if kin and kin.parent and kin.parent.id == parent.id then
                    found[#found + 1] = { id = other.id, files = other.files or {} }
                end
            end
            return found, nil
        end,
        blockers = function()
            local list, why = backend:links(card.id)
            if not list then
                return nil, `Could not read the links of {card.id}. {why}`
            end
            local found: lint.Blockers = { open = 0, stalled = 0, done = 0, unreadable = false }
            for _, link in ipairs(list) do
                if link.kind ~= core.LinkKind.BLOCKED_BY then
                    continue
                end
                local other = known[link.id]
                if other == nil and not whole and not link.board then
                    local read = backend:card(link.id)
                    if read and read.column ~= common.UNKNOWN_COLUMN then
                        other = read
                        known[link.id] = read
                    end
                end
                if link.board or other == nil then
                    found.unreadable = true
                elseif other.done then
                    found.done += 1
                else
                    found.open += 1
                    if stalled[other.column] then
                        found.stalled += 1
                    end
                end
            end
            return found, nil
        end,
        comments = function()
            local list, why = backend:comments(card.id)
            if not list then
                return nil, `Could not read the comments of {card.id}. {why}`
            end
            return list, nil
        end,
        links = function()
            local list, why = backend:links(card.id)
            if not list then
                return nil, `Could not read the links of {card.id}. {why}`
            end
            return list, nil
        end,
        children = function()
            local read, why = family()
            if not read then
                return nil, why
            end
            local counts = read.children or { done = 0, total = 0 }
            return { done = counts.done, total = counts.total, epic = read.epic }, nil
        end,
    }
end

---Report every card, or one, that breaks the board's rules.
---@param backend the board
---@param opts the flags, `strict`, `open` and `rule`
---@param args the named arguments, `card`
---@return result one row per finding, failing when a finding is not the owner's to fix
function M.lint(backend: core.Backend, opts: command.Opts, args: command.Args): Result
    local wanted, bad_rule = wanted_rules(opts)
    if bad_rule then
        return bad_rule
    end
    local required, bad = lint_rows(backend, "required")
    if bad then
        return bad
    end
    local bare, bad_bare = lint_rows(backend, "bare_rows")
    if bad_bare then
        return bad_bare
    end
    local word = shape.text(args.card)
    local cards: { core.Card }
    local known: { [string]: core.Card } = {}
    if word then
        local only, refused = find_card(backend, word)
        if not only then
            return refused or failure("The card could not be read.")
        end
        cards = { only }
    else
        local all, message = backend:cards()
        if not all then
            return failure(message)
        end
        cards = all
        for _, card in ipairs(cards) do
            known[card.id] = card
        end
    end
    local columns, why_columns = backend:columns()
    if not columns then
        return failure(why_columns)
    end
    local waiting: string?
    for _, column in ipairs(columns) do
        if column.stage == core.WAITING_STAGE then
            waiting = column.name
        end
    end
    local stages = stages_of(backend)
    local stalled: { [string]: boolean } = {
        [stages.icebox] = true,
        [stages.backlog] = true,
        [stages.ready] = true,
        [stages.blocked] = true,
    }
    if waiting then
        stalled[waiting] = true
    end
    if word == nil and opts.open == true then
        local kept: { core.Card } = {}
        for _, card in ipairs(cards) do
            if card.done then
                continue
            end
            kept[#kept + 1] = card
        end
        cards = kept
    end
    local rows: { { string } } = {}
    local fixable = false
    for _, card in ipairs(cards) do
        local rules, why, owned = lint.card(card, {
            stages = stages,
            facts = facts_of(backend, card, known, stalled, word == nil),
            strict = opts.strict == true,
            required = required,
            bare = bare,
            waiting = waiting,
        })
        if not rules then
            return failure(why)
        end
        local owners = owned or {}
        for i, found in ipairs(rules) do
            if wanted and not wanted[found.rule] then
                continue
            end
            local line = found.text
            if found.warning then
                line ..= WARNING_MARK
            elseif owners[i] then
                line ..= OWNER_MARK
            else
                fixable = true
            end
            rows[#rows + 1] =
                { card.id:sub(1, core.MIN_PREFIX), card.column, `[{found.rule}]`, line }
        end
    end
    if #rows == 0 then
        return { output = "No findings." }
    end
    return {
        output = table.concat(core.table_lines(rows), "\n"),
        code = if fixable then FAILURE else nil,
    }
end

return M

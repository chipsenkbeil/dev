--!strict
local core = require("@dev/board/core")
local epics = require("@dev/board/epics")
local wait = require("@dev/board/wait")
local clock = require("@dev/board/clock")
local box = require("@dev/cmd/box")
local fs = require("@dev/fs")
local guards = require("@dev/board/guards")
local runner = require("@dev/board/runner")
local store = require("@dev/board/store")

local command = require("@dev/command")
local shape = require("@dev/shape")

local index_of = require("@dev/text").index_of

---The stale command, which lists the cards that sat too long where they are.
local M = {}

local DAYS_UNIT = "days"
local STALE_DAYS = 7
local ICEBOX_DAYS = 30
local LEAD_HOURS = 1
local FLIGHT_HOURS = 24
local ANSWERED_NOTE = " (answered, waiting for your move)"
---Todo file names under the project root
local TODO_FILES = { "TODO.md", "docs/TODO.md" }

type Row = {
    ---the card's full id
    id: string,
    ---the card's column
    column: string,
    ---the card's size label
    size: string,
    ---the card's title, with the reason it is listed
    name: string,
    ---the whole days it sat, nil for a row counted in hours
    days: number?,
    ---the whole hours it sat, nil for a row counted in days
    hours: number?,
    ---the time it entered the column, in seconds since the epoch
    at: number,
    ---whether the owner answered while it waited
    answered: boolean?,
}

type Other = {
    ---the board, nil when it could not be opened
    backend: core.Backend?,
    ---why it could not be opened
    failed: string?,
}

type LimitOpts = {
    ---the limit when the flag is not given
    default: number,
    ---the unit the usage message names
    unit: string,
}

local function usage(message: string): clock.Result
    local result = guards.usage(message)
    return { message = result.message, code = result.code }
end

local function failure(message: string?): clock.Result
    if message == nil then
        return { code = guards.FAILURE }
    end
    local result = guards.failure(message)
    return { message = result.message, code = result.code }
end

local function older(a: Row, b: Row): boolean
    if a.at ~= b.at then
        return a.at < b.at
    end
    return a.id < b.id
end

local function append(lines: { string }, more: { string })
    for _, line in ipairs(more) do
        lines[#lines + 1] = line
    end
end

local function warning(text: string): string
    local bare = text:gsub("%.$", "")
    return bare:sub(1, 1):upper() .. bare:sub(2) .. "."
end

local function stale_rows(cards: { Row }): { string }
    local rows: { { string } } = {}
    for _, card in ipairs(cards) do
        rows[#rows + 1] = {
            card.id:sub(1, core.MIN_PREFIX),
            card.column,
            if card.hours then card.hours .. "h" else tostring(card.days) .. "d",
            card.size,
            card.name .. (if card.answered then ANSWERED_NOTE else ""),
        }
    end
    return core.table_lines(rows)
end

local function whole_limit(flag: string, value: string?, opts: LimitOpts): number | clock.Result
    if not value then
        return opts.default
    end
    local limit = if value:find("^%d+$") then tonumber(value) else nil
    if not limit or limit < 1 then
        return usage(
            "The "
                .. flag
                .. " flag needs a whole number of "
                .. opts.unit
                .. ", 1 or more: "
                .. value
                .. "."
        )
    end
    return limit
end

local function icebox_latest(
    backend: core.Backend,
    card: core.Card,
    stamp: string?,
    limit: number,
    now: number
): (number?, string?)
    local latest: number? = if stamp then box.parse_time(stamp) else nil
    if not latest then
        return nil, warning("could not date " .. card.id .. " " .. card.name)
    end
    if (now - latest) / box.SECONDS_PER_DAY < limit then
        return nil, nil
    end
    local list = backend:comments(card.id)
    if not list then
        return nil, warning("could not read the comments of " .. card.id .. " " .. card.name)
    end
    for _, comment in ipairs(list) do
        local at: number? = box.parse_time(comment.at)
        if not at then
            return nil, warning("could not read the comments of " .. card.id .. " " .. card.name)
        end
        latest = math.max(latest, at)
    end
    return latest, nil
end

local function icebox_rows(
    backend: core.Backend,
    cards: { core.Card },
    entered: { [string]: string },
    limit: number,
    now: number
): ({ Row }, { string })
    local stages = assert(backend.stages)
    local found: { Row } = {}
    local undated: { string } = {}
    for _, card in ipairs(cards) do
        if
            card.column == stages.icebox
            and index_of(card.labels, core.NEEDS_HUMAN) == nil
            and not core.is_turn_card(card)
        then
            local latest, skipped = icebox_latest(backend, card, entered[card.id], limit, now)
            if skipped then
                undated[#undated + 1] = skipped
            elseif latest then
                local days = math.floor((now - latest) / box.SECONDS_PER_DAY)
                if days >= limit then
                    found[#found + 1] = {
                        id = card.id,
                        column = card.column,
                        size = card.size,
                        name = card.name,
                        days = days,
                        at = latest,
                    }
                end
            end
        end
    end
    table.sort(undated)
    table.sort(found, older)
    return found, undated
end

local function flight_rows(
    backend: core.Backend,
    cards: { core.Card },
    entered: { [string]: string },
    limit: number,
    now: number
): { Row }
    local stages = assert(backend.stages)
    local flying: { [string]: boolean } =
        { [stages.progress] = true, [stages.review] = true, [stages.verify] = true }
    local days = limit * box.SECONDS_PER_HOUR / box.SECONDS_PER_DAY
    local found: { Row } = {}
    for _, card in ipairs(cards) do
        if flying[card.column] and not card.claimant and not card.done then
            local latest = icebox_latest(backend, card, entered[card.id], days, now)
            if latest then
                local hours = math.floor((now - latest) / box.SECONDS_PER_HOUR)
                if hours >= limit then
                    found[#found + 1] = {
                        id = card.id,
                        column = card.column,
                        size = card.size,
                        name = card.name,
                        hours = hours,
                        at = latest,
                    }
                end
            end
        end
    end
    table.sort(found, older)
    return found
end

local function started_rows(
    backend: core.Backend,
    cards: { core.Card },
    entered: { [string]: string },
    now: number
): ({ Row }, { string })
    local stages = assert(backend.stages)
    local started: { [string]: boolean } = { [stages.progress] = true, [stages.review] = true }
    local waiting: { [string]: boolean } = { [stages.backlog] = true, [stages.ready] = true }
    local found: { Row } = {}
    local warnings: { string } = {}
    local others: { [string]: Other } = {}
    for _, card in ipairs(cards) do
        local list: { core.Link }?
        if waiting[card.column] and not card.done then
            local why: string?
            list, why = backend:links(card.id)
            if not list then
                warnings[#warnings + 1] = warning(
                    "could not read the links of "
                        .. card.id
                        .. " "
                        .. card.name
                        .. ": "
                        .. tostring(why)
                )
            end
        end
        for _, link in ipairs(list or {}) do
            local board_name = link.board
            if link.kind == "blocked_by" and board_name then
                local target = board_name .. ":" .. link.id:sub(1, core.MIN_PREFIX)
                local other = others[board_name]
                if other == nil then
                    local opened, why = backend:other_board(board_name)
                    other = { backend = opened, failed = if opened then nil else why }
                    others[board_name] = other
                end
                local blocker: core.Card?
                local message: string?
                if other.backend and not other.failed then
                    blocker, message = other.backend:card(link.id)
                end
                if other.failed or not blocker then
                    warnings[#warnings + 1] = warning(
                        "could not read blocker "
                            .. target
                            .. " of "
                            .. card.id
                            .. " "
                            .. card.name
                            .. ": "
                            .. tostring(other.failed or message)
                    )
                elseif started[blocker.column] then
                    local at = entered[card.id] and box.parse_time(entered[card.id]) or now
                    found[#found + 1] = {
                        id = card.id,
                        column = card.column,
                        size = card.size,
                        name = card.name
                            .. " (blocked by "
                            .. target
                            .. " in "
                            .. blocker.column
                            .. ")",
                        days = math.floor((now - at) / box.SECONDS_PER_DAY),
                        at = at,
                    }
                end
            end
        end
    end
    return found, warnings
end

---Read the board a card sits on, opened once.
---@param backend the board the epic sits on
---@param opened the boards opened so far, by name
---@param name the board's name, nil for the epic's own board
---@return the board with its stages, nil when it cannot be read
---@return why it cannot be read
local function open_board(
    backend: core.Backend,
    opened: { [string]: Other },
    name: string?
): (core.Backend?, string?)
    if not name then
        return backend, nil
    end
    local kept = opened[name]
    if kept == nil then
        local home, why = backend:other_board(name)
        if home then
            local found
            found, why = home:find()
            if found == false then
                home, why = nil, `the token cannot open the board {name}`
            elseif found == nil then
                home = nil
            end
        end
        kept =
            { backend = home, failed = if home then nil else why or "the board answered nothing" }
        opened[name] = kept
    end
    return kept.backend, kept.failed
end

---Name the stages of a board.
---@param home the board
---@return the stages of its columns
local function stages_of(home: core.Backend): core.Stages
    return home.stages
        or core.stages(home.column_map, home:done_columns() or {}, nil, core.gate_of(home))
end

---Report whether a card sits in the progress, review or verify column of its board.
---@param home the card's board
---@param card the card
---@return whether it is in flight
local function in_flight(home: core.Backend, card: { read column: string? }): boolean
    local stages = stages_of(home)
    local column = card.column
    return column ~= nil
        and (column == stages.progress or column == stages.review or column == stages.verify)
end

---List the started epics that have no child in flight, with the card that holds them up.
---
---The head blocker is found from the first open child in board order. Its open `blocked_by` cards
---are followed, the first one each time, until a card has none or sits in flight. A child that is
---blocked by nothing open is the head itself.
---@param backend the board
---@param cards every card of the board
---@param entered the time each card entered its column
---@param now the time in seconds since the epoch
---@return the epics, one row each
---@return the warning lines
local function stalled_rows(
    backend: core.Backend,
    cards: { core.Card },
    entered: { [string]: string },
    now: number
): ({ Row }, { string })
    -- Read the open epics, and leave when the board cannot say which are started
    local warnings: { string } = {}
    local found: { Row } = {}
    local survey, why = epics.survey(backend, function(reason: string)
        warnings[#warnings + 1] = warning("could not read the open epics: " .. reason)
    end, 0)
    if not survey then
        warnings[#warnings + 1] = warning("could not read the open epics: " .. tostring(why))
        return found, warnings
    end
    if survey.degraded then
        return found, warnings
    end
    local own = backend:describe():match("(%S+)$") or ""
    local opened: { [string]: Other } = {}

    -- Follow the blocked_by links of a child to the card that holds it up
    local function head_of(child: core.Child): (string?, string?)
        local board, id = child.board, child.id
        local seen: { [string]: boolean } = {}
        while true do
            seen[`{board or ""}:{id}`] = true
            local home, reason = open_board(backend, opened, board)
            if not home then
                return nil, reason
            end
            local links
            links, reason = home:links(id)
            if not links then
                return nil, reason
            end
            local nextcard: core.Card?
            local nextboard: string?
            for _, link in ipairs(links) do
                if link.kind ~= core.LinkKind.BLOCKED_BY then
                    continue
                end
                local target = link.board or board
                if seen[`{target or ""}:{link.id}`] then
                    continue
                end
                local place
                place, reason = open_board(backend, opened, target)
                if not place then
                    return nil, reason
                end
                local blocker
                blocker, reason = place:card(link.id)
                if not blocker then
                    return nil, reason
                end
                if not (blocker.done or blocker.column == stages_of(place).release) then
                    nextcard, nextboard = blocker, target
                    break
                end
            end
            if not nextcard then
                break
            end
            board, id = nextboard, nextcard.id
            if in_flight(assert(open_board(backend, opened, board)), nextcard) then
                break
            end
        end
        return `{board or own}:{id:sub(1, core.MIN_PREFIX)}`, nil
    end

    -- List each started epic that has no child in flight
    for _, card in ipairs(cards) do
        local epic = if card.kind == core.Kind.EPIC and not card.done
            then survey.by_id[card.id]
            else nil
        if not epic or not epic.started then
            continue
        end
        local head: core.Child?
        local flying = false
        local reason: string?
        for _, child in ipairs(epic.children) do
            if child.done then
                continue
            end
            head = head or child
            local home
            home, reason = open_board(backend, opened, child.board)
            if not home then
                break
            end
            if in_flight(home, child) then
                flying = true
                break
            end
        end
        if reason then
            warnings[#warnings + 1] =
                warning(`could not read the board of a child of {card.id} {card.name}: {reason}`)
        elseif head and not flying then
            local blocker
            blocker, reason = head_of(head)
            if not blocker then
                warnings[#warnings + 1] = warning(
                    `could not read the head blocker of {card.id} {card.name}: {tostring(reason)}`
                )
                continue
            end
            local at = entered[card.id] and box.parse_time(entered[card.id]) or now
            found[#found + 1] = {
                id = card.id,
                column = card.column,
                size = card.size,
                name = `{card.name} (head blocker {blocker})`,
                days = math.floor((now - at) / box.SECONDS_PER_DAY),
                at = at,
            }
        end
    end
    return found, warnings
end

---List the cards that sat too long in a column, and the other things a board should clear.
---@param backend the board
---@param opts the flags the spec parsed
---@param since the time in seconds since the epoch, the clock when nil
---@return the report
function M.stale(backend: core.Backend, opts: command.Opts, since: number?): clock.Result
    local limit =
        whole_limit("--days", shape.text(opts.days), { default = STALE_DAYS, unit = DAYS_UNIT })
    if type(limit) ~= "number" then
        return limit
    end
    local icebox_limit = whole_limit(
        "--icebox-days",
        shape.text(opts.icebox_days),
        { default = ICEBOX_DAYS, unit = DAYS_UNIT }
    )
    if type(icebox_limit) ~= "number" then
        return icebox_limit
    end
    local lead_limit = whole_limit(
        "--lead-hours",
        shape.text(opts.lead_hours),
        { default = LEAD_HOURS, unit = runner.limits.HOURS }
    )
    if type(lead_limit) ~= "number" then
        return lead_limit
    end
    local flight_limit = whole_limit(
        "--flight-hours",
        shape.text(opts.flight_hours),
        { default = FLIGHT_HOURS, unit = runner.limits.HOURS }
    )
    if type(flight_limit) ~= "number" then
        return flight_limit
    end
    local cards, message = backend:cards({ summary = true })
    if not cards then
        return failure(message)
    end
    local read, why = backend:entered()
    if not read then
        return failure(why)
    end
    local entered: { [string]: string } = read
    local now: number = since or store.now()
    local stages = assert(backend.stages)
    local found: { Row } = {}
    local owner: { Row } = {}
    local moved: { Row } = {}
    local undated: { string } = {}
    local unsized: { core.Card } = {}
    local commented: { Row } = {}
    local lead: { Row } = {}
    local planner: { Row } = {}
    local nobody: { Row } = {}
    local candidates: { core.Card } = {}
    for _, card in ipairs(cards) do
        if
            card.column == stages.blocked
            and not card.done
            and not index_of(card.labels, core.NEEDS_HUMAN)
            and not index_of(card.labels, core.NEEDS_LEAD)
            and not index_of(card.labels, core.NEEDS_PLANNER)
        then
            local at = entered[card.id] and box.parse_time(entered[card.id])
            if not at then
                undated[#undated + 1] = warning("could not date " .. card.id .. " " .. card.name)
            else
                nobody[#nobody + 1] = {
                    id = card.id,
                    column = card.column,
                    size = card.size,
                    name = card.name,
                    days = math.floor((now - at) / box.SECONDS_PER_DAY),
                    at = at,
                }
            end
        end
        local asks = index_of(card.labels, core.NEEDS_LEAD) and lead
            or index_of(card.labels, core.NEEDS_PLANNER) and planner
        if
            card.column == stages.blocked
            and not card.done
            and asks
            and not index_of(card.labels, core.NEEDS_HUMAN)
        then
            local at = entered[card.id] and box.parse_time(entered[card.id])
            if not at then
                undated[#undated + 1] = warning("could not date " .. card.id .. " " .. card.name)
            else
                local hours = math.floor((now - at) / box.SECONDS_PER_HOUR)
                if hours >= lead_limit then
                    local skipped = false
                    if not card.claimant then
                        local why
                        skipped, why = wait.skipped_by_next(backend, card)
                        if skipped == nil then
                            return failure(why)
                        end
                    end
                    if not skipped then
                        asks[#asks + 1] = {
                            id = card.id,
                            column = card.column,
                            size = card.size,
                            name = card.name,
                            hours = hours,
                            at = at,
                        }
                    end
                end
            end
        end
        if card.column ~= stages.icebox and core.has_color(card, core.SIZES.unsized) then
            unsized[#unsized + 1] = card
        end
        local mine = index_of(card.labels, core.NEEDS_HUMAN) ~= nil
        local held = mine and (card.column == stages.blocked or card.column == stages.icebox)
        if not held then
            candidates[#candidates + 1] = card
        end
        if mine or (not card.done and stages.stale[card.column]) then
            local stamp = entered[card.id]
            if not stamp then
                undated[#undated + 1] = warning("could not date " .. card.id .. " " .. card.name)
            else
                local at = box.parse_time(stamp)
                if not at then
                    return failure(
                        "Pomb sent a column time dev cannot read for card " .. card.id .. "."
                    )
                end
                local days = math.floor((now - at) / box.SECONDS_PER_DAY)
                if mine or days >= limit then
                    local item: Row = {
                        id = card.id,
                        column = card.column,
                        size = card.size,
                        name = card.name,
                        days = days,
                        at = at,
                    }
                    local into = found
                    if held then
                        local answered, why = wait.commented(backend, card)
                        if answered == nil then
                            undated[#undated + 1] = warning(assert(why))
                        else
                            item.answered = answered
                        end
                        into = owner
                    elseif mine then
                        into = moved
                    end
                    into[#into + 1] = item
                end
            end
        end
    end
    table.sort(found, older)
    table.sort(owner, older)
    table.sort(moved, older)
    table.sort(lead, older)
    table.sort(planner, older)
    table.sort(nobody, older)
    local listed: { [string]: boolean } = {}
    for _, list in ipairs({ found, moved, lead, planner }) do
        for _, item in ipairs(list) do
            listed[item.id] = true
        end
    end
    for _, card in ipairs(candidates) do
        if not listed[card.id] then
            local spoke, why = wait.commented(backend, card)
            if spoke == nil then
                if card.column ~= stages.icebox then
                    undated[#undated + 1] = warning(assert(why))
                end
            elseif spoke then
                local at = entered[card.id] and box.parse_time(entered[card.id]) or now
                commented[#commented + 1] = {
                    id = card.id,
                    column = card.column,
                    size = card.size,
                    name = card.name,
                    days = math.floor((now - at) / box.SECONDS_PER_DAY),
                    at = at,
                }
            end
        end
    end
    table.sort(undated)
    table.sort(commented, older)
    local lines: { string } = {}
    if #found == 0 then
        lines[1] = "No stale cards."
    else
        append(lines, stale_rows(found))
    end
    if #owner > 0 then
        lines[#lines + 1] = ""
        lines[#lines + 1] = "for the owner (" .. core.NEEDS_HUMAN .. "):"
        append(lines, stale_rows(owner))
    end
    if #lead > 0 then
        lines[#lines + 1] = ""
        lines[#lines + 1] = "for a lead (" .. core.NEEDS_LEAD .. "):"
        append(lines, stale_rows(lead))
    end
    if #planner > 0 then
        lines[#lines + 1] = ""
        lines[#lines + 1] = "for a planner (" .. core.NEEDS_PLANNER .. "):"
        append(lines, stale_rows(planner))
    end
    if #nobody > 0 then
        lines[#lines + 1] = ""
        lines[#lines + 1] = "asks nobody, add a needs label:"
        append(lines, stale_rows(nobody))
    end
    if #moved > 0 then
        lines[#lines + 1] = ""
        lines[#lines + 1] = "moved by the owner, remove " .. core.NEEDS_HUMAN .. ":"
        append(lines, stale_rows(moved))
    end
    if #commented > 0 then
        lines[#lines + 1] = ""
        lines[#lines + 1] = "newest comment is the owner's:"
        append(lines, stale_rows(commented))
    end
    if #unsized > 0 then
        local rows: { { string } } = {}
        for _, card in ipairs(unsized) do
            rows[#rows + 1] = { card.id:sub(1, core.MIN_PREFIX), card.column, card.name }
        end
        lines[#lines + 1] = ""
        lines[#lines + 1] = "unsized outside " .. stages.icebox .. ":"
        append(lines, core.table_lines(rows))
    end
    local todo: { string } = {}
    local root = backend.root
    for _, name in ipairs(TODO_FILES) do
        if root and fs.is_file(root .. "/" .. name) then
            todo[#todo + 1] = name
        end
    end
    if #todo > 0 then
        lines[#lines + 1] = ""
        lines[#lines + 1] = "todo files, move their items onto cards:"
        append(lines, todo)
    end
    if #undated > 0 then
        lines[#lines + 1] = ""
        append(lines, undated)
    end
    local flying = flight_rows(backend, cards, entered, flight_limit, now)
    local quiet: { Row } = {}
    for _, item in ipairs(flying) do
        if not listed[item.id] then
            quiet[#quiet + 1] = item
        end
    end
    if #quiet > 0 then
        lines[#lines + 1] = ""
        lines[#lines + 1] = "in flight, no claim and quiet for " .. flight_limit .. " hours:"
        append(lines, stale_rows(quiet))
    end
    local begun, begun_warnings = started_rows(backend, cards, entered, now)
    table.sort(begun, older)
    if #begun > 0 then
        lines[#lines + 1] = ""
        lines[#lines + 1] = "blocker started on another board:"
        append(lines, stale_rows(begun))
    end
    if #begun_warnings > 0 then
        lines[#lines + 1] = ""
        append(lines, begun_warnings)
    end
    local ticking, clock_warnings = clock.sweep(backend, cards, now)
    if #ticking > 0 then
        local rows: { { string } } = {}
        for _, item in ipairs(ticking) do
            rows[#rows + 1] =
                { item.id:sub(1, core.MIN_PREFIX), item.role, item.minutes .. " min", item.name }
        end
        lines[#lines + 1] = ""
        lines[#lines + 1] = "clocks running:"
        append(lines, core.table_lines(rows))
    end
    if #clock_warnings > 0 then
        lines[#lines + 1] = ""
        for _, text in ipairs(clock_warnings) do
            lines[#lines + 1] = warning(text)
        end
    end
    local function umbrella_rows(): ({ Row }, { string })
        local running: { [string]: boolean } =
            { [stages.progress] = true, [stages.review] = true, [stages.verify] = true }
        local backlog: { [string]: core.Card } = {}
        local why_started: { [string]: string } = {}
        for _, card in ipairs(cards) do
            if card.column == stages.backlog and not card.done then
                backlog[card.id] = card
                if card.epic and card.epic.done > 0 then
                    why_started[card.id] = card.epic.done
                        .. " of "
                        .. card.epic.total
                        .. " children done"
                end
            end
        end
        local warnings: { string } = {}
        for _, card in ipairs(cards) do
            if running[card.column] and not card.done then
                local family, why = backend:family(card.id)
                if not family then
                    warnings[#warnings + 1] = warning(
                        "could not read the epic of "
                            .. card.id
                            .. " "
                            .. card.name
                            .. ": "
                            .. tostring(why)
                    )
                elseif family.parent and backlog[family.parent.id] then
                    local parent_id = family.parent.id
                    why_started[parent_id] = why_started[parent_id]
                        or "child " .. card.id:sub(1, core.MIN_PREFIX) .. " in " .. card.column
                end
            end
        end
        local rows: { Row } = {}
        for id, reason in pairs(why_started) do
            local card = backlog[id]
            local at = entered[id] and box.parse_time(entered[id]) or now
            rows[#rows + 1] = {
                id = id,
                column = card.column,
                size = card.size,
                name = card.name .. " (" .. reason .. ")",
                days = math.floor((now - at) / box.SECONDS_PER_DAY),
                at = at,
            }
        end
        return rows, warnings
    end
    local umbrellas, umbrella_warnings = umbrella_rows()
    table.sort(umbrellas, older)
    if #umbrellas > 0 then
        lines[#lines + 1] = ""
        lines[#lines + 1] = "umbrella waiting in Backlog for its children:"
        append(lines, stale_rows(umbrellas))
    end
    if #umbrella_warnings > 0 then
        lines[#lines + 1] = ""
        append(lines, umbrella_warnings)
    end
    local stalled, stalled_warnings = stalled_rows(backend, cards, entered, now)
    table.sort(stalled, older)
    if #stalled > 0 then
        lines[#lines + 1] = ""
        lines[#lines + 1] = "started epic with no child in flight:"
        append(lines, stale_rows(stalled))
    end
    if #stalled_warnings > 0 then
        lines[#lines + 1] = ""
        append(lines, stalled_warnings)
    end
    local closable: { Row } = {}
    for _, card in ipairs(cards) do
        if not card.done and core.children_closed(card.epic) then
            local at = entered[card.id] and box.parse_time(entered[card.id]) or now
            closable[#closable + 1] = {
                id = card.id,
                column = card.column,
                size = card.size,
                name = card.name,
                days = math.floor((now - at) / box.SECONDS_PER_DAY),
                at = at,
            }
        end
    end
    table.sort(closable, older)
    if #closable > 0 then
        lines[#lines + 1] = ""
        lines[#lines + 1] = "epic with every child Done, ready to close:"
        append(lines, stale_rows(closable))
    end
    local iced, iced_undated = icebox_rows(backend, cards, entered, icebox_limit, now)
    if #iced > 0 then
        lines[#lines + 1] = ""
        lines[#lines + 1] = "icebox, untouched for " .. icebox_limit .. " days:"
        append(lines, stale_rows(iced))
    end
    if #iced_undated > 0 then
        lines[#lines + 1] = ""
        append(lines, iced_undated)
    end
    return { output = table.concat(lines, "\n") }
end

return M

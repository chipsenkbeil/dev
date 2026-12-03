--!nonstrict
-- Strict typing is adopted folder by folder.
local board = require("@dev/board/core")
local dev_command = require("@dev/command")
local dev_text = require("@dev/text")
local review = require("@dev/board/review")

---The standard board: the nine columns, the size palette and names without
---size words, laid out one step at a time. Each step adds or fixes what is
---missing, renames only In Review and never deletes. The default colour changes before the
---limit group, so a run that stops early can be repeated and still tell the old default.
local M = {}

export type Swatch = {
    ---the colour's standard value
    value: string,
    ---the name a card's size goes by
    label: string,
    ---the legend text
    description: string,
}

---The five colours that carry a size, in size order, then White for no size.
local PALETTE: { Swatch } = {
    { value = "yellow", label = "1 Pomodoro", description = "One pomodoro or less" },
    { value = "green", label = "2 Pomodori", description = "Two pomodori" },
    { value = "blue", label = "3 Pomodori", description = "Three pomodori" },
    { value = "red", label = ">3 Pomodori", description = "More than three, split it first" },
    { value = "white", label = "Unsized", description = "Never sized" },
}
M.PALETTE = PALETTE

---The reviewer seats a board holds by default, which a new card copies.
local SEATS: { string } = review.SEATS
M.SEATS = SEATS

---The labels a board highlights, with their colours.
local HIGHLIGHTS: { { label: string, color: string } } = {
    { label = board.NEEDS_HUMAN, color = "#b8461f" },
    { label = board.NEEDS_LEAD, color = "#2f6fab" },
    { label = board.NEEDS_PLANNER, color = "#7a5ab0" },
}
M.HIGHLIGHTS = HIGHLIGHTS

---Why `run` stopped, when the message alone does not say.
export type Reason = "needs_admin"
M.Reason = { NEEDS_ADMIN = "needs_admin" }

---What a warning is about, when its first argument is not already a sentence.
export type Warning = "roles_unreadable"
M.Warning = { ROLES_UNREADABLE = "roles_unreadable" }

local DEFAULT_VALUE = "white"
local LIMIT_GROUP_CARDS = 4

local SIZE_WORDS = {
    { text = "red, split", value = "red" },
    { text = "yellow", value = "yellow" },
    { text = "green", value = "green" },
    { text = "blue", value = "blue" },
    { text = "red", value = "red" },
}

local function quoted(text)
    return '"' .. text .. '"'
end

---Split a trailing size word off a card's name.
---@param name string the card's name
---@return string? stripped the name without `(yellow)`, `(green)`, `(blue)`, `(red)` or `(red, split)`
---@return string? value the standard colour value the word names
function M.split_size(name)
    local found, value
    local again = true
    while again do
        again = false
        for _, word in ipairs(SIZE_WORDS) do
            local stripped = name:match("^(.-)%s*%(" .. word.text .. "%)$")
            if stripped then
                name, found, again = stripped, stripped, true
                value = value or word.value
                break
            end
        end
    end
    return found, value
end

local function needs_admin(layout, message)
    return board.forbidden(layout:failure(message))
end

local function stop(layout, message)
    if needs_admin(layout, message) then
        return nil, message, M.Reason.NEEDS_ADMIN
    end
    return nil, message
end

local function by_name(columns)
    local found = {}
    for _, column in ipairs(columns) do
        local key = column.name:lower()
        found[key] = found[key] or column
    end
    return found
end

local function columns_step(layout, state, say)
    local RENAMED_FROM = "In Review"
    local present = by_name(state.columns)
    local added = false
    local standard = state.stages.list
    local review = state.stages.review
    local from, to = RENAMED_FROM:lower(), review:lower()
    local old = present[from]
    if old and not present[to] and to ~= from then
        local ok, message = layout:rename_column(old.id, review)
        if not ok then
            return nil, message
        end
        say("renamed column " .. old.name .. " to " .. review)
        state.changes = state.changes + 1
        present[from] = nil
        old.name = review
        present[to] = old
    end
    local done_name = standard[#standard]
    for _, name in ipairs(standard) do
        if not present[name:lower()] then
            local ok, message = layout:add_column(name, name == done_name)
            if not ok then
                return nil, message
            end
            say("added column " .. name)
            state.changes = state.changes + 1
            added = true
        end
    end
    if added then
        local fresh, message = layout:read()
        if not fresh then
            return nil, message
        end
        state.columns = fresh.columns
        present = by_name(state.columns)
    end
    for _, name in ipairs(standard) do
        if not present[name:lower()] then
            return nil, "The board still has no " .. name .. " column after adding it."
        end
    end
    local done = present[done_name:lower()]
    if not done.is_done then
        local ok, message = layout:mark_done(done.id)
        if not ok then
            return nil, message
        end
        say("marked " .. done.name .. " as the column of finished cards")
        state.changes = state.changes + 1
    end
    local blocked = present[state.stages.blocked:lower()]
    if blocked.is_blocked == nil then
        return nil,
            "This Pomb cannot mark a Blocked column yet, and `dev board ask` needs it. "
                .. "Update Pomb and run `dev board init` again."
    end
    if not blocked.is_blocked then
        local ok, message, changed = layout:mark_blocked(blocked.id)
        if not ok then
            return nil, message
        end
        if changed then
            say("marked " .. blocked.name .. " as the column of cards waiting on an answer")
            state.changes = state.changes + 1
        end
    end
    local stages = state.stages
    for _, stage in ipairs({
        { column = stages.ready, name = "ready" },
        { column = stages.progress, name = "in_progress" },
        { column = stages.review, name = "review" },
        { column = stages.verify, name = "verify" },
        { column = stages.release, name = "release" },
    }) do
        local column = present[stage.column:lower()]
        if column.outcomes_locked == false then
            local ok, message, changed = layout:lock_outcomes(column.id)
            if not ok then
                return nil, message
            end
            if changed then
                say("locked the outcomes of " .. column.name)
                state.changes = state.changes + 1
            end
        end
        if not column.stage then
            local ok, message, changed = layout:set_stage(column.id, stage.name)
            if not ok then
                return nil, message
            end
            if changed then
                say("set the " .. stage.name .. " stage on " .. column.name)
                state.changes = state.changes + 1
            end
        end
    end
    local want, used = {}, {}
    for _, name in ipairs(standard) do
        local column = present[name:lower()]
        want[#want + 1] = column
        used[column.id] = true
    end
    for _, column in ipairs(state.columns) do
        if not used[column.id] then
            want[#want + 1] = column
            state.warn(
                "Kept column "
                    .. quoted(column.name)
                    .. ", which is not part of the standard board."
            )
        end
    end
    local order = {}
    for index, column in ipairs(state.columns) do
        order[index] = column.id
    end
    for index, column in ipairs(want) do
        if order[index] ~= column.id then
            local ok, message = layout:move_column(column.id, index - 1)
            if not ok then
                return nil, message
            end
            for at, id in ipairs(order) do
                if id == column.id then
                    table.remove(order, at)
                    break
                end
            end
            table.insert(order, index, column.id)
            say("moved column " .. column.name .. " to position " .. (index - 1))
            state.changes = state.changes + 1
        end
    end
    return true
end

local function roles_step(layout, state, say)
    local ROLES_UNCHANGED = "agent roles unchanged"
    local created, message, missing = layout:add_roles()
    if created == nil then
        if missing == "roles.unreadable" then
            state.warn(M.Warning.ROLES_UNREADABLE, message)
            return true
        end
        if missing == "roles.grant" then
            state.warn("The agent roles are left for `dev board init --admin`.")
            return true
        end
        return nil, message
    end
    if created == false then
        return true
    end
    if #created == 0 then
        say(ROLES_UNCHANGED)
        return true
    end
    say("created agent roles " .. table.concat(created, ", "))
    state.changes = state.changes + 1
    return true
end

local function seats_step(layout, state, say)
    local added, message, missing = layout:add_seats(M.SEATS)
    if added == nil then
        if missing == "seats.manage" then
            state.warn("The default seats are left for `dev board init --admin`.")
            return true
        end
        return nil, message
    end
    if not added or #added == 0 then
        return true
    end
    say("created default seats " .. table.concat(added, ", "))
    state.changes = state.changes + 1
    return true
end

local function checks_step(layout, state, say)
    if state.has_checks then
        return true
    end
    local ok, message = layout:add_checks_field()
    if not ok then
        return nil, message
    end
    say("added the checks field " .. board.field_key(board.CHECKS_FIELD))
    state.changes = state.changes + 1
    return true
end

local function card_fields_step(layout, state, say)
    for _, name in ipairs(board.CARD_FIELDS) do
        if not state.card_fields[name] then
            local ok, message = layout:add_card_field(name)
            if not ok then
                return nil, message
            end
            say("added the field " .. board.field_key(name))
            state.changes = state.changes + 1
        end
    end
    return true
end

local function palette_step(layout, state, say)
    local by_value = {}
    state.by_value = by_value
    for _, color in ipairs(state.colors) do
        by_value[color.value] = color
        if color.is_default then
            state.old_default = color.id
        end
    end
    for _, swatch in ipairs(M.PALETTE) do
        local color = by_value[swatch.value]
        if not color then
            return nil,
                "The board has no " .. swatch.value .. " colour, which only an admin can add."
        end
        local fields = {}
        if color.label ~= swatch.label then
            fields.label = swatch.label
        end
        if color.description ~= swatch.description then
            fields.description = swatch.description
        end
        if next(fields) then
            local ok, message = layout:set_color(color.id, fields)
            if not ok then
                return nil, message
            end
            say("named " .. swatch.value .. " " .. quoted(swatch.label))
            state.changes = state.changes + 1
        end
    end
    return true
end

local function default_step(layout, state, say)
    local default = state.by_value[DEFAULT_VALUE]
    if not default.is_default then
        local ok, message = layout:set_color(default.id, { is_default = true })
        if not ok then
            return nil, message
        end
        say("made " .. default.value .. " the default colour")
        state.changes = state.changes + 1
    end
    return true
end

local LIMIT_MODE = board.LimitMode.REFUSE
local LEFT_LIMIT_MODE =
    "Left the limit mode as it is. This token may not set it. A lead sets it with `dev board limits --mode refuse`."

local DEFAULT_LIMIT_STAGES = { "progress", "review" }

local function limit_names(state)
    local wanted = {}
    for _, stage in ipairs(state.limit_stages) do
        wanted[stage] = true
    end
    local names = {}
    for _, stage in ipairs(board.STAGES) do
        if wanted[stage] then
            names[#names + 1] = state.stages[stage]
        end
    end
    return names
end

local function join_names(names)
    if #names < 2 then
        return names[1] or ""
    end
    return `{table.concat(names, ", ", 1, #names - 1)} and {names[#names]}`
end

local function narrow_group_step(layout, state, say)
    -- Index the wanted limit names for a case-blind match
    local stages = state.stages
    local wanted = limit_names(state)
    local wanted_keys = {}
    for _, name in ipairs(wanted) do
        wanted_keys[name:lower()] = true
    end

    -- Name the columns of each group that holds In Progress or Review
    local names = {}
    for _, column in ipairs(state.columns) do
        names[column.id] = column.name
    end
    local holders = {}
    for _, group in ipairs(state.groups) do
        local held, others, kept = {}, {}, {}
        for _, column_id in ipairs(group.column_ids or {}) do
            local name = names[column_id]
            if name and name:lower() == stages.progress:lower() then
                held.progress = true
            elseif name and name:lower() == stages.review:lower() then
                held.review = true
            end
            if name and wanted_keys[name:lower()] then
                kept[name:lower()] = true
            elseif name then
                others[#others + 1] = name
            end
        end
        if held.progress or held.review then
            local added = {}
            for _, name in ipairs(wanted) do
                if not kept[name:lower()] then
                    added[#added + 1] = name
                end
            end
            holders[#holders + 1] = {
                group = group,
                both = held.progress and held.review,
                others = others,
                added = added,
            }
        end
    end

    -- Leave the groups when none or several of them hold the two columns
    if #holders > 1 then
        state.warn(
            `Left the limit groups as they are. {#holders} of them hold {stages.progress} or {stages.review}.`
        )
        return true
    end
    local holder = holders[1]
    if holder == nil or not holder.both or (#holder.others == 0 and #holder.added == 0) then
        return true
    end

    -- Set the one group to the named stages at its own limit
    local ok, message = layout:narrow_limit_group(holder.group.id, wanted, holder.group.limit)
    if not ok then
        return nil, message
    end
    local dropped = table.concat(holder.others, ", ")
    local added = table.concat(holder.added, ", ")
    if #holder.added == 0 then
        say(`narrowed limit group to {join_names(wanted)}, dropped {dropped}`)
    elseif #holder.others == 0 then
        say(`widened limit group to {join_names(wanted)}, added {added}`)
    else
        say(`set limit group to {join_names(wanted)}, added {added}, dropped {dropped}`)
    end
    state.changes = state.changes + 1
    return true
end

local function limits_step(layout, state, say)
    local groups, message = layout:limit_groups()
    if groups == nil then
        return nil, message
    end
    if groups == false then
        return true
    end
    if #groups > 0 then
        local ok
        state.groups = groups
        ok, message = narrow_group_step(layout, state, say)
        if not ok then
            return nil, message
        end
    end
    if #groups == 0 then
        local wanted = limit_names(state)
        local ok
        ok, message = layout:add_limit_group(wanted, LIMIT_GROUP_CARDS)
        if not ok then
            return nil, message
        end
        say(`created limit group {join_names(wanted)} at {LIMIT_GROUP_CARDS}`)
        state.changes = state.changes + 1
    end
    local mode
    mode, message = layout:limit_mode()
    if mode == nil then
        return nil, message
    end
    if mode == LIMIT_MODE then
        return true
    end
    local set
    set, message = layout:set_limit_mode(LIMIT_MODE)
    if not set then
        if needs_admin(layout, message) then
            state.warn(LEFT_LIMIT_MODE, nil, M.Reason.NEEDS_ADMIN)
            return true
        end
        return nil, message
    end
    say(`set limit mode to {LIMIT_MODE}`)
    state.changes = state.changes + 1
    return true
end

local function enabled_step(layout, state, say)
    local LEFT_ENABLED =
        "Left the colours enabled as they are, since this token may not change them."
    local wanted = {}
    for _, swatch in ipairs(M.PALETTE) do
        wanted[swatch.value] = true
    end
    for _, enable in ipairs({ true, false }) do
        for _, color in ipairs(state.colors) do
            if (wanted[color.value] == true) == enable and color.enabled ~= enable then
                local ok, message = layout:set_color(color.id, { enabled = enable })
                if not ok then
                    if needs_admin(layout, message) then
                        state.warn(LEFT_ENABLED, nil, M.Reason.NEEDS_ADMIN)
                        return true
                    end
                    return nil, message
                end
                color.enabled = enable
                say((enable and "enabled " or "disabled ") .. color.value)
                state.changes = state.changes + 1
            end
        end
    end
    return true
end

local function highlights_step(layout, state, say)
    local LEFT_HIGHLIGHTS =
        "Left the highlighted labels as they are, since this token may not change them."
    local added, message = layout:add_highlights(M.HIGHLIGHTS)
    if added == nil then
        if needs_admin(layout, message) then
            state.warn(LEFT_HIGHLIGHTS, nil, M.Reason.NEEDS_ADMIN)
            return true
        end
        return nil, message
    end
    for _, label in ipairs(added or {}) do
        say("highlighted " .. label)
        state.changes = state.changes + 1
    end
    return true
end

local function worn_step(_, state)
    local off = {}
    for _, color in ipairs(state.colors) do
        if color.enabled == false then
            off[color.id] = color.value
        end
    end
    for _, card in ipairs(state.cards) do
        local value = card.color_id and off[card.color_id]
        if value then
            state.warn(
                "Card "
                    .. card.id:sub(1, board.MIN_PREFIX)
                    .. " wears the disabled colour "
                    .. value
                    .. " and was left as it is."
            )
        end
    end
    return true
end

local function strip_step(layout, state, say)
    local white = state.by_value[DEFAULT_VALUE].id
    for _, card in ipairs(state.cards) do
        local stripped, value = M.split_size(card.name)
        if stripped and stripped == "" then
            state.warn(
                "Kept card "
                    .. card.id:sub(1, board.MIN_PREFIX)
                    .. ", whose name is only a size word."
            )
        elseif stripped then
            local fields = { name = stripped }
            local plain = card.color_id == nil
                or card.color_id == white
                or card.color_id == state.old_default
            local note = ""
            if plain then
                fields.color_id = state.by_value[value].id
                note = " and coloured it " .. value
            end
            local ok, message = layout:set_card(card.id, fields)
            if not ok then
                return nil, message
            end
            say(
                "renamed card "
                    .. card.id:sub(1, board.MIN_PREFIX)
                    .. " to "
                    .. quoted(stripped)
                    .. note
            )
            state.changes = state.changes + 1
        end
    end
    return true
end

local function turn_step(layout, state, say)
    local card, message, existed = layout:add(board.TURN_NAME, state.stages.icebox, { once = true })
    if not card then
        return nil, message
    end
    if not existed then
        say("created the " .. quoted(board.TURN_NAME) .. " card")
        state.changes = state.changes + 1
    end
    return true
end

local function lanes_step(layout, state, say)
    -- Index the lanes the board has and the lanes the config lists
    local have = {}
    for _, lane in ipairs(state.lanes) do
        have[lane:lower()] = true
    end
    local listed = {}
    for _, lane in ipairs(state.wanted_lanes) do
        listed[lane:lower()] = true
    end

    -- Create each listed lane the board lacks
    for _, lane in ipairs(state.wanted_lanes) do
        if not have[lane:lower()] then
            local ok, message = layout:add_lane(lane)
            if not ok then
                return nil, message
            end
            have[lane:lower()] = true
            say("created lane " .. quoted(lane))
            state.changes = state.changes + 1
        end
    end

    -- Warn when the first lane falls outside the config list
    local first = state.lanes[1]
    if
        state.warn_first_lane
        and first
        and #state.wanted_lanes > 0
        and not listed[first:lower()]
    then
        state.warn(
            "The first lane "
                .. quoted(first)
                .. " is not in the [board] lanes list. "
                .. "Cards filed without --lane land in it. "
                .. "Delete or reorder it in the Pomb UI."
        )
    end
    return true
end

export type RunOpts = {
    ---the column set to lay out, the standard names when nil
    stages: any,
    ---the stage words whose columns the limit group holds, progress and review when nil
    limit_stages: { string }?,
    ---the lanes the board config lists, an empty list when nil
    lanes: { string }?,
    ---whether to warn when the first lane is unlisted, false when nil
    warn_first_lane: boolean?,
    ---prints one warning, where `line` is a `Warning` with its `detail`, or a sentence, and
    ---`reason` is set when the token may not change the board; standard error when nil
    warn: ((line: string, detail: string?, reason: Reason?) -> ())?,
}

---Bring a board to the standard, saying each change as it is made.
---
---Missing lanes are made in list order, at the end of the lane order.
---@param layout board.Layout the board to lay out
---@param name string the board's name
---@param say fun(line: string) prints one line
---@param opts RunOpts? what to lay out and how, the defaults when nil
---@return integer? changes how many changes were made, also when a step was left for `--admin`
---@return string? message why it stopped, with the changes made so far already said
---@return Reason? reason `NEEDS_ADMIN` when the token may not change the board, with the changes of the steps that ran when a step was left
function M.run(layout, name, say, opts)
    opts = opts or {}
    local state = {
        changes = 0,
        stages = opts.stages or board.stages(),
        limit_stages = opts.limit_stages or DEFAULT_LIMIT_STAGES,
        wanted_lanes = opts.lanes or {},
        warn_first_lane = opts.warn_first_lane or false,
        warn = opts.warn or dev_command.note,
    }
    local found, message = layout:find()
    if found == nil then
        return stop(layout, message)
    end
    if not found then
        local ok, template
        ok, template = layout:create()
        if not ok then
            return stop(layout, template)
        end
        say(
            "created board "
                .. name
                .. (template and (" from the " .. template .. " template") or " with no template")
        )
        state.changes = 1
    end
    local layout_state
    layout_state, message = layout:read()
    if not layout_state then
        return stop(layout, message)
    end
    state.columns, state.colors, state.cards, state.has_checks =
        layout_state.columns, layout_state.colors, layout_state.cards, layout_state.has_checks
    state.lanes = layout_state.lanes or {}
    state.card_fields = layout_state.card_fields
    local skipped = false
    for _, step in ipairs({
        { name = "columns", run = columns_step },
        { name = "agent roles", run = roles_step },
        { name = "default seats", run = seats_step },
        { name = "checks field", run = checks_step },
        { name = "card fields", run = card_fields_step },
        { name = "palette", run = palette_step },
        { name = "size words", run = strip_step },
        { name = "enabled colours", run = enabled_step },
        { name = "default colour", run = default_step },
        { name = "limit groups", run = limits_step },
        { name = "landing turn", run = turn_step },
        { name = "worn colours", run = worn_step },
        { name = "lanes", run = lanes_step },
        { name = "highlights", run = highlights_step },
    }) do
        local ok
        ok, message = step.run(layout, state, say)
        if not ok then
            if not needs_admin(layout, message) then
                return stop(layout, message)
            end
            state.warn(
                `The {step.name} step is left for \`dev board init --admin\`. `
                    .. dev_text.sentence(message)
            )
            skipped = true
        end
    end
    if skipped then
        return state.changes, nil, M.Reason.NEEDS_ADMIN
    end
    return state.changes
end

return M

--!strict
local core = require("@dev/board/core")
local command = require("@dev/command")
local text = require("@dev/text")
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
    { label = core.NEEDS_HUMAN, color = "#b8461f" },
    { label = core.NEEDS_LEAD, color = "#2f6fab" },
    { label = core.NEEDS_PLANNER, color = "#7a5ab0" },
}
M.HIGHLIGHTS = HIGHLIGHTS

---Why `run` stopped, when the message alone does not say.
export type Reason = "needs_admin"
M.Reason = { NEEDS_ADMIN = "needs_admin" }

---What a warning is about, when its first argument is not already a sentence.
export type Warning = "roles_unreadable"
M.Warning = { ROLES_UNREADABLE = "roles_unreadable" }

---What a layout names as the permission or read a step lacks, in the third value of a call.
M.Missing = {
    ROLES_UNREADABLE = "roles.unreadable",
    ROLES_GRANT = "roles.grant",
    SEATS_MANAGE = "seats.manage",
}

local DEFAULT_VALUE = "white"
local LIMIT_GROUP_CARDS = 4

local SIZE_WORDS = {
    { text = "red, split", value = "red" },
    { text = "yellow", value = "yellow" },
    { text = "green", value = "green" },
    { text = "blue", value = "blue" },
    { text = "red", value = "red" },
}

type State = {
    ---how many changes the steps have made
    changes: number,
    ---the column set to lay out
    stages: core.Stages,
    ---whether the board keeps the Waiting column
    waiting: boolean,
    ---the stage words whose columns the limit group holds
    limit_stages: { string },
    ---the lanes the board config lists
    wanted_lanes: { string },
    ---whether to warn when the first lane is unlisted
    warn_first_lane: boolean,
    ---prints one warning
    warn: (line: string, detail: string?, reason: Reason?) -> (),
    ---the board's columns in board order
    columns: { core.LayoutColumn },
    ---the board's palette
    colors: { core.LayoutColor },
    ---every card on the board
    cards: { { id: string, name: string, color_id: string? } },
    ---whether the board has the checks field
    has_checks: boolean,
    ---the names of the board's lanes in board order
    lanes: { string },
    ---the card fields the board has, by name
    card_fields: { [string]: boolean },
    ---the palette by colour value
    by_value: { [string]: core.LayoutColor },
    ---the id of the colour that was the default before the default step
    old_default: string?,
    ---the board's limit groups
    groups: { core.LimitGroupRow },
}

type Say = (line: string) -> ()

type Holder = {
    ---the limit group that spans the In Progress or Review column
    group: core.LimitGroupRow,
    ---whether the group spans both columns
    both: boolean,
    ---the names of the columns of the group that are not wanted
    others: { string },
    ---the wanted names the group lacks
    added: { string },
}

type Step = (layout: core.Layout, state: State, say: Say) -> (boolean?, string?)

local function quoted(unquoted: string): string
    return '"' .. unquoted .. '"'
end

---Split a trailing size word off a card's name.
---@param name the card's name
---@return the name without `(yellow)`, `(green)`, `(blue)`, `(red)` or `(red, split)`
---@return the standard colour value the word names
function M.split_size(name: string): (string?, string?)
    local found: string? = nil
    local value: string? = nil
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

local function needs_admin(layout: core.Layout, message: string?): boolean
    return core.forbidden(layout:failure(message))
end

local function stop(layout: core.Layout, message: string?): (nil, string?, Reason?)
    if needs_admin(layout, message) then
        return nil, message, M.Reason.NEEDS_ADMIN
    end
    return nil, message, nil
end

local function by_name(columns: { core.LayoutColumn }): { [string]: core.LayoutColumn }
    local found: { [string]: core.LayoutColumn } = {}
    for _, column in ipairs(columns) do
        local key = column.name:lower()
        found[key] = found[key] or column
    end
    return found
end

local NOT_PREVIEWED =
    "The board does not exist yet, so the steps after making it are not previewed."

local NO_WAITING_STAGE =
    "This Pomb has no Waiting stage yet, so the Waiting column has none. Run `dev board init` again after Pomb is updated."

---Find the column that holds the waiting stage, else an unstaged column named Waiting.
---@param columns the board's columns
---@return the column, nil when the board has neither
local function find_waiting(columns: { core.LayoutColumn }): core.LayoutColumn?
    local unstaged: core.LayoutColumn? = nil
    for _, column in ipairs(columns) do
        if column.stage == core.WAITING_STAGE then
            return column
        end
        if column.stage == nil and column.name:lower() == core.DEFAULT_NAMES.waiting:lower() then
            unstaged = unstaged or column
        end
    end
    return unstaged
end

---Make the Waiting column and give it the waiting stage, each only when it is missing.
---
---A Pomb that refuses the stage with a 400 leaves the column as it is and gets one warning.
---@param layout the board to lay out
---@param state the run's state
---@param say prints one line
---@return the Waiting column, nil when the board has none
---@return why the step failed
local function waiting_step(
    layout: core.Layout,
    state: State,
    say: Say
): (core.LayoutColumn?, string?)
    -- Add the column when the board has none and read it back for its id
    local column = find_waiting(state.columns)
    if column == nil then
        local name = core.DEFAULT_NAMES.waiting
        local ok, message = layout:add_column(name, false)
        if not ok then
            return nil, message
        end
        say(`added column {name}`)
        state.changes = state.changes + 1
        local fresh
        fresh, message = layout:read()
        if not fresh then
            return nil, message
        end
        state.columns = fresh.columns
        column = find_waiting(state.columns)
    end
    if column == nil then
        return nil, "The board still has no Waiting column after adding it."
    end

    -- Give the column the waiting stage, and warn once when Pomb refuses it with a 400
    if column.stage ~= core.WAITING_STAGE then
        local ok, message, changed = layout:set_stage(column.id, core.WAITING_STAGE)
        if not ok then
            local failure = layout:failure(message)
            if
                failure
                and failure.reason == core.TransportReason.REFUSED
                and failure.detail
                and failure.detail.status == 400
            then
                state.warn(NO_WAITING_STAGE)
                return column, nil
            end
            return nil, message
        end
        if changed then
            say(`set the {core.WAITING_STAGE} stage on {column.name}`)
            state.changes = state.changes + 1
        end
    end
    return column, nil
end

local function columns_step(layout: core.Layout, state: State, say: Say): (boolean?, string?)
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
    local waiting: core.LayoutColumn? = nil
    if state.waiting then
        local why
        waiting, why = waiting_step(layout, state, say)
        if why then
            return nil, why
        end
        present = by_name(state.columns)
    end
    local want: { core.LayoutColumn } = {}
    local used: { [string]: boolean } = {}
    for _, name in ipairs(standard) do
        local column = present[name:lower()]
        if waiting and name == stages.ready then
            want[#want + 1] = waiting
            used[waiting.id] = true
        end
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
    local order: { string } = {}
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
    return true, nil
end

local function roles_step(layout: core.Layout, state: State, say: Say): (boolean?, string?)
    local ROLES_UNCHANGED = "agent roles unchanged"
    local created, message, missing = layout:add_roles()
    if created == nil then
        if missing == M.Missing.ROLES_UNREADABLE then
            state.warn(M.Warning.ROLES_UNREADABLE, message)
            return true, nil
        end
        if missing == M.Missing.ROLES_GRANT then
            state.warn("The agent roles are left for `dev board init --admin`.")
            return true, nil
        end
        return nil, message
    end
    if created == false then
        return true, nil
    end
    if #created == 0 then
        say(ROLES_UNCHANGED)
        return true, nil
    end
    say("created agent roles " .. table.concat(created, ", "))
    state.changes = state.changes + 1
    return true, nil
end

local function seats_step(layout: core.Layout, state: State, say: Say): (boolean?, string?)
    local added, message, missing = layout:add_seats(M.SEATS)
    if added == nil then
        if missing == M.Missing.SEATS_MANAGE then
            state.warn("The default seats are left for `dev board init --admin`.")
            return true, nil
        end
        return nil, message
    end
    if not added or #added == 0 then
        return true, nil
    end
    say("created default seats " .. table.concat(added, ", "))
    state.changes = state.changes + 1
    return true, nil
end

local function checks_step(layout: core.Layout, state: State, say: Say): (boolean?, string?)
    if state.has_checks then
        return true, nil
    end
    local ok, message = layout:add_checks_field()
    if not ok then
        return nil, message
    end
    say("added the checks field " .. core.field_key(core.CHECKS_FIELD))
    state.changes = state.changes + 1
    return true, nil
end

local function card_fields_step(layout: core.Layout, state: State, say: Say): (boolean?, string?)
    for _, name in ipairs(core.CARD_FIELDS) do
        if not state.card_fields[name] then
            local ok, message = layout:add_card_field(name)
            if not ok then
                return nil, message
            end
            say("added the field " .. core.field_key(name))
            state.changes = state.changes + 1
        end
    end
    return true, nil
end

local function palette_step(layout: core.Layout, state: State, say: Say): (boolean?, string?)
    local by_value: { [string]: core.LayoutColor } = {}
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
        local fields: core.ColorFields = {}
        if color.label ~= swatch.label then
            fields.label = swatch.label
        end
        if color.description ~= swatch.description then
            fields.description = swatch.description
        end
        if fields.label ~= nil or fields.description ~= nil then
            local ok, message = layout:set_color(color.id, fields)
            if not ok then
                return nil, message
            end
            say("named " .. swatch.value .. " " .. quoted(swatch.label))
            state.changes = state.changes + 1
        end
    end
    return true, nil
end

local function default_step(layout: core.Layout, state: State, say: Say): (boolean?, string?)
    local default = state.by_value[DEFAULT_VALUE]
    if not default.is_default then
        local ok, message = layout:set_color(default.id, { is_default = true })
        if not ok then
            return nil, message
        end
        say("made " .. default.value .. " the default colour")
        state.changes = state.changes + 1
    end
    return true, nil
end

local LIMIT_MODE = core.LimitMode.REFUSE
local LEFT_LIMIT_MODE =
    "Left the limit mode as it is. This token may not set it. A lead sets it with `dev board limits --mode refuse`."

local DEFAULT_LIMIT_STAGES = { "progress", "review" }

local function limit_names(state: State): { string }
    local wanted: { [string]: boolean } = {}
    for _, stage in ipairs(state.limit_stages) do
        wanted[stage] = true
    end
    local stages = state.stages
    local columns: { [string]: string } = {
        icebox = stages.icebox,
        backlog = stages.backlog,
        ready = stages.ready,
        progress = stages.progress,
        review = stages.review,
        verify = stages.verify,
        release = stages.release,
        blocked = stages.blocked,
    }
    local names: { string } = {}
    for _, stage in ipairs(core.STAGES) do
        if wanted[stage] then
            names[#names + 1] = columns[stage]
        end
    end
    return names
end

local function join_names(names: { string }): string
    if #names < 2 then
        return names[1] or ""
    end
    return `{table.concat(names, ", ", 1, #names - 1)} and {names[#names]}`
end

local function narrow_group_step(layout: core.Layout, state: State, say: Say): (boolean?, string?)
    -- Index the wanted limit names for a case-blind match
    local stages = state.stages
    local wanted = limit_names(state)
    local wanted_keys: { [string]: boolean } = {}
    for _, name in ipairs(wanted) do
        wanted_keys[name:lower()] = true
    end

    -- Name the columns of each group that holds In Progress or Review
    local names: { [string]: string } = {}
    for _, column in ipairs(state.columns) do
        names[column.id] = column.name
    end
    local holders: { Holder } = {}
    for _, group in ipairs(state.groups) do
        local held: { progress: boolean?, review: boolean? } = {}
        local others: { string } = {}
        local kept: { [string]: boolean } = {}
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
            local added: { string } = {}
            for _, name in ipairs(wanted) do
                if not kept[name:lower()] then
                    added[#added + 1] = name
                end
            end
            holders[#holders + 1] = {
                group = group,
                both = held.progress == true and held.review == true,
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
        return true, nil
    end
    local holder = holders[1]
    if holder == nil or not holder.both or (#holder.others == 0 and #holder.added == 0) then
        return true, nil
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
    return true, nil
end

local function limits_step(layout: core.Layout, state: State, say: Say): (boolean?, string?)
    local groups, message = layout:limit_groups()
    if groups == nil then
        return nil, message
    end
    if groups == false then
        return true, nil
    end
    if #groups > 0 then
        local ok: boolean?
        state.groups = groups
        ok, message = narrow_group_step(layout, state, say)
        if not ok then
            return nil, message
        end
    end
    if #groups == 0 then
        local wanted = limit_names(state)
        local ok: boolean?
        ok, message = layout:add_limit_group(wanted, LIMIT_GROUP_CARDS)
        if not ok then
            return nil, message
        end
        say(`created limit group {join_names(wanted)} at {LIMIT_GROUP_CARDS}`)
        state.changes = state.changes + 1
    end
    local mode: string?
    mode, message = layout:limit_mode()
    if mode == nil then
        return nil, message
    end
    if mode == LIMIT_MODE then
        return true, nil
    end
    local set: boolean?
    set, message = layout:set_limit_mode(LIMIT_MODE)
    if not set then
        if needs_admin(layout, message) then
            state.warn(LEFT_LIMIT_MODE, nil, M.Reason.NEEDS_ADMIN)
            return true, nil
        end
        return nil, message
    end
    say(`set limit mode to {LIMIT_MODE}`)
    state.changes = state.changes + 1
    return true, nil
end

local function enabled_step(layout: core.Layout, state: State, say: Say): (boolean?, string?)
    local LEFT_ENABLED =
        "Left the colours enabled as they are, since this token may not change them."
    local wanted: { [string]: boolean } = {}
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
                        return true, nil
                    end
                    return nil, message
                end
                color.enabled = enable
                say((enable and "enabled " or "disabled ") .. color.value)
                state.changes = state.changes + 1
            end
        end
    end
    return true, nil
end

local function highlights_step(layout: core.Layout, state: State, say: Say): (boolean?, string?)
    local LEFT_HIGHLIGHTS =
        "Left the highlighted labels as they are, since this token may not change them."
    local added, message = layout:add_highlights(M.HIGHLIGHTS)
    if added == nil then
        if needs_admin(layout, message) then
            state.warn(LEFT_HIGHLIGHTS, nil, M.Reason.NEEDS_ADMIN)
            return true, nil
        end
        return nil, message
    end
    for _, label in ipairs(added or {}) do
        say("highlighted " .. label)
        state.changes = state.changes + 1
    end
    return true, nil
end

local function worn_step(_: core.Layout, state: State): (boolean?, string?)
    local off: { [string]: string } = {}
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
                    .. card.id:sub(1, core.MIN_PREFIX)
                    .. " wears the disabled colour "
                    .. value
                    .. " and was left as it is."
            )
        end
    end
    return true, nil
end

local function strip_step(layout: core.Layout, state: State, say: Say): (boolean?, string?)
    local white = state.by_value[DEFAULT_VALUE].id
    for _, card in ipairs(state.cards) do
        local stripped, value = M.split_size(card.name)
        if stripped and stripped == "" then
            state.warn(
                "Kept card "
                    .. card.id:sub(1, core.MIN_PREFIX)
                    .. ", whose name is only a size word."
            )
        elseif stripped then
            local fields: core.CardFields = { name = stripped }
            local plain = card.color_id == nil
                or card.color_id == white
                or card.color_id == state.old_default
            local note = ""
            if plain and value then
                fields.color_id = state.by_value[value].id
                note = " and coloured it " .. value
            end
            local ok, message = layout:set_card(card.id, fields)
            if not ok then
                return nil, message
            end
            say(
                "renamed card "
                    .. card.id:sub(1, core.MIN_PREFIX)
                    .. " to "
                    .. quoted(stripped)
                    .. note
            )
            state.changes = state.changes + 1
        end
    end
    return true, nil
end

local function turn_step(layout: core.Layout, state: State, say: Say): (boolean?, string?)
    local card, message, existed = layout:add(core.TURN_NAME, state.stages.icebox, {
        once = true,
        description = core.TURN_DESCRIPTION,
    })
    if not card then
        return nil, message
    end
    if not existed then
        say("created the " .. quoted(core.TURN_NAME) .. " card")
        state.changes = state.changes + 1
    end
    return true, nil
end

local function lanes_step(layout: core.Layout, state: State, say: Say): (boolean?, string?)
    -- Index the lanes the board has and the lanes the config lists
    local have: { [string]: boolean } = {}
    for _, lane in ipairs(state.lanes) do
        have[lane:lower()] = true
    end
    local listed: { [string]: boolean } = {}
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
    return true, nil
end

export type RunOpts = {
    ---the column set to lay out, the standard names when nil
    stages: core.Stages?,
    ---whether to lay out the Waiting column, false when nil
    waiting: boolean?,
    ---the stage words whose columns the limit group holds, progress and review when nil
    limit_stages: { string }?,
    ---the lanes the board config lists, an empty list when nil
    lanes: { string }?,
    ---whether to warn when the first lane is unlisted, false when nil
    warn_first_lane: boolean?,
    ---whether the layout writes nothing, which ends the run after it says a missing board is made
    dry: boolean?,
    ---prints one warning, where `line` is a `Warning` with its `detail`, or a sentence, and
    ---`reason` is set when the token may not change the board; standard error when nil
    warn: ((line: string, detail: string?, reason: Reason?) -> ())?,
}

---Bring a board to the standard, saying each change as it is made.
---
---Missing lanes are made in list order, at the end of the lane order.
---@param layout the board to lay out
---@param name the board's name
---@param say prints one line
---@param opts what to lay out and how, the defaults when nil
---@return how many changes were made, also when a step was left for `--admin`
---@return why it stopped, with the changes made so far already said
---@return `NEEDS_ADMIN` when the token may not change the board, with the changes of the steps that ran when a step was left
function M.run(
    layout: core.Layout,
    name: string,
    say: Say,
    opts: RunOpts?
): (number?, string?, Reason?)
    local given: RunOpts = opts or {}
    local found, message = layout:find()
    if found == nil then
        return stop(layout, message)
    end
    local changes = 0
    if not found and given.dry then
        say(`created board {name}`)
        local warn = given.warn or command.note
        warn(NOT_PREVIEWED)
        return 1, nil, nil
    end
    if not found then
        local ok: boolean?
        local template: string?
        ok, template = layout:create()
        if not ok then
            return stop(layout, template)
        end
        say(
            "created board "
                .. name
                .. (
                    if template
                        then " from the " .. template .. " template"
                        else " with no template"
                )
        )
        changes = 1
    end
    local layout_state: core.LayoutState?
    layout_state, message = layout:read()
    if not layout_state then
        return stop(layout, message)
    end
    local state: State = {
        changes = changes,
        stages = given.stages or core.stages(),
        waiting = given.waiting or false,
        limit_stages = given.limit_stages or DEFAULT_LIMIT_STAGES,
        wanted_lanes = given.lanes or {},
        warn_first_lane = given.warn_first_lane or false,
        warn = given.warn or command.note,
        columns = layout_state.columns,
        colors = layout_state.colors,
        cards = layout_state.cards,
        has_checks = layout_state.has_checks,
        lanes = layout_state.lanes or {},
        card_fields = layout_state.card_fields,
        by_value = {},
        old_default = nil,
        groups = {},
    }
    local skipped = false
    local steps: { { name: string, run: Step } } = {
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
    }
    for _, step in ipairs(steps) do
        local ok: boolean?
        ok, message = step.run(layout, state, say)
        if not ok then
            if not needs_admin(layout, message) then
                return stop(layout, message)
            end
            state.warn(
                `The {step.name} step is left for \`dev board init --admin\`. `
                    .. text.sentence(message or "")
            )
            skipped = true
        end
    end
    if skipped then
        return state.changes, nil, M.Reason.NEEDS_ADMIN
    end
    return state.changes, nil, nil
end

return M

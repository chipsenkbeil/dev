--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local board = require("@dev/board")
local os = require("@dev/os")
local fs = require("@dev/fs")
local initboard = require("@dev/board/initboard")
local pomb = require("@dev/board/pomb")
local support = require("./support")

local TOKEN = "pomb_SECRETtoken0123456789"
local DEVICE_CODE = "DEVCODE-secret-9876"
local ADMIN_TOKEN = "pomb_ADMINtoken0123456789"
local READY_COLUMN = support.column_id(support.COLUMN_NAME.READY)
local STANDARD = {
    support.COLUMN_NAME.ICEBOX,
    support.COLUMN_NAME.BACKLOG,
    support.COLUMN_NAME.READY,
    support.COLUMN_NAME.PROGRESS,
    support.COLUMN_NAME.REVIEW,
    support.COLUMN_NAME.VERIFY,
    support.COLUMN_NAME.RELEASE,
    support.COLUMN_NAME.BLOCKED,
    support.COLUMN_NAME.DONE,
}

local WAITING = board.DEFAULT_NAMES.waiting
local WAITING_STAGE = board.WAITING_STAGE
local STAGE_LINE = "set the " .. WAITING_STAGE .. " stage on " .. WAITING
local THREE_STAGES = { "progress", "review", "verify" }
local UNCHANGED_LINE = "agent roles unchanged"
local FOLLOWS_STANDARD = "Board demo already follows the standard. Nothing changed."
local WROTE_CONFIG = "wrote [board] to .dev/config.toml"
local STANDARD_OUT = table.concat({ UNCHANGED_LINE, FOLLOWS_STANDARD, "" }, "\n")
local WROTE_CONFIG_OUT = table.concat({ UNCHANGED_LINE, WROTE_CONFIG, FOLLOWS_STANDARD, "" }, "\n")

local function turn_row(column)
    return support.pomb_export_task({
        id = "22222222-bbbb",
        name = board.TURN_NAME,
        column_id = support.column_id(column),
    })
end
local LANES_DIE =
    "The `lanes` setting of `[board]` must be a list of lane names in `.dev/config.toml`."

local function copy(value)
    if type(value) ~= "table" then
        return value
    end
    local out = {}
    for key, inner in pairs(value) do
        out[key] = copy(inner)
    end
    return out
end

local function stock_palette()
    local colors = {}
    for index, value in ipairs({ "yellow", "green", "blue", "red", "orange", "white" }) do
        colors[index] = {
            id = value .. "-id",
            value = value,
            label = value:sub(1, 1):upper() .. value:sub(2),
            description = "",
            is_default = value == "yellow",
            enabled = true,
        }
    end
    return colors
end

local function template_columns()
    local columns = {}
    for index, name in ipairs({
        support.COLUMN_NAME.BACKLOG,
        support.COLUMN_NAME.READY,
        support.COLUMN_NAME.PROGRESS,
        support.COLUMN_NAME.IN_REVIEW,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.DONE,
    }) do
        columns[index] = {
            id = support.column_id(name),
            name = name,
            is_done = name == support.COLUMN_NAME.DONE,
            is_blocked = name == support.COLUMN_NAME.BLOCKED,
        }
    end
    return columns
end

local function every_card_field()
    local fields = {}
    for _, name in ipairs(board.CARD_FIELDS) do
        fields[name] = true
    end
    return fields
end

local function fake_layout(opts)
    opts = opts or {}
    local state = {
        exists = opts.exists ~= false,
        columns = opts.columns or {},
        colors = opts.colors or stock_palette(),
        cards = opts.cards or {},
        has_checks = opts.has_checks ~= false,
        card_fields = opts.card_fields or every_card_field(),
        roles = opts.roles == nil and {} or opts.roles,
        groups = opts.groups or {},
        mode = opts.mode or "refuse",
        seats = opts.seats or {},
        highlights = copy(opts.highlights or initboard.HIGHLIGHTS),
        writes = {},
    }
    local layout = { state = state }
    function layout:failure(message)
        return support.failure_of(message)
    end
    function layout:add_highlights(wanted)
        local held = {}
        for _, highlight in ipairs(state.highlights) do
            held[highlight.label] = true
        end
        local added = {}
        for _, highlight in ipairs(wanted) do
            if not held[highlight.label] then
                state.highlights[#state.highlights + 1] = copy(highlight)
                added[#added + 1] = highlight.label
            end
        end
        if #added > 0 then
            state.writes[#state.writes + 1] = { "put_highlights" }
        end
        return added
    end
    local function write(...)
        state.writes[#state.writes + 1] = { ... }
    end
    function layout:find()
        return state.exists
    end
    function layout:create()
        write("create")
        state.exists = true
        state.columns = template_columns()
        return true, "agent project"
    end
    function layout:read()
        local columns = copy(state.columns)
        for _, column in ipairs(columns) do
            if column.is_blocked == nil and not opts.without_blocked then
                column.is_blocked = false
            end
            if column.outcomes_locked == nil then
                column.outcomes_locked = false
            end
        end
        return copy({
            columns = columns,
            colors = state.colors,
            cards = state.cards,
            has_checks = state.has_checks,
            card_fields = state.card_fields,
            lanes = opts.lanes,
        })
    end
    function layout:add_seats(names)
        local added = {}
        for _, name in ipairs(names) do
            if not state.seats[name] then
                state.seats[name] = true
                added[#added + 1] = name
            end
        end
        return added
    end
    function layout:add_roles()
        if state.roles == false then
            return false
        end
        local created = {}
        if #state.roles == 0 then
            state.roles = copy(pomb.STANDARD_ROLE_KEYS)
            created = copy(pomb.STANDARD_ROLE_KEYS)
        end
        return created
    end
    function layout:add_checks_field()
        write("add_checks_field")
        state.has_checks = true
        return true
    end
    function layout:add_card_field(name)
        write("add_card_field", name)
        state.card_fields[name] = true
        return true
    end
    function layout:add_column(name, is_done)
        write("add_column", name, is_done)
        state.columns[#state.columns + 1] =
            { id = "col-" .. name, name = name, is_done = is_done, is_blocked = false }
        return true
    end
    function layout:rename_column(id, name)
        write("rename_column", id, name)
        for _, column in ipairs(state.columns) do
            if column.id == id then
                column.name = name
            end
        end
        return true
    end
    function layout:move_column(id, position)
        write("move_column", id, position)
        for at, column in ipairs(state.columns) do
            if column.id == id then
                table.insert(state.columns, position + 1, table.remove(state.columns, at))
                break
            end
        end
        return true
    end
    function layout:mark_done(id)
        write("mark_done", id)
        for _, column in ipairs(state.columns) do
            if column.id == id then
                column.is_done = true
            end
        end
        return true
    end
    function layout:mark_blocked(id)
        write("mark_blocked", id)
        for _, column in ipairs(state.columns) do
            if column.id == id then
                column.is_blocked = true
            end
        end
        return true, nil, true
    end
    function layout:set_stage(id, stage)
        write("set_stage", id, stage)
        for _, column in ipairs(state.columns) do
            if column.id == id then
                column.stage = stage
            end
        end
        return true, nil, true
    end
    function layout:lock_outcomes(id)
        write("lock_outcomes", id)
        for _, column in ipairs(state.columns) do
            if column.id == id then
                column.outcomes_locked = true
            end
        end
        return true, nil, true
    end
    function layout:set_color(id, fields)
        write("set_color", id)
        for _, color in ipairs(state.colors) do
            if fields.is_default then
                color.is_default = color.id == id
            end
            if color.id == id and fields.enabled ~= nil then
                color.enabled = fields.enabled
            end
            if color.id == id then
                color.label = fields.label or color.label
                color.description = fields.description or color.description
            end
        end
        return true
    end
    function layout:limit_groups()
        return copy(state.groups)
    end
    function layout:limit_mode()
        return state.mode
    end
    function layout:set_limit_mode(mode)
        write("set_limit_mode", mode)
        state.mode = mode
        return true
    end
    function layout:add_limit_group(names, limit)
        write("add_limit_group", table.concat(names, ","), limit)
        state.groups[#state.groups + 1] = { column_names = names, limit = limit }
        return true
    end
    function layout:narrow_limit_group(id, names, limit)
        write("narrow_limit_group", id, table.concat(names, ","), limit)
        for _, group in ipairs(state.groups) do
            if group.id == id then
                group.column_ids = {}
                for _, name in ipairs(names) do
                    group.column_ids[#group.column_ids + 1] = support.column_id(name)
                end
                return true
            end
        end
        return nil, "The board has no limit group " .. id .. "."
    end
    function layout:add(name, column, add_opts)
        for _, card in ipairs(state.cards) do
            if add_opts and add_opts.once and card.name == name then
                return card, nil, true
            end
        end
        write("add", name)
        local card = {
            id = "card-" .. #state.cards,
            name = name,
            column = column,
            description = add_opts and add_opts.description,
        }
        state.cards[#state.cards + 1] = card
        return card
    end
    function layout:set_card(id, fields)
        write("set_card", id)
        for _, card in ipairs(state.cards) do
            if card.id == id then
                card.name = fields.name or card.name
                card.color_id = fields.color_id or card.color_id
            end
        end
        return true
    end
    return layout
end

local function names(columns)
    local out = {}
    for index, column in ipairs(columns) do
        out[index] = column.name
    end
    return out
end

local function run(layout, limit_stages, waiting)
    local lines, warnings, warned = {}, {}, {}
    local changes, message, reason = initboard.run(layout, "demo", function(line: string)
        if line ~= UNCHANGED_LINE then
            lines[#lines + 1] = line
        end
    end, {
        limit_stages = limit_stages,
        waiting = waiting,
        warn = function(line: string, _: string?, warning_reason: initboard.Reason?)
            warnings[#warnings + 1] = line
            warned[#warned + 1] = warning_reason
        end,
    })
    return changes, message, lines, warnings, reason, warned
end

local function color(layout, value)
    for _, candidate in ipairs(layout.state.colors) do
        if candidate.value == value then
            return candidate
        end
    end
end

test("a fresh board has one landing turn card after init", function()
    -- Run init on a missing board and check the report names the turn card
    local layout = fake_layout({ exists = false })
    local _, message, lines = run(layout)
    eq(message, nil)
    local said = 'created the "' .. board.TURN_NAME .. '" card'
    ok(table.concat(lines, "\n"):find(said, 1, true))

    -- Count the turn cards in the layout and check where the first one sits
    local function count()
        local found = 0
        for _, card in ipairs(layout.state.cards) do
            found = found + (card.name == board.TURN_NAME and 1 or 0)
        end
        return found
    end
    eq(count(), 1)
    eq(layout.state.cards[1].column, support.COLUMN_NAME.ICEBOX)
    eq(layout.state.cards[1].description, board.TURN_DESCRIPTION)

    -- Run init again and expect still one turn card
    run(layout)
    eq(count(), 1)
end)

test("a missing board ends in the standard state", function()
    -- Run init on a board that does not exist yet
    local layout = fake_layout({ exists = false })
    local changes, message, lines = run(layout)
    eq(message, nil)

    -- Check the board ends with the standard columns
    eq(names(layout.state.columns), STANDARD)
    eq(layout.state.columns[9].is_done, true)

    -- Check each colour carries its size label and white is the default
    eq(color(layout, "yellow").label, "1 Pomodoro")
    eq(color(layout, "green").label, "2 Pomodori")
    eq(color(layout, "blue").label, "3 Pomodori")
    eq(color(layout, "red").label, ">3 Pomodori")
    eq(color(layout, "white").label, "Unsized")
    eq(color(layout, "white").is_default, true)
    eq(color(layout, "yellow").is_default, false)

    -- Check the report opens with the creation and counts every line
    eq(lines[1], "created board demo from the agent project template")
    eq(changes, #lines)
end)

test("a board without the checks field gains it once and keeps it", function()
    -- Run init on a board that lacks the checks field
    local layout = fake_layout({ has_checks = false, columns = template_columns() })
    local changes, message, lines
    support.with_user_config("", function()
        changes, message, lines = run(layout)
    end)
    eq(message, nil)
    ok(changes >= 1)

    -- Check the report names the field once
    local said = 0
    for _, line in ipairs(lines) do
        said = said + (line == "added the checks field dev.checks" and 1 or 0)
    end
    eq(said, 1)

    -- Check the field was written once
    local added = 0
    for _, write in ipairs(layout.state.writes) do
        added = added + (write[1] == "add_checks_field" and 1 or 0)
    end
    eq(added, 1)

    -- Run again and check no second write follows
    run(layout)
    added = 0
    for _, write in ipairs(layout.state.writes) do
        added = added + (write[1] == "add_checks_field" and 1 or 0)
    end
    eq(added, 1)
end)

test("init defines the missing card fields, one change each", function()
    local cases = {
        { held = {}, want = { board.ALLOW_FIELD, board.TESTS_FIELD, board.FILES_FIELD } },
        {
            held = { [board.ALLOW_FIELD] = true, [board.FILES_FIELD] = true },
            want = { board.TESTS_FIELD },
        },
    }
    for _, case in ipairs(cases) do
        -- Run init on a board that holds some of the fields
        local held, want = case.held, case.want
        local layout = fake_layout({ card_fields = held, columns = template_columns() })
        local before, message, lines
        support.with_user_config("", function()
            before, message, lines = run(layout)
        end)
        eq(message, nil)

        -- Check only the missing fields were written
        local added = {}
        for _, write in ipairs(layout.state.writes) do
            if write[1] == "add_card_field" then
                added[#added + 1] = write[2]
            end
        end
        eq(added, want)

        -- Check the report names only the missing fields
        local said = {}
        for _, line in ipairs(lines) do
            if line:find("added the field", 1, true) then
                said[#said + 1] = line:match("added the field dev%.(%S+)")
            end
        end
        eq(said, want)
        ok(before >= #want)
    end
end)

test("init leaves a board with every card field alone", function()
    -- Bring a board up to standard and note how many writes that took
    local layout = fake_layout({ columns = template_columns() })
    support.with_user_config("", function()
        run(layout)
    end)
    local writes = #layout.state.writes

    -- Run init again on the board that now holds every field
    local changes, message, lines
    support.with_user_config("", function()
        changes, message, lines = run(layout)
    end)
    eq(message, nil)

    -- Check the second run wrote and said nothing
    eq(#layout.state.writes, writes)
    for _, line in ipairs(lines) do
        eq(line:find("added the field", 1, true), nil)
    end
    eq(changes, 0)
end)

test("a second run changes nothing and says nothing", function()
    -- Create a board and note how many writes that took
    local layout = fake_layout({ exists = false })
    run(layout)
    local writes = #layout.state.writes

    -- Run init again on the finished board
    local changes, message, lines = run(layout)
    eq(message, nil)

    -- Check the second run changed, said and wrote nothing
    eq(changes, 0)
    eq(lines, {})
    eq(#layout.state.writes, writes)
end)

local function column_named(layout, name)
    for _, column in ipairs(layout.state.columns) do
        if column.name == name then
            return column
        end
    end
end

test("init adds the Waiting column left of Ready, staged, and a rerun is silent", function()
    -- Run init with the Waiting column wanted on a board that has none
    local layout = fake_layout({ exists = false })
    local changes, message, lines = run(layout, nil, true)
    eq(message, nil)

    -- Check the column sits between Backlog and Ready and holds the stage
    eq(names(layout.state.columns), {
        support.COLUMN_NAME.ICEBOX,
        support.COLUMN_NAME.BACKLOG,
        WAITING,
        support.COLUMN_NAME.READY,
        support.COLUMN_NAME.PROGRESS,
        support.COLUMN_NAME.REVIEW,
        support.COLUMN_NAME.VERIFY,
        support.COLUMN_NAME.RELEASE,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.DONE,
    })
    eq(column_named(layout, WAITING).stage, WAITING_STAGE)
    ok(table.find(lines, "added column " .. WAITING), table.concat(lines, "\n"))
    ok(table.find(lines, STAGE_LINE), table.concat(lines, "\n"))
    eq(changes, #lines)

    -- Run init again and check it changes, says and writes nothing
    local writes = #layout.state.writes
    changes, message, lines = run(layout, nil, true)
    eq(message, nil)
    eq(changes, 0)
    eq(lines, {})
    eq(#layout.state.writes, writes)
end)

test("init finds a column holding the waiting stage by the stage and adds none", function()
    -- Give a column another name but the waiting stage
    local layout = fake_layout({ exists = false })
    run(layout, nil, true)
    column_named(layout, WAITING).name = "Parked"

    -- Run init and check it adds no column and writes no stage
    local writes = #layout.state.writes
    local changes, message, lines = run(layout, nil, true)
    eq(message, nil)
    eq(changes, 0)
    eq(lines, {})
    eq(#layout.state.writes, writes)
    eq(layout.state.columns[3].name, "Parked")
end)

test("init gives an unstaged column named Waiting the stage instead of adding another", function()
    -- Strip the stage the first run set
    local layout = fake_layout({ exists = false })
    run(layout, nil, true)
    column_named(layout, WAITING).stage = nil

    -- Run init and check the same column gains the stage
    local changes, message, lines = run(layout, nil, true)
    eq(message, nil)
    eq(changes, 1)
    eq(lines, { STAGE_LINE })
    eq(column_named(layout, WAITING).stage, WAITING_STAGE)
    eq(#names(layout.state.columns), 10)
end)

test("init without the Waiting option adds no Waiting column", function()
    local layout = fake_layout({ exists = false })
    run(layout)
    eq(column_named(layout, WAITING), nil)
end)

test("init on a Pomb that refuses the waiting stage warns once and keeps its other work", function()
    -- Answer 400 to the waiting stage and nothing else
    local layout = fake_layout({ exists = false })
    local set_stage = layout.set_stage
    function layout:set_stage(id, stage)
        if stage == WAITING_STAGE then
            return nil, "Board refused: Pomb answered 400. unknown stage"
        end
        return set_stage(self, id, stage)
    end

    -- Run init and check it ends clean with one warning and every other column in place
    local changes, message, _, warnings, reason = run(layout, nil, true)
    eq(message, nil)
    eq(reason, nil)
    ok(changes > 0)
    eq(#warnings, 1)
    ok(warnings[1]:find("no Waiting stage yet", 1, true), warnings[1])
    eq(#names(layout.state.columns), 10)
    eq(column_named(layout, WAITING).stage, nil)
    eq(column_named(layout, support.COLUMN_NAME.READY).stage, "ready")

    -- Run init again and check it adds no second column and warns once more
    local again, again_message, _, again_warnings = run(layout, nil, true)
    eq(again_message, nil)
    eq(again, 0)
    eq(#again_warnings, 1)
    eq(#names(layout.state.columns), 10)
end)

test("init on a refusal of the waiting stage that is not a 400 stops with the message", function()
    local layout = fake_layout({ exists = false })
    function layout:set_stage(_, stage)
        if stage == WAITING_STAGE then
            return nil, "Board unavailable: Pomb answered 500."
        end
        return true, nil, true
    end
    local changes, message = run(layout, nil, true)
    eq(changes, nil)
    eq(message, "Board unavailable: Pomb answered 500.")
end)

test("a new board leaves the three standard labels highlighted in their colours", function()
    local layout = fake_layout({ exists = false, highlights = {} })
    local _, message, lines = run(layout)
    eq(message, nil)
    eq(lines[#lines - 2], "highlighted needs:human")
    eq(lines[#lines - 1], "highlighted needs:lead")
    eq(lines[#lines], "highlighted needs:planner")
    eq(layout.state.highlights, initboard.HIGHLIGHTS)
end)

test("a board with no highlights gains the three standard ones", function()
    -- Strip every highlight from a finished board
    local layout = fake_layout()
    run(layout)
    layout.state.highlights = {}

    -- Run init and check it reports the three standard ones
    local changes, message, lines = run(layout)
    eq(message, nil)
    eq(changes, 3)
    eq(lines, {
        "highlighted needs:human",
        "highlighted needs:lead",
        "highlighted needs:planner",
    })
    eq(layout.state.highlights, initboard.HIGHLIGHTS)
end)

test("a board with custom highlights keeps them and gains only the missing ones", function()
    -- Give a finished board its own highlights
    local custom = {
        { label = "idea", color = "#112233" },
        { label = board.NEEDS_LEAD, color = "#abcdef" },
    }
    local layout = fake_layout()
    run(layout)
    layout.state.highlights = custom

    -- Run init and check it reports only the missing ones
    local changes, message, lines = run(layout)
    eq(message, nil)
    eq(changes, 2)
    eq(lines, { "highlighted needs:human", "highlighted needs:planner" })

    -- Check the custom highlights stay and the missing ones follow
    eq(layout.state.highlights, {
        { label = "idea", color = "#112233" },
        { label = board.NEEDS_LEAD, color = "#abcdef" },
        initboard.HIGHLIGHTS[1],
        initboard.HIGHLIGHTS[3],
    })
end)

test("a second run highlights nothing and writes nothing", function()
    -- Bring a board without highlights up to standard
    local layout = fake_layout({ highlights = {} })
    run(layout)
    local writes = #layout.state.writes

    -- Run init again on the finished board
    local changes, message, lines = run(layout)
    eq(message, nil)

    -- Check the second run changed, said and wrote nothing
    eq(changes, 0)
    eq(lines, {})
    eq(#layout.state.writes, writes)
end)

test("a token that may not change the highlights leaves them and carries on", function()
    -- Make the highlight write answer with a refusal
    local layout = fake_layout()
    run(layout)
    function layout:add_highlights()
        return nil, "pomb answered 403 permission_denied"
    end

    -- Run init and check it carries on without a change
    local changes, message, lines, warnings, _, warned = run(layout)
    eq(message, nil)
    eq(changes, 0)
    eq(lines, {})

    -- Check the warning says the token may not change them
    eq(warnings, {
        "Left the highlighted labels as they are, since this token may not change them.",
    })
    eq(warned, { initboard.Reason.NEEDS_ADMIN })
end)

test("a failed highlight write that is not a refusal ends the run", function()
    local layout = fake_layout({ highlights = {} })
    function layout:add_highlights()
        return nil, "pomb answered 500"
    end
    local changes, message = run(layout)
    eq(changes, nil)
    eq(message, "pomb answered 500")
end)

test("an old board keeps its cards and gains what is missing", function()
    -- Run init on a board with three columns out of order
    local layout = fake_layout({
        columns = {
            { id = "col-Done", name = support.COLUMN_NAME.DONE, is_done = true },
            { id = "col-Ready", name = support.Column.READY, is_done = false },
            { id = "col-Backlog", name = support.COLUMN_NAME.BACKLOG, is_done = false },
        },
    })
    local changes, message = run(layout)
    eq(message, nil)

    -- Check the missing columns join in the standard order
    eq(names(layout.state.columns), {
        support.COLUMN_NAME.ICEBOX,
        support.COLUMN_NAME.BACKLOG,
        support.Column.READY,
        support.COLUMN_NAME.PROGRESS,
        support.COLUMN_NAME.REVIEW,
        support.COLUMN_NAME.VERIFY,
        support.COLUMN_NAME.RELEASE,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.DONE,
    })
    ok(changes > 0)

    -- Run init again and check it changes nothing
    local again = run(layout)
    eq(again, 0)
end)

test("a legacy review column is renamed to Review with its id and cards kept", function()
    -- Run init on a board that still has the legacy review column
    local layout = fake_layout({ columns = template_columns() })
    local _, message, lines = run(layout)
    eq(message, nil)

    -- Check the column keeps its id and takes the new name
    eq(names(layout.state.columns), STANDARD)
    local review = layout.state.columns[5]
    eq(review.id, "col-" .. support.COLUMN_NAME.IN_REVIEW)
    eq(lines[1], "renamed column " .. support.COLUMN_NAME.IN_REVIEW .. " to Review")

    -- Check the rename was written once
    local renames = 0
    for _, write in ipairs(layout.state.writes) do
        renames = renames + (write[1] == "rename_column" and 1 or 0)
    end
    eq(renames, 1)

    -- Run again and check nothing more happens
    local again, _, said = run(layout)
    eq(again, 0)
    eq(said, {})
end)

test("a board with both a legacy review column and Review renames nothing", function()
    local columns = template_columns()
    columns[#columns + 1] =
        { id = "col-Review", name = support.COLUMN_NAME.REVIEW, is_done = false }
    local layout = fake_layout({ columns = columns })
    run(layout)
    for _, write in ipairs(layout.state.writes) do
        ok(write[1] ~= "rename_column")
    end
end)

test("a column init does not recognise is reported and kept where it was named", function()
    -- Run init on a board with a column outside the standard
    local columns = template_columns()
    table.insert(columns, 3, { id = "col-odd", name = "Someday", is_done = false })
    local layout = fake_layout({ columns = columns })
    local _, message, lines, warnings = run(layout)
    eq(message, nil)

    -- Check the column is warned about, kept and left unrenamed
    eq(warnings, { 'Kept column "Someday", which is not part of the standard board.' })
    for _, line in ipairs(lines) do
        eq(line:find("Kept column", 1, true), nil, line)
    end
    eq(layout.state.columns[#layout.state.columns].name, "Someday")
    eq(layout.state.columns[#layout.state.columns].id, "col-odd")
    for _, write in ipairs(layout.state.writes) do
        ok(write[1] ~= "rename")
    end

    -- Run again and check the warning repeats with no report lines
    local _, _, second, second_warnings = run(layout)
    eq(second, {})
    eq(#second_warnings, 1)
    ok(second_warnings[1]:find("Kept column", 1, true))
    eq(#layout.state.writes > 0, true)
end)

test("a Done column that does not count as done is marked", function()
    local columns = template_columns()
    columns[6].is_done = false
    local layout = fake_layout({ columns = columns })
    local _, _, lines = run(layout)
    eq(layout.state.columns[9].is_done, true)
    ok(table.concat(lines, "\n"):find("marked Done", 1, true), lines[1])
end)

test("size words come off names and set the colour of a card still at the default", function()
    -- Run init on cards that carry size words in their names
    local layout = fake_layout({
        columns = template_columns(),
        cards = {
            { id = "aaaaaaaa-1", name = "Plain card", color_id = "yellow-id" },
            { id = "bbbbbbbb-1", name = "Make it (blue)", color_id = "yellow-id" },
            { id = "cccccccc-1", name = "Big thing (red, split)", color_id = nil },
            { id = "dddddddd-1", name = "Chosen (yellow)", color_id = "green-id" },
            { id = "eeeeeeee-1", name = "Small (green)", color_id = "white-id" },
            { id = "ffffffff-1", name = "(blue)", color_id = nil },
        },
    })
    local _, message, lines, warnings = run(layout)
    eq(message, nil)

    -- Check each card lost its size word and took the colour only at the default
    local cards = layout.state.cards
    eq(cards[1].name, "Plain card")
    eq(cards[2].name, "Make it")
    eq(cards[2].color_id, "blue-id")
    eq(cards[3].name, "Big thing")
    eq(cards[3].color_id, "red-id")
    eq(cards[4].name, "Chosen")
    eq(cards[4].color_id, "green-id")
    eq(cards[5].name, "Small")
    eq(cards[5].color_id, "green-id")
    eq(cards[6].name, "(blue)")

    -- Check the report names each rename and warns about the card it kept
    local joined = table.concat(lines, "\n")
    ok(joined:find('renamed card bbbbbbbb to "Make it" and coloured it blue', 1, true), joined)
    ok(
        joined:find('renamed card dddddddd to "Chosen"\n', 1, true)
            or joined:find('renamed card dddddddd to "Chosen"$'),
        joined
    )
    eq(joined:find("Kept card", 1, true), nil, joined)
    ok(table.concat(warnings, "\n"):find("Kept card ffffffff", 1, true), warnings[1])

    -- Run again and check nothing more changes
    local again = run(layout)
    eq(again, 0)
end)

test("split_size takes the five trailing size words and nothing else", function()
    eq({ initboard.split_size("A (yellow)") }, { "A", "yellow" })
    eq({ initboard.split_size("A (green)") }, { "A", "green" })
    eq({ initboard.split_size("A b (blue)") }, { "A b", "blue" })
    eq({ initboard.split_size("A (red)") }, { "A", "red" })
    eq({ initboard.split_size("A (red, split)") }, { "A", "red" })
    eq({ initboard.split_size("A (red) (blue)") }, { "A", "blue" })
    eq(initboard.split_size("A (blue) later"), nil)
    eq(initboard.split_size("A (purple)"), nil)
    eq(initboard.split_size("A blue"), nil)
end)

test("run returns the needs-admin reason on a 403", function()
    -- Make the colour write answer with a scope refusal
    local layout = fake_layout({ columns = template_columns() })
    function layout:set_color()
        return nil, "Board refused: Pomb answered 403: insufficient_scope."
    end

    -- Run init and collect what it reports
    local lines = {}
    local changes, message, reason = initboard.run(layout, "demo", function(line: string)
        if line ~= UNCHANGED_LINE then
            lines[#lines + 1] = line
        end
    end, { warn = function() end })

    -- Check the run finishes with the needs-admin reason and the changes that ran
    eq(message, nil)
    ok(changes > 0)
    eq(reason, initboard.Reason.NEEDS_ADMIN)
    eq(lines[2], "added column Icebox")
end)

test("run names no reason for a failure that is not a refusal", function()
    -- Make the colour write answer with a server error
    local layout = fake_layout({ columns = template_columns() })
    function layout:set_color()
        return nil, "Pomb answered 500."
    end

    -- Run init and let the warnings go unheard
    local changes, message, reason = initboard.run(layout, "demo", function() end, {
        warn = function() end,
    })

    -- Check the run ends with the error and names no reason
    eq(changes, nil)
    eq(message, "Pomb answered 500.")
    eq(reason, nil)
end)

local PERMISSIONS = '[{"name":"cards.read","presets":["read","work","lead","admin"]},'
    .. '{"name":"boards.write","presets":["lead","admin"]},'
    .. '{"name":"templates.write","presets":["admin"]}]'
local BOARDS = '[{"id":"board-1","name":"demo","archived":false}]'
local DETAIL = '{"id":"board-1","name":"demo","swimlanes":[],"columns":['
local GROUPS = '"limit_groups":[{"id":"g1",'
    .. '"column_ids":["col-InProgress","col-Review"],'
    .. '"limit":4,"limit_unit":"count","count":0}]'
local STAGE_OF = {
    [WAITING] = WAITING_STAGE,
    [support.COLUMN_NAME.READY] = "ready",
    [support.COLUMN_NAME.PROGRESS] = "in_progress",
    [support.COLUMN_NAME.IN_REVIEW] = "review",
    [support.COLUMN_NAME.REVIEW] = "review",
    [support.COLUMN_NAME.VERIFY] = "verify",
    [support.COLUMN_NAME.RELEASE] = "release",
}
local function column_json(name)
    local stage = STAGE_OF[name]
    return string.format(
        '{"id":"col-%s","name":"%s","wip_limit":null,"is_done":%s,"is_blocked":%s,"stage":%s,'
            .. '"outcomes_locked":%s}',
        name:gsub(" ", ""),
        name,
        name == support.COLUMN_NAME.DONE and "true" or "false",
        name == support.COLUMN_NAME.BLOCKED and "true" or "false",
        stage and '"' .. stage .. '"' or "null",
        stage and "true" or "false"
    )
end
local function detail(mode)
    local parts = {}
    for _, name in ipairs(STANDARD) do
        if name == support.COLUMN_NAME.READY then
            parts[#parts + 1] = column_json(WAITING)
        end
        parts[#parts + 1] = column_json(name)
    end
    return DETAIL
        .. table.concat(parts, ",")
        .. "],"
        .. GROUPS
        .. (mode == "unset" and "" or ',"limit_mode":"' .. (mode or "refuse") .. '"')
        .. "}"
end

local function colors_json()
    local labels = {
        yellow = "1 Pomodoro",
        green = "2 Pomodori",
        blue = "3 Pomodori",
        red = ">3 Pomodori",
        white = "Unsized",
    }
    local descriptions = {}
    for _, swatch in ipairs(initboard.PALETTE) do
        descriptions[swatch.value] = swatch.description
    end
    local parts = {}
    for _, value in ipairs({ "yellow", "green", "blue", "red", "white" }) do
        parts[#parts + 1] = string.format(
            '{"id":"%s-id","value":"%s","label":"%s","description":"%s",'
                .. '"is_default":%s,"enabled":true}',
            value,
            value,
            labels[value],
            descriptions[value],
            value == "white" and "true" or "false"
        )
    end
    return "[" .. table.concat(parts, ",") .. "]"
end

local STANDARD_LABELS = '{"highlights":[{"label":"needs:human","color":"#b8461f"},'
    .. '{"label":"needs:lead","color":"#2f6fab"},{"label":"needs:planner","color":"#7a5ab0"}],'
    .. '"show_all":false,"added":[]}'

local CHECKS_ONLY = '[{"id":"f1","key":"runner.checks","label":"Checks","kind":"table",'
    .. '"options":[],"columns":[],"required":true}]'
local FIELDS = '[{"id":"f1","key":"runner.checks","label":"Checks","kind":"table",'
    .. '"options":[],"columns":[],"required":true},'
    .. '{"id":"f2","key":"runner.allow","label":"Allow","kind":"multiselect",'
    .. '"options":["test-edits","ci-edits"],"columns":[],"required":false},'
    .. '{"id":"f3","key":"runner.tests","label":"Tests","kind":"multiline",'
    .. '"options":[],"columns":[],"required":false},'
    .. '{"id":"f4","key":"runner.files","label":"Files","kind":"multiline",'
    .. '"options":[],"columns":[],"required":false}]'

local EXPORT = '{"tasks":['
    .. support.pomb_export_task({
        id = "11111111-aaaa",
        name = "Keep",
        column_id = READY_COLUMN,
        color_id = "blue-id",
    })
    .. ","
    .. turn_row(support.COLUMN_NAME.ICEBOX)
    .. "]}"

local DEVICE_BODY = '{"device_code":"'
    .. DEVICE_CODE
    .. '","user_code":"ABCD-EFGH","verification_url":"https://pomb.example/device",'
    .. '"expires_in_seconds":600,"interval_seconds":1}'

local SERVERS = {}
local URLS = {}

---Split the `STATUS|BODY` line a fixture file holds.
local function status_line(text)
    local status, body = text:match("^(%d+)|(.*)$")
    return tonumber(status) or 200, ((body or text):gsub("\n+$", ""))
end

---The routes of the old curl stub for the files in `root`, with `created` once a board was made
---and `poll` the line of the sign-in script the next poll answers.
local function routes_for(root, created, poll, stages)
    local function control(name)
        return fs.read(root .. "/" .. name)
    end
    local function failing(name, status, body)
        local failure = control(name)
        if failure then
            return status_line(failure)
        end
        return status, body
    end
    local routes = {}
    local lines = {}
    for line in (control("script") or ""):gmatch("[^\n]+") do
        lines[#lines + 1] = line
    end
    local poll_status, poll_body = status_line(lines[math.min(poll, #lines)] or "200|{}")
    local poll_route = {
        method = "POST",
        path = "/api/v1/auth/device/token",
        status = poll_status,
        body = poll_body,
    }
    if stages and poll < #lines then
        poll_route.copy = stages[poll + 1] .. ">" .. stages.dest
    end
    routes[#routes + 1] =
        { path = "/api/v1/auth/device", body = control("device.json") or DEVICE_BODY }
    routes[#routes + 1] = poll_route
    routes[#routes + 1] = { path = "/api/v1/auth/whoami", body = control("whoami.json") }
    routes[#routes + 1] = { path = "/api/v1/auth/permissions", body = control("permissions.json") }
    routes[#routes + 1] = { path = "/api/templates", body = control("templates.json") }
    local boards = control("boards.json")
    if created then
        boards = '[{"id":"board-1","name":"demo","archived":false}]'
    end
    local create = { method = "POST", path = "/api/boards", body = '{"id":"board-1"}' }
    if stages and not created then
        create.copy = stages.created .. ">" .. stages.dest
    end
    routes[#routes + 1] = create
    routes[#routes + 1] = { path = "/api/boards", body = boards }
    routes[#routes + 1] = { path = "/api/boards/board-1", body = control("detail.json") }
    local seats_status, seats_body = failing("seats.fail", 200, control("seats.json"))
    routes[#routes + 1] = {
        method = "PUT",
        path = "/api/boards/board-1/seats",
        status = seats_status,
        body = seats_body,
    }
    routes[#routes + 1] = { path = "/api/boards/board-1/seats", body = control("seats.json") }
    local colors_status, colors_body = failing("colors.fail", 200, control("colors.json"))
    routes[#routes + 1] =
        { path = "/api/boards/board-1/colors", status = colors_status, body = colors_body }
    local labels_status, labels_body = failing("labels.fail", 200, control("labels.json"))
    routes[#routes + 1] = {
        method = "PUT",
        path = "/api/boards/board-1/label-settings",
        status = labels_status,
        body = labels_body,
    }
    routes[#routes + 1] =
        { path = "/api/boards/board-1/label-settings", body = control("labels.json") }
    routes[#routes + 1] = { path = "/api/tasks", body = '{"id":"33333333-cccc"}' }
    routes[#routes + 1] =
        { method = "POST", path = "/api/boards/board-1/fields", body = '{"id":"field-1"}' }
    routes[#routes + 1] = { path = "/api/boards/board-1/fields", body = control("fields.json") }
    local listed = '{"items":['
        .. table.concat(support.export_lines(control("export.json") or ""), ",")
        .. '],"next_cursor":null}'
    routes[#routes + 1] = { path = "*/tasks?limit=1000&column_id=*", body = listed }
    routes[#routes + 1] = { path = "/api/boards/board-1/tasks?limit=1000", body = listed }
    routes[#routes + 1] =
        { path = "/api/boards/board-1/export-data", body = control("export.json") }
    local list_status, list_body = failing("rolelist.fail", 200, control("rolelist.json"))
    routes[#routes + 1] = { path = "/api/v1/agent-roles", status = list_status, body = list_body }
    local standard_status, standard_body = status_line(control("roles.json") or "200|{}")
    routes[#routes + 1] =
        { path = "/api/v1/agent-roles/standard", status = standard_status, body = standard_body }
    local waiting_status, waiting_body = failing("waiting.fail", 200, '{"ok":true}')
    routes[#routes + 1] = {
        method = "PATCH",
        path = "/api/columns/" .. support.column_id(WAITING),
        status = waiting_status,
        body = waiting_body,
    }
    routes[#routes + 1] = { path = "*", body = '{"ok":true}' }
    return routes
end

---Make the server answer the way the old curl stub answered, from the files in `root`. A board
---creation switches to the routes that list the new board, and each sign-in poll to the routes
---that answer the next line of the script.
local function sync(root)
    local server = SERVERS[root]
    if server.pid == "" then
        return
    end
    local lines = 0
    for _ in (fs.read(root .. "/script") or ""):gmatch("[^\n]+") do
        lines = lines + 1
    end
    local stages = { dest = server:path() }
    stages.created = server:stage("created", routes_for(root, true, math.max(lines, 1)))
    for poll = lines, 2, -1 do
        stages[poll] = server:stage("poll" .. poll, routes_for(root, false, poll, stages))
    end
    server:set(routes_for(root, false, 1, stages))
end
local function executable(path, body)
    assert(fs.write(path, body))
    assert(os.run({ "chmod", "755", path }) == 0, "chmod failed")
end

local function sandbox(opts)
    opts = opts or {}
    local files = {}
    if opts.project ~= false then
        files[".dev/config.toml"] = opts.project
            or table.concat({
                "[board]",
                'backend = "pomb"',
                'name = "demo"',
                "",
            }, "\n")
    end
    local root = support.sandbox(files, {})
    local home = support.tempdir()
    local tmp = support.tempdir()
    local server = support.fake_http({})
    SERVERS[root] = server
    local url = server.url
    if opts.dead then
        server:stop()
    end
    URLS[root] = url
    assert(fs.mkdir(home .. "/.config/dev", { parents = true }))
    assert(fs.write(home .. "/.config/dev/config.toml", opts.user or table.concat({
        "[board.pomb]",
        'url = "' .. url .. '"',
        'field_prefix = "runner"',
        'lead_token = "pass:secrets/lead/token/pomb"',
        "",
    }, "\n")))
    for name, body in pairs({
        ["boards.json"] = BOARDS,
        ["detail.json"] = detail(),
        ["colors.json"] = colors_json(),
        ["labels.json"] = opts.labels or STANDARD_LABELS,
        ["fields.json"] = opts.fields or FIELDS,
        ["roles.json"] = opts.roles or '200|{"created":[],"roles":[]}\n',
        ["rolelist.json"] = opts.rolelist or "{}",
        ["seats.json"] = opts.seats
            or '{"seats":[{"name":"code","role":"reviewer"},{"name":"style","role":"reviewer"},'
                .. '{"name":"test","role":"reviewer"},'
                .. '{"name":"recheck-code","role":"reviewer"},'
                .. '{"name":"recheck-style","role":"reviewer"},'
                .. '{"name":"recheck-test","role":"reviewer"}]}',
        ["export.json"] = EXPORT,
        ["templates.json"] = '[{"id":"tpl-1","name":"agent project","built_in":false}]',
        ["whoami.json"] = '{"kind":"token","name":"x","scope":"admin"}',
        ["permissions.json"] = PERMISSIONS,
        ["script"] = opts.script
            or ("200|" .. '{"token":"' .. ADMIN_TOKEN .. '","name":"n","scopes":["admin"]}\n'),
    }) do
        assert(fs.write(root .. "/" .. name, body))
    end
    executable(
        root .. "/bin/sleep",
        table.concat({
            "#!/bin/sh",
            "exec " .. os.which("sleep") .. " 0.1",
            "",
        }, "\n")
    )
    support.gpg_stub(
        root,
        table.concat({
            'printf "gpg %s\\n" "$*" >>"$ROOT/calls"',
            'echo "' .. TOKEN .. '"',
        }, "\n")
    )
    executable(`{root}/bin/pomb`, "#!/bin/sh\nexit 0\n")
    return root, home, tmp
end

local function dev(root, home, tmp, args, agent)
    sync(root)
    return support.dev(root, args, {
        env = {
            DEV_AGENT = agent or "dotfiles/lead",
            HOME = home,
            ROOT = root,
            TMPDIR = tmp,
            XDG_STATE_HOME = home .. "/state",
            DEV_PASS_LOCK = tmp .. "/pass.lock",
        },
    })
end

local function dev_split(root, home, tmp, args)
    sync(root)
    return support.dev(root, args, {
        split = true,
        env = {
            DEV_AGENT = "dotfiles/lead",
            HOME = home,
            ROOT = root,
            TMPDIR = tmp,
            XDG_STATE_HOME = home .. "/state",
            DEV_PASS_LOCK = tmp .. "/pass.lock",
        },
    })
end

local function read(root, name)
    return fs.read(root .. "/" .. name) or ""
end

---The pass calls, then each request Pomb got as the `-X METHOD --data-raw BODY URL` line the old
---curl stub logged, with the url named as https://pomb.example.
local function calls_of(root)
    local out = read(root, "calls")
    for method, target, body in SERVERS[root]:requests():gmatch("(%u+) (%S+) body=([^\n]*)") do
        out = out
            .. "-X "
            .. method
            .. " "
            .. (body ~= "" and ("--data-raw " .. body .. " ") or "")
            .. "https://pomb.example"
            .. target
            .. "\n"
    end
    return out
end

---The token of the last request as the line the old curl stub read from its config on stdin.
local function stdin_of(root)
    local last
    for token in SERVERS[root]:requests():gmatch("\n  Authorization: Bearer ([^\n]+)") do
        last = token
    end
    return last and ('header = "Authorization: Bearer ' .. last .. '"\n') or ""
end

local function polls_of(root)
    local _, count = SERVERS[root]:requests():gsub("POST /api/v1/auth/device/token ", "")
    return count
end

local function writes(root)
    local count = 0
    for line in calls_of(root):gmatch("[^\n]+") do
        if
            line:find("-X PATCH", 1, true)
            or line:find("-X PUT", 1, true)
            or (
                line:find("-X POST", 1, true)
                and not line:find("/auth/", 1, true)
                and not line:find("/agent-roles/standard", 1, true)
            )
        then
            count = count + 1
        end
    end
    return count
end

test("init on a board already at the standard says so and writes nothing", function()
    -- Run init on a board already at the standard
    local root, home, tmp = sandbox()
    local out, code = dev(root, home, tmp, { "board", "init" })

    -- Check it says so and writes nothing
    eq(code, 0)
    eq(out, STANDARD_OUT)
    eq(writes(root), 0)

    -- Check the lead token came from pass and rode the request
    ok(read(root, "calls"):find("gpg read secrets/lead/token/pomb", 1, true))
    eq(stdin_of(root), 'header = "Authorization: Bearer ' .. TOKEN .. '"\n')
end)

test("init reads a red label holding > back as written and does not rename it", function()
    -- Run init on a board whose red colour already holds the standard label
    local root, home, tmp = sandbox()
    local out, code = dev(root, home, tmp, { "board", "init" })

    -- Check the label held as > is left alone and nothing in the output is escaped
    eq(code, 0)
    eq(calls_of(root):find("colors/red-id", 1, true), nil)
    eq(out:find("named red", 1, true), nil)
    eq(out:find("&gt;", 1, true), nil)
end)

test("init refuses a name that is not a lead", function()
    -- Run init as an implementer
    local root, home, tmp = sandbox()
    local out, code = dev(root, home, tmp, { "board", "init" }, "dotfiles/implementer/abc12345")

    -- Check the run refuses and sends no call
    eq(code, 1)
    ok(out:find("Only the lead initializes a board.", 1, true), out)
    eq(calls_of(root), "")
end)

test("init with a lead_token that is not a reference names lead_token", function()
    -- Set a lead_token with none of the six prefixes
    local root, home, tmp = sandbox({
        user = table.concat({
            "[board.pomb]",
            'url = "https://pomb.example"',
            'lead_token = "op:vault/x"',
            "",
        }, "\n"),
    })
    local out, code = dev(root, home, tmp, { "board", "init" })

    -- Check the sentence names the setting that is wrong and no call went out
    eq(code, 1, out)
    ok(out:find("Set [board.pomb] lead_token in ~/.config/dev/config.toml", 1, true), out)
    eq(calls_of(root), "")
end)

test("init --admin pairs through pending, slow_down and success", function()
    -- Script a sign-in that waits, slows down, waits again and then succeeds
    local root, home, tmp = sandbox({
        script = table.concat({
            '428|{"code":"authorization_pending","message":"wait"}',
            '429|{"code":"slow_down","message":"slower"}',
            '428|{"code":"authorization_pending","message":"wait"}',
            '200|{"token":"' .. ADMIN_TOKEN .. '","name":"n","scopes":["admin"]}',
            "",
        }, "\n"),
    })
    local out, code = dev(root, home, tmp, { "board", "init", "--admin" })

    -- Check the run prints the sign-in prompt and polls four times
    eq(code, 0)
    eq(
        out,
        table.concat({
            "Open https://pomb.example/device to approve the admin sign-in.",
            "The code is ABCD-EFGH.",
            UNCHANGED_LINE,
            FOLLOWS_STANDARD,
            "",
        }, "\n")
    )
    eq(polls_of(root), 4)

    -- Check the requests carry the admin sign-in and the admin token
    local calls = calls_of(root)
    ok(calls:find('"client_name":"dev-board-init@', 1, true), calls)
    ok(calls:find('"scopes":["admin"]', 1, true), calls)
    eq(calls:find("gpg read", 1, true), nil)
    eq(stdin_of(root), 'header = "Authorization: Bearer ' .. ADMIN_TOKEN .. '"\n')
end)

test("the device token never reaches argv, the environment, a file or the output", function()
    -- Run a verbose admin init
    local root, home, tmp = sandbox()
    local out = dev(root, home, tmp, { "-vv", "board", "init", "--admin" })

    -- Check neither secret shows in the output or the logged calls
    eq(out:find(ADMIN_TOKEN, 1, true), nil)
    eq(read(root, "calls"):find(ADMIN_TOKEN, 1, true), nil)
    eq(read(root, "calls"):find(DEVICE_CODE, 1, true), nil)
    ok(SERVERS[root]:requests():find(DEVICE_CODE, 1, true))
    eq(SERVERS[root]:requests():match("body=[^\n]*" .. ADMIN_TOKEN), nil)

    -- Check no file in the temp or state directories holds the token
    eq(fs.list(tmp), {})
    eq(os.capture({ "find", home .. "/state", "-type", "f", "!", "-name", "*.seen" }), "")
    local found = os.capture({ "grep", "-rl", ADMIN_TOKEN, home, tmp })
    eq(found, "")
end)

test("a denied sign-in ends the run with no board call", function()
    -- Script a sign-in that the approver denies
    local root, home, tmp = sandbox({
        script = '403|{"code":"access_denied","message":"no"}\n',
    })
    local out, code = dev(root, home, tmp, { "board", "init", "--admin" })

    -- Check the run says so and leaves the board alone
    eq(code, 1)
    ok(out:find("The sign-in was denied.", 1, true), out)
    eq(calls_of(root):find("/api/boards", 1, true), nil)
    eq(fs.list(tmp), {})
end)

test("an expired or unknown sign-in ends the run", function()
    for _, case in ipairs({
        {
            '410|{"code":"device_code_expired","message":"x"}\n',
            "The sign-in was not approved in time.",
        },
        { '400|{"code":"invalid_grant","message":"x"}\n', "no longer knows" },
        { '409|{"code":"quota_exceeded","message":"x"}\n', "Revoke one" },
        { '200|{"token":"bad\\"token","name":"n"}\n', "not plain text" },
    }) do
        -- Script a sign-in that ends in a refusal
        local root, home, tmp = sandbox({ script = case[1] })
        local out, code = dev(root, home, tmp, { "board", "init", "--admin" })

        -- Check the run ends with the reason
        eq(code, 1)
        ok(out:find(case[2], 1, true), out)
    end
end)

test("sign-in refusal names each reason", function()
    for _, case in ipairs({
        { '403|{"code":"access_denied","message":"x"}\n', "The sign-in was denied.\n" },
        {
            '410|{"code":"device_code_expired","message":"x"}\n',
            "The sign-in was not approved in time.\n",
        },
        { '400|{"code":"invalid_grant","message":"x"}\n', "Pomb no longer knows this sign-in.\n" },
        {
            '409|{"code":"quota_exceeded","message":"x"}\n',
            "The account holds too many tokens. Revoke one and run it again.\n",
        },
        {
            '200|{"token":"bad\\"token","name":"n"}\n',
            "Pomb sent a token that is not plain text.\n",
        },
        { '500|{"message":"boom"}\n', "Pomb answered 500: boom.\n" },
        { '500|{"message":"Server error."}\n', "Pomb answered 500: Server error.\n" },
        { "200|not json\n", "Pomb sent an answer dev cannot read.\n" },
    }) do
        -- Script a sign-in that ends in a refusal
        local root, home, tmp = sandbox({ script = case[1] })
        local out, code = dev(root, home, tmp, { "board", "init", "--admin" })

        -- Check the run ends with the reason and no doubled full stop
        eq(code, 1)
        ok(out:find(case[2], 1, true), out)
        eq(out:find("..", 1, true), nil)
    end
end)

local function refused_sign_in(opts, sentence)
    local root, home, tmp = sandbox(opts)
    local out, code = dev(root, home, tmp, { "board", "init", "--admin" })
    eq(code, 1)
    ok(out:find((sentence:gsub("URL", (URLS[root]:gsub("%%", "%%%%")))), 1, true), out)
    eq(calls_of(root):find("/api/boards", 1, true), nil)
end

test("sign-in refusal names an unreachable Pomb", function()
    refused_sign_in({ dead = true }, "Cannot reach URL/api/v1/auth/device (curl exit 7).\n")
end)

test("sign-in refusal names a sign-in with no code", function()
    -- Make Pomb answer the sign-in with no device code
    local root, home, tmp = sandbox()
    assert(fs.write(root .. "/device.json", "{}"))

    -- Run an admin init
    local out, code = dev(root, home, tmp, { "board", "init", "--admin" })

    -- Check the run names the missing code and leaves the board alone
    eq(code, 1)
    ok(out:find("Pomb sent a sign-in with no code.\n", 1, true), out)
    eq(calls_of(root):find("/api/boards", 1, true), nil)
end)

test("a token the approver lowered is refused", function()
    -- Make the approved token a work-scope one
    local root, home, tmp = sandbox()
    assert(fs.write(root .. "/whoami.json", '{"kind":"token","name":"x","scope":"work"}'))

    -- Run an admin init
    local out, code = dev(root, home, tmp, { "board", "init", "--admin" })

    -- Check the run refuses the token and writes nothing
    eq(code, 1)
    ok(out:find("The approved token has the work scope, init needs admin.", 1, true), out)
    eq(writes(root), 0)
end)

test("init tells a token that may not change the board to use --admin", function()
    -- Make the colour write fail on scope
    local root, home, tmp = sandbox()
    assert(fs.write(root .. "/colors.fail", '403|{"code":"insufficient_scope","message":"no"}\n'))

    -- Run init without the admin sign-in
    local out, code = dev(root, home, tmp, { "board", "init" })

    -- Check the run points at the admin sign-in
    eq(code, 1)
    ok(
        out:find(
            ". This token may not change this board, so run `dev board init --admin`.\n",
            1,
            true
        ),
        out
    )
end)

test("init writes the hint after the warning when the highlights are refused", function()
    -- Make the highlight write fail on scope
    local root, home, tmp = sandbox({ labels = '{"highlights":[],"show_all":false,"added":[]}' })
    assert(fs.write(root .. "/labels.fail", '403|{"code":"insufficient_scope","message":"no"}\n'))

    -- Run init without the admin sign-in
    local out = dev(root, home, tmp, { "board", "init" })

    -- Check the hint follows the warning
    ok(
        out:find(
            "Left the highlighted labels as they are, since this token may not change them."
                .. " This token may not change this board, so run `dev board init --admin`.\n",
            1,
            true
        ),
        out
    )
end)

test("init without a lead token or --admin says what to set", function()
    -- Give the user config no lead token
    local root, home, tmp = sandbox({
        user = table.concat({
            "[board.pomb]",
            'url = "https://pomb.example"',
            "",
        }, "\n"),
    })

    -- Run init and check it says which setting is missing
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 1)
    ok(out:find("`lead_token` setting of `[board.pomb]` is not set", 1, true), out)
    ok(out:find("`file:` or `sops:` reference or run with `--admin`.", 1, true), out)
end)

test("a project with no [board] section needs --name and then gets one", function()
    -- Run init on a project with an empty config and no name
    local root, home, tmp = sandbox({ project = "" })
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 1)
    ok(out:find("Pass `--name N`", 1, true), out)
    eq(read(root, ".dev/config.toml"), "")

    -- Run init again with a name and check the section is written
    out, code = dev(root, home, tmp, { "board", "init", "--name", "demo" })
    eq(code, 0)
    eq(out, WROTE_CONFIG_OUT)
    eq(
        read(root, ".dev/config.toml"),
        table.concat({
            "[board]",
            'backend = "pomb"',
            'name = "demo"',
            "",
        }, "\n")
    )

    -- Check the board status reads the new section
    out, code = dev(root, home, tmp, { "board", "status" })
    eq(
        out,
        table.concat({
            "backend: pomb",
            "board: demo",
            `pomb: {root}/bin/pomb`,
            "The epics in flight could not be read: Set [board.pomb] token in ~/.config/dev/config.toml to a reference that starts with pass:, keychain:, age:, env:, file: or sops:.",
            "",
        }, "\n")
    )
end)

test("a project with no .dev/config.toml takes --name and gets the file", function()
    -- Run init on a project with no config file and no name
    local root, home, tmp = sandbox({ project = false })
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 1)
    ok(out:find("Pass `--name N`", 1, true), out)

    -- Run init again with a name
    out, code = dev(root, home, tmp, { "board", "init", "--name", "demo" })
    eq(code, 0)
    eq(out, WROTE_CONFIG_OUT)

    -- Check the file holds the new section
    eq(
        read(root, ".dev/config.toml"),
        table.concat({
            "[board]",
            'backend = "pomb"',
            'name = "demo"',
            "",
        }, "\n")
    )
end)

test("a project with no .dev directory gets it and the file", function()
    -- Remove the .dev directory from a project
    local root, home, tmp = sandbox({ project = false })
    assert(fs.remove(root .. "/.dev", { recursive = true }))

    -- Run init with a name
    local out, code = dev(root, home, tmp, { "board", "init", "--name", "demo" })
    eq(code, 0, out)
    eq(out, WROTE_CONFIG_OUT)

    -- Check the directory and the file came back
    ok(fs.is_dir(root .. "/.dev"))
    eq(
        read(root, ".dev/config.toml"),
        table.concat({
            "[board]",
            'backend = "pomb"',
            'name = "demo"',
            "",
        }, "\n")
    )
end)

test("the section is appended after other config", function()
    local root, home, tmp = sandbox({
        project = table.concat({
            "[remote]",
            'runner = "ci"',
        }, "\n"),
    })
    dev(root, home, tmp, { "board", "init", "--name", "demo" })
    eq(
        read(root, ".dev/config.toml"),
        table.concat({
            "[remote]",
            'runner = "ci"',
            "",
            "[board]",
            'backend = "pomb"',
            'name = "demo"',
            "",
        }, "\n")
    )
end)

test("--name that disagrees with the [board] name is a usage error", function()
    local root, home, tmp = sandbox()
    local out, code = dev(root, home, tmp, { "board", "init", "--name", "other" })
    eq(code, 2)
    ok(out:find("--name other is not the [board] name demo", 1, true), out)
    eq(calls_of(root), "")
end)

test("init refuses an unknown flag and a stray argument", function()
    local root, home, tmp = sandbox()
    local _, code = dev(root, home, tmp, { "board", "init", "--bogus" })
    eq(code, 2)
    _, code = dev(root, home, tmp, { "board", "init", "extra" })
    eq(code, 2)
end)

test("init on Pomb posts a landing turn card only when no open one exists", function()
    local function posts(export)
        -- Run init against an export of cards
        local root, home, tmp = sandbox()
        assert(fs.write(root .. "/export.json", export))
        local out, code = dev(root, home, tmp, { "board", "init" })
        assert(code == 0, out)

        -- Count the posts that make a task
        local found = 0
        for line in calls_of(root):gmatch("[^\n]+") do
            if line:find("-X POST", 1, true) and line:find("pomb.example/api/tasks", 1, true) then
                found = found + 1
            end
        end
        return found
    end
    local open = turn_row(support.COLUMN_NAME.ICEBOX)
    local done = turn_row(support.COLUMN_NAME.DONE)
    eq(posts('{"tasks":[' .. open .. "]}"), 0)
    eq(posts('{"tasks":[]}'), 1)
    eq(posts('{"tasks":[' .. done .. "]}"), 1)
end)

test("init defines the checks field once with the runner definition", function()
    -- Run init on a board that holds no card fields
    local root, home, tmp = sandbox({ fields = "[]" })
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 0, out)
    eq(
        out,
        table.concat({
            UNCHANGED_LINE,
            "added the checks field runner.checks",
            "added the field runner.allow",
            "added the field runner.tests",
            "added the field runner.files",
            "board demo: 4 changes",
            "",
        }, "\n")
    )

    -- Check the checks field was posted with the runner definition
    local body = '{"columns":[{"key":"run","kind":"text","label":"Run",'
        .. '"options":[],"required":true},'
        .. '{"key":"on","kind":"multiselect","label":"On","options":["local"],"required":false}],'
        .. '"key":"runner.checks","kind":"table","label":"Checks","required":true}'
    ok(
        calls_of(root):find(
            "--data-raw " .. body .. " https://pomb.example/api/boards/board-1/fields",
            1,
            true
        ),
        calls_of(root)
    )
    eq(writes(root), 4)

    -- Run init on a board that holds every field and check it writes nothing
    root, home, tmp = sandbox()
    out = dev(root, home, tmp, { "board", "init" })
    eq(out, STANDARD_OUT)
    eq(writes(root), 0)
end)

test("init posts only the card fields a Pomb board lacks", function()
    -- Run init on a board that holds only the checks field
    local root, home, tmp = sandbox({ fields = CHECKS_ONLY })
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 0, out)
    eq(
        out,
        table.concat({
            UNCHANGED_LINE,
            "added the field runner.allow",
            "added the field runner.tests",
            "added the field runner.files",
            "board demo: 3 changes",
            "",
        }, "\n")
    )

    -- Check the allow field was posted with its options
    local allow = '{"key":"runner.allow","kind":"multiselect","label":"Allow",'
        .. '"options":["test-edits","ci-edits"],"required":false}'
    ok(
        calls_of(root):find(
            "--data-raw " .. allow .. " https://pomb.example/api/boards/board-1/fields",
            1,
            true
        ),
        calls_of(root)
    )

    -- Check only the three missing fields were written
    eq(writes(root), 3)
end)

---Lay out an old board with a stock palette and one card to rename.
local function old_board()
    local root, home, tmp = sandbox()
    local last = DETAIL
    local ordered = {
        support.COLUMN_NAME.BACKLOG,
        WAITING,
        support.COLUMN_NAME.READY,
        support.COLUMN_NAME.PROGRESS,
        support.COLUMN_NAME.REVIEW,
        support.COLUMN_NAME.VERIFY,
        support.COLUMN_NAME.RELEASE,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.DONE,
        support.COLUMN_NAME.ICEBOX,
    }
    local parts = {}
    for _, name in ipairs(ordered) do
        parts[#parts + 1] = column_json(name)
    end
    assert(fs.write(root .. "/detail.json", last .. table.concat(parts, ",") .. "]}"))
    local stock = {}
    for _, value in ipairs({ "yellow", "green", "blue", "red", "white" }) do
        stock[#stock + 1] = string.format(
            '{"id":"%s-id","value":"%s","label":"%s","description":"","is_default":%s}',
            value,
            value,
            value:sub(1, 1):upper() .. value:sub(2),
            value == "yellow" and "true" or "false"
        )
    end
    assert(fs.write(root .. "/colors.json", "[" .. table.concat(stock, ",") .. "]"))
    assert(fs.write(root .. "/export.json", '{"tasks":[' .. support.pomb_export_task({
        id = "11111111-aaaa",
        name = "Keep it (blue)",
        column_id = READY_COLUMN,
        color_id = "yellow-id",
    }) .. "," .. turn_row(support.COLUMN_NAME.ICEBOX) .. "]}"))
    return root, home, tmp
end

test("init sends the changes an old board needs as the API's own calls", function()
    -- Lay out an old board and run init
    local root, home, tmp = old_board()
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 0)

    -- Check the calls it sent
    local calls = calls_of(root)
    ok(calls:find("-X POST", 1, true), calls)
    ok(
        calls:find(
            '--data-raw {"position":0} https://pomb.example/api/columns/col-Icebox/move',
            1,
            true
        ),
        calls
    )
    ok(calls:find("-X PATCH", 1, true), calls)
    ok(
        calls:find(
            '--data-raw {"description":"One pomodoro or less","label":"1 Pomodoro"} '
                .. "https://pomb.example/api/boards/board-1/colors/yellow-id",
            1,
            true
        ),
        calls
    )
    ok(
        calls:find(
            '--data-raw {"description":"More than three, split it first","label":">3 Pomodori"} '
                .. "https://pomb.example/api/boards/board-1/colors/red-id",
            1,
            true
        ),
        calls
    )
    ok(
        calls:find(
            '--data-raw {"is_default":true} '
                .. "https://pomb.example/api/boards/board-1/colors/white-id",
            1,
            true
        ),
        calls
    )
    ok(
        calls:find(
            '--data-raw {"color_id":"blue-id","name":"Keep it"} '
                .. "https://pomb.example/api/tasks/11111111-aaaa",
            1,
            true
        ),
        calls
    )

    -- Check the report names each change and never the token
    ok(out:find("moved column Icebox to position 0\n", 1, true), out)
    ok(out:find('named yellow "1 Pomodoro"\n', 1, true), out)
    ok(out:find('named red ">3 Pomodori"\n', 1, true), out)
    ok(out:find("made white the default colour\n", 1, true), out)
    ok(out:find('renamed card 11111111 to "Keep it" and coloured it blue\n', 1, true), out)
    eq(out:find(TOKEN, 1, true), nil)
end)

test("init puts the missing highlights after the custom ones and keeps the rest", function()
    -- Give the board custom highlights
    local root, home, tmp = sandbox({
        labels = '{"highlights":[{"label":"idea","color":"#112233"},'
            .. '{"label":"needs:lead","color":"#abcdef"}],"show_all":true,"added":["later"]}',
    })

    -- Run init and check it sends one update that keeps the custom ones first
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 0)
    local calls = calls_of(root)
    ok(
        calls:find(
            '%-X PUT[^\n]*%-%-data%-raw {"added":%["later"%],"highlights":'
                .. '%[{"color":"#112233","label":"idea"},{"color":"#abcdef","label":"needs:lead"},'
                .. '{"color":"#b8461f","label":"needs:human"},'
                .. '{"color":"#7a5ab0","label":"needs:planner"}%],"show_all":true} '
                .. "https://pomb%.example/api/boards/board%-1/label%-settings"
        ),
        calls
    )

    -- Check the report names only the two it added
    ok(
        out:find(
            table.concat({
                "highlighted needs:human",
                "highlighted needs:planner",
                "",
            }, "\n"),
            1,
            true
        ),
        out
    )
    eq(out:find("highlighted needs:lead", 1, true), nil)
    eq(writes(root), 1)
end)

test("init on a board with no highlights sets all three and a rerun sets none", function()
    -- Run init on a board with no highlights
    local root, home, tmp = sandbox({
        labels = '{"highlights":[],"show_all":false,"added":[]}',
    })
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 0)
    ok(
        out:find(
            table.concat({
                "highlighted needs:human",
                "highlighted needs:lead",
                "highlighted needs:planner",
                "",
            }, "\n"),
            1,
            true
        ),
        out
    )
    eq(writes(root), 1)

    -- Run init on a board that holds them and check it sets none
    root, home, tmp = sandbox()
    out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 0)
    eq(out:find("highlighted", 1, true), nil)
    eq(writes(root), 0)
end)

test("init renames a legacy review column to Review through the column update", function()
    -- Give the board a legacy review column
    local root, home, tmp = sandbox()
    local parts = {}
    for _, name in ipairs({
        support.COLUMN_NAME.ICEBOX,
        support.COLUMN_NAME.BACKLOG,
        WAITING,
        support.COLUMN_NAME.READY,
        support.COLUMN_NAME.PROGRESS,
        support.COLUMN_NAME.IN_REVIEW,
        support.COLUMN_NAME.VERIFY,
        support.COLUMN_NAME.RELEASE,
        support.COLUMN_NAME.BLOCKED,
        support.COLUMN_NAME.DONE,
    }) do
        parts[#parts + 1] = column_json(name)
    end
    local body = DETAIL .. table.concat(parts, ",") .. "]," .. GROUPS .. "}"
    assert(fs.write(root .. "/detail.json", body))

    -- Run init and check the rename goes through the column update
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 0, out)
    ok(
        calls_of(root):find(
            '--data-raw {"name":"Review"} https://pomb.example/api/columns/col-InReview',
            1,
            true
        ),
        calls_of(root)
    )
    ok(out:find("renamed column " .. support.COLUMN_NAME.IN_REVIEW .. " to Review\n", 1, true), out)
end)

test("init makes a missing board from the agent project template", function()
    -- List no boards
    local root, home, tmp = sandbox()
    assert(fs.write(root .. "/boards.json", "[]"))

    -- Run init and check it posts the template request
    local out, code = dev(root, home, tmp, { "board", "init" })
    assert(code == 0, out)
    local calls = calls_of(root)
    ok(
        calls:find(
            '--data-raw {"name":"demo","template_id":"tpl-1"} https://pomb.example/api/boards',
            1,
            true
        ),
        calls
    )

    -- Check the report says the board was created
    ok(out:find("created board demo from the agent project template\n", 1, true), out)
end)

test("init adds a column with the done flag where it belongs", function()
    -- Give the board a Backlog column and nothing else
    local root, home, tmp = sandbox()
    assert(
        fs.write(
            root .. "/detail.json",
            '{"id":"board-1","name":"demo","swimlanes":[],'
                .. '"columns":[{"id":"col-Backlog","name":"Backlog","is_done":false}]}'
        )
    )

    -- Run init and check the Done column is posted with its flag
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 1)
    local calls = calls_of(root)
    ok(
        calls:find(
            '--data-raw {"board_id":"board-1","is_done":true,"name":"Done"} '
                .. "https://pomb.example/api/columns",
            1,
            true
        ),
        calls
    )

    -- Check the Icebox column is posted and the report names the gap
    ok(calls:find('"is_done":false,"name":"Icebox"', 1, true), calls)
    ok(out:find("added column Icebox\n", 1, true), out)
    ok(out:find("still has no Icebox column", 1, true), out)
end)

test("board names the columns init lays out", function()
    eq(board.stages().list, STANDARD)
end)

test("a run that stops while stripping can be repeated without losing a size", function()
    -- Make the card update fail partway through
    local layout = fake_layout({
        columns = template_columns(),
        cards = { { id = "aaaaaaaa-1", name = "Thing (red)", color_id = "yellow-id" } },
    })
    local set_card = layout.set_card
    function layout:set_card()
        return nil, "Board unavailable: pomb answered 503: down"
    end
    local changes = run(layout)
    eq(changes, nil)

    -- Repair the update and run again
    layout.set_card = set_card
    run(layout)

    -- Check the card lost its size word and took the size colour
    eq(layout.state.cards[1].name, "Thing")
    eq(layout.state.cards[1].color_id, "red-id")
end)

test("colours outside the size palette are disabled and the five are enabled", function()
    -- Add two stray colours to the palette and disable white
    local colors = stock_palette()
    for _, value in ipairs({ "purple", "brown" }) do
        colors[#colors + 1] = {
            id = value .. "-id",
            value = value,
            label = value,
            description = "",
            is_default = false,
            enabled = true,
        }
    end
    color({ state = { colors = colors } }, "white").enabled = false

    -- Run init and check the report names each colour it enabled or disabled
    local layout = fake_layout({ columns = template_columns(), colors = colors })
    local _, message, lines = run(layout)
    eq(message, nil)
    local joined = table.concat(lines, "\n")
    for _, line in ipairs({
        "enabled white",
        "disabled orange",
        "disabled purple",
        "disabled brown",
    }) do
        ok(joined:find(line .. "\n", 1, true) or joined:find(line .. "$"), joined)
    end

    -- Check the five size colours are on and the rest are off
    for _, value in ipairs({ "yellow", "green", "blue", "red", "white" }) do
        eq(color(layout, value).enabled, true)
    end
    for _, value in ipairs({ "orange", "purple", "brown" }) do
        eq(color(layout, value).enabled, false)
    end

    -- Run again and check nothing more changes
    local again, _, second = run(layout)
    eq(again, 0)
    eq(second, {})
end)

test("a card wearing a disabled colour is reported on every run and left alone", function()
    -- Run init on a card that wears a colour the board disables
    local layout = fake_layout({
        columns = template_columns(),
        cards = { { id = "aaaaaaaa-1", name = "Odd", color_id = "orange-id" } },
    })
    local _, _, lines, warnings = run(layout)

    -- Check the card is warned about and left alone
    local report = "Card aaaaaaaa wears the disabled colour orange and was left as it is."
    eq(warnings, { report })
    eq(lines[#lines] ~= report, true)
    eq(layout.state.cards[1].color_id, "orange-id")

    -- Run again and check the warning repeats with no change
    local changes, _, second, second_warnings = run(layout)
    eq(changes, 0)
    eq(second, {})
    eq(second_warnings, { report })
end)

test("an unreadable roles list warns with the warning and the read failure", function()
    -- Make the roles read fail
    local layout = fake_layout({ columns = template_columns() })
    function layout:add_roles()
        return nil, "Pomb answered 500", "roles.unreadable"
    end

    -- Run init and record each warning
    local calls = {}
    local changes = initboard.run(layout, "demo", function() end, {
        warn = function(...: string?)
            calls[#calls + 1] = { ... }
        end,
    })

    -- Check the run carries on with the one warning and the failure
    ok(changes ~= nil)
    eq(calls, { { initboard.Warning.ROLES_UNREADABLE, "Pomb answered 500" } })
end)

test("a token that may not enable colours leaves them and carries on", function()
    -- Make enabling a colour answer with a scope refusal
    local layout = fake_layout({ columns = template_columns() })
    local set_color = layout.set_color
    function layout:set_color(id, fields)
        if fields.enabled ~= nil then
            return nil, "Board refused: Pomb answered 403: insufficient_scope."
        end
        return set_color(self, id, fields)
    end

    -- Run init and check it carries on with a warning
    local changes, message, lines, warnings, _, warned = run(layout)
    eq(message, nil)
    ok(changes > 0)
    eq(warnings, {
        "Left the colours enabled as they are, since this token may not change them.",
    })
    eq(warned, { initboard.Reason.NEEDS_ADMIN })
    for _, line in ipairs(lines) do
        eq(line:find("dev board init --admin", 1, true), nil, line)
    end

    -- Check the colours stay as they were
    eq(color(layout, "orange").enabled, true)
    eq(color(layout, "white").is_default, true)
end)

test("init sends enabled through the palette PATCH for each colour", function()
    -- Add an orange colour to the board palette
    local root, home, tmp = sandbox()
    local orange = ',{"id":"orange-id","value":"orange","label":"Orange",'
        .. '"description":"","is_default":false,"enabled":true}]'
    assert(fs.write(root .. "/colors.json", colors_json():gsub("%]$", "") .. orange))

    -- Run init and check orange is disabled through the palette PATCH
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 0)
    local patch = '--data-raw {"enabled":false} '
        .. "https://pomb.example/api/boards/board-1/colors/orange-id"
    ok(calls_of(root):find(patch, 1, true), calls_of(root))

    -- Check the report names the change
    eq(
        out,
        table.concat({
            UNCHANGED_LINE,
            "disabled orange",
            "board demo: 1 change",
            "",
        }, "\n")
    )
end)

test("default-seats: the step names the seats it created and says nothing on a rerun", function()
    -- Run init on a board without the default seats
    local layout = fake_layout({ columns = template_columns() })
    local lines = {}
    initboard.run(layout, "demo", function(line: string)
        lines[#lines + 1] = line
    end)

    -- Check the report names the seats it created
    ok(
        table
            .concat(lines, "\n")
            :find("created default seats " .. table.concat(initboard.SEATS, ", "), 1, true)
    )

    -- Run again and check it changes and says nothing
    lines = {}
    eq(
        initboard.run(layout, "demo", function(line: string)
            lines[#lines + 1] = line
        end),
        0
    )
    eq(lines, { UNCHANGED_LINE })
end)

test("default-seats: a first init through Pomb PUTs the seats and counts one change", function()
    -- Run init on a board that holds no seats
    local root, home, tmp = sandbox({ seats = '{"seats":[]}' })
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 0, out)

    -- Check the report names the seats and counts one change
    eq(
        out,
        table.concat({
            UNCHANGED_LINE,
            "created default seats " .. table.concat(initboard.SEATS, ", "),
            "board demo: 1 change",
            "",
        }, "\n")
    )

    -- Check the seats went out in a PUT
    ok(calls_of(root):find("-X PUT", 1, true), calls_of(root))
end)

test("default-seats: a 403 on the PUT warns for the admin run and init goes on", function()
    -- Make the seats PUT fail on permission
    local root, home, tmp = sandbox({ seats = '{"seats":[]}' })
    assert(
        fs.write(root .. "/seats.fail", '403|{"code":"permission_denied","message":"no seats"}\n')
    )

    -- Run init without the admin sign-in
    local out, code = dev(root, home, tmp, { "board", "init" })

    -- Check the run warns and goes on
    eq(code, 0, out)
    ok(out:find("The default seats are left for `dev board init --admin`.", 1, true), out)
end)

test("default-seats: any other refusal of the PUT stops init", function()
    -- Make the seats PUT fail with a server error
    local root, home, tmp = sandbox({ seats = '{"seats":[]}' })
    assert(fs.write(root .. "/seats.fail", '500|{"message":"boom"}\n'))

    -- Run init
    local out, code = dev(root, home, tmp, { "board", "init" })

    -- Check the run stops and names the failure
    eq(code, 1, out)
    ok(out:find("boom", 1, true), out)
end)

test("agent-roles-create: a first init posts the board id and prints names", function()
    -- Make Pomb answer that it created the standard roles
    local root, home, tmp = sandbox({
        roles = '200|{"created":["'
            .. table.concat(pomb.STANDARD_ROLE_KEYS, '","')
            .. '"],"roles":[]}\n',
    })
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 0, out)

    -- Check the report names the roles
    eq(
        out,
        table.concat({
            "created agent roles " .. table.concat(pomb.STANDARD_ROLE_KEYS, ", "),
            "board demo: 1 change",
            "",
        }, "\n")
    )

    -- Check the board id was posted
    ok(
        calls_of(root):find(
            '--data-raw {"boards":["board-1"]} https://pomb.example/api/v1/agent-roles/standard',
            1,
            true
        ),
        calls_of(root)
    )
end)

test("agent-roles-unchanged: a rerun prints unchanged and counts no change", function()
    -- Run init on a board that already holds the roles
    local root, home, tmp = sandbox()
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 0, out)

    -- Check the report counts no change
    eq(out, STANDARD_OUT)

    -- Check the roles post still went out
    ok(calls_of(root):find("/api/v1/agent-roles/standard", 1, true), calls_of(root))
end)

test("agent-roles-create: the step runs once through a layout", function()
    -- Run init on a board without the roles
    local layout = fake_layout({ columns = template_columns() })
    local lines = {}
    local changes = initboard.run(layout, "demo", function(line: string)
        lines[#lines + 1] = line
    end)

    -- Check the report names the roles it created
    ok(changes >= 1)
    ok(
        table
            .concat(lines, "\n")
            :find("created agent roles " .. table.concat(pomb.STANDARD_ROLE_KEYS, ", "), 1, true)
    )

    -- Run again and check it changes nothing
    lines = {}
    eq(
        initboard.run(layout, "demo", function(line: string)
            lines[#lines + 1] = line
        end),
        0
    )
    eq(lines, { UNCHANGED_LINE })
end)

test("a board with no roles says nothing about them", function()
    local layout = fake_layout({ columns = template_columns(), roles = false })
    local lines = {}
    initboard.run(layout, "demo", function(line: string)
        lines[#lines + 1] = line
    end)
    for _, line in ipairs(lines) do
        eq(line:find("agent roles", 1, true), nil, line)
    end
end)

test("agent-roles-exceeds-grant: a board the init token does not hold is named", function()
    -- Make Pomb refuse the roles call for a board the token does not hold
    local root, home, tmp = sandbox({
        roles = '403|{"code":"exceeds_grant",'
            .. '"message":"the calling token does not hold board board-1"}\n',
    })
    local out, code = dev(root, home, tmp, { "board", "init" })

    -- Check the run names the board and does not suggest the admin sign-in
    eq(code, 1)
    ok(out:find("The token does not hold board demo (board-1)", 1, true), out)
    ok(out:find("Add the board to the token", 1, true), out)
    eq(out:find("--admin", 1, true), nil)

    -- Check only whoami reads follow the refusal and nothing was written
    local after = {}
    local seen = false
    for line in calls_of(root):gmatch("[^\n]+") do
        if seen then
            after[#after + 1] = line
        end
        seen = seen or line:find("/api/v1/agent-roles/standard", 1, true) ~= nil
    end
    ok(seen)
    for _, line in ipairs(after) do
        ok(line:find("-X GET", 1, true) and line:find("/api/v1/auth/whoami", 1, true), line)
    end
    eq(writes(root), 0)
end)

test("agent-roles-missing-board: a 404 names the board missing on Pomb", function()
    -- Make Pomb answer the roles call with a missing board
    local root, home, tmp = sandbox({
        roles = '404|{"code":"not_found","message":"no such board"}\n',
    })
    local out, code = dev(root, home, tmp, { "board", "init" })

    -- Check the run names the board and the reason
    eq(code, 1)
    ok(out:find("Board demo does not exist on Pomb", 1, true), out)
    ok(out:find("no such board", 1, true), out)
end)

test("agent-roles-quota: a 409 quota_exceeded names the account over its quota", function()
    -- Make Pomb answer the roles call with a quota refusal
    local root, home, tmp = sandbox({
        roles = '409|{"code":"quota_exceeded","message":"roles limit is 20"}\n',
    })
    local out, code = dev(root, home, tmp, { "board", "init" })

    -- Check the run names the quota and the limit
    eq(code, 1)
    ok(out:find("The account is over its quota", 1, true), out)
    ok(out:find("roles limit is 20", 1, true), out)
end)

test("agent-roles-denied: a permission_denied names the missing permission", function()
    -- Make Pomb answer the roles call with a denied permission
    local root, home, tmp = sandbox({
        roles = '403|{"code":"permission_denied","message":"no","permission":"settings.write",'
            .. '"board_id":null}\n',
    })
    local out, code = dev(root, home, tmp, { "board", "init" })

    -- Check the run names the skipped step and the missing permission
    eq(code, 1)
    ok(out:find("The agent roles step is left for `dev board init --admin`.", 1, true), out)
    ok(out:find("lacks the settings.write permission", 1, true), out)

    -- Check the run counts the changes that ran and points at the admin sign-in
    ok(out:find("board demo: 0 changes\n", 1, true), out)
    ok(
        out:find(
            "Some steps were left undone. This token may not change this board, so run"
                .. " `dev board init --admin`.\n",
            1,
            true
        ),
        out
    )
    eq(out:find("already follows the standard", 1, true), nil, out)
end)

test("init --admin accepts a token with the admin preset's permissions on every board", function()
    -- Make the approved token hold the admin permissions on every board
    local root, home, tmp = sandbox()
    assert(
        fs.write(
            root .. "/whoami.json",
            '{"permissions":["cards.read","boards.write","templates.write"],"boards":"all"}'
        )
    )

    -- Run an admin init and check it accepts the token
    local out, code = dev(root, home, tmp, { "board", "init", "--admin" })
    eq(code, 0)
    ok(out:find("already follows the standard", 1, true), out)
end)

test("init --admin refuses a token missing an admin permission or some boards", function()
    for _, case in ipairs({
        {
            '{"permissions":["cards.read","boards.write"],"boards":"all"}',
            "lacks the templates.write permission, init needs the admin preset",
        },
        {
            '{"permissions":["cards.read","boards.write","templates.write"],'
                .. '"boards":[{"id":"b","name":"n"}]}',
            "assigned only some boards, init needs all of them",
        },
    }) do
        -- Make the approved token hold too little
        local root, home, tmp = sandbox()
        assert(fs.write(root .. "/whoami.json", case[1]))

        -- Run an admin init and check it refuses the token and writes nothing
        local out, code = dev(root, home, tmp, { "board", "init", "--admin" })
        eq(code, 1)
        ok(out:find(case[2], 1, true), out)
        eq(writes(root), 0)
    end
end)

test("init --admin refuses a catalog that lists no admin preset", function()
    -- Make the catalog list no presets
    local root, home, tmp = sandbox()
    assert(fs.write(root .. "/whoami.json", '{"permissions":[],"boards":"all"}'))
    assert(fs.write(root .. "/permissions.json", "[]"))

    -- Run an admin init and check it refuses and writes nothing
    local out, code = dev(root, home, tmp, { "board", "init", "--admin" })
    eq(code, 1)
    ok(out:find("lists no admin preset", 1, true), out)
    eq(writes(root), 0)
end)

test("init on a permission_denied with no board suggests --admin, with a board does not", function()
    -- Refuse a colour write on a permission with no board
    local layout = fake_layout({ columns = template_columns() })
    function layout:set_color()
        return nil,
            board.transport_refusal(board.TransportReason.DENIED, { permission = "boards.write" })
    end

    -- Check the run suggests the admin sign-in
    local _, _, _, _, reason = run(layout)
    eq(reason, initboard.Reason.NEEDS_ADMIN)

    -- Refuse the write on a permission with a board and check it suggests nothing
    function layout:set_color()
        return nil,
            board.transport_refusal(
                board.TransportReason.UNASSIGNED,
                { permission = "boards.write", board_id = "b" }
            )
    end
    _, _, _, _, reason = run(layout)
    eq(reason, nil)
end)

test("needs_admin reads the recorded status and ignores the wording", function()
    -- Record a 403 behind wording that does not mention one
    local layout = fake_layout({ columns = template_columns() })
    function layout:set_color()
        return nil, "the token is too small"
    end
    function layout:failure()
        return { reason = board.TransportReason.REFUSED, detail = { status = 403 } }
    end
    local changes, message, reason = initboard.run(
        layout,
        "demo",
        function() end,
        { warn = function() end }
    )
    ok(changes ~= nil)
    eq(message, nil)
    eq(reason, initboard.Reason.NEEDS_ADMIN)

    -- Record a 409 behind wording that names a 403 and check no reason follows
    function layout:set_color()
        return nil, "Board refused: Pomb answered 403: insufficient_scope."
    end
    function layout:failure()
        return { reason = board.TransportReason.REFUSED, detail = { status = 409 } }
    end
    _, _, reason = initboard.run(layout, "demo", function() end, { warn = function() end })
    eq(reason, nil)

    -- Record no failure at all and check no reason follows
    function layout:failure()
        return nil
    end
    _, _, reason = initboard.run(layout, "demo", function() end, { warn = function() end })
    eq(reason, nil)
end)

test("init marks blocked on a new board", function()
    -- Create a board whose columns come unmarked
    local layout = fake_layout({ exists = false })
    local create = layout.create
    function layout:create()
        local made, template = create(self)
        for _, column in ipairs(self.state.columns) do
            column.is_blocked = false
        end
        return made, template
    end

    -- Run init and check the Blocked column is marked
    local changes, message, lines = run(layout)
    eq(message, nil)
    eq(layout.state.columns[8].is_blocked, true)

    -- Check the report says so
    ok(
        table
            .concat(lines, "\n")
            :find("marked Blocked as the column of cards waiting on an answer", 1, true)
    )
    ok(changes > 0)
end)

test("init blocked rerun says nothing", function()
    -- Run init on a board whose columns are all unmarked
    local columns = template_columns()
    for _, column in ipairs(columns) do
        column.is_blocked = false
    end
    local layout = fake_layout({ columns = columns })
    local first = run(layout)
    eq(layout.state.columns[8].is_blocked, true)

    -- Run again and check it changes and says nothing
    local again, message, said = run(layout)
    eq(message, nil)
    eq(again, 0)
    eq(said, {})
    ok(first > 0)

    -- Check the mark was written once
    local marks = 0
    for _, write in ipairs(layout.state.writes) do
        marks = marks + (write[1] == "mark_blocked" and 1 or 0)
    end
    eq(marks, 1)
end)

test("init refuses when pomb lacks is blocked", function()
    -- Give the board columns with no blocked flag
    local columns = template_columns()
    for _, column in ipairs(columns) do
        column.is_blocked = nil
    end
    local layout = fake_layout({ columns = columns, without_blocked = true })
    local changes, message = run(layout)

    -- Check the run stops and says what to do
    eq(changes, nil)
    ok(message:find("cannot mark a Blocked column", 1, true), message)
    ok(message:find("dev board ask", 1, true), message)

    -- Check nothing was marked
    for _, write in ipairs(layout.state.writes) do
        ok(write[1] ~= "mark_blocked")
    end
end)

test("init sends is blocked through the column update", function()
    -- Unmark the Blocked column in the board detail
    local root, home, tmp = sandbox()
    local unmarked = detail():gsub(
        '("name":"Blocked","wip_limit":null,"is_done":false,"is_blocked":)true',
        "%1false"
    )
    assert(fs.write(root .. "/detail.json", unmarked))

    -- Run init and check the mark goes through the column update
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 0, out)
    ok(
        calls_of(root):find(
            '%-X PATCH[^\n]*%-%-data%-raw {"is_blocked":true} '
                .. "https://pomb%.example/api/columns/col%-Blocked"
        ),
        calls_of(root)
    )

    -- Check the report says so
    ok(out:find("marked Blocked as the column of cards waiting on an answer\n", 1, true), out)
end)

test("init stops before any write when the column views carry no is blocked", function()
    -- Strip the blocked flag from the board detail
    local root, home, tmp = sandbox()
    local bare = detail():gsub(',"is_blocked":%a+', "")
    assert(fs.write(root .. "/detail.json", bare))

    -- Run init and check it stops before any write
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 1)
    ok(out:find("cannot mark a Blocked column yet", 1, true), out)
    eq(writes(root), 0)
end)

local STAGE_CALLS = {
    { stage = "ready", column = support.COLUMN_NAME.READY, id = "col-Ready" },
    { stage = "in_progress", column = support.COLUMN_NAME.PROGRESS, id = "col-InProgress" },
    { stage = "review", column = support.COLUMN_NAME.REVIEW, id = "col-Review" },
    { stage = "verify", column = support.COLUMN_NAME.VERIFY, id = "col-Verify" },
    { stage = "release", column = support.COLUMN_NAME.RELEASE, id = "col-Release" },
}

local function stage_patch(root, call)
    return calls_of(root):find(
        '--data-raw {"stage":"' .. call.stage .. '"} https://pomb.example/api/columns/' .. call.id,
        1,
        true
    )
end

test("init sets the five stages on columns that hold none and says each", function()
    -- Strip the stages from the board detail
    local root, home, tmp = sandbox()
    assert(fs.write(root .. "/detail.json", (detail():gsub(',"stage":"[a-z_]+"', ',"stage":null'))))

    -- Run init and check each stage was set and reported
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 0, out)
    for _, call in ipairs(STAGE_CALLS) do
        ok(stage_patch(root, call), calls_of(root))
        ok(out:find("set the " .. call.stage .. " stage on " .. call.column .. "\n", 1, true), out)
    end

    -- Check one write per stage went out, the Waiting column's among them
    ok(out:find(STAGE_LINE .. "\n", 1, true), out)
    eq(writes(root), #STAGE_CALLS + 1)
end)

test("init locks outcomes on the working and stage columns and says each", function()
    -- Unlock the outcomes in the board detail
    local root, home, tmp = sandbox()
    local unlocked = detail():gsub('"outcomes_locked":true', '"outcomes_locked":false')
    assert(fs.write(root .. "/detail.json", unlocked))

    -- Run init and check each column was locked and reported
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 0, out)
    for _, call in ipairs(STAGE_CALLS) do
        ok(
            calls_of(root):find(
                '--data-raw {"outcomes_locked":true} https://pomb.example/api/columns/' .. call.id,
                1,
                true
            ),
            calls_of(root)
        )
        ok(out:find("locked the outcomes of " .. call.column .. "\n", 1, true), out)
    end
    eq(writes(root), #STAGE_CALLS)
end)

test("init locks outcomes on the working and stage columns and a rerun changes nothing", function()
    -- Run init on a board whose outcomes are unlocked
    local layout = fake_layout({ columns = template_columns() })
    local _, message, lines = run(layout)
    eq(message, nil)

    -- Check the report names the locked columns
    local text = table.concat(lines, "\n")
    ok(text:find("locked the outcomes of " .. support.COLUMN_NAME.PROGRESS, 1, true), text)

    -- Run again and check it changes and says nothing
    local again, _, said = run(layout)
    eq(again, 0)
    eq(said, {})
end)

test("init sends no outcome lock write when every lock is set", function()
    -- Run init on a board whose outcomes are all locked
    local root, home, tmp = sandbox()
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 0, out)

    -- Check it says and writes nothing about locks
    eq(out:find("locked the outcomes", 1, true), nil)
    eq(writes(root), 0)
end)

test("init sends no stage write when every stage is set", function()
    -- Run init on a board whose stages are all set
    local root, home, tmp = sandbox()
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 0, out)

    -- Check it says and writes nothing about stages
    eq(out:find("stage on", 1, true), nil)
    eq(writes(root), 0)
end)

test("init leaves a column that holds another stage as it is", function()
    -- Give the Ready column another stage
    local root, home, tmp = sandbox()
    local other = detail():gsub('("id":"col%-Ready".-"stage":)"ready"', '%1"verify"', 1)
    assert(fs.write(root .. "/detail.json", other))

    -- Run init and check it leaves the column alone
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 0, out)
    eq(calls_of(root):find("api/columns/col-Ready", 1, true), nil)
    eq(writes(root), 0)
end)

test("init sets the stage of the columns that hold none and then says nothing", function()
    -- Run init on a board where the Ready column already holds a stage
    local layout = fake_layout({ columns = template_columns() })
    layout.state.columns[2].stage = "review"
    local _, message, lines = run(layout)
    eq(message, nil)

    -- Check the report names the columns that gained a stage
    local text = table.concat(lines, "\n")
    ok(text:find("set the in_progress stage on In Progress", 1, true), text)
    eq(text:find("on Ready", 1, true), nil)

    -- Run again and check it changes and says nothing
    local again, _, said = run(layout)
    eq(again, 0)
    eq(said, {})
end)

local WAITING_ID = support.column_id(WAITING)
local WAITING_STAGE_PATCH = '--data-raw {"stage":"'
    .. WAITING_STAGE
    .. '"} https://pomb.example/api/columns/'
    .. WAITING_ID

local function unstaged_waiting()
    local at = assert(detail():find('"id":"' .. WAITING_ID .. '"', 1, true))
    local head, tail = detail():sub(1, at), detail():sub(at + 1)
    return head .. tail:gsub('("stage":)"' .. WAITING_STAGE .. '"', "%1null", 1)
end

test("init sets the waiting stage on a Waiting column that holds none and says it", function()
    -- Strip the waiting stage from the board detail
    local root, home, tmp = sandbox()
    assert(fs.write(root .. "/detail.json", unstaged_waiting()))

    -- Run init and check it sent the one stage write and reported it
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 0, out)
    ok(calls_of(root):find(WAITING_STAGE_PATCH, 1, true), calls_of(root))
    ok(out:find(STAGE_LINE .. "\n", 1, true), out)
    eq(writes(root), 1)
end)

test("init sends no waiting stage write to a board whose Waiting column holds it", function()
    local root, home, tmp = sandbox()
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 0, out)
    eq(calls_of(root):find(WAITING_STAGE_PATCH, 1, true), nil)
    eq(writes(root), 0)
end)

test("init on a Pomb that refuses the waiting stage warns once and exits 0", function()
    -- Answer 400 to the waiting stage write of a board that holds no such stage yet
    local root, home, tmp = sandbox()
    assert(fs.write(root .. "/detail.json", unstaged_waiting()))
    assert(fs.write(root .. "/waiting.fail", '400|{"message":"unknown stage"}'))

    -- Run init and check the stage was tried, one line says Pomb lacks it and the run is clean
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 0, out)
    ok(calls_of(root):find(WAITING_STAGE_PATCH, 1, true), calls_of(root))
    local _, said = out:gsub("has no Waiting stage yet", "")
    eq(said, 1, out)
    ok(out:find("already follows the standard", 1, true), out)
    eq(writes(root), 1)
end)

local function limit_posts(root)
    local count = 0
    for line in calls_of(root):gmatch("[^\n]+") do
        count = count
            + (line:find("/limit-groups", 1, true) and line:find("-X POST", 1, true) and 1 or 0)
    end
    return count
end

test("init creates the limit group of 4 on a board that has none", function()
    -- Strip the limit groups from the board detail
    local root, home, tmp = sandbox()
    assert(fs.write(root .. "/detail.json", (detail():gsub(',"limit_groups":%b[]', ""))))

    -- Run init and check it posts the limit group once
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 0, out)
    eq(limit_posts(root), 1)
    ok(
        calls_of(root):find(
            '--data-raw {"column_ids":["col-InProgress","col-Review"],"limit":4} '
                .. "https://pomb.example/api/boards/board-1/limit-groups",
            1,
            true
        ),
        calls_of(root)
    )

    -- Check the report names the group and counts one change
    ok(out:find("created limit group In Progress and Review at 4\n", 1, true), out)
    ok(out:find("board demo: 1 change\n", 1, true), out)
end)

local function granted_roles(skip)
    local rows = {}
    for index, key in ipairs(pomb.STANDARD_ROLE_KEYS) do
        if key ~= skip then
            rows[#rows + 1] = '{"id":"role-'
                .. index
                .. '","name":"'
                .. key
                .. '","standard":"'
                .. key
                .. '","boards":["board-1"]}'
        end
    end
    return "[" .. table.concat(rows, ",") .. "]"
end

local function roles_posts(root)
    return calls_of(root):find("/api/v1/agent-roles/standard", 1, true)
end

test("agent-roles-granted-sends-no-post: every standard role on the board skips it", function()
    -- Make every standard role granted on the board
    local root, home, tmp = sandbox({ rolelist = granted_roles() })
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 0, out)

    -- Check init sends no roles post and says nothing about roles
    eq(roles_posts(root), nil, calls_of(root))
    eq(out, STANDARD_OUT)
end)

test("agent-roles-missing-still-posts: one role off the board sends the post", function()
    local root, home, tmp = sandbox({ rolelist = granted_roles("verifier") })
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 0, out)
    ok(roles_posts(root), calls_of(root))
end)

test("agent-roles-granted-reaches-limits: a refused post is never sent", function()
    -- Grant every role, refuse the roles post and strip the limit groups
    local root, home, tmp = sandbox({
        rolelist = granted_roles(),
        roles = '403|{"code":"permission_denied","message":"no","permission":"roles.grant",'
            .. '"board_id":null}\n',
    })
    assert(fs.write(root .. "/detail.json", (detail():gsub(',"limit_groups":%b[]', ""))))
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 0, out)

    -- Check no roles post went out and the limit group still did
    eq(roles_posts(root), nil, calls_of(root))
    eq(limit_posts(root), 1)
end)

local function mode_puts(root)
    local count = 0
    for line in calls_of(root):gmatch("[^\n]+") do
        count = count
            + (line:find("/limit-mode", 1, true) and line:find("-X PUT", 1, true) and 1 or 0)
    end
    return count
end

test("init sets the limit mode to refuse on a board whose mode is unset or warn", function()
    for _, mode in ipairs({ "unset", "warn" }) do
        -- Serve a board in the mode and run init
        local root, home, tmp = sandbox()
        assert(fs.write(root .. "/detail.json", detail(mode)))
        local out, code = dev(root, home, tmp, { "board", "init" })
        eq(code, 0, out)

        -- Check one put carries refuse and the report says so
        eq(mode_puts(root), 1, calls_of(root))
        ok(
            calls_of(root):find(
                '--data-raw {"limit_mode":"refuse"} '
                    .. "https://pomb.example/api/boards/board-1/limit-mode",
                1,
                true
            ),
            calls_of(root)
        )
        ok(out:find("set limit mode to refuse\n", 1, true), out)
        ok(out:find("board demo: 1 change\n", 1, true), out)
    end
end)

test("init sends no limit mode put to a board already on refuse", function()
    -- Run init on a board that holds refuse
    local root, home, tmp = sandbox()
    local out, code = dev(root, home, tmp, { "board", "init" })

    -- Check no put went out and the report says nothing about the mode
    eq(code, 0, out)
    eq(mode_puts(root), 0, calls_of(root))
    eq(out:find("limit mode", 1, true), nil)
end)

test("init prints a notice and keeps its exit code when the mode put is refused", function()
    -- Refuse the mode put with 403 on a board in warn
    local layout = fake_layout({ columns = template_columns(), mode = "warn" })
    function layout:set_limit_mode()
        return nil, "Board refused: Pomb answered 403: permission_denied."
    end

    -- Run init and check it ends without a failure and warns once
    local changes, message, _, warnings, reason, warned = run(layout)
    eq(message, nil)
    eq(reason, nil)
    ok(changes > 0)
    local text = table.concat(warnings, "\n")
    ok(text:find("Left the limit mode as it is", 1, true), text)
    eq(warned, { initboard.Reason.NEEDS_ADMIN })
end)

test("init sets the limit mode of a layout after it made the group", function()
    -- Run init on a layout with no group and a mode of warn
    local layout = fake_layout({ columns = template_columns(), mode = "warn" })
    local _, message, lines = run(layout)

    -- Check the mode was set once and the report names it
    eq(message, nil)
    eq(layout.state.mode, "refuse")
    ok(table.concat(lines, "\n"):find("set limit mode to refuse", 1, true))
end)

test("init leaves a board that has a limit group alone and says nothing", function()
    -- Run init on a board that has a limit group
    local root, home, tmp = sandbox()
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 0, out)

    -- Check it posts and says nothing about limit groups
    eq(limit_posts(root), 0)
    eq(out:find("limit group", 1, true), nil)
end)

test("init leaves a board with any other limit group alone", function()
    -- Give the board a limit group over other columns
    local root, home, tmp = sandbox()
    local other = detail():gsub('"column_ids":%b[]', '"column_ids":["col-Ready","col-InProgress"]')
    assert(fs.write(root .. "/detail.json", other))

    -- Run init and check it posts no limit group
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 0, out)
    eq(limit_posts(root), 0)
end)

local PROGRESS, REVIEW, VERIFY =
    support.COLUMN_NAME.PROGRESS, support.COLUMN_NAME.REVIEW, support.COLUMN_NAME.VERIFY

local function wide_group_layout(extra)
    local columns = template_columns()

    -- Swap the template's In Review column for the standard Review column
    for _, column in ipairs(columns) do
        if column.name == support.COLUMN_NAME.IN_REVIEW then
            column.name = REVIEW
            column.id = support.column_id(REVIEW)
        end
    end
    columns[#columns + 1] = { id = support.column_id(VERIFY), name = VERIFY, is_done = false }
    local ids = {}
    for _, name in ipairs(extra) do
        ids[#ids + 1] = support.column_id(name)
    end
    return fake_layout({
        columns = columns,
        groups = { { id = "g1", column_ids = ids, limit = 7 } },
    })
end

test("init narrows a limit group of In Progress, Review and Verify and keeps its limit", function()
    -- Run init on a board whose one group also holds Verify
    local layout = wide_group_layout({ PROGRESS, REVIEW, VERIFY })
    local _, message, lines = run(layout)

    -- Check the group was narrowed at its own limit and the report names the dropped column
    eq(message, nil)
    local narrowed = {}
    for _, written in ipairs(layout.state.writes) do
        if written[1] == "narrow_limit_group" then
            narrowed[#narrowed + 1] = written
        end
    end
    eq(narrowed, { { "narrow_limit_group", "g1", PROGRESS .. "," .. REVIEW, 7 } })
    local said = `narrowed limit group to {PROGRESS} and {REVIEW}, dropped {VERIFY}`
    ok(table.concat(lines, "\n"):find(said, 1, true), table.concat(lines, "\n"))
end)

test("init counts the narrowing as a change and a second run changes nothing", function()
    -- Run init twice on the same board
    local layout = wide_group_layout({ PROGRESS, REVIEW, VERIFY })
    local first = run(layout)
    local second, _, lines = run(layout)

    -- Check the narrowing is one change more than a board holding the narrow group
    local baseline = run(wide_group_layout({ PROGRESS, REVIEW }))
    eq(first, baseline + 1)

    -- Check the second run narrows nothing and says nothing
    eq(second, 0)
    eq(lines, {})
end)

test("init keeps a group that is not In Progress and Review plus other columns", function()
    -- Hold the narrow group, a group of one of the two columns and a group of neither
    local kept = {
        { PROGRESS, REVIEW },
        { PROGRESS, VERIFY },
        { VERIFY, support.COLUMN_NAME.DONE },
    }
    for _, columns in ipairs(kept) do
        local layout = wide_group_layout(columns)
        local _, _, lines = run(layout)

        -- Check no narrowing was written or said
        eq(table.concat(lines, "\n"):find("narrowed", 1, true), nil)
        for _, written in ipairs(layout.state.writes) do
            ok(written[1] ~= "narrow_limit_group")
        end
    end
end)

test("init runs past a refused field create and names the skipped step", function()
    -- Hold no card fields, refuse every field create and give the board a wide group in warn mode
    local layout = wide_group_layout({ PROGRESS, REVIEW, VERIFY })
    layout.state.card_fields = {}
    layout.state.mode = "warn"
    function layout:add_card_field()
        return nil,
            board.transport_refusal(board.TransportReason.DENIED, { permission = "fields.create" })
    end

    -- Run init and check it ends with the needs-admin reason and the changes that ran
    local changes, message, lines, warnings, reason = run(layout)
    eq(message, nil)
    eq(reason, initboard.Reason.NEEDS_ADMIN)
    eq(#warnings, 1)
    eq(warnings[1]:find("The card fields step is left for `dev board init --admin`. ", 1, true), 1)

    -- Check the later steps still ran and the refused step added nothing
    local written = {}
    for _, entry in ipairs(layout.state.writes) do
        written[#written + 1] = entry[1]
    end
    ok(table.concat(written, ","):find("narrow_limit_group", 1, true), table.concat(written, ","))
    eq(layout.state.mode, "refuse")
    ok(table.concat(lines, "\n"):find("set limit mode to refuse", 1, true))
    ok(changes > 0)
end)

test("init still stops on a refusal that is not a missing permission", function()
    -- Fail the field create with a server error on a board that also needs a narrowing
    local layout = wide_group_layout({ PROGRESS, REVIEW, VERIFY })
    layout.state.card_fields = {}
    function layout:add_card_field()
        return nil, "Pomb answered 500."
    end

    -- Run init and check it stops there with no reason and narrows nothing
    local changes, message, _, warnings, reason = run(layout)
    eq(changes, nil)
    eq(message, "Pomb answered 500.")
    eq(reason, nil)
    eq(warnings, {})
    for _, written in ipairs(layout.state.writes) do
        ok(written[1] ~= "narrow_limit_group")
    end
end)

test("init leaves the group narrowing for --admin when Pomb refuses it", function()
    -- Refuse the write that narrows the group
    local layout = wide_group_layout({ PROGRESS, REVIEW, VERIFY })
    function layout:narrow_limit_group()
        return nil, "Board refused: Pomb answered 403: insufficient_scope."
    end

    -- Run init and check it finishes with the needs-admin reason and names the step
    local changes, message, _, warnings, reason = run(layout)
    ok(changes ~= nil)
    eq(message, nil)
    eq(reason, initboard.Reason.NEEDS_ADMIN)
    eq(warnings, {
        "The limit groups step is left for `dev board init --admin`."
            .. " Board refused: Pomb answered 403: insufficient_scope.",
    })
end)

test("init warns and narrows nothing when two groups hold In Progress or Review", function()
    -- Give the board a second group over Review and Verify
    local layout = wide_group_layout({ PROGRESS, REVIEW, VERIFY })
    layout.state.groups[2] = {
        id = "g2",
        column_ids = { support.column_id(REVIEW), support.column_id(VERIFY) },
        limit = 3,
    }

    -- Run init and check it warns once and writes no narrowing
    local _, _, _, warnings = run(layout)
    eq(#warnings, 1)
    ok(warnings[1]:find("Left the limit groups as they are", 1, true), warnings[1])
    for _, written in ipairs(layout.state.writes) do
        ok(written[1] ~= "narrow_limit_group")
    end
end)

test("init patches the old group of an HTTP board down to In Progress and Review", function()
    -- Give the board a group that also holds Verify
    local root, home, tmp = sandbox()
    local wide = detail():gsub(
        '"column_ids":%b[]',
        '"column_ids":["col-InProgress","col-Review","col-Verify"]'
    )
    assert(fs.write(root .. "/detail.json", wide))

    -- Run init and check the patch keeps the limit and the report names the drop
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 0, out)
    ok(
        calls_of(root):find(
            '-X PATCH --data-raw {"column_ids":["col-InProgress","col-Review"],"limit":4} '
                .. "https://pomb.example/api/boards/board-1/limit-groups/g1",
            1,
            true
        ),
        calls_of(root)
    )
    local said = `narrowed limit group to {PROGRESS} and {REVIEW}, dropped {VERIFY}\n`
    ok(out:find(said, 1, true), out)
    eq(limit_posts(root), 0)
end)

test("init leaves the limit group for --admin when Pomb refuses it", function()
    -- Hold no limit groups and refuse the write that adds one
    local layout = fake_layout({ columns = template_columns() })
    function layout:limit_groups()
        return {}
    end
    function layout:add_limit_group()
        return nil, "Board refused: Pomb answered 403: insufficient_scope."
    end

    -- Run init and check it finishes with the needs-admin reason
    local changes, message, _, _, reason = run(layout)
    ok(changes ~= nil)
    eq(message, nil)
    eq(reason, initboard.Reason.NEEDS_ADMIN)
end)

test("a layout with no limits gets no limit group", function()
    -- Make the layout hold no limits and fail on a group write
    local layout = fake_layout({ columns = template_columns() })
    function layout:limit_groups()
        return false
    end
    function layout:add_limit_group()
        error("must not be called")
    end

    -- Run init and check it ends without a failure
    local changes, message = run(layout)
    eq(message, nil)
    ok(changes > 0)
end)

test("a missing board gets one limit group once", function()
    -- Run init on a board that does not exist yet
    local layout = fake_layout({ exists = false })
    local _, _, lines = run(layout)

    -- Check the report names the group once
    local said = 0
    for _, line in ipairs(lines) do
        said = said + (line == "created limit group In Progress and Review at 4" and 1 or 0)
    end
    eq(said, 1)

    -- Check the group holds In Progress and Review at four
    eq(layout.state.groups[1].limit, 4)
    eq(
        layout.state.groups[1].column_names,
        { support.COLUMN_NAME.PROGRESS, support.COLUMN_NAME.REVIEW }
    )

    -- Run again and check it changes and says nothing
    local changes
    changes, _, lines = run(layout)
    eq(changes, 0)
    eq(#lines, 0)
end)

local function narrow_writes(layout)
    local found = {}
    for _, written in ipairs(layout.state.writes) do
        if written[1] == "narrow_limit_group" then
            found[#found + 1] = written
        end
    end
    return found
end

test("init leaves a group of the three named stages alone and says nothing", function()
    -- Run init with the three stages named on a board whose group holds exactly them
    local layout = wide_group_layout({ PROGRESS, REVIEW, VERIFY })
    local _, message, lines = run(layout, THREE_STAGES)

    -- Check it wrote no group change and said nothing about limit groups
    eq(message, nil)
    eq(narrow_writes(layout), {})
    eq(table.concat(lines, "\n"):find("limit group", 1, true), nil)
end)

test("init widens a two-column group to the three named stages at its limit", function()
    -- Run init with the three stages named on a board whose group holds two of them
    local layout = wide_group_layout({ PROGRESS, REVIEW })
    local first, message, lines = run(layout, THREE_STAGES)

    -- Check the group was set to all three at its own limit and the report names the added column
    eq(message, nil)
    eq(narrow_writes(layout), { { "narrow_limit_group", "g1", `{PROGRESS},{REVIEW},{VERIFY}`, 7 } })
    local said = `widened limit group to {PROGRESS}, {REVIEW} and {VERIFY}, added {VERIFY}`
    ok(table.concat(lines, "\n"):find(said, 1, true), table.concat(lines, "\n"))

    -- Check it counts one change more than a board already holding the three, and a rerun is quiet
    local baseline = run(wide_group_layout({ PROGRESS, REVIEW, VERIFY }), THREE_STAGES)
    eq(first, baseline + 1)
    local second, _, again = run(layout, THREE_STAGES)
    eq(second, 0)
    eq(again, {})
end)

test("init names both the added and the dropped column when it sets a group", function()
    -- Run init with the three stages named on a board whose group holds Ready in place of Verify
    local READY = support.COLUMN_NAME.READY
    local layout = wide_group_layout({ PROGRESS, REVIEW, READY })
    local _, _, lines = run(layout, THREE_STAGES)

    -- Check the one write and the report that names both columns
    eq(#narrow_writes(layout), 1)
    local said =
        `set limit group to {PROGRESS}, {REVIEW} and {VERIFY}, added {VERIFY}, dropped {READY}`
    ok(table.concat(lines, "\n"):find(said, 1, true), table.concat(lines, "\n"))
end)

test("init creates the limit group over the three named stages", function()
    -- Run init on a missing board with the three stages named
    local layout = fake_layout({ exists = false })
    local _, _, lines = run(layout, THREE_STAGES)

    -- Check the group holds the three columns and the report names them
    eq(
        layout.state.groups[1].column_names,
        { support.COLUMN_NAME.PROGRESS, support.COLUMN_NAME.REVIEW, support.COLUMN_NAME.VERIFY }
    )
    local said = `created limit group {PROGRESS}, {REVIEW} and {VERIFY} at 4`
    ok(table.concat(lines, "\n"):find(said, 1, true), table.concat(lines, "\n"))
end)

local function limits_project(stages)
    return table.concat({
        "[board]",
        'backend = "pomb"',
        'name = "demo"',
        "",
        "[board.limits]",
        "stages = " .. stages,
        "",
    }, "\n")
end

test("init reads board.limits stages from the project file and widens the group", function()
    -- Name the three stages in the project file and give the board its two-column group
    local root, home, tmp =
        sandbox({ project = limits_project('["progress", "review", "verify"]') })

    -- Run init and check the patch holds the three columns at the group's limit
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 0, out)
    ok(
        calls_of(root):find(
            '-X PATCH --data-raw {"column_ids":["col-InProgress","col-Review","col-Verify"],"limit":4} '
                .. "https://pomb.example/api/boards/board-1/limit-groups/g1",
            1,
            true
        ),
        calls_of(root)
    )
    ok(out:find(`widened limit group to {PROGRESS}, {REVIEW} and {VERIFY}`, 1, true), out)
end)

test("init leaves an HTTP group of the three named stages alone", function()
    -- Name the three stages and give the board a group that holds them
    local root, home, tmp =
        sandbox({ project = limits_project('["progress", "review", "verify"]') })
    local wide = detail():gsub(
        '"column_ids":%b[]',
        '"column_ids":["col-InProgress","col-Review","col-Verify"]'
    )
    assert(fs.write(root .. "/detail.json", wide))

    -- Run init and check no limit group was written
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 0, out)
    eq(calls_of(root):find("/limit-groups", 1, true), nil)
    eq(out:find("limit group", 1, true), nil)
end)

test("init refuses board.limits stages that name an unknown stage word", function()
    -- Name a word that is not a stage
    local root, home, tmp = sandbox({ project = limits_project('["progress", "qa"]') })

    -- Run init and check it refuses before any write and names the word
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 1, out)
    ok(
        out:find(
            "The stage `qa` in the `stages` setting of `[board.limits]` is not a stage word in `.dev/config.toml`.",
            1,
            true
        ),
        out
    )
    eq(writes(root), 0)
end)

test("init refuses board.limits stages that name the waiting stage, which has no limit", function()
    -- Name the waiting stage beside progress
    local root, home, tmp = sandbox({
        project = limits_project('["progress", "' .. WAITING_STAGE .. '"]'),
    })

    -- Run init and check it refuses before any write and says the stage has no limit
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 1, out)
    ok(out:find("The stage `waiting` in the `stages` setting", 1, true), out)
    ok(out:find("has no limit in `.dev/config.toml`", 1, true), out)
    eq(writes(root), 0)
end)

test("init refuses board.limits stages that hold a value that is not a word", function()
    -- Name a number in the list
    local root, home, tmp = sandbox({ project = limits_project('["progress", 1]') })

    -- Run init and check it refuses before any write and names the value
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 1, out)
    ok(out:find("The stage `1` in the `stages` setting of `[board.limits]`", 1, true), out)
    eq(writes(root), 0)
end)

test("init refuses board.limits stages that leave out progress", function()
    -- Name stages without progress
    local root, home, tmp = sandbox({ project = limits_project('["review", "verify"]') })

    -- Run init and check it refuses before any write and names the stage
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 1, out)
    ok(
        out:find(
            "The `stages` setting of `[board.limits]` must list the stage `progress` in `.dev/config.toml`.",
            1,
            true
        ),
        out
    )
    eq(writes(root), 0)
end)

test("init refuses board.limits stages that is not a list of words", function()
    -- Name a single string in place of a list
    local root, home, tmp = sandbox({ project = limits_project('"progress"') })

    -- Run init and check it refuses before any write
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 1, out)
    ok(
        out:find(
            "The `stages` setting of `[board.limits]` must be a list of stage words in `.dev/config.toml`.",
            1,
            true
        ),
        out
    )
    eq(writes(root), 0)
end)

local LANES_PROJECT = table.concat({
    "[board]",
    'backend = "pomb"',
    'name = "demo"',
    'lanes = ["Parity", "Fixes", "Features"]',
    "",
}, "\n")
local NO_ROLES_GRANT = '403|{"code":"permission_denied","message":"no",'
    .. '"permission":"roles.grant","board_id":null}\n'

local function with_lanes(root, json)
    local text = detail():gsub('"swimlanes":%[%]', '"swimlanes":' .. json, 1)
    assert(fs.write(root .. "/detail.json", text))
end

test("init creates the lanes the board config lists", function()
    -- Run init on a project whose config lists three lanes
    local root, home, tmp = sandbox({ project = LANES_PROJECT })
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 0, out)
    eq(
        out,
        table.concat({
            UNCHANGED_LINE,
            'created lane "Parity"',
            'created lane "Fixes"',
            'created lane "Features"',
            "board demo: 3 changes",
            "",
        }, "\n")
    )

    -- Check the lanes were posted in the order listed
    local calls = calls_of(root)
    local at = 1
    for _, lane in ipairs({ "Parity", "Fixes", "Features" }) do
        local body = '{"board_id":"board-1","name":"' .. lane .. '"}'
        local sent = "--data-raw " .. body .. " https://pomb.example/api/swimlanes"
        local from = calls:find(sent, at, true)
        ok(from, calls)
        at = from + 1
    end

    -- Check one write per lane went out under the lead token
    eq(writes(root), 3)
    eq(stdin_of(root), 'header = "Authorization: Bearer ' .. TOKEN .. '"\n')
end)

test("init leaves the lanes that exist alone", function()
    -- Run init on a board that holds two of the three lanes
    local root, home, tmp = sandbox({ project = LANES_PROJECT })
    with_lanes(root, '[{"id":"l1","name":"parity"},{"id":"l2","name":"Fixes"}]')
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 0, out)
    eq(
        out,
        table.concat({
            UNCHANGED_LINE,
            'created lane "Features"',
            "board demo: 1 change",
            "",
        }, "\n")
    )
    eq(writes(root), 1)

    -- Run init on a board that holds all three and check it writes nothing
    root, home, tmp = sandbox({ project = LANES_PROJECT })
    with_lanes(
        root,
        '[{"id":"l1","name":"Parity"},{"id":"l2","name":"Fixes"},{"id":"l3","name":"Features"}]'
    )
    out = dev(root, home, tmp, { "board", "init" })
    eq(out, STANDARD_OUT)
    eq(writes(root), 0)
end)

test("init warns when the first lane is not in the lanes list", function()
    -- Expect the warning after the new lanes on a Pomb board with an unlisted first lane
    local root, home, tmp = sandbox({ project = LANES_PROJECT })
    with_lanes(root, '[{"id":"l1","name":"Default"}]')
    local out, code, errors = dev_split(root, home, tmp, { "board", "init" })
    eq(code, 0, out)
    eq(
        out,
        table.concat({
            UNCHANGED_LINE,
            'created lane "Parity"',
            'created lane "Fixes"',
            'created lane "Features"',
            "board demo: 3 changes",
            "",
        }, "\n")
    )
    eq(
        errors,
        'The first lane "Default" is not in the [board] lanes list. '
            .. "Cards filed without --lane land in it. "
            .. "Delete or reorder it in the Pomb UI.\n"
    )

    -- Expect no warning from a local board, even with an unlisted first lane
    local lines, warnings = {}, {}
    local layout = fake_layout({ columns = template_columns(), lanes = { "Default", "Parity" } })
    initboard.run(layout, "demo", function(line: string)
        lines[#lines + 1] = line
    end, {
        lanes = { "Parity" },
        warn_first_lane = false,
        warn = function(line: string)
            warnings[#warnings + 1] = line
        end,
    })
    eq(warnings, {})
    for _, line in ipairs(lines) do
        eq(line:find("first lane", 1, true), nil, line)
    end

    -- Expect no warning without a lanes list, even with an unlisted first lane
    local plain_root, plain_home, plain_tmp = sandbox()
    with_lanes(plain_root, '[{"id":"l1","name":"Default"}]')
    local plain_out, plain_code = dev(plain_root, plain_home, plain_tmp, { "board", "init" })
    eq(plain_code, 0, plain_out)
    eq(plain_out, STANDARD_OUT)
end)

test("init stays silent when the first lane is listed", function()
    -- Give the board a first lane that the config lists
    local root, home, tmp = sandbox({ project = LANES_PROJECT })
    with_lanes(root, '[{"id":"l1","name":"parity"},{"id":"l2","name":"Extra"}]')

    -- Run init and check it creates only the missing lanes
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 0, out)
    eq(
        out,
        table.concat({
            UNCHANGED_LINE,
            'created lane "Fixes"',
            'created lane "Features"',
            "board demo: 2 changes",
            "",
        }, "\n")
    )
end)

test("a worker token is refused a lane", function()
    -- Run an admin init on a project whose config lists lanes
    local root, home, tmp = sandbox({ project = LANES_PROJECT })
    local out, code = dev(root, home, tmp, { "board", "init", "--admin" })

    -- Check the run names the missing permission and posts no lane
    eq(code, 1, out)
    ok(out:find("swimlanes.create", 1, true), out)
    ok(out:find("lead token", 1, true), out)
    eq(calls_of(root):find("/api/swimlanes", 1, true), nil)
    eq(writes(root), 0)
end)

test("init-lead-without-roles-grant-creates-lanes", function()
    -- Run init on a lanes project whose token may not grant roles
    local root, home, tmp = sandbox({ project = LANES_PROJECT, roles = NO_ROLES_GRANT })
    local out, code, errors = dev_split(root, home, tmp, { "board", "init" })
    eq(code, 0, out)

    -- Check every lane was posted
    local calls = calls_of(root)
    for _, lane in ipairs({ "Parity", "Fixes", "Features" }) do
        local body = '{"board_id":"board-1","name":"' .. lane .. '"}'
        local sent = "--data-raw " .. body .. " https://pomb.example/api/swimlanes"
        ok(calls:find(sent, 1, true), calls)
    end

    -- Check the report names the lanes and the warning names the roles step
    eq(
        out,
        table.concat({
            'created lane "Parity"',
            'created lane "Fixes"',
            'created lane "Features"',
            "board demo: 3 changes",
            "",
        }, "\n")
    )
    eq(errors, "The agent roles are left for `dev board init --admin`.\n")
end)

test("init-lead-without-roles-grant-names-the-roles-step", function()
    -- Refuse the roles step on the roles.grant permission
    local layout = fake_layout({ columns = template_columns() })
    function layout:add_roles()
        return nil,
            board.transport_refusal(board.TransportReason.DENIED, { permission = "roles.grant" }),
            "roles.grant"
    end

    -- Run init and check it carries on with a warning naming the step
    local changes, message, _, warnings = run(layout)
    eq(message, nil)
    ok(changes > 0)
    eq(warnings, { "The agent roles are left for `dev board init --admin`." })
end)

test("init-lead-roles-read-fails-names-the-failure", function()
    -- Refuse the roles post and the roles list read
    local root, home, tmp = sandbox({ project = LANES_PROJECT, roles = NO_ROLES_GRANT })
    assert(
        fs.write(
            root .. "/rolelist.fail",
            '403|{"code":"permission_denied","message":"no","permission":"settings.read",'
                .. '"board_id":null}\n'
        )
    )
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 0, out)

    -- Check the report names the read failure and the post still went out
    ok(out:find("Agent roles were not checked. The roles list could not be read. ", 1, true), out)
    ok(out:find("settings.read", 1, true), out)
    eq(out:find("left for `dev board init --admin`", 1, true), nil, out)
    eq(roles_posts(root) ~= nil, true, calls_of(root))
end)

test("init-lead-roles-list-that-is-not-a-list-names-the-fallback", function()
    -- Make the roles list a string and refuse the roles post
    local root, home, tmp = sandbox({
        project = LANES_PROJECT,
        roles = NO_ROLES_GRANT,
        rolelist = '"nope"',
    })
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 0, out)

    -- Check the report names the fallback
    ok(
        out:find(
            "Agent roles were not checked. The roles list could not be read. "
                .. "Pomb sent a roles list dev cannot read.",
            1,
            true
        ),
        out
    )
end)

test("init-lead-roles-missing-after-a-read-still-names-the-admin-step", function()
    -- Leave one role off the board and refuse the roles post
    local root, home, tmp = sandbox({
        project = LANES_PROJECT,
        roles = NO_ROLES_GRANT,
        rolelist = granted_roles("verifier"),
    })
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 0, out)

    -- Check the report names the admin step and not a read failure
    ok(out:find("The agent roles are left for `dev board init --admin`.\n", 1, true), out)
    eq(out:find("could not be read", 1, true), nil, out)
end)

test("init refuses a lanes value that is not a list", function()
    -- Give the project config a lanes value that is a string
    local root, home, tmp = sandbox({
        project = table.concat({
            "[board]",
            'backend = "pomb"',
            'name = "demo"',
            'lanes = "Parity"',
            "",
        }, "\n"),
    })

    -- Run init and check it refuses before any write
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 1, out)
    ok(out:find(LANES_DIE, 1, true), out)
    eq(writes(root), 0)
end)

test("init refuses a lane name that is empty", function()
    -- Give the project config a lanes list with an empty name
    local root, home, tmp = sandbox({
        project = table.concat({
            "[board]",
            'backend = "pomb"',
            'name = "demo"',
            'lanes = [""]',
            "",
        }, "\n"),
    })

    -- Run init and check it refuses before any write
    local out, code = dev(root, home, tmp, { "board", "init" })
    eq(code, 1, out)
    ok(out:find(LANES_DIE, 1, true), out)
    eq(writes(root), 0)
end)

local DRY_SUFFIX = " (dry run, nothing written)"

---List every request the server got that is not a GET, one line each.
local function mutations(root)
    local found = {}
    for line in SERVERS[root]:requests():gmatch("[^\n]+") do
        local method = line:match("^(%u+) %S+ body=")
        if method and method ~= "GET" then
            found[#found + 1] = line
        end
    end
    return found
end

test("init --dry-run prints the lines a real run prints and sends no write", function()
    -- Dry run an old board that needs many changes
    local root, home, tmp = old_board()
    assert(fs.write(root .. "/rolelist.json", granted_roles()))
    local dry, dry_code = dev(root, home, tmp, { "board", "init", "--dry-run" })
    eq(dry_code, 0, dry)
    eq(mutations(root), {})

    -- Check the lines it printed are the ones a real run prints
    ok(dry:find(`moved column {support.COLUMN_NAME.ICEBOX} to position 0\n`, 1, true), dry)
    ok(dry:find(DRY_SUFFIX .. "\n", 1, true), dry)
    local real, real_code = dev(root, home, tmp, { "board", "init" })
    eq(real_code, 0, real)
    ok(#mutations(root) > 0)
    eq((dry:gsub(DRY_SUFFIX:gsub("%p", "%%%0"), "")), real)
end)

test("init --dry-run on a board at the standard says nothing changed and writes nothing", function()
    -- Dry run a board that already follows the standard
    local root, home, tmp = sandbox({ rolelist = granted_roles() })
    local out, code = dev(root, home, tmp, { "board", "init", "--dry-run" })

    -- Check the nothing-changed line and no write
    eq(code, 0, out)
    eq(out, STANDARD_OUT)
    eq(mutations(root), {})
end)

test("init --dry-run carries the columns it would add into the later steps", function()
    -- Dry run a board that has a Backlog column and nothing else
    local root, home, tmp = sandbox()
    assert(
        fs.write(
            root .. "/detail.json",
            '{"id":"board-1","name":"demo","swimlanes":[],'
                .. '"columns":[{"id":"col-Backlog","name":"Backlog","is_done":false}]}'
        )
    )
    local out, code = dev(root, home, tmp, { "board", "init", "--dry-run" })

    -- Check each column is added and none is missing afterwards
    eq(code, 0, out)
    local names = support.COLUMN_NAME
    ok(out:find(`added column {names.ICEBOX}\n`, 1, true), out)
    ok(out:find(`added column {names.DONE}\n`, 1, true), out)
    ok(
        out:find(`marked {names.BLOCKED} as the column of cards waiting on an answer\n`, 1, true),
        out
    )
    eq(out:find("still has no", 1, true), nil, out)
    eq(mutations(root), {})
end)

test("init --dry-run shows a renamed column to the steps after it", function()
    -- Dry run a board that holds In Review and lacks Waiting
    local root, home, tmp = sandbox({ rolelist = granted_roles() })
    local parts = {}
    for _, name in ipairs(STANDARD) do
        if name == support.COLUMN_NAME.REVIEW then
            name = support.COLUMN_NAME.IN_REVIEW
        end
        parts[#parts + 1] = column_json(name)
    end
    assert(fs.write(root .. "/detail.json", DETAIL .. table.concat(parts, ",") .. "]}"))
    local out, code = dev(root, home, tmp, { "board", "init", "--dry-run" })

    -- Check the rename and the added Waiting column both show, and nothing fails
    eq(code, 0, out)
    local names = support.COLUMN_NAME
    ok(out:find(`renamed column {names.IN_REVIEW} to {names.REVIEW}\n`, 1, true), out)
    ok(out:find(`added column {WAITING}\n`, 1, true), out)
    eq(out:find("still has no", 1, true), nil, out)
    eq(mutations(root), {})
end)

test("init --dry-run warns and goes on when the roles list is unreadable", function()
    -- Make the roles list answer 500
    local root, home, tmp = sandbox()
    assert(fs.write(root .. "/rolelist.fail", '500|{"message":"boom"}'))
    local out, code = dev(root, home, tmp, { "board", "init", "--dry-run" })

    -- Check the warning, the exit code and that nothing was written
    eq(code, 0, out)
    ok(out:find("Agent roles were not checked. The roles list could not be read.", 1, true), out)
    eq(mutations(root), {})
end)

test("init --dry-run --admin reads with the lead token and signs in nowhere", function()
    -- Dry run with --admin
    local root, home, tmp = sandbox({ rolelist = granted_roles() })
    local out, code = dev(root, home, tmp, { "board", "init", "--admin", "--dry-run" })

    -- Check it says so, never opens a sign-in and sends the lead token
    eq(code, 0, out)
    ok(out:find("Dry run: reading with the lead token and signing in as no admin.", 1, true), out)
    eq(polls_of(root), 0)
    eq(SERVERS[root]:requests():find("/api/v1/auth/device", 1, true), nil)
    eq(stdin_of(root), 'header = "Authorization: Bearer ' .. TOKEN .. '"\n')
    eq(mutations(root), {})
end)

test("init --dry-run needs the lead token even with --admin", function()
    -- Dry run with no lead token configured
    local root, home, tmp = sandbox({
        user = table.concat({ "[board.pomb]", 'url = "http://127.0.0.1:1"', "" }, "\n"),
    })
    local out, code = dev(root, home, tmp, { "board", "init", "--admin", "--dry-run" })

    -- Check it names the setting and sends nothing
    eq(code, 1, out)
    ok(out:find("`lead_token` setting of `[board.pomb]` is not set", 1, true), out)
    ok(out:find("`file:` or `sops:` reference, since a dry run", 1, true), out)
    eq(mutations(root), {})
end)

test("init --dry-run on a missing board says it is made and previews no more", function()
    -- Dry run on a Pomb that lists no board
    local root, home, tmp = sandbox()
    assert(fs.write(root .. "/boards.json", "[]"))
    local out, code = dev(root, home, tmp, { "board", "init", "--dry-run" })

    -- Check the made-board line, the note and no write
    eq(code, 0, out)
    ok(out:find("created board demo\n", 1, true), out)
    ok(out:find("so the steps after making it are not previewed.", 1, true), out)
    ok(out:find("board demo: 1 change" .. DRY_SUFFIX .. "\n", 1, true), out)
    eq(mutations(root), {})
end)

test("init --dry-run names the roles the board lacks", function()
    -- Dry run with one role off the board
    local root, home, tmp = sandbox({ rolelist = granted_roles("verifier") })
    local out, code = dev(root, home, tmp, { "board", "init", "--dry-run" })

    -- Check it names that role and sends no roles post
    eq(code, 0, out)
    ok(out:find("created agent roles verifier\n", 1, true), out)
    eq(mutations(root), {})
end)

local LOCK_LINE = `locked the outcomes of {support.COLUMN_NAME.READY}`

---Unlock the outcomes of the Ready column alone in the board detail.
local function unlock_ready(root)
    local ready = column_json(support.COLUMN_NAME.READY)
    local unlocked = ready:gsub('"outcomes_locked":true', '"outcomes_locked":false')
    local text = detail()
    local from, to = text:find(ready, 1, true)
    assert(from, "the detail holds no Ready column")
    assert(fs.write(root .. "/detail.json", text:sub(1, from - 1) .. unlocked .. text:sub(to + 1)))
end

test("init --dry-run of a lone outcome lock prints the lock and counts one change", function()
    -- Dry run a board whose only missing change is the lock on Ready
    local root, home, tmp = sandbox({ rolelist = granted_roles() })
    unlock_ready(root)
    local out, code = dev(root, home, tmp, { "board", "init", "--dry-run" })

    -- Check the lock line, the count of one and no write
    eq(code, 0, out)
    eq(
        out,
        table.concat({ LOCK_LINE, UNCHANGED_LINE, `board demo: 1 change{DRY_SUFFIX}`, "" }, "\n")
    )
    eq(mutations(root), {})
end)

test("init real run of a lone outcome lock prints the same lock and counts one change", function()
    -- Run a board whose only missing change is the lock on Ready
    local root, home, tmp = sandbox()
    unlock_ready(root)
    local out, code = dev(root, home, tmp, { "board", "init" })

    -- Check the lock line, the count of one and one write
    eq(code, 0, out)
    eq(out, table.concat({ LOCK_LINE, UNCHANGED_LINE, "board demo: 1 change", "" }, "\n"))
    eq(writes(root), 1)
end)

---Count the lines a run printed before its summary that report a change.
local function change_lines(out)
    local count = 0
    for line in out:gmatch("[^\n]+") do
        if line ~= UNCHANGED_LINE and not line:find("^board demo: ") then
            count = count + 1
        end
    end
    return count
end

test("init change lines equal the summary count, dry and real", function()
    -- Dry run and then run an old board that needs many changes
    local root, home, tmp = old_board()
    assert(fs.write(root .. "/rolelist.json", granted_roles()))
    local dry, dry_code = dev(root, home, tmp, { "board", "init", "--dry-run" })
    eq(dry_code, 0, dry)
    local real, real_code = dev(root, home, tmp, { "board", "init" })
    eq(real_code, 0, real)

    -- Check each run printed as many change lines as its summary counts
    for _, out in ipairs({ dry, real }) do
        local count = tonumber(out:match("board demo: (%d+) changes"))
        ok(count and count > 1, out)
        eq(change_lines(out), count, out)
    end
end)

test("init --dry-run is refused on a local board", function()
    -- Run it on a local board
    local root, home, tmp = sandbox({
        project = table.concat({ "[board]", 'backend = "local"', 'name = "demo"', "" }, "\n"),
    })
    local out, code = dev(root, home, tmp, { "board", "init", "--dry-run" })

    -- Check the usage error
    eq(code, 2, out)
    ok(out:find("--dry-run applies to a Pomb board, not a local one", 1, true), out)
end)

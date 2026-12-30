--!strict
local core = require("@dev/board/core")
local json = require("@dev/json")
local pombroles = require("@dev/board/pombroles")
local shape = require("@dev/shape")
local text = require("@dev/text")

---The calls that find, read and change the layout of a board and check the admin token for init.
local M = {}

type Doc = shape.Doc

local rows = shape.rows
local present = json.present

local CONFLICT = 409
local FORBIDDEN = 403
local NOT_FOUND = 404
local EXCEEDS_GRANT = pombroles.CODES.EXCEEDS_GRANT
local PERMISSION_DENIED = pombroles.CODES.PERMISSION_DENIED
local QUOTA_EXCEEDED = pombroles.CODES.QUOTA_EXCEEDED
local ROLES_LIST_PATH = pombroles.ROLES_PATH
local ROLES_PATH = "/api/v1/agent-roles/standard"
local TEMPLATE = "agent project"
local ROLES_GRANT = "roles.grant"
local ROLES_UNREADABLE = "roles.unreadable"
local ADMIN = "admin"
local ALL_BOARDS = "all"
local NEEDS_LEAD_LANE = "Making a lane needs swimlanes.create, which only the lead token holds. "
    .. "Set [board.pomb] lead_token in ~/.config/dev/config.toml, "
    .. "then run `dev board init` without `--admin`."

---The path that says who the token is.
M.WHOAMI_PATH = "/api/v1/auth/whoami"

---The path that lists the permissions the server knows.
M.PERMISSIONS_PATH = "/api/v1/auth/permissions"

---The role a seat is made with.
M.SEAT_ROLE = "reviewer"

---The permission whose lack refuses a seat change.
M.SEATS_MANAGE = "seats.manage"

---The keys of the standard agent roles a board grants.
M.STANDARD_ROLE_KEYS = { "planner", "implementer", "reviewer", "verifier", "release", "lead" }

local function checks_definition(): Doc
    return {
        key = core.field_key(core.CHECKS_FIELD),
        label = "Checks",
        kind = "table",
        required = true,
        columns = {
            { key = core.CHECKS_RUN, label = "Run", kind = "text", options = {}, required = true },
            {
                key = "on",
                label = "On",
                kind = "multiselect",
                options = { "local" },
                required = false,
            },
        },
    }
end

type CardField = {
    ---the field's label
    label: string,
    ---the field's kind
    kind: string,
    ---the words the field offers
    options: { string },
}

---The definitions of the allow, tests and files card fields, by name
local CARD_FIELDS: { [string]: CardField } = {
    [core.ALLOW_FIELD] = { label = "Allow", kind = "multiselect", options = core.ALLOW_WORDS },
    [core.TESTS_FIELD] = { label = "Tests", kind = "multiline", options = {} },
    [core.FILES_FIELD] = { label = "Files", kind = "multiline", options = {} },
}

---What the calls need from a Pomb backend.
export type Calls = {
    ---the name of the board
    name: string,
    ---whether the token is the lead token
    lead: boolean?,
    ---send a request, answering the reply, why it failed, the HTTP status and the refusal body
    request: (
        method: string,
        path: string,
        body: Doc?
    ) -> (unknown?, string?, number?, unknown?),
    ---the object a request answers, the reason it did not, the HTTP status and the refusal body
    object: (
        method: string,
        path: string,
        body: Doc?
    ) -> (Doc?, string?, number?, unknown?),
    ---the objects of the JSON list a request answers
    rows: (method: string, path: string) -> ({ Doc }?, string?),
    ---the summaries of the cards in the given columns, or in all of them
    summaries: (id: string, columns: { string }?) -> ({ Doc }?, string?),
    ---the fields of a board
    fields: (id: string) -> ({ Doc }?, string?),
    ---the name of the role the token holds
    role: () -> string?,
    ---read the board's detail once
    load: () -> (boolean?, string?),
    ---the id of the column of a name
    column_id: (name: string) -> string?,
    ---the board's id, found by name once
    board_id: () -> (string?, string?),
    ---the board's id when it is known
    id: () -> string?,
}

---Check that the token in use is an admin token, on either server shape.
---
---A server that reports a `scope` is admin when it says so. A server that
---reports `permissions` and `boards` is admin when the token holds every
---permission the catalog lists for the admin preset and is assigned all boards.
---@param calls the calls to Pomb
---@return whether the token is admin
---@return why not, or why it could not be read
function M.admin(calls: Calls): (boolean?, string?)
    local who, message = calls.object("GET", M.WHOAMI_PATH)
    if not who then
        return nil, message
    end
    if type(who.permissions) ~= "table" then
        local scope = shape.text(present(who.scope)) or "none"
        if scope ~= ADMIN then
            return nil, "The approved token has the " .. scope .. " scope, init needs admin."
        end
        return true, nil
    end
    local catalog
    catalog, message = calls.rows("GET", M.PERMISSIONS_PATH)
    if not catalog then
        return nil, message
    end
    local held: { [string]: boolean } = {}
    for _, name in ipairs(shape.words(who.permissions)) do
        held[name] = true
    end
    local missing: { string } = {}
    local wanted = 0
    for _, entry in ipairs(catalog) do
        local entry_name = shape.text(present(entry.name))
        if entry_name and text.contains(shape.words(entry.presets), ADMIN) then
            wanted = wanted + 1
            if not held[entry_name] then
                missing[#missing + 1] = entry_name
            end
        end
    end
    if wanted == 0 then
        return nil, "The permission catalog lists no admin preset, so the token cannot be checked."
    end
    if #missing > 0 then
        return nil,
            "The approved token lacks the "
                .. table.concat(missing, ", ")
                .. " permission, init needs the admin preset."
    end
    if who.boards ~= ALL_BOARDS then
        return nil, "The approved token is assigned only some boards, init needs all of them."
    end
    return true, nil
end

---Say why the board is not in the list the token sees.
---
---A server that reports the token's boards may be hiding the board by
---assignment, which looks the same as a board that does not exist.
---@param calls the calls to Pomb
---@return the reason
function M.missing(calls: Calls): string
    local name = calls.name
    local who = calls.object("GET", M.WHOAMI_PATH)
    if who and type(who.boards) == "table" then
        local names: { string } = {}
        for _, entry in ipairs(rows(who.boards)) do
            names[#names + 1] = tostring(present(entry.name) or present(entry.id))
        end
        return core.transport_refusal(
            core.TransportReason.UNLISTED_BOARD,
            { name = name, names = names }
        )
    end
    return core.transport_refusal(core.TransportReason.NO_BOARD, { name = name })
end

---Find the board's id by name, asking once.
---@param calls the calls to Pomb
---@return the board's id
---@return why it cannot be found
function M.board_id(calls: Calls): (string?, string?)
    local boards, message = calls.rows("GET", "/api/boards")
    if not boards then
        return nil, message
    end
    for _, entry in ipairs(boards) do
        local entry_id = shape.text(entry.id)
        if entry.name == calls.name and entry_id then
            return entry_id, nil
        end
    end
    return nil, M.missing(calls)
end

---Tell whether the board exists.
---@param calls the calls to Pomb
---@return the board's id when it is listed, nil when it is not or the list could not be read
---@return why the list could not be read
function M.find(calls: Calls): (string?, string?)
    local boards, message = calls.rows("GET", "/api/boards")
    if not boards then
        return nil, message
    end
    for _, entry in ipairs(boards) do
        local entry_id = shape.text(entry.id)
        if entry.name == calls.name and entry_id then
            return entry_id, nil
        end
    end
    return nil, nil
end

---What making the board answered.
export type Made = {
    ---the template used
    used: string?,
    ---the new board's id
    id: string?,
}

---Make the board.
---@param calls the calls to Pomb
---@return the template used and the new board's id, nil when the board was not made
---@return why it was not made
function M.create(calls: Calls): (Made?, string?)
    local templates, message = calls.rows("GET", "/api/templates")
    if not templates then
        return nil, message
    end
    local body: { [string]: unknown } = { name = calls.name }
    local used: string?
    for _, template in ipairs(templates) do
        if template.name == TEMPLATE then
            body.template_id = template.id
            used = shape.text(template.name)
        end
    end
    local made
    made, message = calls.object("POST", "/api/boards", body)
    if not made then
        return nil, message
    end
    return { used = used, id = shape.text(made.id) }, nil
end

---Read the columns, colors, cards, fields and lanes of the board.
---@param calls the calls to Pomb
---@return the layout
---@return why it could not be read
function M.read(calls: Calls): (core.LayoutState?, string?)
    local id, message = calls.board_id()
    if not id then
        return nil, message
    end
    local detail
    detail, message = calls.object("GET", "/api/boards/" .. id)
    if not detail then
        return nil, message
    end
    local palette
    palette, message = calls.rows("GET", "/api/boards/" .. id .. "/colors")
    if not palette then
        return nil, message
    end
    local tasks
    tasks, message = calls.summaries(id, nil)
    if not tasks then
        return nil, message
    end
    local fields
    fields, message = calls.fields(id)
    if not fields then
        return nil, message
    end
    local has_checks = false
    local card_fields: { [string]: boolean } = {}
    for _, item in ipairs(fields) do
        has_checks = has_checks or item.key == core.field_key(core.CHECKS_FIELD)
        for name in pairs(CARD_FIELDS) do
            if item.key == core.field_key(name) then
                card_fields[name] = true
            end
        end
    end
    local columns: { core.LayoutColumn } = {}
    local colors: { core.LayoutColor } = {}
    local cards: { { id: string, name: string, color_id: string? } } = {}
    for _, column in ipairs(rows(detail.columns)) do
        local column_id, column_name = shape.text(column.id), shape.text(column.name)
        if column_id == nil or column_name == nil then
            continue
        end
        local stage = shape.text(column.stage)
        columns[#columns + 1] = {
            id = column_id,
            name = column_name,
            is_done = column.is_done == true,
            is_blocked = if type(column.is_blocked) == "boolean" then column.is_blocked else nil,
            stage = if stage ~= "" then stage else nil,
            outcomes_locked = if type(column.outcomes_locked) == "boolean"
                then column.outcomes_locked
                else nil,
        }
    end
    for _, color in ipairs(palette) do
        local color_id, value = shape.text(color.id), shape.text(color.value)
        local label = shape.text(color.label)
        if color_id and value and label then
            colors[#colors + 1] = {
                id = color_id,
                value = value,
                label = label,
                description = shape.text(color.description) or "",
                is_default = color.is_default == true,
                enabled = color.enabled ~= false,
            }
        end
    end
    for _, task in ipairs(tasks) do
        local task_id, task_name = shape.text(task.id), shape.text(task.name)
        if task_id and task_name then
            cards[#cards + 1] = {
                id = task_id,
                name = task_name,
                color_id = shape.text(present(task.color_id)),
            }
        end
    end
    local lanes: { string } = {}
    for _, lane in ipairs(rows(detail.swimlanes)) do
        local lane_name = shape.text(lane.name)
        if lane_name then
            lanes[#lanes + 1] = lane_name
        end
    end
    return {
        columns = columns,
        colors = colors,
        cards = cards,
        has_checks = has_checks,
        card_fields = card_fields,
        lanes = lanes,
    },
        nil
end

---Make a swimlane on the board.
---@param calls the calls to Pomb
---@param name the lane's name
---@return whether the lane was made
---@return why it was not
function M.add_lane(calls: Calls, name: string): (boolean?, string?)
    if not calls.lead then
        return nil, NEEDS_LEAD_LANE
    end
    local id, message = calls.board_id()
    if not id then
        return nil, message
    end
    local made
    made, message = calls.request("POST", "/api/swimlanes", { board_id = id, name = name })
    if not made then
        return nil, message
    end
    return true, nil
end

---Make the checks field on the board.
---@param calls the calls to Pomb
---@return whether the field was made
---@return why it was not
function M.add_checks_field(calls: Calls): (boolean?, string?)
    local id, message = calls.board_id()
    if not id then
        return nil, message
    end
    local made
    made, message = calls.request("POST", "/api/boards/" .. id .. "/fields", checks_definition())
    if not made then
        return nil, message
    end
    return true, nil
end

---Make a card field on the board.
---@param calls the calls to Pomb
---@param name the field's name
---@return whether the field was made
---@return why it was not
function M.add_card_field(calls: Calls, name: string): (boolean?, string?)
    local definition = CARD_FIELDS[name]
    if not definition then
        return nil, "No card field is named " .. tostring(name) .. "."
    end
    local id, message = calls.board_id()
    if not id then
        return nil, message
    end
    local made
    made, message = calls.request("POST", "/api/boards/" .. id .. "/fields", {
        key = core.field_key(name),
        label = definition.label,
        kind = definition.kind,
        options = definition.options,
        required = false,
    })
    if not made then
        return nil, message
    end
    return true, nil
end

---Read the label settings of the board.
---@param calls the calls to Pomb
---@return the settings
---@return why they could not be read
---@return the path they are written to
function M.label_settings(calls: Calls): (Doc?, string?, string?)
    local id, message = calls.board_id()
    if not id then
        return nil, message, nil
    end
    local path = "/api/boards/" .. id .. "/label-settings"
    local current
    current, message = calls.object("GET", path)
    if not current then
        return nil, message or "Pomb sent label settings that dev cannot read.", nil
    end
    return current, nil, path
end

local function held_labels(current: Doc): { [string]: boolean }
    local held: { [string]: boolean } = {}
    for _, highlight in ipairs(rows(current.highlights)) do
        local label = shape.text(highlight.label)
        if label then
            held[label] = true
        end
    end
    return held
end

---Read the highlight labels the board holds.
---@param calls the calls to Pomb
---@return the labels held
---@return why they could not be read
function M.highlights(calls: Calls): ({ [string]: boolean }?, string?)
    local current, message = M.label_settings(calls)
    if not current then
        return nil, message
    end
    return held_labels(current), nil
end

---Add the highlights the board does not hold.
---@param calls the calls to Pomb
---@param wanted the highlights to hold
---@return the labels added, or false when the settings could not be written
---@return why they could not be added
function M.add_highlights(
    calls: Calls,
    wanted: { core.Highlight }
): ({ string } | false | nil, string?)
    local current, message, path = M.label_settings(calls)
    if not current or not path then
        return nil, message
    end
    local highlights: { Doc } = rows(current.highlights)
    local held = held_labels(current)
    local added: { string } = {}
    for _, highlight in ipairs(wanted) do
        if not held[highlight.label] then
            highlights[#highlights + 1] = { label = highlight.label, color = highlight.color }
            added[#added + 1] = highlight.label
        end
    end
    if #added == 0 then
        return added, nil
    end
    local put
    put, message = calls.request("PUT", path, {
        highlights = highlights,
        show_all = current.show_all == true,
        added = if type(current.added) == "table" then current.added else {},
    })
    if not put then
        return nil, message
    end
    return added, nil
end

---Read the standard roles granted on the board.
---@param calls the calls to Pomb
---@return the standard roles held
---@return why they could not be read
function M.roles_held(calls: Calls): ({ [string]: boolean }?, string?)
    local board_id, message = calls.board_id()
    if not board_id then
        return nil, message
    end
    local reply
    reply, message = calls.request("GET", ROLES_LIST_PATH)
    if type(reply) ~= "table" then
        return nil, message or "Pomb sent a roles list dev cannot read."
    end
    local held: { [string]: boolean } = {}
    for _, row in ipairs(rows(reply)) do
        local standard = shape.text(row.standard)
        for _, id in ipairs(shape.items(row.boards)) do
            if id == board_id and standard then
                held[standard] = true
            end
        end
    end
    return held, nil
end

---Tell whether every standard role is granted on the board.
---@param calls the calls to Pomb
---@return whether every standard role is held
---@return why the roles could not be read
function M.roles_granted(calls: Calls): (boolean, string?)
    local held, message = M.roles_held(calls)
    if not held then
        return false, message
    end
    for _, key in ipairs(M.STANDARD_ROLE_KEYS) do
        if not held[key] then
            return false, nil
        end
    end
    return true, nil
end

---Grant the standard roles on the board.
---@param calls the calls to Pomb
---@return the roles created, empty when all were held
---@return why they were not granted
---@return the permission the token lacks
function M.add_roles(calls: Calls): (({ string } | false)?, string?, string?)
    local id, message = calls.board_id()
    if not id then
        return nil, message, nil
    end
    local granted, unread = M.roles_granted(calls)
    if granted then
        return {}, nil, nil
    end
    local reply, status, doc
    reply, message, status, doc = calls.request("POST", ROLES_PATH, { boards = { id } })
    if not reply then
        if status == FORBIDDEN and shape.field(doc, "code") == EXCEEDS_GRANT then
            local role = calls.role()
            return nil,
                core.transport_refusal(
                    core.TransportReason.ROLES_NOT_HELD,
                    { role = role, name = calls.name, id = id }
                ),
                nil
        end
        local detail = shape.text(present(shape.field(doc, "message"))) or "no message"
        if status == NOT_FOUND then
            return nil,
                core.transport_refusal(
                    core.TransportReason.ROLES_NO_BOARD,
                    { name = calls.name, message = detail }
                ),
                nil
        end
        if status == CONFLICT and shape.field(doc, "code") == QUOTA_EXCEEDED then
            return nil,
                core.transport_refusal(core.TransportReason.ROLES_QUOTA, { message = detail }),
                nil
        end
        local no_grant = status == FORBIDDEN
            and shape.field(doc, "code") == PERMISSION_DENIED
            and shape.field(doc, "permission") == ROLES_GRANT
            and present(shape.field(doc, "board_id")) == nil
        if no_grant and unread then
            return nil, unread, ROLES_UNREADABLE
        end
        if no_grant then
            return nil, message, ROLES_GRANT
        end
        return nil, message, nil
    end
    local created: { string } = {}
    for _, entry in ipairs(shape.items(shape.field(reply, "created"))) do
        local named = if type(entry) == "table" then shape.field(entry, "name") else entry
        if type(named) == "string" then
            created[#created + 1] = named
        end
    end
    return created, nil, nil
end

---Read the seats of the board.
---@param calls the calls to Pomb
---@return the seats
---@return why they could not be read
---@return the HTTP status of a refusal
function M.board_seats(calls: Calls): ({ { name: string, role: string? } }?, string?, number?)
    local id, message = calls.board_id()
    if not id then
        return nil, message, nil
    end
    local reply, status
    reply, message, status = calls.object("GET", "/api/boards/" .. id .. "/seats")
    if not reply then
        return nil, message, status
    end
    local seats: { { name: string, role: string? } } = {}
    for _, seat in ipairs(rows(reply.seats)) do
        local name = shape.text(seat.name)
        if name then
            seats[#seats + 1] = { name = name, role = shape.text(seat.role) }
        end
    end
    return seats, nil, nil
end

---Add the seats the board does not hold.
---@param calls the calls to Pomb
---@param names the seats to hold
---@return the seats added
---@return why they were not added
---@return the permission the token lacks
function M.add_seats(calls: Calls, names: { string }): ({ string } | false | nil, string?, string?)
    local seats, message, status = M.board_seats(calls)
    if not seats then
        return nil, message, if status == FORBIDDEN then M.SEATS_MANAGE else nil
    end
    local path = "/api/boards/" .. tostring(calls.id()) .. "/seats"
    local held: { [string]: boolean } = {}
    for _, seat in ipairs(seats) do
        held[seat.name:lower()] = true
    end
    local reply
    local added: { string } = {}
    for _, name in ipairs(names) do
        if not held[name:lower()] then
            held[name:lower()] = true
            seats[#seats + 1] = { name = name, role = M.SEAT_ROLE }
            added[#added + 1] = name
        end
    end
    if #added == 0 then
        return added, nil, nil
    end
    reply, message, status = calls.request("PUT", path, { seats = seats })
    if not reply then
        return nil, message, if status == FORBIDDEN then M.SEATS_MANAGE else nil
    end
    return added, nil, nil
end

---Make a column on the board.
---@param calls the calls to Pomb
---@param name the column's name
---@param is_done whether the column holds finished cards
---@return whether the column was made
---@return why it was not
function M.add_column(calls: Calls, name: string, is_done: boolean): (boolean?, string?)
    local id, message = calls.board_id()
    if not id then
        return nil, message
    end
    local made
    made, message =
        calls.request("POST", "/api/columns", { board_id = id, name = name, is_done = is_done })
    if not made then
        return nil, message
    end
    return true, nil
end

---Rename a column.
---@param calls the calls to Pomb
---@param id the column's id
---@param name the new name
---@return whether the column was renamed
---@return why it was not
function M.rename_column(calls: Calls, id: string, name: string): (boolean?, string?)
    local renamed, message = calls.request("PATCH", "/api/columns/" .. id, { name = name })
    if not renamed then
        return nil, message
    end
    return true, nil
end

---Move a column to a position.
---@param calls the calls to Pomb
---@param id the column's id
---@param position the new position
---@return whether the column was moved
---@return why it was not
function M.move_column(calls: Calls, id: string, position: number): (boolean?, string?)
    local moved, message = calls.request("POST", "/api/columns/" .. id .. "/move", {
        position = position,
    })
    if not moved then
        return nil, message
    end
    return true, nil
end

---Mark a column as done.
---@param calls the calls to Pomb
---@param id the column's id
---@return whether the column was marked
---@return why it was not
function M.mark_done(calls: Calls, id: string): (boolean?, string?)
    local done, message = calls.request("PATCH", "/api/columns/" .. id, { is_done = true })
    if not done then
        return nil, message
    end
    return true, nil
end

---Mark a column as blocked.
---@param calls the calls to Pomb
---@param id the column's id
---@return whether the column was marked
---@return why it was not
---@return true once the server took the flag
function M.mark_blocked(calls: Calls, id: string): (boolean?, string?, boolean?)
    local done, message = calls.request("PATCH", "/api/columns/" .. id, { is_blocked = true })
    if not done then
        return nil, message, nil
    end
    return true, nil, true
end

---Set flags on the column named `name`.
---@param calls the calls to Pomb
---@param name the column to change
---@param fields the flags to send, by Pomb's column key
---@return whether the change was made
---@return why the change failed
function M.set_column(
    calls: Calls,
    name: string,
    fields: { [string]: boolean }
): (boolean?, string?)
    local ok, message = calls.load()
    if not ok then
        return nil, message
    end
    local id = calls.column_id(name)
    if not id then
        return nil, "The board has no column " .. name .. "."
    end
    local done
    done, message = calls.request("PATCH", "/api/columns/" .. id, fields)
    if not done then
        return nil, message
    end
    return true, nil
end

---Set the stage of a column.
---@param calls the calls to Pomb
---@param id the column's id
---@param stage the stage to set
---@return whether the stage was set
---@return why it was not
---@return true once the server took the stage
function M.set_stage(calls: Calls, id: string, stage: string): (boolean?, string?, boolean?)
    local done, message = calls.request("PATCH", "/api/columns/" .. id, { stage = stage })
    if not done then
        return nil, message, nil
    end
    return true, nil, true
end

---Lock the outcomes of the cards in a column.
---@param calls the calls to Pomb
---@param id the column's id
---@return whether the outcomes were locked
---@return why they were not
---@return true once the server took the flag
function M.lock_outcomes(calls: Calls, id: string): (boolean?, string?, boolean?)
    local done, message = calls.request("PATCH", "/api/columns/" .. id, { outcomes_locked = true })
    if not done then
        return nil, message, nil
    end
    return true, nil, true
end

---Change a color of the board's palette.
---@param calls the calls to Pomb
---@param id the color's id
---@param fields the fields to change
---@return whether the color was changed
---@return why it was not
function M.set_color(calls: Calls, id: string, fields: core.ColorFields): (boolean?, string?)
    local board_id, message = calls.board_id()
    if not board_id then
        return nil, message
    end
    local body: Doc = {
        label = fields.label,
        description = fields.description,
        is_default = fields.is_default,
        enabled = fields.enabled,
    }
    local done
    done, message = calls.request("PATCH", "/api/boards/" .. board_id .. "/colors/" .. id, body)
    if not done then
        return nil, message
    end
    return true, nil
end

return M

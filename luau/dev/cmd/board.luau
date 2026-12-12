--!nonstrict
-- Strict typing is adopted folder by folder.
local core = require("@dev/board/core")
local open = require("@dev/board/open")
local setup = require("@dev/board/setup")
local claims = require("@dev/board/claims")
local clock = require("@dev/board/clock")
local config = require("@dev/config")
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local guards = require("@dev/board/guards")
local json = require("@dev/json")
local lint = require("@dev/board/lint")
local pomb = require("@dev/board/pomb")
local pombcli = require("@dev/board/pombcli")
local queue = require("@dev/board/queue")
local runcard = require("@dev/board/runcard")
local runner = require("@dev/board/runner")
local stale = require("@dev/board/stale")
local store = require("@dev/board/store")
local tokenfile = require("@dev/board/tokenfile")
local text = require("@dev/text")
local ui = require("@dev/ui")
local command = require("@dev/command")
local wait = require("@dev/board/wait")
local claim = require("@dev/board/cli/claim")
local common = require("@dev/board/cli/common")
local cycle = require("@dev/board/cli/cycle")
local gates = require("@dev/board/cli/gates")
local move = require("@dev/board/cli/move")
local read = require("@dev/board/cli/read")
local write = require("@dev/board/cli/write")

local USAGE = guards.USAGE
local FAILURE = guards.FAILURE
local usage = guards.usage
local failure = guards.failure
local queue_unreadable = common.queue_unreadable
local not_lead_message = common.not_lead_message
local QUEUE_RULES = common.QUEUE_RULES
local reparse = common.reparse
local idempotent = common.idempotent
local listed = common.listed
local home_of = common.home_of
local named_column = common.named_column
local named_lane = common.named_lane
local unready = common.unready
local named_field_problem = common.named_field_problem
local write_field = common.write_field
local find_card = common.find_card
local other_card = common.other_card

local agent_name = guards.agent_name
local index_of = require("@dev/text").index_of
local owner_holds = runner.owner_holds
local OWNER_MARK = " (owner)"
local DONE_MARK = " (done)"
local CLEARS_BLOCKERS_MARK = " (clears blockers)"
local BLOCKED_MARK = " (blocked)"
local SEAT_NAME_PATTERN = "^[%w_-]+$"
local LEAD_TOKEN_KEY = open.LEAD_TOKEN_KEY
local REVIEWER_TOKEN_KEY = open.REVIEWER_TOKEN_KEY
local VERIFIER_TOKEN_KEY = open.VERIFIER_TOKEN_KEY
local CLEARS_BLOCKERS_FLAG = "--clears-blockers"
local BLOCKED_FLAG = "--blocked"
local RESERVED_NOTE = common.RESERVED_NOTE
local LINK_HELP = table.concat(core.LINK_KINDS, ", ")
local NO_BIN = "This board keeps no recycle bin. Dev cannot delete a card from it."
local NO_RESTORE = "This board keeps no recycle bin. Dev cannot restore a card to it."
local AS_FLAG = guards.AS_FLAG
local QUEUED_NOTICE = "queued: Pomb unreachable, will sync"

export type Result = common.Result

local M = {}

local commands = {}

commands.ls = read.ls
commands.next = read.next
commands.notes = read.notes
commands.history = read.history
commands.flow = read.flow
commands.show = read.show
commands.questions = read.questions
commands.add = write.add
commands.note = write.note
commands.edit = write.edit
commands.size = write.size
commands.label = write.label
commands.outcome = write.outcome
commands.checks = write.checks
commands.move = move.move
commands.order = move.order
commands.ask = move.ask
commands.answer = move.answer
commands.escalate = move.escalate
M.move = move.move_words
M.move_proved = move.move_proved
M.clean_up = move.clean_up
M.workspace_work = move.workspace_work
local closes_epic = move.closes_epic
local lint_rows = gates.lint_rows

function commands.discard(backend, opts, args)
    return move.discard(backend, opts, args, M.run)
end

local internal = {}

internal.discard_move = move.discard_move

---Tell whether a word is a real calendar date written `YYYY-MM-DD`.
---@param word string the word to test
---@return boolean valid whether the word names a date that exists
local function calendar_date(word)
    local year, month, day = word:match("^(%d%d%d%d)-(%d%d)-(%d%d)$")
    if not year then
        return false
    end
    local at =
        os.time({ year = tonumber(year), month = tonumber(month), day = tonumber(day), hour = 12 })
    return at ~= nil and os.date("%Y-%m-%d", at) == word
end

---The length buckets of `time --day`, each holding the entries under its `below_minutes`.
local LENGTH_BUCKETS = {
    { label = "1 minute or less", below_minutes = 2 },
    { label = "2 to 9 minutes", below_minutes = 10 },
    { label = "10 minutes or more", below_minutes = math.huge },
}

---Print one UTC day's time entries as a total and counts by length and by role.
---@param backend the board
---@param day the UTC day, written `YYYY-MM-DD`
local function time_report(backend: core.Backend, day: string): Result
    -- Fetch the day's entries
    local entries, message = backend:time_entries(day)
    if not entries then
        return failure(message)
    end

    -- Count each entry into its length bucket and its role
    local lengths = {}
    local roles = {}
    for _, entry in ipairs(entries) do
        for index, bucket in ipairs(LENGTH_BUCKETS) do
            if entry.minutes < bucket.below_minutes then
                lengths[index] = (lengths[index] or 0) + 1
                break
            end
        end
        local role = entry.role or "none"
        roles[role] = (roles[role] or 0) + 1
    end

    -- Print the total and the length counts
    local lines = { `{day}: {#entries} entries`, "by length:" }
    for index, bucket in ipairs(LENGTH_BUCKETS) do
        lines[#lines + 1] = `  {bucket.label}: {lengths[index] or 0}`
    end

    -- Order the roles by count, then name
    local names = {}
    for role in pairs(roles) do
        names[#names + 1] = role
    end
    table.sort(names, function(left, right)
        if roles[left] ~= roles[right] then
            return roles[left] > roles[right]
        end
        return left < right
    end)

    -- Print the role counts
    lines[#lines + 1] = "by role:"
    for _, role in ipairs(names) do
        lines[#lines + 1] = `  {role}: {roles[role]}`
    end
    return { output = table.concat(lines, "\n") }
end

function commands.time(backend, opts, args)
    local positional = {}
    for _, word in ipairs({ args.first, args.second }) do
        positional[#positional + 1] = word
    end
    if opts.day then
        if #positional > 0 or opts.as or opts.note then
            return usage("The --day flag takes no card, minutes, " .. AS_FLAG .. " or --note.")
        end
        if not calendar_date(opts.day) then
            return usage("The day is written YYYY-MM-DD and must exist.")
        end
        return time_report(backend, opts.day)
    end
    if clock.WORDS[positional[1]] then
        return clock.run(backend, positional, opts.as, opts.note, function(word)
            return find_card(backend, word)
        end)
    end
    if #positional ~= 2 then
        return usage("Needs a card and the minutes.")
    end
    local minutes = positional[2]:match("^%d+$") and tonumber(positional[2])
    if not minutes or minutes < 1 or minutes > clock.MAX_MINUTES then
        return usage("The minutes are a whole number from 1 to " .. clock.MAX_MINUTES .. ".")
    end
    local role = clock.role(opts.as)
    if not role then
        return usage("The " .. AS_FLAG .. " flag needs the role the time was logged in.")
    end
    local card, err = find_card(backend, positional[1])
    if not card then
        return err
    end
    local ok, message = backend:log_time(card.id, minutes, role, opts.note)
    if not ok then
        return failure(message)
    end
    local prefix = card.id:sub(1, core.MIN_PREFIX)
    return { output = `logged {text.count(minutes, "minute")} as {role} on {prefix}` }
end

local Owner = {}

function commands.rename(backend, _, args)
    if not args.card or not args.title or #args.title < 1 then
        return usage("Needs a card and the new title.")
    end
    local name = table.concat(args.title, " ")
    if not name:find("%S") or #name > setup.NAME_CHARS or not name:find(setup.NAME_PATTERN) then
        return usage(
            "A title is one line of up to "
                .. setup.NAME_CHARS
                .. " characters, with no quotes or backslashes."
        )
    end
    local card, err = find_card(backend, args.card)
    if not card then
        return err.unresolved and usage(err.message) or err
    end
    local held_back = owner_holds(card)
    if held_back then
        return held_back
    end
    local held = claims.read(card.id)
    local ok, message = backend:set_name(card.id, name, held and held.fence)
    if not ok then
        return failure(message)
    end
    return { output = "renamed " .. card.id:sub(1, core.MIN_PREFIX) }
end

commands.check = cycle.check
commands.review = cycle.review
commands.land = cycle.land
commands.turn = cycle.turn

function commands.ship(backend, opts, _, _, _, raw)
    return cycle.ship(backend, opts, raw, M.run)
end

M.new_workspace = claim.new_workspace
M.workspace_of = claim.workspace_of

---Read the words of an allow command.
---@param given string[]? the words after the card
---@return string[]? words the words to set, empty with none
---@return boolean|Result none whether the field is cleared, or the failure
local function allow_words(given)
    if not given then
        return nil,
            usage(
                "Needs a card and one or more of "
                    .. table.concat(core.ALLOW_WORDS, ", ")
                    .. " or "
                    .. core.ALLOW_NONE
                    .. "."
            )
    end
    local words = {}
    local seen = {}
    local none = false
    for _, word in ipairs(given) do
        if word == core.ALLOW_NONE then
            none = true
        elseif not index_of(core.ALLOW_WORDS, word) then
            return nil,
                usage(
                    "Unknown allow word "
                        .. word
                        .. ". The words are "
                        .. table.concat(core.ALLOW_WORDS, ", ")
                        .. " and "
                        .. core.ALLOW_NONE
                        .. "."
                )
        elseif not seen[word] then
            seen[word] = true
            words[#words + 1] = word
        end
    end
    if none and #given > 1 then
        return nil,
            usage(
                "The word " .. core.ALLOW_NONE .. " clears the allow field and takes no other word."
            )
    end
    return words, none
end

---Find a card and refuse the change when its claim bars the caller.
---@param backend the board
---@param ref string the card
---@param what string the change refused, for the message
---@return the failure or refusal, nil when the caller may change the card
local function claim_refused(backend, ref, what)
    local found, err = find_card(backend, ref)
    if not found then
        return err
    end
    return guards.claimant_refused(backend, found, { what = what })
end

function commands.allow(backend, _, args)
    local words, none = allow_words(args.card and listed(args.words))
    if not words then
        return none
    end
    local refused = claim_refused(backend, args.card, "change its allow field")
    if refused then
        return refused
    end
    local short, failed = write_field(backend, args.card, core.ALLOW_FIELD, function(id, fence)
        return backend:set_field(id, core.ALLOW_FIELD, none and json.null or words, fence)
    end)
    if not short then
        return failed
    end
    if none then
        return { output = "cleared allow " .. short }
    end
    return { output = "set allow " .. short .. ", " .. table.concat(words, " ") }
end

---Replace a card's multiline name field with one name per line.
---@param backend the board
---@param args table<string, any> the parsed arguments, `card` and the `names` list
---@param key string the field's key
---@param noun string what a name is, for the messages
---@return the output, or a message and the exit code
local function set_names(backend, args, key, noun)
    local names = listed(args.names)
    if not args.card or not names then
        return usage("Needs a card and one or more " .. noun .. " names.")
    end
    for _, name in ipairs(names) do
        if not name:find("%S") or name:find("%c") then
            return usage("A " .. noun .. " name must be one line of text.")
        end
    end
    local refused = claim_refused(backend, args.card, "change its " .. noun .. "s")
    if refused then
        return refused
    end
    local short, failed = write_field(backend, args.card, key, function(id, fence)
        return backend:set_field(id, key, table.concat(names, "\n"), fence)
    end)
    if not short then
        return failed
    end
    return { output = "set " .. noun .. "s " .. short .. ", " .. text.count(#names, "name") }
end

function commands.tests(backend, _, args)
    return set_names(backend, args, core.TESTS_FIELD, "test")
end

function commands.files(backend, _, args)
    return set_names(backend, args, core.FILES_FIELD, "file")
end

local function link_rows(list, columns)
    local rows = {}
    for at, link in ipairs(list) do
        rows[#rows + 1] = { link.kind, link.id:sub(1, core.MIN_PREFIX), link.board or "-" }
        if columns then
            rows[#rows][4] = columns[at]
        end
    end
    return table.concat(core.table_lines(rows), "\n")
end

local function link_columns(backend, list)
    local columns, others = {}, {}
    for at, link in ipairs(list) do
        local reader = backend
        if link.board then
            if others[link.board] == nil then
                others[link.board] = backend:other_board(link.board) or false
            end
            reader = others[link.board]
        end
        local linked = reader and reader:card(link.id)
        columns[at] = linked and linked.column or "-"
    end
    return columns
end

local function link_ends(backend, args)
    if not args.card or not args.kind or not args.other then
        return nil,
            nil,
            nil,
            usage("Needs a card, a kind (" .. LINK_HELP .. ") and the other card.")
    end
    if not index_of(core.LINK_KINDS, args.kind) then
        return nil,
            nil,
            nil,
            usage("Unknown link kind " .. args.kind .. ". The kinds are " .. LINK_HELP .. ".")
    end
    local card, err = find_card(backend, args.card)
    if not card then
        return nil, nil, nil, err
    end
    local other, shown
    other, shown, err = other_card(backend, args.other)
    if not other then
        return nil, nil, nil, err
    end
    return card, other, shown
end

function commands.link(backend, _, args)
    local card, other, shown, err = link_ends(backend, args)
    if not card then
        return err
    end
    if args.kind == core.LinkKind.PARENT and other.kind ~= core.Kind.EPIC then
        local prefix = other.id:sub(1, core.MIN_PREFIX)
        return failure(
            "Card "
                .. shown
                .. " is not an epic. Make it one with `dev board epic "
                .. prefix
                .. "`"
                .. (shown == prefix and "" or " from the project that owns that board")
                .. "."
        )
    end
    local ok, message = backend:link(card.id, args.kind, other.id)
    if not ok then
        return failure(message)
    end
    return {
        output = "linked " .. card.id:sub(1, core.MIN_PREFIX) .. " " .. args.kind .. " " .. shown,
    }
end

function commands.epic(backend, _, args)
    if not args.card then
        return usage("Needs a card.")
    end
    local card, err = find_card(backend, args.card)
    if not card then
        return err
    end
    local held = claims.read(card.id)
    local ok, message = backend:make_epic(card.id, held and held.fence)
    if not ok then
        return failure(message)
    end
    return { output = "made " .. card.id:sub(1, core.MIN_PREFIX) .. " an epic" }
end

function commands.responsible(backend, opts, args)
    if not args.card or (opts.clear and args.name) then
        return usage("Needs a card, and a session name or --clear to change it.")
    end
    local card, err = find_card(backend, args.card)
    if not card then
        return err
    end
    local short = card.id:sub(1, core.MIN_PREFIX)
    if not args.name and not opts.clear then
        return { output = short .. " " .. (card.responsible or "none") }
    end
    local name = args.name
    if name and not name:find("%S") then
        return usage("A session name needs text.")
    end
    local held = claims.read(card.id)
    local ok, message = backend:set_responsible(card.id, name, held and held.fence)
    if not ok then
        return failure(message)
    end
    if name then
        return { output = "set " .. short .. " responsible " .. name }
    end
    return { output = "cleared " .. short .. " responsible" }
end

function commands.due(backend, opts, args)
    if not args.card or (opts.clear and args.date) then
        return usage("Needs a card, and a YYYY-MM-DD date or --clear.")
    end
    local date = args.date
    if date and not calendar_date(date) then
        return usage("The date is written YYYY-MM-DD and must exist.")
    end
    local card, err = find_card(backend, args.card)
    if not card then
        return err
    end
    local short = card.id:sub(1, core.MIN_PREFIX)
    if not date and not opts.clear then
        if card.due then
            return { output = short .. " due " .. card.due }
        end
        return { output = short .. " has no due date" }
    end
    local held = claims.read(card.id)
    local ok, message = backend:set_due(card.id, date, held and held.fence)
    if not ok then
        return failure(message)
    end
    if date then
        return { output = "set " .. short .. " due " .. date }
    end
    return { output = "cleared " .. short .. " due" }
end

function commands.delete(backend, opts, args)
    local reason = opts.reason
    if not args.card or reason == nil or reason:find("^%s*$") then
        return usage("Needs a card and --reason TEXT.")
    end
    if guards.delete_refusal() == guards.Refusal.NOT_LEAD then
        return failure(not_lead_message())
    end
    if not backend.bin then
        return failure(NO_BIN)
    end
    local reason_text = "the lead deletes this card, reason: " .. reason
    if core.reserved(reason_text) then
        return failure(RESERVED_NOTE)
    end
    local card, err = find_card(backend, args.card)
    if not card then
        return err
    end
    local ok, message = backend:note(card.id, reason_text, nil, { kind = core.NoteKind.DECISION })
    if not ok then
        return failure(message)
    end
    ok, message = backend:bin(card.id)
    if not ok then
        return failure(message)
    end
    return { output = "moved " .. card.id:sub(1, core.MIN_PREFIX) .. " to the bin" }
end

function commands.restore(backend, _, args)
    if not args.card then
        return usage("Needs a card.")
    end
    if not backend.restore then
        return failure(NO_RESTORE)
    end
    local binned, message = backend:binned()
    if not binned then
        return failure(message)
    end
    local item, why = core.resolve(binned, args.card, "card in the bin")
    if not item then
        return failure(why)
    end
    local column
    column, message = backend:restore(item.id)
    if not column then
        return failure(message)
    end
    return {
        output = "restored "
            .. item.id:sub(1, core.MIN_PREFIX)
            .. " to "
            .. column
            .. ". The links the delete dropped stay dropped. Add them again with `dev board link`.",
    }
end

function commands.unlink(backend, _, args)
    local card, other, shown, err = link_ends(backend, args)
    if not card then
        return err
    end
    local list, message = backend:links(card.id)
    if not list then
        return failure(message)
    end
    for _, link in ipairs(list) do
        if link.kind == args.kind and link.id == other.id then
            local ok
            ok, message = backend:unlink(card.id, args.kind, other.id)
            if not ok then
                return failure(message)
            end
            return {
                output = "unlinked "
                    .. card.id:sub(1, core.MIN_PREFIX)
                    .. " "
                    .. args.kind
                    .. " "
                    .. shown,
            }
        end
    end
    local held = #list == 0 and "It holds no links."
        or "Its links are listed below.\n" .. link_rows(list)
    return failure("The card holds no " .. args.kind .. " link to " .. shown .. ". " .. held)
end

function commands.attach(backend, _, args)
    local files = args.files or {}
    if args.card == nil or #files < 1 then
        return usage("Needs a card and one or more files.")
    end
    for index = 1, #files do
        if not fs.is_file(files[index]) then
            return failure(files[index] .. " is not a file.")
        end
    end
    local card, err = find_card(backend, args.card)
    if not card then
        return err
    end
    local held, message = backend:attachments(card.id)
    if not held then
        return failure(message)
    end
    local names = {}
    for _, attachment in ipairs(held) do
        names[attachment.name] = true
    end
    local lines = {}
    local refused = false
    for index = 1, #files do
        local name = fs.basename(files[index])
        if names[name] then
            lines[#lines + 1] = "skipped " .. name
        else
            local made
            made, message = backend:attach(card.id, files[index])
            if made then
                names[name] = true
                lines[#lines + 1] = "attached "
                    .. made.id:sub(1, core.MIN_PREFIX)
                    .. " "
                    .. made.name
            else
                refused = true
                lines[#lines + 1] = name .. ": " .. message
            end
        end
    end
    if refused then
        return failure(table.concat(lines, "\n"))
    end
    return { output = table.concat(lines, "\n") }
end

function commands.attachments(backend, _, args)
    if args.card == nil then
        return usage("Needs a card.")
    end
    local card, err = find_card(backend, args.card)
    if not card then
        return err
    end
    local held, message = backend:attachments(card.id)
    if not held then
        return failure(message)
    end
    if #held == 0 then
        return { output = "No attachments." }
    end
    local lines = {}
    for _, attachment in ipairs(held) do
        lines[#lines + 1] = attachment.id:sub(1, core.MIN_PREFIX)
            .. "  "
            .. string.format("%d", attachment.size)
            .. "  "
            .. attachment.name
    end
    return { output = table.concat(lines, "\n") }
end

function commands.detach(backend, _, args)
    if args.card == nil or args.attachment == nil then
        return usage("Needs a card and an attachment id.")
    end
    local card, err = find_card(backend, args.card)
    if not card then
        return err
    end
    local held, message = backend:attachments(card.id)
    if not held then
        return failure(message)
    end
    local match
    for _, attachment in ipairs(held) do
        if attachment.id:sub(1, #args.attachment) == args.attachment then
            if match then
                return failure(args.attachment .. " matches more than one attachment.")
            end
            match = attachment
        end
    end
    if not match then
        return failure("The card holds no attachment with the id " .. args.attachment .. ".")
    end
    local ok
    ok, message = backend:detach(card.id, match.id)
    if not ok then
        return failure(message)
    end
    return {
        output = "detached " .. match.id:sub(1, core.MIN_PREFIX) .. " " .. match.name,
    }
end

function commands.download(backend, opts, args)
    if args.card == nil or args.attachment == nil then
        return usage("Needs a card and an attachment id or name.")
    end
    local card, err = find_card(backend, args.card)
    if not card then
        return err
    end
    local held, message = backend:attachments(card.id)
    if not held then
        return failure(message)
    end
    local matches = {}
    for _, attachment in ipairs(held) do
        if
            attachment.id:sub(1, #args.attachment) == args.attachment
            or attachment.name == args.attachment
        then
            matches[#matches + 1] = attachment
        end
    end
    if #matches == 0 then
        return failure(
            "The card holds no attachment with the id or name " .. args.attachment .. "."
        )
    end
    if #matches > 1 then
        return failure(args.attachment .. " matches more than one attachment.")
    end
    local match = matches[1]
    local name = fs.basename(match.name)
    if name == "" or name == "." or name == ".." then
        return failure("The attachment's name " .. match.name .. " cannot name a file.")
    end
    local dir = opts.out
    if dir and not fs.is_dir(dir) then
        return failure(dir .. " is not a directory.")
    end
    if not dir then
        local reason
        dir, message, reason = fs.mktemp({ prefix = "dev-board-download", dir = true })
        if not dir then
            if reason == fs.Reason.TEMP then
                return failure("Cannot make a temporary folder for the download.")
            end
            return failure(message)
        end
    end
    local path = fs.join(dir, name)
    local part = fs.join(dir, "." .. name .. ".part")
    local ok
    ok, message = backend:download(card.id, match.id, part)
    if not ok then
        fs.remove(part)
        return failure(message)
    end
    fs.remove(path)
    ok, message = fs.move(part, path)
    if not ok then
        fs.remove(part)
        return failure(message)
    end
    return { output = path }
end

function commands.boards(backend)
    local names, message = backend:boards()
    if not names then
        return failure(message)
    end
    return { output = table.concat(names, "\n") }
end

function commands.whoami(backend)
    if not backend.whoami then
        return failure("This board holds no credential. There is nobody to show.")
    end
    local who, message = backend:whoami()
    if not who then
        return failure(message)
    end
    local function list(items)
        return type(items) == "string" and items
            or (#items > 0 and table.concat(items, ", ") or "none")
    end
    local lines = {
        "name: " .. who.name,
        "kind: " .. who.kind,
        "scope: " .. who.scope,
        "role: " .. (who.role or "none"),
        "label: " .. (who.label or "none"),
        "issuer: " .. (who.issuer or "none"),
        "expires: " .. (who.expires and os.date("!%Y-%m-%dT%H:%M:%SZ", who.expires) or "never"),
        "boards: " .. list(who.boards),
        "permissions: " .. list(who.permissions),
        "setting: " .. who.setting,
    }
    local drift = {}
    for _, side in ipairs({ "beyond", "lacks" }) do
        local names = who.drift and who.drift[side] or {}
        if #names > 0 then
            drift[#drift + 1] = side .. " " .. table.concat(names, ", ")
        end
    end
    lines[#lines + 1] = "drift: " .. (#drift > 0 and table.concat(drift, "; ") or "none")
    if who.preset then
        table.insert(lines, 5, "preset: " .. who.preset)
    end
    return { output = table.concat(lines, "\n") }
end

function commands.permissions(backend)
    if not backend.permissions then
        return failure("This board holds no credential. There is no catalog to show.")
    end
    local catalog, message = backend:permissions()
    if not catalog then
        return failure(message)
    end
    local lines = {}
    for i, entry in ipairs(catalog) do
        local presets = #entry.presets > 0 and table.concat(entry.presets, ", ") or "none"
        lines[i] = entry.name .. " (" .. entry.group .. "): " .. presets
    end
    return { output = table.concat(lines, "\n") }
end

function commands.columns(backend, _, args)
    local rows, message = backend:columns(args.board)
    if not rows then
        return failure(message)
    end
    local lines = {}
    for i, column in ipairs(rows) do
        lines[i] = column.name
            .. (column.is_done and DONE_MARK or "")
            .. (column.clears_blockers and CLEARS_BLOCKERS_MARK or "")
            .. (column.is_blocked and BLOCKED_MARK or "")
    end
    return { output = table.concat(lines, "\n") }
end

---Fail a board edit, naming the lead token when Pomb refused it.
---@param backend the board that refused
---@param message string the backend's reason
---@return the failure
local function board_edit_failure(backend, message)
    if core.forbidden(backend:failure(message)) then
        return failure(
            "Pomb refused the change. This token may not edit the board, "
                .. "so use a lead token, which holds columns.edit."
        )
    end
    return failure(message)
end

---Column field by flag name
local COLUMN_SWITCHES = {
    clears_blockers = "clears_blockers",
    blocked = "is_blocked",
}

function commands.column(backend, opts, args)
    if args.name == nil then
        return usage("Needs a column name.")
    end
    local fields = {}
    for flag, field in pairs(COLUMN_SWITCHES) do
        local value = opts[flag]
        if value ~= nil then
            if value ~= "on" and value ~= "off" then
                return usage("The --" .. flag:gsub("_", "-") .. " flag takes on or off.")
            end
            fields[field] = value == "on"
        end
    end
    if next(fields) == nil then
        return usage("Needs " .. CLEARS_BLOCKERS_FLAG .. " or " .. BLOCKED_FLAG .. ".")
    end
    local rows, message = backend:columns()
    if not rows then
        return failure(message)
    end
    local name
    for _, column in ipairs(rows) do
        if column.name:lower() == args.name:lower() then
            name = column.name
        end
    end
    if not name then
        return failure("The board has no column " .. args.name .. ".")
    end
    local done
    done, message = backend:set_column(name, fields)
    if not done then
        return board_edit_failure(backend, message)
    end
    return { output = "Set the flags of " .. name .. "." }
end

local function set_limit(backend, value, board_name)
    local limit = value:match("^%d+$") and tonumber(value)
    if not limit or limit < 1 then
        return usage("The --set flag needs a whole number of at least 1.")
    end
    if board_name ~= nil then
        return usage("The --set flag changes only this project's board.")
    end
    local stages = backend.stages
    local columns = { stages.progress, stages.review }
    local done, message = backend:set_limit_group(columns, limit)
    if not done then
        return board_edit_failure(backend, message)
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

local function set_limit_mode(backend, value, board_name)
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
        return board_edit_failure(backend, message)
    end
    return { output = "Set the limit mode to " .. value .. "." }
end

function commands.limits(backend, opts, args)
    if opts.set and opts.mode then
        return usage("The --set and --mode flags do not combine.")
    end
    if opts.set then
        return set_limit(backend, opts.set, args.board)
    end
    if opts.mode then
        return set_limit_mode(backend, opts.mode, args.board)
    end
    local limits, message = backend:limits(args.board)
    if not limits then
        return failure(message)
    end
    local lines = {}
    if limits.mode then
        lines[1] = "mode: " .. limits.mode
    end
    local names = {}
    for name in pairs(limits.columns) do
        names[#names + 1] = name
    end
    table.sort(names)
    for _, name in ipairs(names) do
        lines[#lines + 1] = name .. ": " .. limits.columns[name] .. " " .. limits.units[name]
    end
    for _, group in ipairs(limits.groups) do
        lines[#lines + 1] = table.concat(group.columns, ", ")
            .. ": "
            .. group.limit
            .. (group.count and (" (" .. group.count .. " in flight)") or "")
    end
    if #limits.groups == 0 then
        lines[#lines + 1] = "The board has no limit group."
        return { output = table.concat(lines, "\n"), code = FAILURE }
    end
    return { output = table.concat(lines, "\n") }
end

function commands.links(backend, _, args)
    if args.card == nil then
        return usage("Needs a card.")
    end
    local card, err = find_card(backend, args.card)
    if not card then
        return err
    end
    local list, message = backend:links(card.id)
    if not list then
        return failure(message)
    end
    if #list == 0 then
        return { output = "No links." }
    end
    return { output = link_rows(list, link_columns(backend, list)) }
end

function commands.stale(backend, opts, _, now)
    return stale.stale(backend, opts, now)
end

function commands.audit(backend)
    return require("@dev/board/audit").audit(backend)
end

function commands.lint(backend, opts, args)
    local strict = opts.strict == true
    local open_only = opts.open == true and not args.card
    local known = {}
    for _, rule in pairs(lint.RULE) do
        known[rule] = true
    end
    local wanted
    for _, name in ipairs(listed(opts.rule) or {}) do
        if not known[name] then
            return usage(
                string.format(
                    "No lint rule is named %s. The rules are %s.",
                    name,
                    table.concat(lint.names(), ", ")
                )
            )
        end
        wanted = wanted or {}
        wanted[name] = true
    end
    local required, bad = lint_rows(backend, "required")
    if bad then
        return bad
    end
    local bare, bad_bare = lint_rows(backend, "bare_rows")
    if bad_bare then
        return bad_bare
    end
    local cards, message = backend:cards()
    if not cards then
        return failure(message)
    end
    if args.card then
        local only, why = core.resolve(cards, args.card)
        if not only then
            return failure(why)
        end
        cards = { only }
    end
    local rows = {}
    local fixable = false
    if open_only then
        local kept = {}
        for _, card in ipairs(cards) do
            if not card.done then
                kept[#kept + 1] = card
            end
        end
        cards = kept
    end
    for _, card in ipairs(cards) do
        local facts = {
            comments = function()
                local list, why = backend:comments(card.id)
                if not list then
                    return nil, "Could not read the comments of " .. card.id .. ". " .. why
                end
                return list
            end,
            links = function()
                local list, why = backend:links(card.id)
                if not list then
                    return nil, "Could not read the links of " .. card.id .. ". " .. why
                end
                return list
            end,
            children = function()
                local family, why = backend:family(card.id)
                if not family then
                    return nil, "Could not read the family of " .. card.id .. ". " .. why
                end
                local counts = family.children or { done = 0, total = 0 }
                return { done = counts.done, total = counts.total, epic = family.epic }
            end,
        }
        local rules, why, owned = lint.card(card, {
            stages = backend.stages,
            facts = facts,
            strict = strict,
            required = required,
            bare = bare,
        })
        if not rules then
            return failure(why)
        end
        for i, found in ipairs(rules) do
            if not wanted or wanted[found.rule] then
                local text = found.text
                if owned[i] then
                    text = text .. OWNER_MARK
                else
                    fixable = true
                end
                rows[#rows + 1] =
                    { card.id:sub(1, core.MIN_PREFIX), card.column, "[" .. found.rule .. "]", text }
            end
        end
    end
    if #rows == 0 then
        return { output = "No findings." }
    end
    return {
        output = table.concat(core.table_lines(rows), "\n"),
        code = fixable and FAILURE or nil,
    }
end

commands.take = claim.take
commands.release = claim.release

function commands.run(backend, opts)
    return claim.run(backend, opts, M.run)
end

M.take = claim.take_words

---Run one board subcommand against a backend, parsing its words through the subcommand's spec.
---@param sub string the subcommand, such as `ls`, `move` or `outcome`
---@param argv string[] the words after the subcommand
---@param backend the board
---@param now integer? the time in seconds since the epoch that `stale` counts from, the clock when nil
---@param screen the terminal `ls` draws for, left nil for the plain lines
---@return the output, or a message and the exit code
function M.run(sub, argv, backend, now, screen)
    local finished = backend:done_columns() or {}
    core.retarget(backend, backend.column_map, backend.root, finished)
    if internal[sub] then
        return internal[sub](backend, argv, now, screen)
    end
    local opts, args, passthrough = reparse(sub, argv)
    if not opts then
        return args
    end
    return commands[sub](
        backend,
        opts,
        args,
        now,
        screen,
        { argv = argv, passthrough = passthrough }
    )
end

local settings = open.settings

local function description_args(argv)
    local opts, args = reparse("edit", argv)
    if not opts then
        return nil, args.message
    end
    if args.card == nil or args.text ~= nil then
        return nil, "Needs a card, and the description from --file PATH or standard input."
    end
    local body_text, message
    if opts.file then
        body_text, message = fs.read(opts.file)
        if not body_text then
            return nil, "Cannot read " .. opts.file .. ": " .. tostring(message) .. "."
        end
    elseif dev_os.isatty(0) then
        return nil, "Needs the description from --file PATH or standard input."
    else
        body_text = dev_os.stdin:read("*a")
    end
    body_text = body_text:gsub("%s+$", "")
    if body_text == "" then
        return nil, "The new description is empty."
    end
    if opts.board then
        return { args.card, "--board", opts.board, body_text }
    end
    return { args.card, body_text }
end

local function brief(entry)
    return entry.sub .. " " .. tostring(entry.args[1])
end

---Replay the changes queued while Pomb was unreachable, oldest first.
---
---A change Pomb refuses is reported and dropped. A change that finds Pomb
---unreachable again stays queued with the ones behind it.
---@param backend the Pomb board
---@param pending the board's queue
---@param say prints one line
---@return how many changes are still queued, nil when the queue could not be used
---@return why the queue could not be used, nil when it was used
---@return the kind of failure when the queue could not be loaded
local function replay(backend, pending, say)
    local drained, message, reason = pending:drain(function(entry)
        if not QUEUE_RULES[entry.sub] or type(entry.args) ~= "table" then
            say("dropped " .. tostring(entry.sub) .. ": not a change dev queues")
            return queue.Replay.DONE
        end
        local result = M.run(entry.sub, entry.args, backend)
        if not result.message then
            say("synced " .. brief(entry))
            return queue.Replay.DONE
        elseif
            pomb.unreachable(backend:failure(result.message), idempotent(entry.sub, entry.args))
        then
            say("Pomb is still unreachable, " .. brief(entry) .. " stays queued")
            return queue.Replay.STOP
        end
        say("dropped " .. brief(entry) .. ": " .. result.message)
        return queue.Replay.DONE
    end)
    if not drained then
        return nil, message, reason
    end
    return pending:count()
end

local function stderr_line(line)
    command.note(line)
end

local function stderr_news(line)
    if not line:find("^Pomb is still unreachable") then
        stderr_line(line)
    end
end

local function open_board(ctx)
    local found = settings(ctx)
    local backend, message = open.open(found)
    if not backend then
        command.die(message)
    end
    local pending
    if found.backend == core.Backend.POMB then
        pending = queue.new(found.name)
        local waiting, why, reason = pending:count()
        if not waiting then
            stderr_line(
                queue_unreadable(pending.path, reason, why) .. " The queue is left in place."
            )
        elseif waiting > 0 then
            replay(backend, pending, stderr_news)
        end
    end
    return backend, pending
end

local function open_lead(ctx, action, permission)
    if guards.delete_refusal() == guards.Refusal.NOT_LEAD then
        command.die(not_lead_message(action))
    end
    local found = settings(ctx)
    if found.backend ~= core.Backend.POMB then
        command.die(NO_BIN)
    end
    if config.user("board.pomb." .. LEAD_TOKEN_KEY) == nil then
        command.die(
            "The `lead_token` setting of `[board.pomb]` is not set in `~/.config/dev/config.toml`."
                .. (
                    permission
                        and " The `" .. permission .. "` permission needs the lead token."
                    or ""
                )
        )
    end
    local backend, message = open.open(found, { token_key = LEAD_TOKEN_KEY })
    if not backend then
        command.die(message)
    end
    return backend
end

local CREDENTIALS = {
    worker = "token",
    lead = LEAD_TOKEN_KEY,
    reviewer = REVIEWER_TOKEN_KEY,
    verifier = VERIFIER_TOKEN_KEY,
}

local function unknown_credential(name: string): string
    return `No credential is named {name}. The names are worker, lead, reviewer and verifier.`
end

---Open the board with the token one setting names, whatever the agent is called.
local function open_credential(ctx, key: string): core.Backend
    if key == LEAD_TOKEN_KEY then
        return open_lead(ctx, "shows the lead credential")
    end
    if config.user("board.pomb." .. key) == nil then
        command.die(
            "The `"
                .. key
                .. "` setting of `[board.pomb]` is not set in `~/.config/dev/config.toml`."
        )
    end
    local backend, message = open.open(settings(ctx), { token_key = key, named = true })
    if not backend then
        command.die(message)
    end
    return backend
end

local function run_token_mint(ctx, opts)
    if not opts.role or not opts.as or opts.as == "" then
        command.usage_error(ctx, "needs --role ROLE and --as NAME")
    end
    local hours = opts.hours and opts.hours:match("^%d+$") and tonumber(opts.hours)
    if opts.hours and (not hours or hours < 1 or hours > pomb.MAX_TOKEN_HOURS) then
        command.usage_error(ctx, "--hours takes a whole number from 1 to " .. pomb.MAX_TOKEN_HOURS)
    end
    local backend = open_lead(ctx, "mints a role token")
    local issued, message =
        backend:mint(opts.role, opts.as, { hours = hours, renew = opts.renew == true })
    if not issued then
        command.die(message)
    end
    local stamp = issued.expires > 0 and os.date("!%Y-%m-%dT%H:%M:%SZ", issued.expires) or "never"
    command.say(
        string.format(
            "minted role %s as %s, label %s, expires %s",
            issued.role,
            opts.as,
            issued.label,
            stamp
        )
    )
    return 0
end

local function run_token_revoke(ctx, opts)
    if not opts.as or opts.as == "" then
        command.usage_error(ctx, "needs --as NAME")
    end
    local backend = open_lead(ctx, "revokes a role token")
    local done, message = backend:revoke(opts.as)
    if not done then
        command.die(message)
    end
    command.say(
        done.revoked and ("Revoked the role token of " .. opts.as)
            or ("Nothing was left to revoke for " .. opts.as .. ".")
    )
    return 0
end

local function run_seat_reset(ctx, _, args)
    if args.card == nil or args.seat == nil then
        command.usage_error(ctx, "needs CARD and SEAT")
    elseif not args.seat:find(SEAT_NAME_PATTERN) then
        command.usage_error(ctx, "SEAT is a seat name such as code, style, test or recheck-code")
    end
    local found = settings(ctx)
    if found.backend ~= core.Backend.POMB then
        command.die("A local board has no seats to reset.")
    end
    local backend = open_lead(ctx, "resets a seat", "seats.manage")
    local card, err = find_card(backend, args.card)
    if not card then
        command.die(err.message)
    end
    local short = card.id:sub(1, core.MIN_PREFIX)
    local seat = args.seat
    local done, why, missing, previous = backend:reset_seat(card.id, seat)
    if not done then
        if missing then
            command.die(
                string.format(
                    "The reset of seat %s on card %s needs the %s permission, and Pomb refused this token (%s).",
                    seat,
                    short,
                    missing,
                    why
                )
            )
        end
        command.die(why)
    end
    if not previous then
        command.say(string.format("Added seat %s to card %s, open.", seat, short))
        return 0
    end
    local holder = previous.holder or "no one"
    local verdict = previous.verdict or "no verdict"
    command.say(
        `Reset seat {seat} on card {short}. It was held by {holder} with verdict {verdict}, and is open again.`
    )
    local text = `The lead reset seat {seat}. It was held by {holder} with verdict {verdict}.`
    local noted, note_why = backend:note(card.id, text, nil, { kind = core.NoteKind.DECISION })
    if not noted then
        command.die(
            `Seat {seat} on card {short} was reset, but its decision note failed ({note_why}). It was held by {holder} with verdict {verdict}.`
        )
    end
    return 0
end

local function run_seat_ls(ctx, opts)
    local found = settings(ctx)
    if found.backend ~= core.Backend.POMB and opts.board == nil then
        command.die("A local board has no seats.")
    end
    local backend = open_board(ctx)
    if opts.board ~= nil then
        local home, why = guards.other_home(backend, opts.board)
        if not home then
            command.die(why)
        end
        backend = home
    end
    local seats, message = backend:board_seats()
    if not seats then
        command.die(message)
    end
    if #seats == 0 then
        command.say("No seats.")
        return 0
    end
    for _, seat in ipairs(seats) do
        command.say(string.format("%s %s", seat.name or "?", seat.role or "?"))
    end
    return 0
end

function Owner.print_needs_human(found)
    local backend, message = open.open(found)
    if not backend then
        command.die(message)
    end
    local rows, unreadable = backend:needs_human()
    if not rows then
        command.die(unreadable)
    end
    if #rows == 0 then
        command.say("No cards.")
    else
        local cells = {}
        for i, row in ipairs(rows) do
            cells[i] = { row.board, row.id:sub(1, core.MIN_PREFIX), row.epic, row.name }
        end
        command.say(table.concat(core.table_lines(cells), "\n"))
    end
    if #unreadable > 0 then
        command.say("unreadable: " .. table.concat(unreadable, ", "))
    end
end

---Print a line for each trigger pipeline whose newest run failed, filing a card for it.
---@param ctx the command context
---@param found the board settings
---@param board_opener opens the board when a card is to be filed
function M.say_trunk(ctx: command.Ctx, found: any, board_opener: () -> (any, string?))
    local line = require("@dev/board/trunk").report(
        ctx.root,
        found.name,
        board_opener,
        function(on, argv)
            return M.run("add", argv, on)
        end
    )
    if line then
        command.say(line)
    end
end

local function run_status(ctx, opts)
    local found = settings(ctx)
    command.say("backend: " .. found.backend)
    command.say("board: " .. found.name)
    if found.backend == core.Backend.POMB then
        command.say(pombcli.status_line())
        local pending = queue.new(found.name)
        local waiting, why, reason = pending:count()
        if not waiting then
            stderr_line(
                queue_unreadable(pending.path, reason, why) .. " The queue is left in place."
            )
        elseif waiting > 0 then
            local backend = open.open(found)
            if backend then
                replay(backend, pending, stderr_line)
            end
            local left = pending:count()
            if left and left > 0 then
                command.say("queued: " .. left)
            end
        end
    end
    local soon, expired = tokenfile.expiring(os.time())
    if soon > 0 or expired > 0 then
        command.say(string.format("tokens: %d expire within an hour, %d expired", soon, expired))
    end
    if opts.all then
        Owner.print_needs_human(found)
    end
    M.say_trunk(ctx, found, function()
        return open.open(found)
    end)
    return 0
end

M.wait = wait.wait

local function run_wait(ctx, opts)
    local found = settings(ctx)
    if found.backend ~= core.Backend.POMB then
        command.die("A local board has nothing to wait on.")
    end
    local backend = open_board(ctx)
    local result = M.wait(backend, opts, { stem = wait.cursor_path(found.name) })
    if result.message then
        if result.code == USAGE then
            command.usage_error(ctx, result.message)
        end
        command.die(result.message)
    end
    command.say(result.output)
    return 0
end

local function run_sync(ctx)
    local found = settings(ctx)
    if found.backend ~= core.Backend.POMB then
        command.die("A local board has nothing to sync.")
    end
    local pending = queue.new(found.name)
    local waiting, message, reason = pending:count()
    if not waiting then
        command.die(
            queue_unreadable(pending.path, reason, message) .. " The queue is left in place."
        )
    end
    if waiting == 0 then
        command.say("Nothing is queued.")
        return 0
    end
    local backend
    backend, message = open.open(found)
    if not backend then
        command.die(message)
    end
    local left
    left, message, reason = replay(backend, pending, print)
    if not left then
        command.die(
            queue_unreadable(pending.path, reason, message) .. " The queue is left in place."
        )
    end
    if left > 0 then
        command.say("queued: " .. left)
        return 1
    end
    command.say("synced")
    return 0
end

local OWN_HANDLERS = {
    ["init"] = claim.init,
    ["token mint"] = run_token_mint,
    ["token revoke"] = run_token_revoke,
    ["seat reset"] = run_seat_reset,
    ["seat ls"] = run_seat_ls,
    ["status"] = run_status,
    ["wait"] = run_wait,
    ["sync"] = run_sync,
}

---The words of a subcommand with the environment's ticker added to an outcome tick.
---@param argv string[] the words after `outcome`
---@param opts table<string, any> the parsed flags
---@return string[] argv the words, with `--as NAME` when a tick named no one and DEV_AGENT is set
local function env_ticker(argv, opts)
    if opts.tick == nil or opts.as ~= nil then
        return argv
    end
    local name = agent_name()
    if not name then
        return argv
    end
    local with = {}
    for index, word in ipairs(argv) do
        with[index] = word
    end
    with[#with + 1] = AS_FLAG
    with[#with + 1] = name
    return with
end

local LEAD_TOKEN_READS = {
    answer = "answers",
    questions = "lists questions",
}

---Choose the backend a subcommand runs against, the lead's for the ones that need its token.
---@param sub string the subcommand
---@param ctx the command context
---@param opts table<string, any> the parsed flags
---@param argv string[] the words after the subcommand
---@return the board the subcommand runs against
---@return the queue of changes to replay, nil on the lead's board
local function backend_for(sub, ctx, opts, argv)
    local lead_agent = function()
        return guards.is_lead(dev_os.getenv("DEV_AGENT") or "", false)
    end
    local verb = LEAD_TOKEN_READS[sub]
    if sub == "note" and opts.kind ~= nil and opts.kind:lower() == core.NoteKind.DECISION then
        verb = "sends a decision note"
    end
    local pomb_board = function()
        return settings(ctx).backend == core.Backend.POMB
    end
    if sub == "delete" then
        return open_lead(ctx)
    elseif verb and pomb_board() and lead_agent() then
        if config.user("board.pomb." .. LEAD_TOKEN_KEY) == nil then
            command.die(
                `A lead {verb} with the lead token. Set \`lead_token\` in \`[board.pomb]\` in \`~/.config/dev/config.toml\`.`
            )
        end
        return open_lead(ctx, verb)
    elseif sub == "outcome" and opts.delete ~= nil and pomb_board() then
        return open_lead(ctx, "deletes an outcome", "subtasks.delete")
    elseif sub == "limits" and opts.set ~= nil and pomb_board() then
        return open_lead(ctx, "sets a limit", "columns.edit")
    elseif sub == "limits" and opts.mode ~= nil and pomb_board() then
        return open_lead(ctx, "sets a limit mode", "columns.edit")
    elseif sub == "column" and pomb_board() then
        return open_lead(ctx, "sets a column flag", "columns.edit")
    elseif sub == "whoami" and opts.credential ~= nil then
        local key = CREDENTIALS[opts.credential]
        if key == nil then
            command.usage_error(ctx, unknown_credential(opts.credential))
        end
        if pomb_board() then
            return open_credential(ctx, key)
        end
    end
    local backend, pending = open_board(ctx)
    if sub == "move" and pomb_board() then
        if closes_epic(backend, argv) then
            return open_lead(ctx, "closes an epic", "epics.manage"), nil
        end
    end
    return backend, pending
end

---Run one board subcommand for the command line: open the board, run it and print the result.
---@param sub string the subcommand, `ls` or `token mint`
---@param ctx the command context, whose `argv` holds the words after the subcommand
---@return integer code the exit code
function M.invoke(sub, ctx)
    local argv = ctx.argv
    if sub == "ship" and ctx.dashed and #(ctx.passthrough or {}) == 0 then
        command.usage_error(ctx, "Needs a command after --.")
    end
    if sub == "ship" and ctx.passthrough and #ctx.passthrough > 0 and not index_of(argv, "--") then
        argv = { table.unpack(argv) }
        argv[#argv + 1] = "--"
        for _, word in ipairs(ctx.passthrough) do
            argv[#argv + 1] = word
        end
    end
    local opts, args = reparse(sub, argv)
    if not opts then
        command.usage_error(ctx, args.message)
    end
    local own = OWN_HANDLERS[sub]
    if own then
        return own(ctx, opts, args)
    end
    if sub == "run" and opts.orders ~= nil and not opts["end"] then
        local _, refused = runcard.precheck(opts, setup.NAME_CHARS)
        if refused then
            if refused.code == USAGE then
                command.usage_error(ctx, refused.message)
            end
            command.note(refused.message)
            return refused.code or FAILURE
        end
        setup.ensure_board(ctx, function(making)
            local init_opts = reparse("init", making.argv)
            return claim.init(making, init_opts or {})
        end)
    end
    if sub == "edit" then
        local why
        argv, why = description_args(argv)
        if not argv then
            command.usage_error(ctx, why)
        end
        opts, args = reparse(sub, argv)
    end
    if sub == "outcome" then
        argv = env_ticker(argv, opts)
        opts, args = reparse(sub, argv)
    end
    if sub == "lint" then
        local strict = config.get(ctx.root, "board.lint.strict")
        if strict ~= nil and type(strict) ~= "boolean" then
            command.die("The `strict` setting of `[board.lint]` must be true or false.")
        end
        if strict and not opts.strict then
            argv = { "--strict", table.unpack(argv) }
        end
    end
    local backend, pending = backend_for(sub, ctx, opts, argv)
    local result = M.run(sub, argv, backend, nil, sub == "ls" and ui.context() or nil)
    if result.message then
        local note = sub == "note" and (opts.edit ~= nil or opts.delete ~= nil)
        local queued = result.queue
        local form_skips = sub == "outcome" and (opts.convert or opts.delete ~= nil)
        if
            not queued
            and QUEUE_RULES[sub]
            and not result.unqueued
            and not note
            and not form_skips
        then
            queued = { { sub = sub, args = argv } }
        end
        if
            pending
            and queued
            and pomb.unreachable(
                backend:failure(result.message),
                idempotent(queued[1].sub, queued[1].args)
            )
        then
            for _, entry in ipairs(queued) do
                local ok, why, reason = pending:push(entry.sub, entry.args)
                if not ok then
                    command.die(
                        result.message
                            .. " The change could not be queued. "
                            .. queue_unreadable(pending.path, reason, why)
                    )
                end
            end
            command.say(QUEUED_NOTICE)
            return 0
        end
        if result.code == USAGE then
            command.usage_error(ctx, result.message)
        end
        command.note(result.message)
        return result.code or FAILURE
    end
    if result.page then
        ui.page(result.output .. "\n")
    else
        command.say(result.output)
    end
    dev_os.stdout:flush()
    for _, line in ipairs(result.warnings or {}) do
        stderr_line(line)
    end
    if sub == "next" then
        M.say_trunk(ctx, settings(ctx), function()
            return backend
        end)
    end
    return result.code or 0
end

return M

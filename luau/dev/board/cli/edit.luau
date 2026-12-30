--!strict
local claims = require("@dev/board/claims")
local cli_setup = require("@dev/board/cli/setup")
local clock = require("@dev/board/clock")
local command = require("@dev/command")
local common = require("@dev/board/cli/common")
local core = require("@dev/board/core")
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local guards = require("@dev/board/guards")
local json = require("@dev/json")
local runner = require("@dev/board/runner")
local setup = require("@dev/board/setup")
local shape = require("@dev/shape")
local text = require("@dev/text")
local write = require("@dev/board/cli/write")

---The subcommands that change a card: its title, time, due date, fields, links, files and bin.
local M = {}

local usage = guards.usage
local failure = guards.failure
local AS_FLAG = guards.AS_FLAG
local find_card = common.find_card
local listed = common.listed
local other_card = common.other_card
local write_field = common.write_field
local owner_holds = runner.owner_holds
local LINK_HELP = table.concat(core.LINK_KINDS, ", ")
local NO_BIN = "This board keeps no recycle bin. Dev cannot delete a card from it."
local NO_RESTORE = "This board keeps no recycle bin. Dev cannot restore a card to it."

type Result = common.Result

---The words an allow command sets.
type AllowChoice = {
    ---the allow words to set, empty when the field is cleared
    words: { string },
    ---whether the field is cleared
    none: boolean,
}

---The cards a link command joins.
type LinkEnds = {
    ---the card the link starts from
    card: core.Card,
    ---the card it points at
    other: core.Card,
    ---the word that names the other card from this board
    shown: string,
}

---Tell whether a word is a real calendar date written `YYYY-MM-DD`.
---@param word the word to test
---@return valid whether the word names a date that exists
local function calendar_date(word: string): boolean
    local year, month, day = word:match("^(%d%d%d%d)-(%d%d)-(%d%d)$")
    local y, m, d = tonumber(year), tonumber(month), tonumber(day)
    if not y or not m or not d then
        return false
    end
    local at = os.time({ year = y, month = m, day = d, hour = 12 })
    return os.date("%Y-%m-%d", at) == word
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
---@return result the counts
local function time_report(backend: core.Backend, day: string): Result
    -- Fetch the day's entries
    local entries, message = backend:time_entries(day)
    if not entries then
        return failure(message)
    end

    -- Count each entry into its length bucket and its role
    local lengths: { [number]: number } = {}
    local roles: { [string]: number } = {}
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
    local names: { string } = {}
    for role in pairs(roles) do
        names[#names + 1] = role
    end
    table.sort(names, function(left: string, right: string): boolean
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

---Log minutes on a card, run its clock, or report a day's time entries.
---@param backend the board
---@param opts the flags, `day`, `as` and `note`
---@param args the named arguments, `first` and `second`
---@return result the confirmation or the report
function M.time(backend: core.Backend, opts: command.Opts, args: command.Args): Result
    local positional: { string } = {}
    local first = shape.text(args.first)
    if first then
        positional[1] = first
        local second = shape.text(args.second)
        if second then
            positional[2] = second
        end
    end
    local day, as_flag, note = shape.text(opts.day), shape.text(opts.as), shape.text(opts.note)
    if day then
        if #positional > 0 or as_flag or note then
            return usage("The --day flag takes no card, minutes, " .. AS_FLAG .. " or --note.")
        end
        if not calendar_date(day) then
            return usage("The day is written YYYY-MM-DD and must exist.")
        end
        return time_report(backend, day)
    end
    local clock_words: { [string]: boolean } = clock.WORDS
    if first and clock_words[first] then
        return clock.run(backend, positional, as_flag, note, function(word: string)
            return find_card(backend, word)
        end)
    end
    if #positional ~= 2 then
        return usage("Needs a card and the minutes.")
    end
    local minutes = if positional[2]:match("^%d+$") then tonumber(positional[2]) else nil
    if not minutes or minutes < 1 or minutes > clock.MAX_MINUTES then
        return usage("The minutes are a whole number from 1 to " .. clock.MAX_MINUTES .. ".")
    end
    local role = clock.role(as_flag)
    if not role then
        return usage("The " .. AS_FLAG .. " flag needs the role the time was logged in.")
    end
    local card, err = find_card(backend, positional[1])
    if not card then
        return err or failure(nil)
    end
    local ok, message = backend:log_time(card.id, minutes, role, note)
    if not ok then
        return failure(message)
    end
    local prefix = card.id:sub(1, core.MIN_PREFIX)
    return { output = `logged {text.count(minutes, "minute")} as {role} on {prefix}` }
end

---Change a card's title.
---@param backend the board
---@param _opts the flags, which `rename` has none of
---@param args the named arguments, `card` and the one `title`
---@return result the confirmation
function M.rename(backend: core.Backend, _opts: command.Opts, args: command.Args): Result
    local word = shape.text(args.card)
    local name = shape.text(args.title)
    if not word or not name then
        return usage("Needs a card and the new title.")
    end
    if not name:find("%S") or #name > setup.NAME_CHARS or not name:find(setup.NAME_PATTERN) then
        return usage(
            "A title is one line of up to "
                .. setup.NAME_CHARS
                .. " characters, with no quotes or backslashes."
        )
    end
    local card, err = find_card(backend, word)
    if not card then
        if err and err.unresolved then
            local reason = err.message or ""
            return usage(reason)
        end
        return err or failure(nil)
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

---Read the words of an allow command.
---@param given the words after the card, nil when the card was not given
---@return choice the words to set or the clear, nil when refused
---@return refused the usage error
local function allow_words(given: { string }?): (AllowChoice?, Result?)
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
    local words: { string } = {}
    local seen: { [string]: boolean } = {}
    local none = false
    for _, word in ipairs(given) do
        if word == core.ALLOW_NONE then
            none = true
        elseif not text.index_of(core.ALLOW_WORDS, word) then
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
    return { words = words, none = none }, nil
end

---Find a card and refuse the change when its claim bars the caller.
---@param backend the board
---@param ref the card
---@param what the change refused, for the message
---@return refused the failure or refusal, nil when the caller may change the card
local function claim_refused(backend: core.Backend, ref: string, what: string): Result?
    local found, err = find_card(backend, ref)
    if not found then
        return err or failure(nil)
    end
    return guards.claimant_refused(backend, found, { what = what })
end

---Set the allow words of a card, or clear them, and post the reason as a decision note.
---@param backend the board
---@param opts the flags, `reason`
---@param args the named arguments, `card` and the `words`
---@return result the confirmation
function M.allow(backend: core.Backend, opts: command.Opts, args: command.Args): Result
    -- Refuse a caller that is not a lead, then a missing reason
    if guards.delete_refusal() == guards.Refusal.NOT_LEAD then
        return failure(
            common.not_lead_message(
                "sets a card's allow field",
                ", with the card, the words and the reason"
            )
        )
    end
    local reason = shape.text(opts.reason)
    if reason == nil or reason:find("^%s*$") then
        return usage("Needs --reason TEXT, why the allow field changes.")
    end
    local word = shape.text(args.card)
    local choice, bad = allow_words(if word then listed(args.words) else nil)
    if not choice or not word then
        return bad or failure(nil)
    end

    -- Find the card and word the note
    local card, err = find_card(backend, word)
    if not card then
        return err or failure(nil)
    end
    local agent = dev_os.getenv("DEV_AGENT") or ""
    local who = if agent:find("/", 1, true) then agent else "the owner"
    local note_text = if choice.none
        then `{who} clears this card's allow field, reason: {reason}`
        else `{who} sets this card's allow field to {table.concat(choice.words, ", ")}, `
            .. `reason: {reason}`
    if core.reserved(note_text) then
        return failure(common.RESERVED_NOTE)
    end

    -- Set the field
    local held = claims.read(card.id)
    local fence = held and held.fence
    local short, failed = write_field(
        backend,
        word,
        core.ALLOW_FIELD,
        function(id: string, held_fence: number?)
            return backend:set_field(
                id,
                core.ALLOW_FIELD,
                if choice.none then json.null else choice.words,
                held_fence
            )
        end
    )
    if not short then
        return failed or failure(nil)
    end

    -- Post the reason, and put the old field back when the note fails
    local ok, message = backend:note(card.id, note_text, fence, { kind = core.NoteKind.DECISION })
    if not ok then
        local restored, why = backend:set_field(
            card.id,
            core.ALLOW_FIELD,
            if #card.allow == 0 then json.null else card.allow,
            fence
        )
        if not restored then
            return guards.unqueued(
                failure(
                    `{message} The allow field of {short} was changed `
                        .. `and could not be put back. {why}`
                )
            )
        end
        return guards.unqueued(failure(message))
    end
    if choice.none then
        return { output = "cleared allow " .. short }
    end
    return { output = "set allow " .. short .. ", " .. table.concat(choice.words, " ") }
end

---Replace a card's multiline name field with one name per line.
---@param backend the board
---@param args the parsed arguments, `card` and the `names` list
---@param key the field's key
---@param noun what a name is, for the messages
---@return result the confirmation
local function set_names(
    backend: core.Backend,
    args: command.Args,
    key: string,
    noun: string
): Result
    local names = listed(args.names)
    local word = shape.text(args.card)
    if not word or not names then
        return usage("Needs a card and one or more " .. noun .. " names.")
    end
    for _, name in ipairs(names) do
        if not name:find("%S") or name:find("%c") then
            return usage("A " .. noun .. " name must be one line of text.")
        end
    end
    local refused = claim_refused(backend, word, "change its " .. noun .. "s")
    if refused then
        return refused
    end
    local short, failed = write_field(backend, word, key, function(id: string, fence: number?)
        return backend:set_field(id, key, table.concat(names, "\n"), fence)
    end)
    if not short then
        return failed or failure(nil)
    end
    return { output = "set " .. noun .. "s " .. short .. ", " .. text.count(#names, "name") }
end

---Set the test names of a card.
---@param backend the board
---@param _opts the flags, which `tests` has none of
---@param args the named arguments, `card` and the `names`
---@return result the confirmation
function M.tests(backend: core.Backend, _opts: command.Opts, args: command.Args): Result
    return set_names(backend, args, core.TESTS_FIELD, "test")
end

---Append file names to a card's list and post the reason as a note.
---@param backend the board
---@param opts the flags, `reason`
---@param args the named arguments, `card` and the `names`
---@return result the confirmation
local function add_files(backend: core.Backend, opts: command.Opts, args: command.Args): Result
    -- Check the card, the reason and the names
    local names = listed(args.names)
    local word = shape.text(args.card)
    local reason = shape.text(opts.reason)
    if not word or not names then
        return usage("Needs a card and one or more file names.")
    end
    if reason == nil or not reason:find("%S") then
        return usage("The --add flag needs --reason TEXT.")
    end
    for _, name in ipairs(names) do
        if not name:find("%S") or name:find("%c") then
            return usage("A file name must be one line of text.")
        end
    end
    local card, err = find_card(backend, word)
    if not card then
        return err or failure(nil)
    end

    -- Keep the names the card lacks, once each
    local merged: { string } = { table.unpack(card.files or {}) }
    local seen: { [string]: boolean } = {}
    for _, name in ipairs(merged) do
        seen[name] = true
    end
    local added: { string } = {}
    for _, name in ipairs(names) do
        if not seen[name] then
            seen[name] = true
            added[#added + 1] = name
            merged[#merged + 1] = name
        end
    end
    local prefix = card.id:sub(1, core.MIN_PREFIX)
    if #added == 0 then
        return { output = `files {prefix} already hold those names` }
    end
    local body = `Added files: {table.concat(added, ", ")}. Reason: {reason}`

    -- Write the list, then the note
    local short, failed = write_field(
        backend,
        word,
        core.FILES_FIELD,
        function(id: string, fence: number?)
            local joined = table.concat(merged, "\n")
            local ok, message = backend:set_field(id, core.FILES_FIELD, joined, fence)
            if not ok then
                return ok, message
            end
            ok, message = backend:note(id, body, fence, { kind = core.NoteKind.STATUS })
            if not ok then
                return ok, `The files were added, but the note failed. {message} It read "{body}".`
            end
            return true, nil
        end
    )
    if not short then
        return failed or failure(nil)
    end
    return { output = `added files {short}, {text.count(#added, "name")}` }
end

---Set the file names of a card, or append names with `--add`.
---@param backend the board
---@param opts the flags, `add` and `reason`
---@param args the named arguments, `card` and the `names`
---@return result the confirmation
function M.paths(backend: core.Backend, opts: command.Opts, args: command.Args): Result
    local result: Result
    if opts.add == true then
        result = add_files(backend, opts, args)
    elseif opts.reason ~= nil then
        return usage("The --reason flag goes with --add.")
    else
        result = set_names(backend, args, core.FILES_FIELD, "file")
    end
    local word = shape.text(args.card)
    if result.message or not word then
        return result
    end
    result.warnings = write.shared_files(backend, word, listed(args.names) or {})
    return result
end

---Find the two cards a link command joins.
---@param backend the board
---@param args the named arguments, `card`, `kind` and `other`
---@return ends the two cards and the word that names the second, nil when refused
---@return refused the usage error or failure
local function link_ends(backend: core.Backend, args: command.Args): (LinkEnds?, Result?)
    local word, kind, other_word =
        shape.text(args.card), shape.text(args.kind), shape.text(args.other)
    if not word or not kind or not other_word then
        return nil, usage("Needs a card, a kind (" .. LINK_HELP .. ") and the other card.")
    end
    if not text.index_of(core.LINK_KINDS, kind) then
        return nil, usage("Unknown link kind " .. kind .. ". The kinds are " .. LINK_HELP .. ".")
    end
    local card, err = find_card(backend, word)
    if not card then
        return nil, err
    end
    local other, shown, why = other_card(backend, other_word)
    if not other or not shown then
        return nil, why
    end
    return { card = card, other = other, shown = shown }, nil
end

---Link a card to another card.
---@param backend the board
---@param _opts the flags, which `link` has none of
---@param args the named arguments, `card`, `kind` and `other`
---@return result the confirmation
function M.link(backend: core.Backend, _opts: command.Opts, args: command.Args): Result
    local ends, err = link_ends(backend, args)
    if not ends then
        return err or failure(nil)
    end
    local card, other, shown = ends.card, ends.other, ends.shown
    local kind = shape.text(args.kind) or ""
    if kind == core.LinkKind.PARENT and other.kind ~= core.Kind.EPIC then
        local prefix = other.id:sub(1, core.MIN_PREFIX)
        return failure(
            "Card "
                .. shown
                .. " is not an epic. Make it one with `dev board epic "
                .. prefix
                .. "`"
                .. (if shown == prefix then "" else " from the project that owns that board")
                .. "."
        )
    end
    local ok, message = backend:link(card.id, kind, other.id)
    if not ok then
        return failure(message)
    end
    return { output = "linked " .. card.id:sub(1, core.MIN_PREFIX) .. " " .. kind .. " " .. shown }
end

---Make a card an epic.
---@param backend the board
---@param _opts the flags, which `epic` has none of
---@param args the named arguments, `card`
---@return result the confirmation
function M.epic(backend: core.Backend, _opts: command.Opts, args: command.Args): Result
    local word = shape.text(args.card)
    if not word then
        return usage("Needs a card.")
    end
    local card, err = find_card(backend, word)
    if not card then
        return err or failure(nil)
    end
    local held = claims.read(card.id)
    local ok, message = backend:make_epic(card.id, held and held.fence)
    if not ok then
        return failure(message)
    end
    return { output = "made " .. card.id:sub(1, core.MIN_PREFIX) .. " an epic" }
end

---Show, set or clear a card's due date.
---@param backend the board
---@param opts the flags, `clear`
---@param args the named arguments, `card` and `date`
---@return result the due date or the confirmation
function M.due(backend: core.Backend, opts: command.Opts, args: command.Args): Result
    local word = shape.text(args.card)
    local date = shape.text(args.date)
    local clear = opts.clear == true
    if not word or (clear and date) then
        return usage("Needs a card, and a YYYY-MM-DD date or --clear.")
    end
    if date and not calendar_date(date) then
        return usage("The date is written YYYY-MM-DD and must exist.")
    end
    local card, err = find_card(backend, word)
    if not card then
        return err or failure(nil)
    end
    local short = card.id:sub(1, core.MIN_PREFIX)
    if not date and not clear then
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

---Move a card to the bin with the reason written on it.
---@param backend the board
---@param opts the flags, `reason`
---@param args the named arguments, `card`
---@return result the confirmation
function M.delete(backend: core.Backend, opts: command.Opts, args: command.Args): Result
    local word = shape.text(args.card)
    local reason = shape.text(opts.reason)
    if not word or reason == nil or reason:find("^%s*$") then
        return usage("Needs a card and --reason TEXT.")
    end
    if guards.delete_refusal() == guards.Refusal.NOT_LEAD then
        return failure(common.not_lead_message())
    end
    local bin = backend.bin
    if not bin then
        return failure(NO_BIN)
    end
    local reason_text = "the lead deletes this card, reason: " .. reason
    if core.reserved(reason_text) then
        return failure(common.RESERVED_NOTE)
    end
    local card, err = find_card(backend, word)
    if not card then
        return err or failure(nil)
    end
    local ok, message = backend:note(card.id, reason_text, nil, { kind = core.NoteKind.DECISION })
    if not ok then
        return failure(message)
    end
    ok, message = bin(backend, card.id)
    if not ok then
        return failure(message)
    end
    return { output = "moved " .. card.id:sub(1, core.MIN_PREFIX) .. " to the bin" }
end

---Bring a card back from the bin.
---@param backend the board
---@param _opts the flags, which `restore` has none of
---@param args the named arguments, `card`
---@return result the confirmation
function M.restore(backend: core.Backend, _opts: command.Opts, args: command.Args): Result
    local word = shape.text(args.card)
    if not word then
        return usage("Needs a card.")
    end
    local restore, binned_cards = backend.restore, backend.binned
    if not restore or not binned_cards then
        return failure(NO_RESTORE)
    end
    local binned, message = binned_cards(backend)
    if not binned then
        return failure(message)
    end
    local item, why = core.resolve(binned, word, "card in the bin")
    if not item then
        return failure(why)
    end
    local column
    column, message = restore(backend, item.id)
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

---Remove a link from a card.
---@param backend the board
---@param _opts the flags, which `unlink` has none of
---@param args the named arguments, `card`, `kind` and `other`
---@return result the confirmation
function M.unlink(backend: core.Backend, _opts: command.Opts, args: command.Args): Result
    local ends, err = link_ends(backend, args)
    if not ends then
        return err or failure(nil)
    end
    local card, other, shown = ends.card, ends.other, ends.shown
    local kind = shape.text(args.kind) or ""
    local list, message = backend:links(card.id)
    if not list then
        return failure(message)
    end
    for _, link in ipairs(list) do
        if link.kind == kind and link.id == other.id then
            local ok
            ok, message = backend:unlink(card.id, kind, other.id)
            if not ok then
                return failure(message)
            end
            return {
                output = "unlinked "
                    .. card.id:sub(1, core.MIN_PREFIX)
                    .. " "
                    .. kind
                    .. " "
                    .. shown,
            }
        end
    end
    local held = if #list == 0
        then "It holds no links."
        else "Its links are listed below.\n" .. cli_setup.link_rows(list)
    return failure("The card holds no " .. kind .. " link to " .. shown .. ". " .. held)
end

---List the files a card holds.
---@param backend the board
---@param _opts the flags, which `attachments` has none of
---@param args the named arguments, `card`
---@return result one line per file
function M.attachments(backend: core.Backend, _opts: command.Opts, args: command.Args): Result
    local word = shape.text(args.card)
    if word == nil then
        return usage("Needs a card.")
    end
    local card, err = find_card(backend, word)
    if not card then
        return err or failure(nil)
    end
    local held, message = backend:attachments(card.id)
    if not held then
        return failure(message)
    end
    if #held == 0 then
        return { output = "No attachments." }
    end
    local lines: { string } = {}
    for _, attachment in ipairs(held) do
        lines[#lines + 1] = attachment.id:sub(1, core.MIN_PREFIX)
            .. "  "
            .. string.format("%d", attachment.size)
            .. "  "
            .. attachment.name
    end
    return { output = table.concat(lines, "\n") }
end

---Remove a file from a card.
---@param backend the board
---@param _opts the flags, which `detach` has none of
---@param args the named arguments, `card` and `attachment`
---@return result the confirmation
function M.detach(backend: core.Backend, _opts: command.Opts, args: command.Args): Result
    local word, wanted = shape.text(args.card), shape.text(args.attachment)
    if word == nil or wanted == nil then
        return usage("Needs a card and an attachment id.")
    end
    local card, err = find_card(backend, word)
    if not card then
        return err or failure(nil)
    end
    local held, message = backend:attachments(card.id)
    if not held then
        return failure(message)
    end
    local match: core.Attachment? = nil
    for _, attachment in ipairs(held) do
        if attachment.id:sub(1, #wanted) == wanted then
            if match then
                return failure(wanted .. " matches more than one attachment.")
            end
            match = attachment
        end
    end
    if not match then
        return failure("The card holds no attachment with the id " .. wanted .. ".")
    end
    local ok
    ok, message = backend:detach(card.id, match.id)
    if not ok then
        return failure(message)
    end
    return { output = "detached " .. match.id:sub(1, core.MIN_PREFIX) .. " " .. match.name }
end

---Replace the bytes of a card's file, keeping its id and name.
---@param backend the board
---@param _opts the flags, which `replace` has none of
---@param args the named arguments, `card`, `attachment` and `file`
---@return result the confirmation
function M.replace(backend: core.Backend, _opts: command.Opts, args: command.Args): Result
    local word, wanted = shape.text(args.card), shape.text(args.attachment)
    local file = shape.text(args.file)
    if word == nil or wanted == nil or file == nil then
        return usage("Needs a card, an attachment id and a file.")
    end
    if not fs.is_file(file) then
        return failure(`The path {file} is not a file.`)
    end
    local card, err = find_card(backend, word)
    if not card then
        return err or failure(nil)
    end
    local held, message = backend:attachments(card.id)
    if not held then
        return failure(message)
    end
    local matches: { core.Attachment } = {}
    for _, attachment in ipairs(held) do
        if attachment.id:sub(1, #wanted) == wanted then
            matches[#matches + 1] = attachment
        end
    end
    if #matches == 0 then
        return failure(`The card holds no attachment with the id {wanted}.`)
    end
    if #matches > 1 then
        return failure(`{wanted} matches more than one attachment.`)
    end
    local made
    made, message = backend:replace(card.id, matches[1].id, file)
    if not made then
        return failure(message)
    end
    return { output = `replaced {made.id:sub(1, core.MIN_PREFIX)} {made.name}` }
end

---Download a file of a card to a folder.
---@param backend the board
---@param opts the flags, `out`
---@param args the named arguments, `card` and `attachment`
---@return result the path of the downloaded file
function M.download(backend: core.Backend, opts: command.Opts, args: command.Args): Result
    local word, wanted = shape.text(args.card), shape.text(args.attachment)
    if word == nil or wanted == nil then
        return usage("Needs a card and an attachment id or name.")
    end
    local card, err = find_card(backend, word)
    if not card then
        return err or failure(nil)
    end
    local held, message = backend:attachments(card.id)
    if not held then
        return failure(message)
    end
    local matches: { core.Attachment } = {}
    for _, attachment in ipairs(held) do
        if attachment.id:sub(1, #wanted) == wanted or attachment.name == wanted then
            matches[#matches + 1] = attachment
        end
    end
    if #matches == 0 then
        return failure("The card holds no attachment with the id or name " .. wanted .. ".")
    end
    if #matches > 1 then
        return failure(wanted .. " matches more than one attachment.")
    end
    local match = matches[1]
    local name = fs.basename(match.name)
    if name == "" or name == "." or name == ".." then
        return failure("The attachment's name " .. match.name .. " cannot name a file.")
    end
    local given = shape.text(opts.out)
    if given and not fs.is_dir(given) then
        return failure(given .. " is not a directory.")
    end
    local dir: string
    if given then
        dir = given
    else
        local made, why, reason = fs.mktemp({ prefix = "dev-board-download", dir = true })
        if not made then
            if reason == fs.Reason.TEMP then
                return failure("Cannot make a temporary folder for the download.")
            end
            return failure(why)
        end
        dir = made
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

return M

--!strict
local claims = require("@dev/board/claims")
local clock = require("@dev/board/clock")
local command = require("@dev/command")
local core = require("@dev/board/core")
local guards = require("@dev/board/guards")
local queue = require("@dev/board/queue")
local runtime = require("@dev/runtime")
local shape = require("@dev/shape")
local spec = require("@dev/spec")
local text = require("@dev/text")
local os = require("@dev/os")

---The helpers every group of board subcommands shares.
local M = {}

local UNKNOWN_COLUMN = "?"
local RESERVED_NOTE = "A note cannot begin with "
    .. `{core.CHECK_PREFIX}, which \`dev board check\` writes, `
    .. `{core.DESCRIPTION_PREFIX}, which \`dev board check\` writes for a description, `
    .. `{core.REVIEW_PREFIX}, which \`dev board review\` writes, `
    .. `{core.CLAIM_PREFIX}, which taking a card writes, `
    .. `{core.TICK_PREFIX}, which ticking an outcome writes, `
    .. `{core.ANSWER_PREFIX}, which \`dev board answer\` writes, `
    .. `{core.LIFT_PREFIX}, which \`dev board lift\` writes, `
    .. `{core.HOLD_PREFIX}, which \`dev board check --hold\` writes, `
    .. `{core.LAND_ROWS_PREFIX}, which \`dev board land\` writes, `
    .. "or the start of a land note (Landed commit, landed HEX on NAME/main or Landed change), "
    .. "which `dev board land` and `dev board move --landed-with` write. "
    .. "It cannot end with a blank line and a dev-agent: line, "
    .. "which dev appends to name the poster."
local usage = guards.usage
local failure = guards.failure

---What a board command returns: the line to print on success, a code and a message on failure.
export type Result = guards.Result

---Replay idempotency for each queued subcommand
local QUEUE_RULES: { [string]: { idempotent: boolean } } = {
    add = { idempotent = false },
    move = { idempotent = true },
    discard_move = { idempotent = true },
    order = { idempotent = true },
    note = { idempotent = false },
    size = { idempotent = true },
    label = { idempotent = true },
    link = { idempotent = true },
    epic = { idempotent = false },
    due = { idempotent = true },
    edit = { idempotent = true },
    rename = { idempotent = true },
    checks = { idempotent = true },
    allow = { idempotent = true },
    tests = { idempotent = true },
    paths = { idempotent = true },
    outcome = { idempotent = false },
}

---Say that a clock did not follow a change.
---@param opening what the change did
---@param reason why the clock did not follow
---@param detail the board's words for it
local function clock_note(opening: string, reason: clock.Reason?, detail: string): string
    local note_text = `{opening} {detail}`
    if reason == clock.Reason.DROPPED then
        note_text = `{note_text} The clock was dropped.`
    end
    return note_text
end

---Say how many minutes a dropped clock lost.
---@param card the card the clock ran on
---@param lost the minutes the clock lost
---@param detail the board's words for it
local function dropped_line(card: core.Card, lost: number, detail: string): string
    return `The clock dropped {text.count(lost, "minute")} on {card.id:sub(1, core.MIN_PREFIX)}. {detail}`
end

---Say why the queue of unsent changes could not be used.
---@param path the queue file
---@param reason why the queue is unreadable
---@param message the queue's words for it
local function queue_unreadable(path: string, reason: queue.Reason?, message: string): string
    if reason == queue.Reason.READ then
        return `Cannot read the queue at {path}. {text.sentence(message)}`
    end
    return text.sentence(message)
end

---Write the refusal of a command that only a lead runs.
---@param action what the lead does, nil for deleting a card
---@param ask what to bring to the lead, as a phrase that follows `Ask the lead`
local function not_lead_message(action: string?, ask: string?): string
    local agent = os.getenv("DEV_AGENT") or ""
    local bring = ask or if action then "" else ", with the card and the reason"
    return `Only the lead {action or "deletes a card"}. DEV_AGENT {agent} is refused. Ask the lead{bring}.`
end

---The folder of the spec files, one per subcommand
local SPEC_DIR = "luau/dev/commands/board/"
local specs: { [string]: command.Spec | false } = {}

---Load the spec of a subcommand from the embedded command files.
---@param sub the subcommand, `ls` or `token mint`
---@return spec the validated spec, nil when the subcommand has no spec file
local function spec_of(sub: string): command.Spec?
    local cached = specs[sub]
    if cached ~= nil then
        return cached or nil
    end
    local path = SPEC_DIR .. sub:gsub(" ", "/") .. ".luau"
    local source = runtime.asset(path)
    if not source then
        specs[sub] = false
        return nil
    end
    local env = setmetatable({ command = command }, { __index = _G })
    local chunk, why = runtime.load(source, `@{path}`, env)
    if not chunk then
        error(why)
    end

    -- A board spec file returns its spec table, which spec.parse checks as it reads the words
    local loaded = chunk() :: command.Spec
    specs[sub] = loaded
    return loaded
end

---Parse the words of a subcommand through its spec.
---@param sub the subcommand
---@param argv the words after the subcommand
---@return opts the flags by name with `-` as `_`, nil on a usage error
---@return args the named arguments, or the usage error
---@return passthrough the words after `--`
local function reparse(
    sub: string,
    argv: { string }
): (command.Opts?, command.Args | Result, { string }?)
    local flag_spec = spec_of(sub)
    local opts, args, passthrough = spec.parse(flag_spec, argv)
    if not opts then
        local reason = tostring(args)
        return nil, usage(reason), nil
    end
    local orders = opts.orders
    if sub == "session" and orders ~= nil then
        local given = shape.words(orders)
        if #given > 1 then
            return nil, usage("The --orders flag takes one value, so give its text once."), nil
        end
        opts.orders = given[1]
    end
    return opts, args, passthrough
end

---Tell whether replaying a queued change twice does no more harm than once.
---@param sub the queued subcommand
---@param argv the queued words
local function idempotent(sub: string, argv: { string }): boolean
    local rule = QUEUE_RULES[sub]
    if rule ~= nil and rule.idempotent then
        return true
    end
    if sub ~= "outcome" then
        return false
    end
    local opts = reparse(sub, argv)
    return opts ~= nil
        and (opts.tick ~= nil or opts.untick ~= nil)
        and opts.delete == nil
        and opts.rename == nil
end

---Give a flag's repeated values as a list, nil when the flag was not given.
---@param values the values the spec gathered
---@return list the values, nil when there are none
local function listed(values: unknown): { string }?
    local words = shape.words(values)
    if #words == 0 then
        return nil
    end
    return words
end

---Find the board a command names with `--board` or a `BOARD:CARD` word.
---@param backend the board the command ran against
---@param card the card word
---@param board_name the value of `--board`
---@return home the board the card is on, nil when refused
---@return word the card word without its board prefix
---@return refused the usage error or failure, set when home is nil
local function home_of(
    backend: core.Backend,
    card: string?,
    board_name: string?
): (core.Backend?, string?, Result?)
    if card == nil then
        return nil, nil, usage("Needs a card.")
    end
    local words = { card }
    if board_name ~= nil then
        words = { card, "--board", board_name }
    end
    local home, rest, refused = guards.on_board(backend, words)
    if not home or not rest then
        return nil, nil, refused
    end
    return home, rest[1], nil
end

---Read the column set the runner chose for the board.
---@param backend the board
---@return stages the board's stages, which the runner sets before a command runs
local function stages_of(backend: core.Backend): core.Stages
    local stages = backend.stages
    assert(stages, "the runner sets the board's stages before a command runs")
    return stages
end

---Resolve a column word to the board's column name.
---@param backend the board
---@param word the column word
---@return column the column name, nil when the board has none by that word
---@return refused the usage error naming the columns
local function named_column(backend: core.Backend, word: string): (string?, Result?)
    local stages = stages_of(backend)
    local column = stages:column(word)
    if not column then
        return nil, usage(`Unknown column {word}. The columns are {stages:help()}.`)
    end
    return column, nil
end

---Resolve a lane word to the board's lane name.
---@param backend the board
---@param word the lane word
---@return lane the lane name, nil when refused
---@return refused the usage error or failure
local function named_lane(backend: core.Backend, word: string): (string?, Result?)
    local lanes, message = backend:lanes()
    if not lanes then
        return nil, failure(message)
    end
    for _, lane in ipairs(lanes) do
        if lane:lower() == word:lower() then
            return lane, nil
        end
    end
    if #lanes == 0 then
        return nil, usage(`The board has no lanes, so --lane {word} names none.`)
    end
    return nil, usage(`Unknown lane {word}. The lanes are {table.concat(lanes, ", ")}.`)
end

---Resolve a size word to the board's colour.
---@param word the size word
---@return color the colour, nil when the size is unknown
---@return refused the usage error naming the sizes
local function sized(word: string): (string?, Result?)
    local color = core.size_color(word)
    if not color then
        return nil, usage(`Unknown size {word}. The sizes are {core.size_help()}.`)
    end
    return color, nil
end

---Tell whether a card's size keeps it out of Ready.
---@param color the card's colour
---@return unready whether the card is unsized or red
local function unready(color: string?): boolean
    return color == nil or color == core.SIZES.unsized or color == core.SIZES["3+"]
end

type MissingFlag = {
    ---the text of a missing part, as `core.unplanned` words it
    part: string,
    ---the add flag that supplies it, false when passing a flag cannot fix it
    flag: string | false,
}

---The add flag that supplies each part `core.unplanned` can report missing, most specific first.
---A false flag marks a problem that passing a flag again cannot fix.
local MISSING_FLAGS: { MissingFlag } = {
    { part = core.MISPLACED, flag = false },
    { part = " for an epic", flag = false },
    { part = core.SOURCE, flag = "--source" },
    { part = core.HEADINGS[3], flag = "--out-of-scope" },
    { part = core.HEADINGS[2], flag = "--change" },
    { part = core.HEADINGS[1], flag = "--problem" },
    { part = "Done when", flag = "--done-when" },
    { part = "a size", flag = "--size" },
}

---List the add flags that supply what a card still lacks, each once, in the order reported.
---@param missing problems from `core.unplanned`
local function missing_flags(missing: { string }): { string }
    local flags: { string } = {}
    local seen: { [string]: boolean } = {}
    for _, item in ipairs(missing) do
        for _, pair in ipairs(MISSING_FLAGS) do
            if item:find(pair.part, 1, true) then
                local flag = pair.flag
                if flag and not seen[flag] then
                    seen[flag] = true
                    flags[#flags + 1] = flag
                end
                break
            end
        end
    end
    return flags
end

---Refusal messages for reserved card fields, by key
local FIELD_REFUSALS: { [string]: string } = {
    [core.CHECKS_FIELD] = "The board has no checks field. Run `dev board init` to add it.",
}

---Say why a card cannot take a custom field: the board does not define it.
---@param backend the board
---@param key the field's key
---@return reason the reason, nil when the board has the field
---@return failure the failure when the board could not be asked
local function named_field_problem(backend: core.Backend, key: string): (string?, Result?)
    local has, message = backend:has_field(key)
    if has == nil then
        return nil, failure(message)
    end
    if not has then
        return FIELD_REFUSALS[key]
            or `The board has no {core.field_key(key)} field. Run \`dev board init\` to add it.`,
            nil
    end
    return nil, nil
end

---Check that a label is one word that does not start with a dash.
---@param label the label
---@return label the label, nil when refused
---@return refused the usage error
local function plain(label: string): (string?, Result?)
    if label == "" or label:find("%s") or label:find("%c") or label:sub(1, 1) == "-" then
        return nil, usage(`Label {label} must be one word that does not start with -.`)
    end
    return label, nil
end

---Write the table line of a card.
---@param card the card
local function card_line(card: core.Card): string
    return core.table_lines({ core.cells(card, { lanes = card.lane ~= nil }) })[1]
end

---Build the link line for `card`.
---@param backend the board
---@param card the card
---@return lines the card's link line behind a newline, empty when the board has no host
local function link_suffix(backend: core.Backend, card: core.Card): string
    local card_url = backend.card_url
    if not card_url then
        return ""
    end
    return `\nlink: {card_url(backend, card.id)}`
end

---Find the card a word names on the board.
---@param backend the board
---@param word the card word, an id prefix or a name
---@return card the card, nil when refused
---@return refused the failure, marked unresolved when the word named no one card
local function find_card(backend: core.Backend, word: string): (core.Card?, Result?)
    if core.is_card_prefix(word) then
        local card = backend:card(word:lower())
        if card and card.column ~= UNKNOWN_COLUMN then
            return card, nil
        end
    end
    local cards, message = backend:cards({ summary = true })
    if not cards then
        return nil, failure(message)
    end
    local found, why = core.resolve(cards, word)
    if not found then
        local unresolved = failure(why)
        unresolved.unresolved = true
        return nil, unresolved
    end
    local card, card_message = backend:card(found.id)
    if not card then
        return nil, failure(card_message)
    end
    return card, nil
end

---Find a card and replace one of its custom fields under its claim's fence.
---@param backend the board
---@param ref the card word
---@param key the field's key
---@param write the write to send, given the card id and the claim's fence
---@return short the card's short id, nil on a failure
---@return refused the failure
local function write_field(
    backend: core.Backend,
    ref: string,
    key: string,
    write: (id: string, fence: number?) -> (boolean?, string?)
): (string?, Result?)
    local card, err = find_card(backend, ref)
    if not card then
        return nil, err
    end
    local why, problem = named_field_problem(backend, key)
    if problem then
        return nil, problem
    end
    if why then
        return nil, failure(why)
    end
    local held = claims.read(card.id)
    local ok, message = write(card.id, held and held.fence)
    if not ok then
        return nil, failure(message)
    end
    return card.id:sub(1, core.MIN_PREFIX), nil
end

---Find a card that may sit on another board, named `BOARD:PREFIX`.
---@param backend the board
---@param word the card word
---@return card the card, nil when refused
---@return shown the word that names the card from this board
---@return refused the failure
local function other_card(backend: core.Backend, word: string): (core.Card?, string?, Result?)
    local other_name, prefix = word:match("^(.+):([^:]*)$")
    local home = backend
    local bare = word
    if other_name and prefix then
        local opened, why = backend:other_board(other_name)
        if not opened then
            return nil, nil, failure(why)
        end
        home = opened
        bare = prefix
    end
    local other, err = find_card(home, bare)
    if not other then
        local refusal = err
        local refused_message = refusal and refusal.message
        if not other_name and refused_message and refused_message:find("^No card starts with") then
            refusal = failure(`{refused_message} For a card on another board, give BOARD:PREFIX.`)
        end
        return nil, nil, refusal
    end
    local board_prefix = if other_name then `{other_name}:` else ""
    return other, `{board_prefix}{other.id:sub(1, core.MIN_PREFIX)}`, nil
end

M.RESERVED_NOTE = RESERVED_NOTE
M.QUEUE_RULES = QUEUE_RULES
M.clock_note = clock_note
M.dropped_line = dropped_line
M.queue_unreadable = queue_unreadable
M.not_lead_message = not_lead_message
M.spec_of = spec_of
M.reparse = reparse
M.idempotent = idempotent
M.listed = listed
M.home_of = home_of
M.stages_of = stages_of
M.named_column = named_column
M.named_lane = named_lane
M.sized = sized
M.unready = unready
M.missing_flags = missing_flags
M.named_field_problem = named_field_problem
M.plain = plain
M.card_line = card_line
M.link_suffix = link_suffix
M.find_card = find_card
M.UNKNOWN_COLUMN = UNKNOWN_COLUMN
M.write_field = write_field
M.other_card = other_card

return M

--!strict
local core = require("@dev/board/core")
local review = require("@dev/board/review")

---The rules `dev board lint` holds every card to, with no read of the board of its own.
local M = {}

---The most words an open card's description holds.
M.MAX_WORDS = 400

---The stable name of each rule, which `dev board lint --rule` takes and every finding prints.
M.RULE = {
    SIZE = "size",
    PLAN = "plan",
    OUTCOMES_UNREADABLE = "outcomes-unreadable",
    CHECKS_ROW = "checks-row",
    REQUIRED_ROWS = "required-rows",
    BARE_ROWS = "bare-rows",
    OUTCOME_CHECK = "outcome-check",
    OUTCOME_ON_MAIN = "outcome-on-main",
    RED_READY = "red-ready",
    WORDS = "words",
    HUMAN_COLUMN = "human-column",
    AGENT_QUESTION_UNSIZED = "agent-question-unsized",
    AGENT_QUESTION_COLUMN = "agent-question-column",
    HUMAN_NO_QUESTION = "human-no-question",
    BLOCKED_NO_REASON = "blocked-no-reason",
    NO_CLAIMANT = "no-claimant",
    CHILDREN_OPEN = "children-open",
    OUTCOMES_UNTICKED = "outcomes-unticked",
    BUILT_AND_REVIEWED = "built-and-reviewed",
    BUILT_AND_VERIFIED = "built-and-verified",
    BLOCKED_UNCLASSIFIED = "blocked-unclassified",
    OWNER_QUESTION_UNLABELLED = "owner-question-unlabelled",
    READY_LINK_BLOCKED = "ready-link-blocked",
    WAITING_PROMOTABLE = "waiting-promotable",
    WAITING_MISPLACED = "waiting-misplaced",
    HUMAN_ACTION_READY = "human-action-ready",
    JUDGED_OUTCOMES = "judged-outcomes",
    SIBLING_LINK = "sibling-link",
}

---The rules whose findings print as warnings and leave the exit code alone.
M.WARNING = {
    [M.RULE.READY_LINK_BLOCKED] = true,
    [M.RULE.WAITING_PROMOTABLE] = true,
    [M.RULE.WAITING_MISPLACED] = true,
    [M.RULE.SIBLING_LINK] = true,
}

---List every rule name, sorted.
function M.names(): { string }
    local names: { string } = {}
    local rules: { [string]: string } = M.RULE
    for _, name in pairs(rules) do
        names[#names + 1] = name
    end
    table.sort(names)
    return names
end

export type Opts = {
    ---the board's columns
    stages: core.Stages,
    ---lazy readers of the card's comments, links and children
    facts: Facts,
    ---whether a Done card is held to the v4 sections and its outcomes too
    strict: boolean?,
    ---the checks rows every open card must hold, none when nil
    required: { string }?,
    ---the rows an open card's checks must hold exactly, none when nil
    bare: { string }?,
    ---the column that holds the Waiting stage, nil on a board with none
    waiting: string?,
}

export type Facts = {
    ---the card's comments, read only when a rule needs them
    comments: () -> ({ core.Comment }?, string?),
    ---the card's links, read only when a rule needs them
    links: () -> ({ core.Link }?, string?),
    ---the card's children, total 0 when it has none, and whether it is an epic
    children: () -> (Kids?, string?),
    ---the state of the cards the card is blocked by, read only when a rule needs it
    blockers: () -> (Blockers?, string?),
    ---the open siblings the card is `blocked_by`, read only when a rule needs them
    siblings: () -> ({ Sibling }?, string?),
}

export type Sibling = {
    ---the sibling's full id
    id: string,
    ---the paths of the sibling's files field
    files: { string },
}

export type Blockers = {
    ---how many `blocked_by` links point at an open card
    open: number,
    ---how many of those sit in Icebox, Backlog, Ready, Waiting or Blocked, not in flight
    stalled: number,
    ---how many `blocked_by` links point at a Done card
    done: number,
    ---whether a link points at another board or a card that could not be found
    unreadable: boolean,
}

export type Kids = {
    ---how many children are done
    done: number,
    ---how many children there are
    total: number,
    ---whether the card is an epic
    epic: boolean?,
}

export type Finding = {
    ---the stable name of the rule
    rule: string,
    ---what the card breaks
    text: string,
    ---whether the finding is a warning that leaves the exit code alone
    warning: boolean?,
}

local RULE = M.RULE

---The actor kind a comment from a token carries.
local AGENT = core.ACTOR.AGENT

---Tell whether an outcome's text says the change is on main or lands first.
---@param name the outcome text
local function waits_for_land(name: string): boolean
    return name:find("on main", 1, true) ~= nil or name:find("after land", 1, true) ~= nil
end

local function word_count(description: string?): number
    local count = 0
    if not description then
        return 0
    end
    for _ in description:gmatch("%S+") do
        count = count + 1
    end
    return count
end

local function asks(comments: { core.Comment }): boolean
    for _, comment in ipairs(comments) do
        if comment.kind == core.NoteKind.QUESTION or comment.kind == core.NoteKind.BLOCKED then
            return true
        end
    end
    return false
end

---Tell whether an agent left a question that nobody has answered.
---@param comments the card's comments
local function agent_asked(comments: { core.Comment }): boolean
    for _, comment in ipairs(comments) do
        local question = comment.question
        if comment.actor == AGENT and question and not question.answer then
            return true
        end
    end
    return false
end

---Describe a Blocked card that gives no reason to be blocked.
---@param facts the card's lazy readers
---@param read the cached reader of the card's comments
---@return the finding text, nil when the card gives a reason
---@return why a read failed
local function blocked_rule(
    facts: Facts,
    read: () -> ({ core.Comment }?, string?)
): (string?, string?)
    local comments, why = read()
    if not comments then
        return nil, why
    end
    if asks(comments) then
        return nil, nil
    end
    local links: { core.Link }?
    links, why = facts.links()
    if not links then
        return nil, why
    end
    for _, link in ipairs(links) do
        if link.kind == core.LinkKind.BLOCKED_BY then
            return nil, nil
        end
    end
    return "blocked with no question or blocked note and no blocker", nil
end

---Describe the outcomes of a card that are still open.
---@param card the card
---@return how many outcomes are open, nil when all are ticked
local function unticked(card: core.Card): string?
    local open = 0
    for _, outcome in ipairs(card.outcomes) do
        if not outcome.done then
            open = open + 1
        end
    end
    if open > 0 then
        return open .. " of " .. #card.outcomes .. " outcomes unticked"
    end
    return nil
end

---Name who both claimed a card and recorded a review on it.
---@param comments the card's comments
---@return the overlapping names, nil when no name played both roles
local function overlap(comments: { core.Comment }): string?
    local builders = core.claimants(comments)
    local seen: { [string]: boolean } = {}
    local names: { string } = {}
    for _, comment in ipairs(comments) do
        local record = review.parse(comment.body)
        if record and builders[record.by] and not seen[record.by] then
            seen[record.by] = true
            names[#names + 1] = record.by
        end
    end
    table.sort(names)
    if #names > 0 then
        return "built and reviewed by the same name: " .. table.concat(names, ", ")
    end
    return nil
end

---Name who both claimed a card and ticked an outcome on it.
---@param comments the card's comments
---@return the overlapping names, nil when no name played both roles
local function verified_overlap(comments: { core.Comment }): string?
    local builders = core.claimants(comments)
    local names: { string } = {}
    for name in pairs(core.tickers(comments)) do
        if builders[name] then
            names[#names + 1] = name
        end
    end
    table.sort(names)
    if #names > 0 then
        return "built and verified by the same name: " .. table.concat(names, ", ")
    end
    return nil
end

---The folders whose files never count as shared between two cards.
local UNCOUNTED_FOLDERS = { "generated", "tests/dev/fixtures", "docs" }

---The pattern of a folder name, anywhere in a path, that holds snapshots and never counts.
local UNCOUNTED_SNAPSHOT = "snapshots?$"

---The files that never count as shared between two cards, wherever they sit.
local UNCOUNTED_FILES = { ["README.md"] = true, ["CLAUDE.md"] = true, ["AGENTS.md"] = true }

---Tell whether a path of a files field counts as a shared source or test path.
---@param path a path of a files field
local function counts(path: string): boolean
    local trimmed = path:gsub("/+$", "")
    if UNCOUNTED_FILES[trimmed:match("[^/]+$") or ""] then
        return false
    end
    for _, folder in ipairs(UNCOUNTED_FOLDERS) do
        if trimmed == folder or trimmed:sub(1, #folder + 1) == folder .. "/" then
            return false
        end
    end
    for segment in trimmed:gmatch("[^/]+") do
        if segment:match(UNCOUNTED_SNAPSHOT) then
            return false
        end
    end
    return true
end

---Keep the paths of a files field that count as shared source or test paths.
---@param paths a files field
local function counted(paths: { string }): { string }
    local kept: { string } = {}
    for _, path in ipairs(paths) do
        if counts(path) then
            kept[#kept + 1] = path
        end
    end
    return kept
end

---Tell whether a card carries any `needs:` label.
---@param card the card
local function needs_label(card: core.Card): boolean
    for _, label in ipairs(card.labels or {}) do
        if label:sub(1, 6) == "needs:" then
            return true
        end
    end
    return false
end

---List the rules a card breaks.
---@param card the card
---@param opts the board's columns, the lazy reads and whether Done cards are held to the v4 sections too
---@return the rule name and text of each finding, empty when the card follows every rule
---@return why a read failed
---@return the indexes of the findings only the owner can fix
function M.card(card: core.Card, opts: Opts): ({ Finding }?, string?, { [number]: boolean }?)
    if core.is_turn_card(card) then
        return {}, nil, {}
    end
    local stages, facts = opts.stages, opts.facts
    local rules: { Finding } = {}
    local owned: { [number]: boolean } = {}
    local human = core.labelled(card, core.NEEDS_HUMAN)
    local function add(rule: string, text: string, agent: boolean?)
        rules[#rules + 1] = { rule = rule, text = text, warning = M.WARNING[rule] }
        if human and not agent then
            owned[#rules] = true
        end
    end
    local held: { core.Comment }?
    local held_why: string?
    local function comments(): ({ core.Comment }?, string?)
        if not held then
            held, held_why = facts.comments()
        end
        return held, held_why
    end
    local column = card.column
    local discarded = core.labelled(card, core.DISCARDED)
    local dropped = card.done and discarded
    local landed = card.done and not discarded
    local open = not card.done and column ~= stages.icebox
    local need_outcomes = not dropped
        and not card.outcomes_unreadable
        and (not card.done or opts.strict == true)
    local kids: Kids?
    local kids_why: string?
    local function children(): (Kids?, string?)
        if not kids then
            kids, kids_why = facts.children()
        end
        return kids, kids_why
    end
    if column ~= stages.icebox then
        local child_total, child_epic, child_closing = 0, false, false
        if need_outcomes then
            local found, why = children()
            if not found then
                return nil, why, nil
            end
            child_total, child_epic = found.total, found.epic == true
            child_closing = card.done and core.children_closed(found)
        end
        local sectioned = open or opts.strict == true
        local missing = core.unplanned({
            color = card.color,
            description = card.description,
            outcomes = #card.outcomes,
            need_outcomes = need_outcomes,
            closing = child_closing,
            children = child_total,
            epic = child_epic,
            sections = sectioned,
        })
        for _, item in ipairs(missing) do
            if item ~= "a size" or not dropped then
                local rule = item == "a size" and RULE.SIZE or RULE.PLAN
                add(rule, "lacks " .. item, item == "a size")
            end
        end
        if card.outcomes_unreadable then
            add(RULE.OUTCOMES_UNREADABLE, "outcomes unreadable")
        end
    end
    if open then
        local worked = column == stages.ready
            or column == stages.progress
            or column == stages.review
            or column == stages.verify
            or column == stages.release
        local lacks_checks = worked and #card.checks == 0
        local names_checks = (column == stages.ready or column == stages.progress)
            and #card.checks > 0
            and not card.outcomes_unreadable
            and card.kind ~= core.Kind.EPIC
        local planned = worked or column == stages.backlog
        local lacks_required = planned
            and #card.checks > 0
            and #(opts.required or {}) > 0
            and card.kind ~= core.Kind.EPIC
            and not core.labelled(card, core.NO_CHANGE)
        local lacks_bare = planned
            and #card.checks > 0
            and #(opts.bare or {}) > 0
            and card.kind ~= core.Kind.EPIC
        local judges = (column == stages.ready or column == stages.progress)
            and not card.outcomes_unreadable
            and card.kind ~= core.Kind.EPIC
            and not core.labelled(card, core.NO_CHANGE)
            and not core.labelled(card, core.TRUNK_BLOCKER)
            and not core.labelled(card, core.RUN)
        if lacks_checks or names_checks or lacks_required or lacks_bare or judges then
            local found, why = children()
            if not found then
                return nil, why, nil
            end
            if found.total == 0 and lacks_checks then
                add(RULE.CHECKS_ROW, "no checks row")
            end
            local required = opts.required
            local bare = opts.bare
            if found.total == 0 and lacks_required and required then
                for _, row in ipairs(core.missing_rows(card.checks, required)) do
                    add(RULE.REQUIRED_ROWS, "checks lack the required row: " .. row)
                end
            end
            if found.total == 0 and lacks_bare and bare then
                for _, row in ipairs(core.missing_bare_rows(card.checks, bare)) do
                    add(RULE.BARE_ROWS, "checks lack the bare row: " .. row)
                end
            end
            if found.total == 0 and names_checks then
                for _, name in
                    ipairs(core.unnamed_checks(core.outcome_names(card.outcomes), card.checks))
                do
                    add(RULE.OUTCOME_CHECK, "outcome names no deciding check: " .. name)
                end
            end
            if found.total == 0 and judges then
                local judged = core.judgement_outcomes(core.outcome_names(card.outcomes))
                if #judged > 1 then
                    add(
                        RULE.JUDGED_OUTCOMES,
                        `{#judged} outcomes end in {core.JUDGEMENT}: {table.concat(judged, ", ")}`
                    )
                end
            end
        end
        for _, outcome in ipairs(card.outcomes) do
            if not outcome.done and waits_for_land(outcome.name) then
                add(RULE.OUTCOME_ON_MAIN, "outcome requires the change on main: " .. outcome.name)
            end
        end
        if column == stages.ready and card.color == core.SIZES["3+"] then
            add(RULE.RED_READY, "red card in " .. column)
        end
        local words = word_count(card.description)
        if words > M.MAX_WORDS then
            add(RULE.WORDS, "over " .. M.MAX_WORDS .. " words (" .. words .. ")")
        end
        local files = card.files or {}
        if #files > 0 then
            local siblings, why = facts.siblings()
            if not siblings then
                return nil, why, nil
            end
            local mine = counted(files)
            for _, sibling in ipairs(siblings) do
                if
                    #sibling.files > 0
                    and #core.file_overlaps(mine, counted(sibling.files)) == 0
                then
                    local name = sibling.id:sub(1, core.MIN_PREFIX)
                    add(RULE.SIBLING_LINK, `blocked_by {name} shares no source or test path`)
                end
            end
        end
    end
    if human and column ~= stages.blocked and column ~= stages.icebox then
        add(
            RULE.HUMAN_COLUMN,
            core.NEEDS_HUMAN .. " outside " .. stages.blocked .. " and " .. stages.icebox,
            true
        )
    end
    if column == stages.ready and card.action and table.find(core.HUMAN_ACTIONS, card.action) then
        add(RULE.HUMAN_ACTION_READY, `action {card.action} only a human can take`, true)
    end
    local unsized = core.has_color(card, core.SIZES.unsized)
    if human then
        local list, why = comments()
        if not list then
            return nil, why, nil
        end
        if agent_asked(list) then
            if unsized then
                add(RULE.AGENT_QUESTION_UNSIZED, "agent question on an unsized card", true)
            end
            if column ~= stages.blocked then
                add(RULE.AGENT_QUESTION_COLUMN, "agent question outside " .. stages.blocked, true)
            end
        end
        if not core.open_question(list) then
            add(
                RULE.HUMAN_NO_QUESTION,
                core.NEEDS_HUMAN .. " with no open question, ask with dev board ask",
                true
            )
        end
    end
    if not human and not card.done then
        local list, why = comments()
        if not list then
            return nil, why, nil
        end
        local asked = core.open_question(list)
        if asked and asked.question and not asked.question.addressee then
            add(RULE.OWNER_QUESTION_UNLABELLED, "open owner question without " .. core.NEEDS_HUMAN)
        end
    end
    if column == stages.blocked then
        local rule, why = blocked_rule(facts, comments)
        if why then
            return nil, why, nil
        end
        if rule then
            add(RULE.BLOCKED_NO_REASON, rule)
        elseif not needs_label(card) then
            local blockers: Blockers?
            blockers, why = facts.blockers()
            if not blockers then
                return nil, why, nil
            end
            if not blockers.unreadable and blockers.open == 0 then
                add(RULE.BLOCKED_UNCLASSIFIED, "blocked with no needs label and no open blocker")
            end
        end
    end
    local waiting = opts.waiting
    if waiting and (column == stages.ready or column == waiting) then
        local blockers, why = facts.blockers()
        if not blockers then
            return nil, why, nil
        end
        if not blockers.unreadable then
            if column == stages.ready and blockers.stalled > 0 then
                add(RULE.READY_LINK_BLOCKED, `blocked by an open card, belongs in {waiting}`)
            elseif column == waiting and blockers.open == 0 then
                if blockers.done > 0 then
                    add(RULE.WAITING_PROMOTABLE, "every blocker is Done, ready to move out")
                else
                    add(RULE.WAITING_MISPLACED, `in {waiting} with no blocked_by link`)
                end
            end
        end
    end
    if column == stages.progress and not card.claimant and not core.labelled(card, core.RUN) then
        add(RULE.NO_CLAIMANT, "in progress with no claimant")
    end
    if landed then
        local found, why = children()
        if not found then
            return nil, why, nil
        end
        local unfinished = core.open_children(found)
        if unfinished > 0 then
            add(RULE.CHILDREN_OPEN, unfinished .. " of " .. found.total .. " children open")
        end
    end
    if landed and opts.strict == true and not card.outcomes_unreadable then
        local unticked_rule = unticked(card)
        if unticked_rule then
            add(RULE.OUTCOMES_UNTICKED, unticked_rule)
        end
    end
    if landed then
        local list, why = comments()
        if not list then
            return nil, why, nil
        end
        local shared = overlap(list)
        if shared then
            add(RULE.BUILT_AND_REVIEWED, shared)
        end
        shared = verified_overlap(list)
        if shared then
            add(RULE.BUILT_AND_VERIFIED, shared)
        end
    end
    return rules, nil, owned
end

return M

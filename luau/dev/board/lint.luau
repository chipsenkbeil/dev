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
}

export type Facts = {
    ---the card's comments, read only when a rule needs them
    comments: () -> ({ core.Comment }?, string?),
    ---the card's links, read only when a rule needs them
    links: () -> ({ core.Link }?, string?),
    ---the card's children, total 0 when it has none, and whether it is an epic
    children: () -> (Kids?, string?),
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

local function blocked_rule(facts: Facts): (string?, string?)
    local comments, why = facts.comments()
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
        rules[#rules + 1] = { rule = rule, text = text }
        if human and not agent then
            owned[#rules] = true
        end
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
        local lacks_required = worked
            and #card.checks > 0
            and #(opts.required or {}) > 0
            and card.kind ~= core.Kind.EPIC
            and not core.labelled(card, core.NO_CHANGE)
        local lacks_bare = worked
            and #card.checks > 0
            and #(opts.bare or {}) > 0
            and card.kind ~= core.Kind.EPIC
        if lacks_checks or names_checks or lacks_required or lacks_bare then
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
    end
    if human and column ~= stages.blocked and column ~= stages.icebox then
        add(
            RULE.HUMAN_COLUMN,
            core.NEEDS_HUMAN .. " outside " .. stages.blocked .. " and " .. stages.icebox,
            true
        )
    end
    local unsized = core.has_color(card, core.SIZES.unsized)
    if human then
        local list, why = facts.comments()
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
    if column == stages.blocked then
        local rule, why = blocked_rule(facts)
        if why then
            return nil, why, nil
        end
        if rule then
            add(RULE.BLOCKED_NO_REASON, rule)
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
        local comments, why = facts.comments()
        if not comments then
            return nil, why, nil
        end
        local shared = overlap(comments)
        if shared then
            add(RULE.BUILT_AND_REVIEWED, shared)
        end
        shared = verified_overlap(comments)
        if shared then
            add(RULE.BUILT_AND_VERIFIED, shared)
        end
    end
    return rules, nil, owned
end

return M

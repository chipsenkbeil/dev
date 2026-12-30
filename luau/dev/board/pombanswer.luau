--!strict
local core = require("@dev/board/core")
local box = require("@dev/cmd/box")
local hash = require("@dev/hash")
local json = require("@dev/json")
local pombretry = require("@dev/board/pombretry")

---The owner and role answers to the open questions of a card.
local M = {}

local present = json.present

---The history event kind that a comment added, which a card's history also lists as a comment
M.COMMENT_ADDED = "comment_added"

local GATEWAY_STATUSES = pombretry.GATEWAY_STATUSES
local SEEN_PREFIX_CHARS = core.SEEN_PREFIX_CHARS
local DESCRIPTION_UPDATED = "description_updated"
local HISTORY_COMMENT = "comment"

---What an answer needs from a Pomb backend.
export type Calls = {
    ---read a card
    card: (id: string) -> (core.Card?, string?),
    ---read the comments of a card
    comments: (id: string) -> ({ core.Comment }?, string?),
    ---read the history of a card
    history: (id: string) -> ({ core.HistoryEvent }?, string?),
    ---set the labels of a card
    set_labels: (id: string, labels: { string }, fence: number?) -> (boolean?, string?),
    ---post a note on a card
    note: (
        id: string,
        body: string,
        fence: number?,
        opts: core.NoteOpts?
    ) -> (boolean?, string?),
    ---send a request, answering the decoded reply, why it failed and the HTTP status of a refusal
    request: (
        method: string,
        path: string,
        body: { [string]: unknown }?,
        fence: number?
    ) -> (unknown?, string?, number?),
}

---Compare the choices of two questions.
---@param first the first question
---@param other the second question
---@return whether both menus hold the same labels and columns
local function same_menu(first: core.Question?, other: core.Question?): boolean
    local mine = if first then first.choices else {}
    local theirs = if other then other.choices else {}
    if #mine ~= #theirs then
        return false
    end
    for index, choice in ipairs(mine) do
        local mate = theirs[index]
        if choice.label ~= mate.label or choice.column_id ~= mate.column_id then
            return false
        end
    end
    return true
end

---List each open question's id prefix and text.
---@param open the open question comments
---@return the entries, comma separated
local function listed_questions(open: { core.Comment }): string
    local texts: { string } = {}
    for index, comment in ipairs(open) do
        local asked = comment.question
        texts[index] = comment.id:sub(1, core.MIN_PREFIX)
            .. ' "'
            .. tostring(asked and asked.text)
            .. '"'
    end
    return table.concat(texts, ", ")
end

---Record an owner answer on a needs:human card that holds no question record.
---@param calls the calls of the backend
---@param id the card id
---@param comments the card's comments
---@param answer the choice or other text
---@param quote the owner's words
---@param fence the claim's fence
---@return whether the label is gone and the note posted
---@return message why it failed
local function answer_unasked(
    calls: Calls,
    id: string,
    comments: { core.Comment },
    answer: { choice: number?, other: string? },
    quote: string?,
    fence: number?
): (boolean?, string?)
    -- Refuse a card that was ever asked a question or lacks needs:human
    local asked = false
    for _, comment in ipairs(comments) do
        asked = asked or comment.question ~= nil
    end
    local card, message = calls.card(id)
    if not card then
        return nil, message
    end
    if asked or not core.labelled(card, core.NEEDS_HUMAN) then
        return nil, "The card holds no open question to answer."
    end

    -- Drop needs:human first, since Pomb refuses a comment on a labelled card
    local labels: { string } = {}
    for _, label in ipairs(card.labels) do
        if label ~= core.NEEDS_HUMAN then
            labels[#labels + 1] = label
        end
    end
    local done
    done, message = calls.set_labels(id, labels, fence)
    if not done then
        return nil, message
    end

    -- Post the quote as the decision record
    local how = if answer.choice then `choice {answer.choice}` else `other: {answer.other}`
    local text = `Owner's answer: {how}, quote: {quote}`
    done, message = calls.note(id, text, fence, { kind = core.NoteKind.DECISION })
    if not done then
        local prefix = id:sub(1, core.MIN_PREFIX)
        local post = `Post the answer with: dev board note {prefix} --kind decision TEXT`
        return nil, `{message} The label is gone. {post}`
    end
    return true, nil
end

---Refuse an answer to a question the description changed under, unless the caller saw it.
---
---The history keeps a `description_updated` event for each change and at most 500 events, so a
---history whose oldest event is newer than the question cannot say what changed since.
---@param calls the calls of the backend
---@param id the card id
---@param open the questions the answer settles
---@param seen the caller's prefix of the description's sha256, nil when it passed none
---@return whether the answer may go through
---@return why it may not
local function bind(
    calls: Calls,
    id: string,
    open: { core.Comment },
    seen: string?
): (boolean?, string?)
    -- Let a caller through who names the current description
    local current: string?
    if seen then
        local card, message = calls.card(id)
        if not card then
            return nil, message
        end
        current = hash.sha256(card.description or "")
        if #seen >= SEEN_PREFIX_CHARS and current:sub(1, #seen) == seen:lower() then
            return true, nil
        end
    end
    local events, why = calls.history(id)
    if not events then
        return nil, why
    end

    -- Find when the oldest question was asked
    local asked: number?
    local asked_text = ""
    for _, comment in ipairs(open) do
        local at = box.parse_time(comment.at)
        if at and (not asked or at < asked) then
            asked, asked_text = at, comment.at
        end
    end

    -- Find the newest description change and the oldest event the history kept
    local changed: number?
    local changed_text = ""
    local oldest: number?
    for _, event in ipairs(events) do
        local at = box.parse_time(event.at)
        if at and event.kind ~= HISTORY_COMMENT and event.kind ~= M.COMMENT_ADDED then
            oldest = if oldest then math.min(oldest, at) else at
            if event.kind == DESCRIPTION_UPDATED and (not changed or at > changed) then
                changed, changed_text = at, event.at
            end
        end
    end
    local reason: string
    if not asked then
        reason =
            "The question's time is unreadable, so dev cannot tell whether the description changed since."
    elseif changed and changed > asked then
        reason =
            `The description changed at {changed_text}, after the question was asked at {asked_text}.`
    elseif not oldest or oldest > asked then
        reason =
            `Pomb keeps no history event as old as the question, asked at {asked_text}, so dev cannot tell whether the description changed since.`
    else
        return true, nil
    end

    -- Name the description the caller must have read
    local digest: string
    if current then
        digest = current
    else
        local card, message = calls.card(id)
        if not card then
            return nil, message
        end
        digest = hash.sha256(card.description or "")
    end
    local prefix = digest:sub(1, SEEN_PREFIX_CHARS)
    return nil,
        `{reason} The description's sha256 starts {prefix}. Read the card, then answer again with --seen {prefix}.`
end

---Name a stored answer in words.
---@param given the answer a question holds
---@return the choice number or the other text
local function stored_words(given: { choice: number?, other: string? }): string
    if given.choice then
        return `choice {given.choice}`
    end
    return `other text {given.other}`
end

---Read the answered questions again and check each stores the answer that was sent.
---@param calls the calls of the backend
---@param id the card id
---@param open the questions the answer settled
---@param answer the choice or other text that was sent
---@param quote the quote that was sent
---@param cause what the POST reported when Pomb sent no reply, nil when Pomb accepted it
---@return the stored answers, nil when one question does not store the answer it was sent
---@return why one does not
local function read_back(
    calls: Calls,
    id: string,
    open: { core.Comment },
    answer: { choice: number?, other: string? },
    quote: string?,
    cause: string?
): ({ core.AnswerReceipt }?, string?)
    local lead = if cause then `{cause} Pomb sent no reply.` else "Pomb accepted the answer."
    local comments, message = calls.comments(id)
    if not comments then
        return nil,
            `{lead} Reading the question again failed, so dev cannot tell what is stored: {message}`
    end
    local receipts: { core.AnswerReceipt } = {}
    for _, asked in ipairs(open) do
        local short = asked.id:sub(1, core.MIN_PREFIX)
        local given: core.Question? = nil
        for _, comment in ipairs(comments) do
            if comment.id == asked.id then
                given = comment.question
            end
        end
        local stored = given and given.answer
        if not stored then
            if cause then
                return nil,
                    `{lead} Question {short} is still open, so the answer did not land. Nothing was posted twice, so answer again to retry.`
            end
            return nil, `{lead} Question {short} reads back open, so the answer is not stored.`
        end
        if stored.choice ~= answer.choice or stored.other ~= answer.other then
            return nil,
                `{lead} Question {short} stores {stored_words(stored)}, not the {stored_words(
                    answer
                )} that was sent.`
        end
        if quote ~= nil and stored.quote ~= quote then
            return nil,
                `{lead} Question {short} stores the quote {tostring(stored.quote)}, not the quote that was sent.`
        end
        receipts[#receipts + 1] = {
            id = asked.id,
            answered_by = stored.answered_by,
            answered_at = stored.answered_at,
            recovered = cause ~= nil,
        }
    end
    return receipts, nil
end

---Record an owner or role answer on the open questions it settles.
---@param calls the calls of the backend
---@param id the card id
---@param answer the choice or other text
---@param quote the owner's words
---@param fence the claim's fence
---@param question the prefix of the one open question to answer, nil for every open question
---@param seen a prefix of the current description's sha256, which lets a changed card through
---@return the stored answers, read back, nil when Pomb did not store the answer
---@return why it did not
function M.answer(
    calls: Calls,
    id: string,
    answer: { choice: number?, other: string? },
    quote: string?,
    fence: number?,
    question: string?,
    seen: string?
): ({ core.AnswerReceipt }?, string?)
    local comments, message = calls.comments(id)
    if not comments then
        return nil, message
    end
    local open: { core.Comment } = {}
    for _, comment in ipairs(comments) do
        if comment.question and not present(comment.question.answer) then
            open[#open + 1] = comment
        end
    end
    if #open == 0 then
        local posted, why = answer_unasked(calls, id, comments, answer, quote, fence)
        if not posted then
            return nil, why
        end
        return {}, nil
    end
    if question then
        local wanted = question:lower()
        local matched: { core.Comment } = {}
        for _, comment in ipairs(open) do
            if comment.id:lower():sub(1, #wanted) == wanted then
                matched[#matched + 1] = comment
            end
        end
        if #matched ~= 1 then
            local lead = if #matched == 0
                then "No open question matches "
                else "More than one open question matches "
            return nil, lead .. question .. ". Open questions: " .. listed_questions(open) .. "."
        end
        open = matched
    end
    for _, comment in ipairs(open) do
        if not same_menu(open[1].question, comment.question) then
            return nil,
                "The card holds open questions with different menus. Answer one with --question ID: "
                    .. listed_questions(open)
                    .. "."
        end
    end
    local bound
    bound, message = bind(calls, id, open, seen)
    if not bound then
        return nil, message
    end
    for _, comment in ipairs(open) do
        local done, status
        done, message, status = calls.request(
            "POST",
            "/api/tasks/" .. id .. "/comments/" .. comment.id .. "/answer",
            { choice = answer.choice, other = answer.other, quote = quote },
            fence
        )
        if not done then
            if status ~= nil and not GATEWAY_STATUSES[status] then
                return nil, message
            end
            return read_back(calls, id, open, answer, quote, message or "Pomb did not answer.")
        end
    end
    return read_back(calls, id, open, answer, quote, nil)
end

return M

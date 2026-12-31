--!strict
local config = require("@dev/config")
local core = require("@dev/board/core")
local land = require("@dev/board/land")
local box = require("@dev/cmd/box")
local command = require("@dev/command")
local follow = require("@dev/cmd/follow")
local fs = require("@dev/fs")
local store = require("@dev/board/store")
local trigger = require("@dev/board/trigger")

---Turn the trigger runs ci read into the red card, its notes and the freeze refusal.
local M = {}

local SHORT_COMMIT_CHARS = 8
local DONE_SLACK_SECONDS = 3600
local CARD_SIZE = "2"
type RangeState = "known" | "no_green" | "unread"
local RANGE: { KNOWN: "known", NO_GREEN: "no_green", UNREAD: "unread" } =
    { KNOWN = "known", NO_GREEN = "no_green", UNREAD = "unread" }
local UNKNOWN_LINE = "trunk: verdict unknown, ci could not be read"
local UNREADABLE_BOARD = "the board could not be read"
local FREEZE_KEY = "board.trunk.freeze_on_red"
local VERDICT_PREFIX = "dev-trunk:"
local CULPRIT_MARK = "The ci bisect"
local LATE_PREFIX = "Late answer from ci."

---The result of filing a card the way `board add` does.
export type Added = {
    ---why no card was filed, nil when one was
    message: string?,
    ---the new card's id
    output: string?,
}

---The call that files a card the way `board add` does.
export type Add = (backend: core.Backend, argv: { string }) -> Added

---The read of the commits a tip holds and a base lacks, nil when the tip is not in the repo.
export type Range = (root: string, tip: string, base: string) -> { [string]: boolean }?

---A card landed in a red run's range.
type Found = {
    ---the card's full id
    id: string,
    ---the card's title
    name: string,
    ---the card's comments, as read to find its land note
    comments: { core.Comment },
}

---Build the title of the card a failed trigger run gets.
---@param pipeline the pipeline's declared name
---@param run the ci run id
---@param commit the commit the run tested
---@return title the title that names the pipeline, the run and the short commit
function M.title(pipeline: string, run: string, commit: string): string
    return `{pipeline} run {run} failed at {commit:sub(1, SHORT_COMMIT_CHARS)}`
end

---Name the file that holds the commit the last ship moved a board's main checkout onto.
---@param name the board's name
---@return path the file under the board state folder
function M.shipped_path(name: string): string
    local stem = name:gsub("[^%w._-]", "_")
    return `{store.dir()}/{stem}.shipped`
end

---Record the commit a ship tested, so status expects the main checkout there.
---@param name the board's name
---@param commit the full commit id the ship moved, or tried to move, the main checkout onto
---@return recorded false when the file could not be written
function M.record_ship(name: string, commit: string): boolean
    local made = fs.mkdir(store.dir(), { parents = true })
    if not made then
        return false
    end
    local written = fs.write(M.shipped_path(name), commit .. "\n")
    return written == true
end

---Say when the main checkout is behind trunk.
---
---A checkout on trunk or on the commit of the last ship has no line. A board that deploys keeps it
---on the shipped commit until the next ship.
---@param root the project root, the main checkout or one of its workspaces
---@param name the board's name
---@return line the commit count and the command that moves the checkout, nil when not behind
function M.behind_line(root: string, name: string): string?
    local main = follow.main(root)
    if not main then
        return nil
    end
    local behind, base = land.behind_trunk(main)
    if not behind or behind == 0 then
        return nil
    end
    local shipped = fs.read(M.shipped_path(name))
    if shipped and base and shipped:match("^%x+") == base then
        return nil
    end
    local noun = if behind == 1 then "commit" else "commits"
    return `main checkout: {behind} {noun} behind trunk, run dev vcs follow`
end

---Say what ci found about a failed run's first bad commit.
---@param root the project root
---@param run the failed run's id
---@return sentence the first bad commit or the reason for none, nil when ci has neither
local function culprit(root: string, run: string): string?
    local answer = trigger.bisect(root, run)
    if answer == nil then
        return nil
    end
    if answer.first_bad then
        return `The ci bisect names {answer.first_bad} as the first bad commit.`
    end
    if answer.no_first_bad then
        return `The ci bisect found no first bad commit ({answer.no_first_bad}).`
    end
    return nil
end

---Find the card a failed run already has.
---@param cards the board's cards
---@param reading the failed run's reading
---@return id the card id, nil when none carries the run's title
function M.card_for(cards: { core.Card }, reading: trigger.Reading): string?
    local title = M.title(reading.pipeline, reading.run.run, reading.run.commit)
    for _, card in ipairs(cards) do
        if card.name == title then
            return card.id
        end
    end
    return nil
end

---Build the refusal for a freeze that cannot be checked while the project asks for it.
---@param cause the sentence that says what could not be read
---@return problem the refusal, which names the cause and the label that lands past it
local function unchecked(cause: string): string
    return `The freeze could not be checked and \`freeze_on_red\` is set: {cause} Land waits until `
        .. `it can be. Only a card labelled \`{core.TRUNK_BLOCKER}\` lands past the freeze, and `
        .. "dev or a lead with a reason sets that label."
end

---Name why a red trigger run stops every landing, when the project asks for the freeze.
---
---Only `[board.trunk] freeze_on_red = true` as trunk holds it turns it on, so the landing change
---cannot set it. The newest finished run of each pipeline the `trunk` trigger starts counts, one
---that only the `nightly` trigger starts never, and a newer finished green run lifts the stop. A
---run still queued or running neither sets nor lifts it. A card with the `trunk-blocker` label,
---the red card that fixes or reverts the run, may land. A run skipped for failing at placement is
---named on standard error and reads as no run. A trunk config, a fetch or a ci that cannot be
---read is a problem that names the cause, when the setting is on. A trunk with no config file
---leaves the freeze off, and a config file that does not parse ends the process. Ci lists the
---pipelines of the `.ci` files trunk holds, so a working copy behind trunk still sees a new
---pipeline. Where trunk holds none, ci lists the working copy's, and a working copy that does
---not hold trunk's tip gives no problem and no line, as the landing rebases onto the tip and the
---pass after it reads the freeze again.
---@param root the project root
---@param repo the repo name ci knows the runs by
---@param backend the board, to find the card filed for the red run
---@param labels the labels of the card that lands
---@return problem the refusal, nil when the landing may go on
function M.freeze_problem(
    root: string,
    repo: string,
    backend: core.Backend,
    labels: { string }?
): string?
    -- Let the red card that fixes the run past the freeze, then read the setting as trunk holds it
    if table.find(labels or {}, core.TRUNK_BLOCKER) then
        return nil
    end
    local text, why = land.trunk_config(root)
    if not text then
        -- Trunk's file cannot say, so the working copy's and the user's setting decide the refusal
        if config.get(root, FREEZE_KEY) == true then
            return unchecked(why or "Trunk's config could not be read.")
        end
        return nil
    end
    if config.get_text(root, FREEZE_KEY, text) ~= true then
        return nil
    end

    -- Fetch trunk's tip
    local tip = land.fetched_commit(root, land.TRUNK_REVSET)
    if not tip then
        return unchecked("Trunk could not be fetched or read.")
    end

    -- Read each trigger pipeline's newest finished run at or before trunk, and find a red one
    local readings, readable, skipped, from_trunk = trigger.newest_at(root, repo, tip, true, true)
    if not readable then
        return unchecked("Trigger runs could not be read from ci.")
    end

    -- Pass a working copy behind the tip, whose pipelines are stale, to the pass after the rebase
    if not from_trunk and not land.holds(root, tip, "@") then
        return nil
    end
    for _, skip in ipairs(skipped) do
        command.note(trigger.skip_line(skip))
    end
    local red: trigger.Reading? = nil
    for _, reading in ipairs(readings) do
        if reading.run.status == trigger.FAILED then
            red = reading
            break
        end
    end
    if not red then
        return nil
    end
    local cards = backend:cards({ summary = true })
    local id = cards and M.card_for(cards, red)
    local card = if id then `, card {id:sub(1, core.MIN_PREFIX)}` else ""
    return `Trunk is red and \`freeze_on_red\` is set: the {red.pipeline} pipeline's run `
        .. `{red.run.run} failed at {red.run.commit:sub(1, SHORT_COMMIT_CHARS)}{card}. Land `
        .. `waits until a newer run of it passes. Only a card labelled \`{core.TRUNK_BLOCKER}\` `
        .. "lands past the freeze."
end

---What filing and linking the cards of a verdict needs.
type Filing = {
    ---the board
    backend: core.Backend,
    ---the board's cards
    cards: { core.Card },
    ---the board's column names
    stages: core.Stages,
    ---the project root
    root: string,
    ---files a card the way `board add` does
    add: Add,
    ---reads the commits one revision holds and another lacks
    range: Range,
}

---Make the test of whether a Done card finished late enough to count toward a run's range.
---
---A card counts unless the board dates its finish and the finish falls before the green run began,
---less an hour of slack. A card the board does not date counts, and so does every card when the
---green run has no start time or the board keeps no dates.
---@param backend the board
---@param green the last green run, which starts the range
---@return counts says whether a Done card finished late enough to count
local function finished_late_enough(
    backend: core.Backend,
    green: trigger.Run
): (card: core.Card) -> boolean
    local since: number? = nil
    if green.created_at then
        since = green.created_at - DONE_SLACK_SECONDS
    end
    local finished: { [string]: number } = {}
    local entered = backend.entered and backend:entered()
    for id, stamp in pairs(entered or {}) do
        local at = box.parse_time(stamp)
        if at then
            finished[id] = at
        end
    end
    return function(card: core.Card): boolean
        return not since or not entered or (finished[card.id] or since) >= since
    end
end

---List the landed cards whose commit the failed run holds and the last green run lacks.
---@param filing the board and what it needs
---@param reading the failed run's reading
---@return found each card in the range, `id` and `name`, in board order
---@return state `known`, `no_green` when the reading holds no green run to start the range, or
---`unread` when the failed commit is not in the local repo
local function range_cards(filing: Filing, reading: trigger.Reading): ({ Found }, RangeState)
    -- Name no range unless a green run starts it and the failed commit is here
    local backend, stages = filing.backend, filing.stages
    local green = reading.green
    if not green then
        return {}, RANGE.NO_GREEN
    end
    local commits = filing.range(filing.root, reading.run.commit, green.commit)
    if not commits then
        return {}, RANGE.UNREAD
    end

    -- Keep each landed card whose commit sits in the range, skipping a Done card that finished
    -- before the green run began
    local late_enough = finished_late_enough(backend, green)
    local found: { Found } = {}
    for _, card in ipairs(filing.cards) do
        local waiting = card.column == stages.release
        local done = card.done and card.kind ~= core.Kind.EPIC and late_enough(card)
        if waiting or done then
            local comments = backend:comments(card.id)
            local landed = comments and land.landed_commit(comments)
            if comments and landed and commits[landed] then
                found[#found + 1] = { id = card.id, name = card.name, comments = comments }
            end
        end
    end
    return found, RANGE.KNOWN
end

---Write the Problem section of a red run's card.
---@param reading the failed run's reading
---@param found the cards landed in the range
---@param state how far the range could be read
---@param named ci's answer about the first bad commit, nil when it has none yet
---@return text the sentences, one paragraph
local function problem_text(
    reading: trigger.Reading,
    found: { Found },
    state: RangeState,
    named: string?
): string
    -- Name the failed run
    local run, green = reading.run, reading.green
    local short = run.commit:sub(1, SHORT_COMMIT_CHARS)
    local parts = {
        `The {reading.pipeline} pipeline run {run.run} failed on commit {short}.`,
    }

    -- Name the range since the last green run
    if state == RANGE.NO_GREEN or green == nil then
        parts[#parts + 1] =
            `No green run is among the newest {trigger.RUN_LIMIT} of the pipeline, so the range is unknown.`
    else
        local from = green.commit:sub(1, SHORT_COMMIT_CHARS)
        parts[#parts + 1] =
            `The last green run was {green.run} at {from}, so the range is {from}..{short}.`
    end
    if state == RANGE.UNREAD then
        parts[#parts + 1] = "The failed commit is not in the local repo, so no card is linked."
    end

    -- List the cards landed in the range
    if #found > 0 then
        local names = {}
        for i, card in ipairs(found) do
            names[i] = `{card.id:sub(1, core.MIN_PREFIX)} {card.name}`
        end
        parts[#parts + 1] = `Cards landed in the range: {table.concat(names, ", ")}.`
    elseif state == RANGE.KNOWN then
        parts[#parts + 1] = "No card landed in the range."
    end
    if named then
        parts[#parts + 1] = named
    end
    parts[#parts + 1] = `Read the run with \`ci ps {run.run}\` and \`ci logs {run.run} --job\`.`
    return table.concat(parts, " ")
end

---Make the arguments that file a red run's card at the top of Ready.
---@param reading the failed run's reading
---@param ready the name of the Ready column
---@param found the cards landed in the range
---@param state how far the range could be read
---@param named ci's answer about the first bad commit, nil when it has none yet
---@return argv the arguments of `board add`
local function card_argv(
    reading: trigger.Reading,
    ready: string,
    found: { Found },
    state: RangeState,
    named: string?
): { string }
    local run = reading.run
    return {
        M.title(reading.pipeline, run.run, run.commit),
        "--column",
        ready,
        "--top",
        "--size",
        CARD_SIZE,
        "--label",
        core.TRUNK_BLOCKER,
        "--problem",
        problem_text(reading, found, state, named),
        "--change",
        "Fix trunk forward, or revert the commit that broke it.",
        "--out-of-scope",
        "Bisecting the range, which ci does.",
        "--source",
        `dev board status, the trunk verdict of the {reading.pipeline} pipeline.`,
        "--done-when",
        `The cause of run {run.run} is named in a note {core.JUDGEMENT}`,
        "--done-when",
        `Lint passes on the fix {core.CHECK_OPEN}dev --remote lint)`,
        "--done-when",
        `The suite passes on the fix {core.CHECK_OPEN}dev --remote test)`,
        "--checks",
        "dev --remote lint",
        "--checks",
        "dev --remote test",
        "--id-only",
    }
end

---Link every card in the range that the red card does not block yet.
---
---A refused link does not stop the cards after it.
---@param backend the board
---@param id the red card's id
---@param found the cards landed in the range
---@return problem why the first link failed, nil when every card is linked
local function link_range(backend: core.Backend, id: string, found: { Found }): string?
    -- List the cards the red card already blocks
    local linked: { [string]: boolean } = {}
    for _, link in ipairs(backend:links(id) or {}) do
        if link.kind == core.LinkKind.BLOCKS then
            linked[link.id] = true
        end
    end

    -- Link the others
    local problem: string? = nil
    for _, card in ipairs(found) do
        if not linked[card.id] then
            local ok, why = backend:link(card.id, core.LinkKind.BLOCKED_BY, id)
            if not ok and not problem then
                problem = `card {card.id:sub(1, core.MIN_PREFIX)} was not linked: {why}`
            end
        end
    end
    return problem
end

---Start the line about a failed run.
---@param reading the failed run's reading
---@return head the pipeline, the run id and the short commit
local function head_line(reading: trigger.Reading): string
    local run = reading.run
    return `{reading.pipeline}: run {run.run} failed at {run.commit:sub(1, SHORT_COMMIT_CHARS)}`
end

---Add ci's answer about the first bad commit to a red card filed before ci had one.
---
---The card gets the note once. A card whose Problem names the bisect, a card that already holds
---the late note and a card in a finished column are left alone, and ci is read only for the rest.
---@param filing the board and what it needs
---@param id the red card's id
---@param reading the failed run's reading
local function add_late_culprit(filing: Filing, id: string, reading: trigger.Reading)
    -- Leave a finished card, and one whose Problem already names the bisect's answer
    local backend = filing.backend
    for _, card in ipairs(filing.cards) do
        if card.id == id and card.done then
            return
        end
    end
    local card = backend:card(id)
    if not card or (card.description or ""):find(CULPRIT_MARK, 1, true) then
        return
    end

    -- Leave a card that already got the late note
    local comments = backend:comments(id)
    if not comments then
        return
    end
    for _, comment in ipairs(comments) do
        if comment.body:sub(1, #LATE_PREFIX) == LATE_PREFIX then
            return
        end
    end

    -- Ask ci again and note the answer when it has one
    local named = culprit(filing.root, reading.run.run)
    if named then
        backend:note(id, `{LATE_PREFIX} {named}`, nil, { kind = core.NoteKind.STATUS })
    end
end

---Note a run's verdict on every card in its range that has no note for the run yet.
---
---The note is one `dev-trunk:` line that names the pipeline, the run, the range and the verdict. A
---range that could not be read has no cards, so it gets no note. A card whose note for the run
---exists is left alone, and a note the board refuses does not stop the cards after it.
---@param backend the board
---@param reading the run's reading, passed or failed
---@param found the cards landed in the range
local function note_verdict(backend: core.Backend, reading: trigger.Reading, found: { Found })
    local green = reading.green
    if not green then
        return
    end
    local run = reading.run
    local head = `{VERDICT_PREFIX} pipeline={reading.pipeline} run={run.run} `
    local body = `{head}from={green.commit} to={run.commit} verdict={assert(run.status)}`
    for _, card in ipairs(found) do
        local noted = false
        for _, comment in ipairs(card.comments) do
            if comment.body:sub(1, #head) == head then
                noted = true
                break
            end
        end
        if not noted then
            backend:note(card.id, body, nil, { kind = core.NoteKind.STATUS })
        end
    end
end

---Report one failed run, filing its card and linking the cards in its range.
---@param filing the board and what it needs
---@param reading the failed run's reading
---@return line the line to print
---@return found the cards landed in the range
local function report_red(filing: Filing, reading: trigger.Reading): (string, { Found })
    -- Find the card the run already has
    local backend = filing.backend
    local head = head_line(reading)
    local existing = M.card_for(filing.cards, reading)
    if existing then
        add_late_culprit(filing, existing, reading)
    end

    -- Find the cards landed in the range, then file the card unless one exists
    local found, state = range_cards(filing, reading)
    local id: string
    if existing then
        id = existing
    else
        local named = culprit(filing.root, reading.run.run)
        local argv = card_argv(reading, filing.stages.ready, found, state, named)
        local result = filing.add(backend, argv)
        if result.message then
            return `{head}, no card filed: {result.message}`, found
        end
        id = assert(result.output)
    end

    -- Link each card in the range to it
    local line = `{head}, card {id:sub(1, core.MIN_PREFIX)}`
    local problem = link_range(backend, id, found)
    if problem then
        line ..= `, {problem}`
    end
    return line, found
end

---Report every trigger pipeline's newest run, filing a card for each that failed.
---
---Each run that passed after an earlier green run, and each that failed, also gets its verdict
---noted once on every card in its range.
---@param root the project root
---@param repo the repo name ci knows the runs by
---@param open opens the board when a card is to be filed
---@param add files a card the way `board add` does
---@param range reads the commits one revision holds and another lacks, `land.range` when nil
---@return line the lines to print, nil when there is nothing to say
function M.report(
    root: string,
    repo: string,
    open: () -> (core.Backend?, string?),
    add: Add,
    range: Range?
): string?
    -- Say nothing unless some pipeline's newest run failed
    local readings, readable, skipped = trigger.read(root, repo)
    if not readable then
        return UNKNOWN_LINE
    end
    local red: { trigger.Reading } = {}
    local verdicts: { trigger.Reading } = {}
    for _, reading in ipairs(readings) do
        local status = reading.run.status
        if status == trigger.FAILED then
            red[#red + 1] = reading
            verdicts[#verdicts + 1] = reading
        elseif status == trigger.PASSED and reading.green then
            verdicts[#verdicts + 1] = reading
        end
    end
    local skip_lines: { string } = {}
    for i, skip in ipairs(skipped) do
        skip_lines[i] = trigger.skip_line(skip)
    end
    if #verdicts == 0 then
        return if #skip_lines > 0 then table.concat(skip_lines, "\n") else nil
    end

    -- List the board's cards
    local backend, why = open()
    local cards: { core.Card }?
    if backend then
        cards, why = backend:cards({ summary = true })
    end
    local lines: { string } = {}
    if cards == nil or backend == nil then
        for _, reading in ipairs(red) do
            lines[#lines + 1] = `{head_line(reading)}, no card filed: {why or UNREADABLE_BOARD}`
        end
        table.move(skip_lines, 1, #skip_lines, #lines + 1, lines)
        return if #lines > 0 then table.concat(lines, "\n") else nil
    end

    -- File and link each red run's card, and note each verdict on the cards in its range
    local stages = backend.stages or core.stages(backend.column_map, backend:done_columns() or {})
    local filing: Filing = {
        backend = backend,
        cards = cards,
        stages = stages,
        root = root,
        add = add,
        range = range or land.range,
    }
    for _, reading in ipairs(verdicts) do
        local found: { Found }
        if reading.run.status == trigger.FAILED then
            local line
            line, found = report_red(filing, reading)
            lines[#lines + 1] = line
        else
            found = range_cards(filing, reading)
        end
        note_verdict(backend, reading, found)
    end
    table.move(skip_lines, 1, #skip_lines, #lines + 1, lines)
    return if #lines > 0 then table.concat(lines, "\n") else nil
end

return M

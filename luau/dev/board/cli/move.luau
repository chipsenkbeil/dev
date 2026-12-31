--!strict
local check = require("@dev/board/check")
local claims = require("@dev/board/claims")
local clock = require("@dev/board/clock")
local command = require("@dev/command")
local common = require("@dev/board/cli/common")
local config = require("@dev/config")
local core = require("@dev/board/core")
local fs = require("@dev/fs")
local gates = require("@dev/board/cli/gates")
local guards = require("@dev/board/guards")
local land = require("@dev/board/land")
local os = require("@dev/os")
local pomb = require("@dev/board/pomb")
local read = require("@dev/board/cli/read")
local runner = require("@dev/board/runner")
local shape = require("@dev/shape")
local text = require("@dev/text")
local trigger = require("@dev/board/trigger")
local turn = require("@dev/board/turn")
local vcs = require("@dev/vcs")
local wait = require("@dev/board/wait")
local wiring = require("@dev/board/wiring")
local ws = require("@dev/cmd/ws")

---The board subcommands that move, order, drop and ask about cards.
local M = {}

local failure = guards.failure
local usage = guards.usage
local unqueued = guards.unqueued
local agent_name = guards.agent_name
local stages_of = common.stages_of
local find_card = common.find_card
local listed = common.listed
local owner_holds = runner.owner_holds
local index_of = text.index_of

local KIND_FLAG = "--kind"

---What a board command returns: the line to print on success, a code and a message on failure.
export type Result = common.Result

---The card and the column words of a move.
type Words = {
    ---the card word, nil when none was given
    card: string?,
    ---the column words, nil when none were given
    column: { string }?,
}

---Runs one board subcommand, which `discard` uses for each of its steps.
export type Runner = (sub: string, argv: { string }, backend: core.Backend) -> Result

---The options of a move and the hooks tests inject.
export type MoveOpts = {
    ---skips the outcome check, and the planning check from Icebox
    drop: boolean?,
    ---skips the proof of a move into Release or Done that land already checked
    landed: boolean?,
    ---reads the commit the proof of a move into Release or Done covers, `land.state` when nil
    state: ((root: string) -> (check.State?, string?))?,
    ---says whether trunk holds a card's landed commit, `land.holds` when nil
    holds: trigger.Holds?,
    ---reads the trunk pipelines with no green run holding a landed commit, `trigger.uncovered` when
    ---nil
    uncovered: guards.Uncovered?,
    ---says why the working copy is not the card's own workspace, `land.workspace_problem` when nil
    workspace_problem: ((root: string, short: string) -> string?)?,
    ---removes the card's workspace after a no-change move into Done, or a move out of In
    ---Progress, Review and Verify, `M.clean_up` when nil
    clean_up: ((root: string, short: string) -> string)?,
    ---reads the card's workspace folder and what it holds that has not landed,
    ---`M.workspace_work` when nil
    workspace_work: ((root: string, short: string) -> ws.CardWork?)?,
    ---sleeps between tries, `os.nap` when nil
    nap: ((seconds: number) -> ())?,
    ---jitters the sleeps, `turn.entropy` when nil
    random: turn.Random?,
    ---the clock in seconds since the epoch, `store.now` when nil
    now: (() -> number)?,
}

---Mark a refusal as one a queue must not keep when the move goes to Done.
---@param to_done whether the move closes the card
---@param refused the refusal
---@return result the refusal, marked when the move closes the card
local function unqueued_when(to_done: boolean, refused: Result): Result
    if to_done then
        return unqueued(refused)
    end
    return refused
end

---Delete the card's bookmark or branch and remove its workspace.
---@param root absolute path of the workspace dev runs in
---@param short the card's short id, which names both
---@return lines what was deleted, removed or kept, each on its own line
local function clean_up(root: string, short: string): string
    local kind = vcs.backend(root)
    local lines: { string } = {}
    local function add(line: string)
        lines[#lines + 1] = line
    end
    local function delete_branch_from(from: string)
        if not kind then
            return
        end
        local deleted, why = vcs.delete_branch(from, kind, short)
        if deleted then
            add(`Deleted {if kind == vcs.JJ then "bookmark" else "branch"} {short}`)
        elseif deleted == nil then
            add(`Kept {short}. {why}`)
        end
    end
    local main = root
    if kind == vcs.GIT then
        local argv = vcs.with(
            vcs.base(root, kind),
            "rev-parse",
            "--path-format=absolute",
            "--git-common-dir"
        )
        local out, code = os.capture(argv, { stderr = "null" })
        if code == 0 then
            main = out:gsub("\n$", ""):gsub("/%.git$", "")
        end
    elseif kind then
        os.capture(
            vcs.with(vcs.base(root, kind, { quiet = true }), "workspace", "update-stale"),
            { stderr = "null" }
        )
        delete_branch_from(root)
    end
    local folder = ws.path(root, short)
    local inside = folder ~= nil and fs.realpath(folder) == fs.realpath(root)
    local result = ws.remove(root, short, { inside = true })
    if result.ok then
        add(result.message)
        for _, line in ipairs(result.purged) do
            add(line)
        end
        add(
            if inside
                then "The workspace is gone. Run the next command from another folder."
                else "The workspace is gone."
        )
        if kind == vcs.GIT then
            delete_branch_from(main)
        end
    else
        local reason = ws.describe(result)
        if result.path and not reason:find(result.path, 1, true) then
            reason = `{reason} The workspace is at {result.path}.`
        end
        add(`Kept the workspace. {reason}`)
    end
    return `\n{table.concat(lines, "\n")}`
end

---Read the folder of a card's workspace and what it holds that has not landed.
---@param root absolute path of the project root dev runs in
---@param short the card's short id, which names its workspace
---@return work the folder with what it holds and what stopped the read, nil when the card has none
local function read_workspace(root: string, short: string): ws.CardWork?
    local path = ws.path(root, short)
    if not path then
        return nil
    end
    local work, why = ws.work(path)
    return { path = path, work = work, why = why }
end

---Refuse a move that takes a card out of In Progress before its claimant has noted.
---@param backend the board
---@param card the card being moved
---@param column the column it moves to
---@return refusal the failure, nil when the move may go on
local function unnoted(backend: core.Backend, card: core.Card, column: string): Result?
    local stages = stages_of(backend)
    local claimant = card.claimant
    local leaving = card.column == stages.progress
        and (column == stages.review or column == stages.ready or column == stages.blocked)
    if not (leaving and claimant) then
        return nil
    end
    local past, why = backend:comments(card.id)
    if not past then
        return failure(why)
    end
    if core.noted_since_claim(past, claimant) == false then
        local short = card.id:sub(1, core.MIN_PREFIX)
        local looked = core.claim_poster(past, claimant)
        return failure(
            `Card {short} has no note from its claimant {claimant} since the claim. It looked for a later note by the poster of the claim record ({looked}) and counted only that token's notes. It cannot leave In Progress. Note what you built, tried and learned first with \`dev board note {short} TEXT\`.`
        )
    end
    return nil
end

---Name the last claimant of a card that leaves Blocked for In Progress under another name.
---
---Nothing applies when the card does not sit in Blocked or its newest claim record names the
---caller or no one.
---@param backend the board
---@param card the card, which holds no live claim
---@param name the caller's agent name
---@return other the other name, nil when the move claims the card as usual
---@return refusal the failure, nil when the comments were read
local function blocked_holder(
    backend: core.Backend,
    card: core.Card,
    name: string?
): (string?, Result?)
    if card.column ~= stages_of(backend).blocked then
        return nil, nil
    end
    local past, why = backend:comments(card.id)
    if not past then
        return nil, failure(why)
    end
    local last = core.last_claimant(past)
    if last and last ~= runner.claimant(name) then
        return last, nil
    end
    return nil, nil
end

---Take a lapsed claim again when the caller is the card's last claimant and leaves In Progress.
---
---A card whose claim lapsed during a long ci wait has no claimant, and the card's newest claim
---record still names who held it. Only that name takes the claim again, after the same note rule
---that a live claim meets. Any other caller, and a card another claimant holds, change nothing.
---@param backend the board
---@param card the card, whose claimant this sets when it takes the claim
---@param column the column the card moves to
---@return refusal the failure, nil when nothing applied or the claim was taken
---@return retaken true when the claim was taken again, after the note rule passed, nil when it was not
local function retake_lapsed(
    backend: core.Backend,
    card: core.Card,
    column: string
): (Result?, boolean?)
    local stages = stages_of(backend)
    if card.column ~= stages.progress or column == stages.progress or card.claimant then
        return nil, nil
    end
    local name, bad = agent_name()
    if bad then
        return nil, nil
    end
    local past, why = backend:comments(card.id)
    if not past then
        return failure(why), nil
    end
    local who = runner.claimant(name)
    local last = core.last_claimant(past)
    if last ~= who then
        if last and column == stages.review then
            local short = card.id:sub(1, core.MIN_PREFIX)
            return failure(
                `The claim of {last} lapsed. Take card {short} again with \`dev board take {short}\`.`
            ),
                nil
        end
        return nil, nil
    end
    card.claimant = who
    local refused = unnoted(backend, card, column)
    if refused then
        card.claimant = nil
        return refused, nil
    end
    local result, fence = runner.claim_card(backend, card, name)
    if not fence then
        card.claimant = nil
        return result, nil
    end
    return nil, true
end

---Remove the workspace of a no-change card that has moved to Done.
---
---Only the card's own workspace goes: the working copy must sit in a folder named for the card, and
---`land.workspace_problem` must find it to be the card's.
---@param backend the board
---@param card the card that moved
---@param opts the checks and the removal, injected by tests
---@return lines the cleanup's lines behind a newline, empty when nothing was removed or kept
local function no_change_clean_up(backend: core.Backend, card: core.Card, opts: MoveOpts?): string
    local root = backend.root
    if not (root and core.labelled(card, core.NO_CHANGE)) then
        return ""
    end
    local short = card.id:sub(1, core.MIN_PREFIX)
    local folder = fs.realpath(root) or root
    if fs.basename(folder) ~= short then
        return ""
    end
    if (opts and opts.workspace_problem or land.workspace_problem)(root, short) then
        return ""
    end
    return (opts and opts.clean_up or clean_up)(root, short)
end

---Say whether a column keeps the workspace of the card in it.
---@param stages the board's columns
---@param column the column
---@return keeps true for In Progress, Review and Verify
local function keeps_workspace(stages: core.Stages, column: string): boolean
    return column == stages.progress or column == stages.review or column == stages.verify
end

---Read what the card's workspace holds that has not landed.
---@param backend the board
---@param card the card
---@param opts the read, injected by tests
---@return work the folder with what it holds and what stopped the read, nil when the card has none
local function workspace_work(backend: core.Backend, card: core.Card, opts: MoveOpts?): ws.CardWork?
    local root = backend.root
    if not root then
        return nil
    end
    local reader = opts and opts.workspace_work or read_workspace
    return reader(root, card.id:sub(1, core.MIN_PREFIX))
end

---Wording for a read that stopped with no output, by reason
local WORK_UNREAD: { [ws.WorkReason]: string } = {
    [ws.WorkReason.JJ_REFRESH] = "jj could not refresh the workspace",
    [ws.WorkReason.JJ_LIST] = "jj could not list the commits",
    [ws.WorkReason.GIT_STATUS] = "git could not read the status",
    [ws.WorkReason.GIT_LIST] = "git could not list the commits",
}

---Say what stopped the read of a workspace.
---@param why the failure `ws.work` reported
---@return reason the reason, which the command printed or else names the read that failed
local function unread_reason(why: ws.WorkFailure?): string
    if not why then
        return "unknown error"
    end
    return why.detail or WORK_UNREAD[why.reason]
end

---Refuse to close a card whose workspace holds unlanded work.
---@param backend the board
---@param card the card
---@param verb what the card cannot do, such as "move to Done"
---@param opts the read, injected by tests
---@return refusal the refusal naming the work, nil when the workspace is empty or absent
local function unlanded_refusal(
    backend: core.Backend,
    card: core.Card,
    verb: string,
    opts: MoveOpts?
): Result?
    local held = workspace_work(backend, card, opts)
    if not held then
        return nil
    end
    local path, work = held.path, held.work
    local short = card.id:sub(1, core.MIN_PREFIX)
    if not work then
        return failure(
            `Card {short} cannot {verb}. Its workspace {path} could not be read: {text.sentence(
                unread_reason(held.why)
            )}`
        )
    end
    if #work == 0 then
        return nil
    end
    return failure(
        `Card {short} cannot {verb}. Its workspace {path} holds unlanded work: {table.concat(
            work,
            ", "
        )}. Land it with \`dev board land {short}\`, which also finishes a land that stopped after its push, or abandon it first.`
    )
end

---Remove the workspace of a card that moved from In Progress, Review or Verify into a column that
---keeps none, when it is empty.
---
---A move between columns that keep none leaves the workspace alone, and a workspace that holds
---work stays, with one line naming it.
---@param backend the board
---@param card the card, still in the column it left
---@param column the column it moved to
---@param opts the read and the removal, injected by tests
---@return lines the removal or the kept line behind a newline, empty when no workspace
local function leave_workspace(
    backend: core.Backend,
    card: core.Card,
    column: string,
    opts: MoveOpts?
): string
    local stages = stages_of(backend)
    local root = backend.root
    if
        not root
        or card.column == column
        or keeps_workspace(stages, column)
        or not keeps_workspace(stages, card.column)
    then
        return ""
    end
    local held = workspace_work(backend, card, opts)
    if not held then
        return ""
    end
    if held.work and #held.work == 0 then
        return (opts and opts.clean_up or clean_up)(root, card.id:sub(1, core.MIN_PREFIX))
    end
    local why = if held.work
        then "It holds unlanded work."
        else text.sentence(`It could not be read: {unread_reason(held.why)}`)
    return `\nKept the workspace {held.path}. {why}`
end

---Read the commit another card landed, for a card whose change sits in that commit.
---
---The other card must sit in Release or Done, and its newest land note must name a commit that
---trunk holds. A card whose own land note names a commit needs the commit of the other card to hold
---it.
---@param backend the board
---@param card the card being moved
---@param word the id prefix or name of the other card
---@param opts `holds` reads the ancestry, `land.holds` when nil
---@return commit the commit the other card landed, nil when refused
---@return other the other card's short id, set with the commit
---@return refusal the failure, nil when the other card qualifies
local function landed_with(
    backend: core.Backend,
    card: core.Card,
    word: string,
    opts: MoveOpts?
): (string?, string?, Result?)
    local stages = stages_of(backend)
    local short = card.id:sub(1, core.MIN_PREFIX)
    local other, refused = find_card(backend, word)
    if not other then
        return nil, nil, refused or failure(nil)
    end
    local named = other.id:sub(1, core.MIN_PREFIX)
    local head = `Card {short} cannot be landed with {named}.`
    if other.id == card.id then
        return nil, nil, failure(`Card {short} cannot be landed with itself.`)
    end
    local done_column = stages:done_column()
    if other.column ~= stages.release and other.column ~= done_column then
        return nil,
            nil,
            failure(`{head} {named} is in {other.column}, not {stages.release} or {done_column}.`)
    end
    local comments, why = backend:comments(other.id)
    if not comments then
        return nil, nil, failure(why)
    end
    local commit = land.landed_commit(comments)
    if not commit then
        return nil, nil, failure(`{head} Its newest land note names no commit.`)
    end
    if not guards.landed_on_trunk(backend, other, opts) then
        return nil,
            nil,
            failure(`{head} Trunk does not hold its landed commit {land.short(commit)}.`)
    end
    local root = backend.root
    local own_comments, own_why = backend:comments(card.id)
    if not own_comments then
        return nil, nil, failure(own_why)
    end
    local own = land.landed_commit(own_comments)
    if own and root then
        local holds = opts and opts.holds or land.holds
        if not holds(root, own, commit) then
            return nil,
                nil,
                failure(
                    `{head} Its own landed commit {land.short(own)} is not in the commit {land.short(
                        commit
                    )} of {named}.`
                )
        end
    end
    return commit, named, nil
end

---Refuse the move of a card out of the gate column while a trunk pipeline has no green run that
---holds its landed commit.
---@param backend the board
---@param card the card being moved
---@param column the column it moves to
---@param commit the commit the card landed in with its partner, nil to read its own land note
---@param opts `uncovered` reads the pipelines with no covering run
---@return refusal the failure, nil when the card may leave
local function gate_refusal(
    backend: core.Backend,
    card: core.Card,
    column: string,
    commit: string?,
    opts: MoveOpts?
): Result?
    local root = backend.root
    if not root then
        return nil
    end
    local landed = commit
    if not landed then
        local comments, why = backend:comments(card.id)
        if not comments then
            return failure(why)
        end
        landed = land.landed_commit(comments)
    end
    local repo = shape.text(config.get(root, "board.name")) or fs.basename(root)
    local reason = guards.gate_reason(root, repo, landed, opts and opts.uncovered)
    if not reason then
        return nil
    end
    return failure(
        `Card {card.id:sub(1, core.MIN_PREFIX)} stays in {card.column} and cannot move to {column}. `
            .. reason
    )
end

---Move a card to a column, checking its outcomes first when the column is Done.
---@param backend the board
---@param flags the parsed flags of the move
---@param words the card and the column words
---@param opts `drop` skips the outcome check, and the planning check from Icebox
---@return result the output, or a message and the exit code
local function move_once(
    backend: core.Backend,
    flags: command.Opts,
    words: Words,
    opts: MoveOpts?
): Result
    local card_word, column_words = words.card, words.column
    if not card_word or not column_words then
        return usage("Needs a card and a column.")
    end
    local dropping = opts ~= nil and opts.drop == true
    local landed = opts ~= nil and opts.landed == true
    local lane: string?
    local lane_word = shape.text(flags.lane)
    if lane_word then
        local named, bad = common.named_lane(backend, lane_word)
        if not named then
            return bad or failure(nil)
        end
        lane = named
    end
    local size_word = shape.text(flags.max_size)
    if size_word then
        local _, bad = runner.limit(size_word)
        if bad then
            return bad
        end
    end
    local stages = stages_of(backend)
    local column, err = common.named_column(backend, table.concat(column_words, " "))
    if
        not column
        or column == stages.review
        or column == stages.verify
        or column == stages.release
    then
        local refused = guards.stage_refusal(backend)
        if refused then
            return refused
        end
    end
    if not column then
        return err or failure(nil)
    end
    local done_column = stages:done_column()
    local to_done = column == done_column and not dropping
    if flags.no_change == true and not to_done then
        return usage("The --no-change flag goes with a move into Done.")
    end
    local close_reason = shape.text(flags.reason)
    if close_reason ~= nil then
        if flags.no_change ~= true then
            return usage("The --reason flag goes with --no-change.")
        end
        if close_reason:find("^%s*$") then
            return usage("The --reason flag needs text.")
        end
    end
    local partner_word = shape.text(flags.landed_with)
    if partner_word then
        if dropping or not (to_done or column == stages.release) then
            return usage("The --landed-with flag goes with a move into Release or Done.")
        end
        if flags.no_change == true then
            return usage("The --landed-with flag cannot go with --no-change.")
        end
    end
    local card, found = find_card(backend, card_word)
    if not card then
        return unqueued_when(to_done, found or failure(nil))
    end
    if card.column ~= column then
        local held_back = owner_holds(card)
        if held_back then
            return held_back
        end
    end
    if column == stages.progress then
        local refused = gates.blocker_refusal(backend, card, nil)
        if refused then
            return refused
        end
    end
    if to_done then
        local refused = guards.done_refusal(card, done_column)
        if refused then
            return refused
        end
    end
    if column == done_column and card.column ~= column and not landed then
        local verb = if dropping then "be discarded" else `move to {column}`
        local refused = unlanded_refusal(backend, card, verb, opts)
        if refused then
            return unqueued_when(to_done, refused)
        end
    end
    local partner_commit: string?
    local partner_short: string?
    if partner_word then
        local commit, named, refused = landed_with(backend, card, partner_word, opts)
        if not commit then
            return unqueued_when(to_done, refused or failure(nil))
        end
        partner_commit, partner_short = commit, named
        local open = guards.done_refusal(card, column)
        if open then
            return unqueued_when(to_done, open)
        end
    end
    local label_after = to_done
        and card.column ~= column
        and flags.no_change == true
        and not core.labelled(card, core.NO_CHANGE)
        and not (landed or dropping)
    local proving = (column == stages.release or to_done)
        and card.column ~= stages.release
        and card.kind ~= core.Kind.EPIC
        and not (landed or dropping)
        and not core.labelled(card, core.TRUNK_BLOCKER)
        and not (to_done and (label_after or core.labelled(card, core.NO_CHANGE)))
        and not partner_commit
    local no_change_close = to_done
        and card.column ~= column
        and (label_after or core.labelled(card, core.NO_CHANGE))
        and not (landed or dropping)
    if no_change_close then
        local refused = guards.no_change_check_refusal(backend, card, column)
        if refused then
            return refused
        end
    end
    if to_done and stages.gate and card.column == stages.gate then
        local refused = gate_refusal(backend, card, column, partner_commit, opts)
        if refused then
            return unqueued_when(to_done, refused)
        end
    end
    if proving and guards.landed_on_trunk(backend, card, opts) then
        local refused = guards.done_refusal(card, column)
        if refused then
            return unqueued_when(to_done, refused)
        end
        proving = false
    end
    if proving then
        local refused = guards.proof_refusal(backend, card, column, opts)
        if refused then
            return unqueued_when(to_done, refused)
        end
    end
    local epic = card.epic ~= nil or card.kind == core.Kind.EPIC
    local kids: core.Children?
    if epic then
        local family, why = backend:family(card.id)
        if not family then
            return unqueued_when(to_done, failure(why))
        end
        kids = family.children
    end
    local children = if kids then kids.total else 0
    local closing = to_done and core.children_closed(kids)
    if column == stages.ready then
        local refused = gates.size_refusal(card)
        if refused then
            return refused
        end
    end
    if not dropping then
        local refused = guards.children_refusal(backend, card, column, kids)
        if refused then
            return refused
        end
    end
    local dropping_icebox = dropping and card.column == stages.icebox
    local reasoned = close_reason ~= nil and card.column == stages.icebox
    if column ~= stages.icebox and column ~= stages.ready and not dropping_icebox then
        local missing = core.unplanned({
            color = card.color,
            description = card.description,
            outcomes = #card.outcomes,
            need_outcomes = not dropping and not card.outcomes_unreadable and not reasoned,
            closing = closing,
            children = children,
            epic = epic,
            shapes = not dropping,
            sections = if reasoned then false else nil,
        })
        if #missing > 0 then
            local hint = ""
            if no_change_close and card.column == stages.icebox and not close_reason then
                for _, item in ipairs(missing) do
                    if item ~= "a size" then
                        hint =
                            " A no-change close of a sized card needs only `--no-change --reason TEXT`."
                        break
                    end
                end
            end
            return failure(
                `Card {card.id:sub(1, core.MIN_PREFIX)} is not planned and cannot enter {column}. It lacks {table.concat(
                    missing,
                    ", "
                )}. Fix it with \`dev board size\`, \`dev board edit\` and \`dev board outcome\`.{hint}`
            )
        end
    end
    local starting = column == stages.progress and gates.before_work(stages, card)
    if column == stages.ready or starting then
        local refused = if starting then gates.size_refusal(card) else nil
        refused = refused
            or gates.ready_refusal(backend, card, { children = children, epic = epic })
        if refused then
            return refused
        end
    end
    if column == stages.progress then
        local limit, bad = runner.limit(size_word)
        if bad then
            return bad
        end
        local refused = runner.refusal(card, limit)
        if refused then
            return refused
        end
        if card.column ~= stages.progress and not claims.read(card.id) then
            local _, wrong = agent_name()
            if wrong then
                return wrong
            end
            refused = runner.limited(backend, card, column)
            if refused then
                return runner.full(refused.message or "")
            end
        end
    elseif card.column ~= column and not to_done then
        local refused = runner.limited(backend, card, column)
        if refused then
            return runner.full(refused.message or "")
        end
    end
    local lapsed, retaken = retake_lapsed(backend, card, column)
    if lapsed then
        return lapsed
    end
    local skipped = guards.skipped_refusal(stages, card, column)
    if skipped then
        return skipped
    end
    if not retaken then
        local missing_note = unnoted(backend, card, column)
        if missing_note then
            return missing_note
        end
    end
    local held = claims.read(card.id)
    local started = false
    if column == stages.progress and not held and not card.claimant then
        local name, bad = agent_name()
        if bad then
            return bad
        end
        local shaped = runner.shape_refusal(name)
        if shaped then
            return shaped
        end
        local last, refused = blocked_holder(backend, card, name)
        if refused then
            return refused
        end
        if last then
            local short = card.id:sub(1, core.MIN_PREFIX)
            command.note(
                `Moved without a claim: the last claimant of {short} is {last}. Take it with \`dev board take {short}\`.`
            )
        else
            local result, fence = runner.claim_card(backend, card, name)
            if not fence then
                return result
            end
            started = true
            held = { card = card.id, fence = fence }
        end
    end
    local own_claim = held ~= nil
    if held and not started then
        wiring.renew_claim(backend, card, (agent_name()))
        held = claims.read(card.id) or held
    elseif card.claimant then
        local name, bad = agent_name()
        own_claim = not bad and runner.claimant(name) == card.claimant
    end
    local closes: string?
    if to_done and card.column ~= column then
        local own = backend:family(card.id)
        local parent = if own then own.parent else nil
        if parent then
            local siblings = backend:family(parent.id)
            if siblings and siblings.children and core.open_children(siblings.children) == 1 then
                closes = parent.id
            end
        end
    end
    local ok, message, refusal = backend:move(card.id, column, {
        fence = held and held.fence,
        lane = lane,
        force = core.labelled(card, core.TRUNK_BLOCKER) or nil,
    })
    if not ok then
        if started and held then
            claims.stop(card.id)
            backend:release(card.id, held.fence)
        end
        if refusal == core.MoveReason.FULL then
            return runner.full(`{runner.limits.REFUSED}{message or ""}`)
        end
        local refused = core.move_refusal(refusal, message, column, lane)
        return unqueued_when(to_done, failure(refused))
    end
    local carried = false
    local carry_failed: string?
    if column == stages.review and card.column == stages.progress and #card.outcomes > 0 then
        local any_open = false
        for _, outcome in ipairs(card.outcomes) do
            any_open = any_open or not outcome.done
        end
        if not any_open then
            local moved, why, verify_refusal =
                backend:move(card.id, stages.verify, { fence = held and held.fence })
            if moved then
                carried = true
            else
                carry_failed =
                    `moved {card.id:sub(1, core.MIN_PREFIX)} to {column}, but the move to Verify failed. {core.move_refusal(
                        verify_refusal,
                        why,
                        stages.verify
                    )}`
            end
        end
    end
    local closer = agent_name()
    local run_by = if closer then `, run by {closer}` else ""
    local done_text = `Closed with no change{run_by}. The card carries the no-change label.`
    if close_reason then
        done_text = `{done_text} Reason: {close_reason}`
    end
    local label_held = true
    local queue_left: Result?
    if label_after then
        local labels = table.clone(card.labels)
        labels[#labels + 1] = core.NO_CHANGE
        local short_id = card.id:sub(1, core.MIN_PREFIX)
        local label_args = { short_id, core.NO_CHANGE }
        local done_args = { short_id, KIND_FLAG, core.NoteKind.DONE, done_text }
        local labelled_ok, label_why = backend:set_labels(card.id, labels, held and held.fence)
        if labelled_ok then
            card.labels = labels
        else
            label_held = false
            local why = label_why or ""
            if
                backend.failure ~= nil
                and pomb.unreachable(backend:failure(why), common.idempotent("label", label_args))
            then
                local pending: Result = {
                    message = why,
                    queue = {
                        { sub = "label", args = label_args },
                        { sub = "note", args = done_args },
                    },
                }
                queue_left = pending
            else
                command.note(
                    `Moved, but the label was not written. {text.sentence(why)} Run \`dev board label {short_id} {core.NO_CHANGE}\` to add it.`
                )
            end
        end
    end
    if partner_commit and partner_short and card.column ~= column then
        local landed_text =
            `Landed commit {partner_commit} on trunk, in the commit of card {partner_short}{run_by}.`
        local noted, why =
            backend:note(card.id, landed_text, held and held.fence, { kind = core.NoteKind.DONE })
        if not noted then
            command.note(`Moved, but the done note was not written. {text.sentence(why or "")}`)
        end
    end
    if no_change_close and label_held then
        local noted, why =
            backend:note(card.id, done_text, held and held.fence, { kind = core.NoteKind.DONE })
        if not noted then
            local short_id = card.id:sub(1, core.MIN_PREFIX)
            if
                label_after
                and backend.failure ~= nil
                and pomb.unreachable(
                    backend:failure(why or ""),
                    common.idempotent("note", { short_id })
                )
            then
                local pending: Result = {
                    message = why,
                    queue = {
                        {
                            sub = "note",
                            args = { short_id, KIND_FLAG, core.NoteKind.DONE, done_text },
                        },
                    },
                }
                queue_left = pending
            else
                command.note(`Moved, but the done note was not written. {text.sentence(why or "")}`)
            end
        end
    end
    local clock_lost: string?
    if own_claim then
        local reason, detail, lost = clock.follow(
            backend,
            card,
            if carried then stages.verify else column,
            runner.claimant((agent_name()))
        )
        if reason then
            command.note(
                common.clock_note("Moved, but its clock did not follow.", reason, detail or "")
            )
        end
        clock_lost = if lost then common.dropped_line(card, lost, detail or "") else nil
    end
    if own_claim and column ~= stages.progress and column ~= stages.blocked then
        claims.stop(card.id)
        local release_fence = held and held.fence
        local released, why, why_reason, why_detail = backend:release(card.id, release_fence)
        if not released then
            command.note(
                `Moved, but the claim was not released. {core.release_refusal(
                    why_reason,
                    why,
                    why_detail,
                    release_fence
                )}`
            )
        end
    end
    if carry_failed then
        return failure(carry_failed)
    end
    if queue_left then
        return queue_left
    end
    local short = card.id:sub(1, core.MIN_PREFIX)
    local output = `moved {short} to {column}`
    if carried then
        output ..= `\nmoved {short} to {stages.verify}`
    end
    if clock_lost then
        output ..= `\n{clock_lost}`
    end
    if closes then
        output ..= `\nEpic {closes:sub(1, core.MIN_PREFIX)} has every child Done and can close now.`
    end
    if card.column ~= column and not landed then
        local cleaned = if to_done then no_change_clean_up(backend, card, opts) else ""
        if cleaned == "" then
            cleaned = leave_workspace(backend, card, column, opts)
        end
        output ..= cleaned
    end
    local result: Result = { output = output }
    if started then
        card.column = column
        return read.claimed_view(backend, card, result)
    end
    return result
end

---Move a card to a column of another board, which only Pomb can do.
---@param backend the board the card sits on
---@param target the name of the board the card goes to
---@param flags the parsed flags
---@param words the card and the column words
---@return result the output, or a message and the exit code
local function move_across(
    backend: core.Backend,
    target: string,
    flags: command.Opts,
    words: Words
): Result
    local card_word, column_words = words.card, words.column
    if not card_word or not column_words then
        return usage("Needs a card and a column.")
    end
    if
        flags.lane ~= nil
        or flags.wait ~= nil
        or flags.max_size ~= nil
        or flags.no_change == true
        or flags.landed_with ~= nil
        or flags.reason ~= nil
    then
        return usage(
            `The --to-board flag cannot go with --lane, --wait, --no-change, --reason, --landed-with or {runner.FLAG}.`
        )
    end
    local card, err = find_card(backend, card_word)
    if not card then
        return err or failure(nil)
    end
    local held_back = owner_holds(card)
    if held_back then
        return held_back
    end
    local held = claims.read(card.id)
    local column = table.concat(column_words, " ")
    local ok, message, reason, detail = backend:move_to_board(
        card.id,
        target,
        column,
        { fence = held and held.fence, closed = card.done }
    )
    if not ok then
        return failure(
            if reason then core.cross_move_refusal(reason, detail, target, column) else message
        )
    end
    return { output = `moved {card.id:sub(1, core.MIN_PREFIX)} to {column} on board {target}` }
end

---Move a card, and with `--wait SECONDS` try again while its column is full.
---@param backend the board
---@param flags the parsed flags
---@param words the card and the column words
---@param opts the options of `move_once` and the clock
---@return result the result of the last try
local function move_parsed(
    backend: core.Backend,
    flags: command.Opts,
    words: Words,
    opts: MoveOpts?
): Result
    local target = shape.text(flags.to_board)
    if target then
        return move_across(backend, target, flags, words)
    end
    local move_wait, bad_wait = gates.wait_seconds(flags)
    if not move_wait then
        return bad_wait or failure(nil)
    end
    return gates.until_room(move_wait, opts, function()
        return move_once(backend, flags, words, opts)
    end)
end

---Parse the words of a move call.
---@param args the card, the column and the flags
---@return flags the parsed flags, nil on a usage error
---@return words the card and the column words
---@return refused the usage error when the words did not parse
local function parse_move(args: { string }): (command.Opts?, Words?, Result?)
    local flags, parsed = common.reparse("move", args)
    if not flags then
        -- The reparse call returns the usage error in the second slot when it gives no flags
        return nil, nil, parsed :: Result
    end
    return flags,
        {
            card = shape.text(shape.field(parsed, "card")),
            column = listed(shape.field(parsed, "column")),
        },
        nil
end

---Move a card from the words of a call, which may name another board in the card word.
---@param backend the board
---@param args the card, the column and the flags
---@param opts the options of `move_once` and the clock
---@return result the result of the last try
local function move_card(backend: core.Backend, args: { string }, opts: MoveOpts?): Result
    local foreign = guards.foreign_refusal(args[1], "move")
    if foreign then
        return foreign
    end
    local flags, words, refused = parse_move(args)
    if not flags or not words then
        return refused or failure(nil)
    end
    return move_parsed(backend, flags, words, opts)
end

---Post the owner's words of a move on the roadmap board as a decision note on the card.
---@param home the board the card was on
---@param word the card word without its board prefix
---@param source the owner's words
---@param to_board the board a move across went to, nil for a move on `home`
---@param result the result of the move
---@return result the move's result, with a warning when the note was not posted
local function post_source(
    home: core.Backend,
    word: string,
    source: string,
    to_board: string?,
    result: Result
): Result
    local target, why = home, nil
    if to_board then
        target, why = guards.other_home(home, to_board)
    end
    local card = if target then find_card(target, word) else nil
    local noted: boolean?, reason: string? = false, why
    if card and target then
        local held = if to_board then nil else claims.read(card.id)
        noted, reason =
            target:note(card.id, source, held and held.fence, { kind = core.NoteKind.DECISION })
    end
    if not noted then
        local warnings = result.warnings or {}
        warnings[#warnings + 1] = `Moved, but the source note was not posted. {text.sentence(
            reason or "The card was not found"
        )}`
        result.warnings = warnings
    end
    return result
end

---Move a card, as `dev board move` does.
---@param backend the board
---@param opts the parsed flags
---@param args the parsed card and column
---@return result the output, or a message and the exit code
function M.move(backend: core.Backend, opts: command.Opts, args: command.Args): Result
    local words: Words = { card = shape.text(args.card), column = listed(args.column) }
    if words.card == nil then
        return move_parsed(backend, opts, words, nil)
    end
    local home, word, refused = common.home_of(backend, words.card, shape.text(opts.board))
    if not home then
        return refused or failure(nil)
    end

    -- Refuse a move that ranks a roadmap card without the owner's words, or at all
    local source = shape.text(opts.source)
    local to_board = shape.text(opts.to_board)
    local column_word = if words.column then table.concat(words.column, " ") else nil
    local blocked, ranked = guards.roadmap_refusal(
        home,
        { kind = "move", column = column_word, to_board = to_board, source = source }
    )
    if blocked then
        return blocked
    end
    local result = move_parsed(home, opts, { card = word, column = words.column }, nil)
    if source and ranked and result.message == nil and word then
        return post_source(home, word, source, to_board, result)
    end
    return result
end

---Move a card, retrying a full column until room frees when `--wait` is given.
---@param backend the board
---@param args the arguments after `move`
---@param opts how to sleep and tell time
---@return result the result of the last try
function M.move_words(backend: core.Backend, args: { string }, opts: MoveOpts?): Result
    backend.stages = backend.stages
        or core.stages(backend.column_map, backend:done_columns() or {}, nil, core.gate_of(backend))
    return move_card(backend, args, opts)
end

---Move a card with the commit its proof covers fixed, as a caller that holds the commit does.
---@param backend the board
---@param args the arguments after `move`
---@param state the commit to prove, the one `land.state` reads when nil
---@return result the result of the move
function M.move_proved(backend: core.Backend, args: { string }, state: check.State?): Result
    if state == nil then
        return M.move_words(backend, args, nil)
    end
    local opts: MoveOpts = {
        state = function(_root: string): (check.State?, string?)
            return state, nil
        end,
    }
    return M.move_words(backend, args, opts)
end

---Tell whether a move args list closes an epic, a move of an epic into the Done column.
---@param backend the board
---@param args the arguments after `move`
---@return closes whether the move closes an epic
function M.closes_epic(backend: core.Backend, args: { string }): boolean
    local home, rest = guards.on_board(backend, args)
    if not home or not rest then
        return false
    end
    local flags, words = parse_move(rest)
    if not flags or not words or not words.card or not words.column then
        return false
    end
    home.stages = home.stages or core.stages(home.column_map, home:done_columns() or {})
    local column = common.named_column(home, table.concat(words.column, " "))
    if not column or column ~= stages_of(home):done_column() then
        return false
    end
    local card = find_card(home, words.card)
    return card ~= nil and (card.epic ~= nil or card.kind == core.Kind.EPIC)
end

---Move a card to Done without the outcome check, as a discard does.
---@param backend the board
---@param args the card and the column
---@return result the output, or a message and the exit code
function M.discard_move(backend: core.Backend, args: { string }): Result
    return move_card(backend, args, { drop = true })
end

---Order cards of one column and lane, as `dev board order` does.
---@param backend the board
---@param opts the parsed flags
---@param args the parsed cards
---@return result the cards of the column in their new order
function M.order(backend: core.Backend, opts: command.Opts, args: command.Args): Result
    local words = shape.words(args.cards)
    if #words == 0 then
        return usage("Needs one or more cards.")
    end
    local last = opts.last == true
    local named: { core.Card } = {}
    local seen: { [string]: boolean } = {}
    local column: string?
    for _, word in ipairs(words) do
        local card, refused = find_card(backend, word)
        if not card then
            return refused or failure(nil)
        end
        if seen[card.id] then
            return failure(`Card {card.id:sub(1, core.MIN_PREFIX)} is named twice.`)
        end
        if column and card.column ~= column then
            return failure(
                `Order takes cards of one column, but card {card.id:sub(1, core.MIN_PREFIX)} is in {card.column} and card {named[1].id:sub(
                    1,
                    core.MIN_PREFIX
                )} is in {column}.`
            )
        end
        if named[1] and card.lane ~= named[1].lane then
            return failure(
                `Order takes cards of one lane, but card {card.id:sub(1, core.MIN_PREFIX)} is in lane {card.lane or "none"} and card {named[1].id:sub(
                    1,
                    core.MIN_PREFIX
                )} is in lane {named[1].lane or "none"}.`
            )
        end
        column = card.column
        seen[card.id] = true
        named[#named + 1] = card
    end
    local place = named[1].column
    local lane = named[1].lane
    local end_place: number?
    if last then
        local count = 0
        local listed, list_message = backend:cards({ column = place })
        if not listed then
            return failure(list_message)
        end
        for _, card in ipairs(listed) do
            if card.column == place and card.lane == lane then
                count += 1
            end
        end
        end_place = count - 1
    end
    local after: { core.Card } = {}
    local strays: { string } = {}
    for _ = 1, 2 do
        for position, card in ipairs(named) do
            local held = claims.read(card.id)
            local ok, why, reason = backend:move(
                card.id,
                place,
                { fence = held and held.fence, position = end_place or position - 1 }
            )
            if not ok then
                return failure(core.move_refusal(reason, why, place))
            end
        end
        local fetched, fetch_message = backend:cards({ column = place })
        if not fetched then
            return failure(fetch_message)
        end
        after = fetched
        strays = {}
        local places: { core.Card } = {}
        for _, card in ipairs(after) do
            if card.column == place and card.lane == lane then
                places[#places + 1] = card
            end
        end
        local first = if last then #places - #named else 0
        for position, card in ipairs(named) do
            local placed = places[first + position]
            if placed and placed.id ~= card.id then
                strays[#strays + 1] = placed.id:sub(1, core.MIN_PREFIX)
            end
        end
        if #strays == 0 then
            break
        end
    end
    if #strays > 0 then
        local where = if last then " among the named cards in " else " above the named cards in "
        local noun = if #strays == 1 then "card" else "cards"
        local list = table.concat(strays, ", ")
        return failure(`Order left {noun} {list}{where}{place} after a second pass of moves.`)
    end
    local rows: { string } = {}
    for _, card in ipairs(after) do
        if card.column == place then
            rows[#rows + 1] = common.card_line(card)
        end
    end
    return { output = table.concat(rows, "\n") }
end

---Close a card as dropped: the move to Done, the label, then the reason as a decision note.
---
---Each step is a command of its own. A refused move queues the steps left.
---A label or note that fails because Pomb is unreachable after the move queues itself and the
---steps behind it. A refused one warns.
---@param backend the board
---@param opts the parsed flags
---@param args the parsed card
---@param run runs one board subcommand
---@return result the output, or the failure with the steps a queue keeps
function M.discard(
    backend: core.Backend,
    opts: command.Opts,
    args: command.Args,
    run: Runner
): Result
    local home, word, refused =
        common.home_of(backend, shape.text(args.card), shape.text(opts.board))
    if not home then
        return refused or failure(nil)
    end
    local elsewhere = home ~= backend
    if not word then
        return usage("Needs a card, and an optional --reason TEXT.")
    end
    local reason = shape.text(opts.reason)
    if reason and reason:find("^%s*$") then
        return usage("The --reason flag needs text.")
    end
    local source = shape.text(opts.source)
    local blocked, ranked = guards.roadmap_refusal(home, { kind = "discard", source = source })
    if blocked then
        return blocked
    end
    local card, err = find_card(home, word)
    if not card then
        return err or failure(nil)
    end
    local held_back = owner_holds(card)
    if held_back then
        return held_back
    end
    local stages = stages_of(home)
    if card.column ~= stages:done_column() then
        local unlanded = unlanded_refusal(home, card, "be discarded", nil)
        if unlanded then
            return unlanded
        end
    end
    local missing: { string } = {}
    if not (reason and card.column == stages.icebox) then
        missing = core.unplanned({
            color = card.color,
            description = card.description,
            outcomes = #card.outcomes,
            need_outcomes = false,
            children = 0,
            shapes = false,
        })
    end
    if #missing > 0 then
        return failure(
            `Card {card.id:sub(1, core.MIN_PREFIX)} is not planned and cannot be discarded. It lacks {table.concat(
                missing,
                ", "
            )}. Fix it with \`dev board size\` and \`dev board edit\`.`
        )
    end
    local steps: { guards.Step } = {}
    steps[#steps + 1] = { sub = "discard_move", args = { word, stages:done_column() } }
    steps[#steps + 1] = { sub = "label", args = { word, core.DISCARDED } }
    if reason then
        steps[#steps + 1] =
            { sub = "note", args = { word, KIND_FLAG, core.NoteKind.DECISION, reason } }
    end
    if source and ranked then
        steps[#steps + 1] =
            { sub = "note", args = { word, KIND_FLAG, core.NoteKind.DECISION, source } }
    end
    local warnings: { string } = {}
    for i, step in ipairs(steps) do
        local result = run(step.sub, step.args, home)
        local unreachable = i > 1
            and not elsewhere
            and result.message ~= nil
            and home.failure ~= nil
            and pomb.unreachable(
                home:failure(result.message),
                common.idempotent(step.sub, step.args)
            )
        if unreachable then
            local left: { guards.Step } = {}
            for j = i, #steps do
                left[#left + 1] = steps[j]
            end
            return { message = result.message, code = result.code, queue = left }
        elseif result.message and i > 1 then
            warnings[#warnings + 1] =
                `Moved, but the {step.sub} was not written. {text.sentence(result.message)}`
        elseif result.message then
            local left: { guards.Step } = {}
            for j = i, #steps do
                left[#left + 1] = steps[j]
            end
            if elsewhere then
                return { message = result.message, code = result.code, unqueued = true }
            end
            return { message = result.message, code = result.code, queue = left }
        end
        for _, line in ipairs(result.warnings or {}) do
            warnings[#warnings + 1] = line
        end
    end
    return {
        output = `discarded {card.id:sub(1, core.MIN_PREFIX)}`,
        warnings = warnings,
    }
end

---Ask the owner or a role a structured question, which moves the card to Blocked.
---@param backend the board
---@param opts the parsed flags
---@param args the parsed card
---@return result the output, or a message and the exit code
function M.ask(backend: core.Backend, opts: command.Opts, args: command.Args): Result
    local card_word = shape.text(args.card)
    if not card_word then
        return usage(
            "Needs a card, --question TEXT, --choice COLUMN=LABEL, --recommend N, --why TEXT"
                .. " and --list KEY or --searched TEXT."
        )
    end
    local choices: { { label: string, column: string } } = {}
    for _, value in ipairs(listed(opts.choice) or {}) do
        local column, label = value:match("^%s*([^=]-)%s*=%s*(.-)%s*$")
        if not column or not label or column == "" or label == "" then
            return usage(`The --choice flag takes COLUMN=LABEL, not {value}.`)
        end
        choices[#choices + 1] = { column = column, label = label }
    end
    local recommended: number?
    local recommend = shape.text(opts.recommend)
    if recommend then
        if not recommend:match("^%d+$") then
            return usage(`The --recommend flag takes a choice number, not {recommend}.`)
        end
        recommended = tonumber(recommend)
    end
    local to = shape.text(opts.to)
    local addressee = if to then to:match("^%s*(.-)%s*$") else nil
    if addressee and (addressee == "" or addressee:lower() == "owner") then
        addressee = nil
    end
    local list_key = shape.text(opts.list)
    local searched = shape.text(opts.searched)
    if searched and not searched:find("%S") then
        searched = nil
    end
    if not list_key and not searched then
        return usage(
            "A question names the owner's list item with --list KEY"
                .. " or the precedent search it ran with --searched TEXT."
        )
    end
    local question_text = shape.text(opts.question)
    if question_text and list_key then
        question_text = core.list_tag(list_key) .. question_text
    end
    local question: core.Ask = {
        text = question_text,
        choices = choices,
        recommended = recommended,
        why = shape.text(opts.why),
        addressee = addressee,
    }
    local card, err = find_card(backend, card_word)
    if not card then
        return err or failure(nil)
    end
    local short = card.id:sub(1, core.MIN_PREFIX)
    if not addressee and index_of(card.labels, core.NEEDS_HUMAN) then
        local answered, why = wait.commented(backend, card)
        if answered == nil then
            return failure(why)
        end
        if not answered then
            local label = core.NEEDS_HUMAN
            return failure(
                `Card {short} already carries {label} and its newest comment is not the owner's. \`dev board ask\` adds that label itself. Run \`dev board label {short} --remove {label}\` and then ask again.`
            )
        end
    end
    local missing = core.unplanned({
        color = card.color,
        description = card.description,
        outcomes = #card.outcomes,
        need_outcomes = not card.outcomes_unreadable,
        children = 0,
    })
    if #missing > 0 then
        return failure(
            `Card {short} is not planned, and a question locks it against the edits that would plan it. It lacks {table.concat(
                missing,
                ", "
            )}. Fix it with \`dev board size\`, \`dev board edit\` and \`dev board outcome\`, then ask again.`
        )
    end
    local held = claims.read(card.id)
    local ok, message = backend:ask(card.id, question, held and held.fence)
    if not ok then
        return failure(message)
    end
    if addressee then
        return {
            output = `asked {short} of {addressee}\nNo {core.NEEDS_HUMAN} label was added, and the card stays where it is.`,
        }
    end
    if held then
        claims.stop(card.id)
        local released, why, why_reason, why_detail = backend:release(card.id, held.fence)
        if not released and why_reason ~= core.ReleaseReason.NOT_HELD then
            command.note(
                `Asked, but the claim was not released. {core.release_refusal(
                    why_reason,
                    why,
                    why_detail,
                    held.fence
                )}`
            )
        end
    end
    return {
        output = `asked {short}{leave_workspace(backend, card, stages_of(backend).blocked, nil)}`,
    }
end

---List the questions a structured answer settles: the open ones, narrowed to an id prefix.
---@param comments the card's comments
---@param prefix the `--question` prefix, nil for every open question
---@return rows the open questions, oldest first
local function answerable(comments: { core.Comment }, prefix: string?): { core.Comment }
    local open_rows: { core.Comment } = {}
    local wanted = if prefix then prefix:lower() else nil
    for _, comment in ipairs(comments) do
        local question = comment.question
        local named = not wanted or comment.id:lower():sub(1, #wanted) == wanted
        if question and not question.answer and named then
            open_rows[#open_rows + 1] = comment
        end
    end
    return open_rows
end

---What `dev board answer` was asked to do, checked before any backend call.
type AnswerRequest = {
    ---the card word the caller typed
    card: string,
    ---the choice number as typed, nil for an answer in words
    choice: string?,
    ---the answer's words, trimmed, nil for a choice
    other: string?,
    ---the owner's quote, nil when none was passed
    quote: string?,
    ---`typed` or `relay:NAME`, nil when no quote was passed
    via: string?,
    ---who chose in the owner's place, nil for an owner answer
    decided_by: string?,
    ---the id of what the choice rests on, nil with no --decided-by
    source: string?,
    ---the prefix of the one question to answer, nil for every open question
    question: string?,
    ---the file the description is written from, nil with --unchanged
    file: string?,
    ---the description read from the file, nil with --unchanged
    description: string?,
    ---why the description stands, nil with --file
    unchanged: string?,
    ---the caller's prefix of the description's sha256, nil when none was passed
    seen: string?,
}

---Read and check the flags of `dev board answer`.
---@param opts the parsed flags
---@param args the parsed card and the words of the quote
---@return the request, nil when the call is malformed
---@return the refusal to print, nil when the request is sound
local function answer_request(opts: command.Opts, args: command.Args): (AnswerRequest?, Result?)
    local choice, other = shape.text(opts.choice), shape.text(opts.other)
    local card_word = shape.text(args.card)
    if not card_word or (not choice and not other) then
        return nil, usage("Needs a card and --choice N or --other TEXT.")
    end
    if choice and other then
        return nil, usage("Pass --choice or --other, not both.")
    end
    if choice and (not choice:match("^%d+$") or (tonumber(choice) or 0) < 1) then
        return nil, usage(`The --choice flag counts from 1, not {choice}.`)
    end
    if other and not other:find("%S") then
        return nil, usage("The --other flag needs the answer's words.")
    end
    if other then
        other = other:match("^%s*(.-)%s*$")
    end
    local quote: string?
    local quote_flag = shape.text(opts.quote)
    if quote_flag then
        local parts = { quote_flag }
        for _, word in ipairs(shape.words(args.rest)) do
            parts[#parts + 1] = word
        end
        local joined = table.concat(parts, " ")
        if not joined:find("%S") then
            return nil, usage("The --quote flag needs the owner's words.")
        end
        quote = joined:match("^%s*(.-)%s*$")
    end
    local via = shape.text(opts.via)
    if quote and not via then
        return nil, usage("The --quote flag needs --via typed or --via relay:NAME.")
    end
    if via and not quote then
        return nil, usage("The --via flag goes with --quote.")
    end
    if via and via ~= "typed" then
        local named = via:match("^relay:(.+)$")
        if not named or #named > core.AUTHOR_CHARS or not named:find("^[%w._/:@#-]+$") then
            return nil,
                usage(
                    `The --via flag takes typed or relay:NAME with one word of up to {core.AUTHOR_CHARS} characters, not {via}.`
                )
        end
    end
    local decided_by, source = shape.text(opts.decided_by), shape.text(opts.source)
    if (decided_by == nil) ~= (source == nil) then
        return nil, usage("The --decided-by and --source flags go together.")
    end
    for _, word in ipairs({ decided_by or "", source or "" }) do
        if #word > core.AUTHOR_CHARS or (word ~= "" and not word:find("^[%w._/:@#-]+$")) then
            return nil,
                usage(
                    `The --decided-by and --source flags each take one word of up to {core.AUTHOR_CHARS} characters.`
                )
        end
    end
    local question = shape.text(opts.question)
    if question and #question < core.MIN_PREFIX then
        return nil,
            usage(`The --question flag needs at least {core.MIN_PREFIX} characters of an id.`)
    end
    local file, unchanged = shape.text(opts.file), shape.text(opts.unchanged)
    if (file == nil) == (unchanged == nil) then
        return nil,
            usage(
                "Needs exactly one of --file FILE, the description the answer settles, and --unchanged REASON."
            )
    end
    local description: string?
    if file then
        local body, read_why = fs.read(file)
        if not body then
            return nil, usage(`Cannot read {file}: {tostring(read_why)}.`)
        end
        description = (body:gsub("%s+$", ""))
        if description == "" then
            return nil, usage(`The description in {file} is empty.`)
        end
    elseif unchanged and not unchanged:find("%S") then
        return nil, usage("The --unchanged flag needs the reason.")
    end
    local seen = shape.text(opts.seen)
    if seen and (#seen < core.SEEN_PREFIX_CHARS or seen:find("%X")) then
        return nil,
            usage(
                `The --seen flag needs at least {core.SEEN_PREFIX_CHARS} hex characters of the description's sha256.`
            )
    end
    if unchanged and core.reserved(unchanged) then
        return nil, failure(common.RESERVED_NOTE)
    end
    return {
        card = card_word,
        choice = choice,
        other = other,
        quote = quote,
        via = via,
        decided_by = decided_by,
        source = source,
        question = question,
        file = file,
        description = description,
        unchanged = unchanged,
        seen = seen,
    },
        nil
end

---Name the command that finishes the sync of an answer.
---@param card the answered card
---@param request the checked request
---@return the command line
local function finish_command(card: core.Card, request: AnswerRequest): string
    local prefix = card.id:sub(1, core.MIN_PREFIX)
    if request.description then
        return `dev board edit {prefix} --file {request.file}`
    end
    return `dev board note {prefix} --kind decision TEXT`
end

---What `record_answers` needs besides the board and the card.
type RecordOpts = {
    ---the checked request
    request: AnswerRequest,
    ---the agent that recorded the answer
    by: string,
    ---the claim's fence
    fence: number?,
    ---the ids of the questions this call answered
    settled: { [string]: boolean },
}

---Write the dev-answer records of an answer, and of earlier answers a held card could not take.
---@param backend the board
---@param card the answered card
---@param opts the checked request, the recording agent and the claim's fence
---@param receipts what Pomb stored for each question answered now
---@param comments the card's comments before the answer
---@return nil when every record is written, otherwise the refusal
local function record_answers(
    backend: core.Backend,
    card: core.Card,
    opts: RecordOpts,
    receipts: { core.AnswerReceipt },
    comments: { core.Comment }
): Result?
    -- Read what the records name from the request
    local request = opts.request
    local source = if request.decided_by then request.source else "owner"
    local choice = request.choice or "other"
    local records: { core.AnswerRecord } = {}

    -- Record each question this call answered, or the card's lone answer when it had none
    for _, receipt in ipairs(receipts) do
        records[#records + 1] = {
            by = opts.by,
            question = receipt.id:sub(1, core.MIN_PREFIX),
            choice = choice,
            source = tostring(source),
            decided_by = request.decided_by,
            via = request.via,
        }
    end
    if #records == 0 then
        records[1] = {
            by = opts.by,
            question = "none",
            choice = choice,
            source = tostring(source),
            decided_by = request.decided_by,
            via = request.via,
        }
    end

    -- Add the answers given earlier while the card was held, which have no record yet
    local recorded: { [string]: boolean } = {}
    for _, comment in ipairs(comments) do
        local one = core.parse_answer(comment.body)
        if one then
            recorded[one.question] = true
        end
    end
    for _, comment in ipairs(comments) do
        local question = comment.question
        local stored = if question then question.answer else nil
        local id = comment.id:sub(1, core.MIN_PREFIX)
        if stored and not recorded[id] and not opts.settled[comment.id] then
            records[#records + 1] = {
                by = opts.by,
                question = id,
                choice = if stored.choice then tostring(stored.choice) else "other",
                source = "owner",
                via = core.VIA_UNRECORDED,
            }
        end
    end

    -- Post the records in order, stopping at the first one the board refuses
    for _, record in ipairs(records) do
        local done, why = backend:note(
            card.id,
            core.answer_record(record),
            opts.fence,
            { kind = core.NoteKind.STATUS }
        )
        if not done then
            local prefix = card.id:sub(1, core.MIN_PREFIX)
            local label = if request.decided_by
                then ` Run dev board label {prefix} {core.DECIDED} first.`
                else ""
            return failure(
                `The answer is stored, but its {core.ANSWER_PREFIX} record was not written: {why} Only dev answer writes a record, so name who answered in the sync note.{label} Finish the sync with: {finish_command(
                    card,
                    request
                )}`
            )
        end
    end
    return nil
end

---Label a card decided once an answer came from someone other than the owner.
---@param backend the board
---@param card the answered card
---@param request the checked request
---@param fence the claim's fence
---@return nil when the card carries the label, otherwise the refusal
local function label_decided(
    backend: core.Backend,
    card: core.Card,
    request: AnswerRequest,
    fence: number?
): Result?
    if index_of(card.labels, core.DECIDED) then
        return nil
    end
    local labels = table.clone(card.labels)
    labels[#labels + 1] = core.DECIDED
    local done, why = backend:set_labels(card.id, labels, fence)
    if not done then
        local prefix = card.id:sub(1, core.MIN_PREFIX)
        return failure(
            `The answer and its record are stored, but the card was not labelled {core.DECIDED}: {why} Run dev board label {prefix} {core.DECIDED}, then finish the sync with: {finish_command(
                card,
                request
            )}`
        )
    end
    return nil
end

---Write the description an answer settles, or post the reason it stands.
---@param backend the board
---@param card the answered card
---@param request the checked request
---@param fence the claim's fence
---@param lines the output so far
---@return the output, or the refusal that names the command that finishes the sync
local function sync_answer(
    backend: core.Backend,
    card: core.Card,
    request: AnswerRequest,
    fence: number?,
    lines: { string }
): Result
    local description = request.description
    local synced: boolean?
    local sync_why: string?
    if description then
        synced, sync_why = backend:set_description(card.id, description, fence)
    else
        synced, sync_why = backend:note(
            card.id,
            tostring(request.unchanged),
            fence,
            { kind = core.NoteKind.DECISION }
        )
    end
    if not synced then
        return failure(
            `{table.concat(lines, "\n")}\nThe answer is stored, but the card was not synced: {sync_why} Finish it with: {finish_command(
                card,
                request
            )}`
        )
    end
    lines[#lines + 1] = if description
        then "description written"
        else "reason posted as a decision note"
    return { output = table.concat(lines, "\n") }
end

---Answer an open question of a card with a choice or the owner's own words.
---@param backend the board
---@param opts the parsed flags
---@param args the parsed card and the words of the quote
---@return result the output, or a message and the exit code
function M.answer(backend: core.Backend, opts: command.Opts, args: command.Args): Result
    -- Refuse a malformed call before any backend call
    local request, refusal = answer_request(opts, args)
    if not request then
        return refusal or failure(nil)
    end
    local choice, quote, question_prefix = request.choice, request.quote, request.question
    local card, err = find_card(backend, request.card)
    if not card then
        return err or failure(nil)
    end
    local prefix = card.id:sub(1, core.MIN_PREFIX)
    local comments, why = backend:comments(card.id)
    if not comments then
        return failure(why)
    end
    local answer_rows = answerable(comments, question_prefix)
    if #answer_rows == 0 and not index_of(card.labels, core.NEEDS_HUMAN) then
        return failure(`Card {prefix} holds no open question. Nothing waits on an answer.`)
    end
    local owner_asked = #answer_rows == 0
    for _, comment in ipairs(answer_rows) do
        local addressee = if comment.question then comment.question.addressee else nil
        if addressee == nil or addressee == "" then
            owner_asked = true
        end
    end
    if request.decided_by and (owner_asked or index_of(card.labels, core.NEEDS_HUMAN)) then
        return usage(
            "Only the owner answers an owner question or a needs:human card, so --decided-by is refused here."
        )
    end
    if request.via and request.via ~= "typed" then
        for _, comment in ipairs(answer_rows) do
            local key = if comment.question then core.question_list(comment.question.text) else nil
            if key and core.TYPED_ONLY_KEYS[key] then
                return failure(
                    `Question {comment.id:sub(1, core.MIN_PREFIX)} was asked with --list {key}, which only the owner's own typed words answer, so --via {request.via} is refused. Pass --via typed only when he typed the words in this session.`
                )
            end
        end
    end
    if owner_asked and not quote then
        return usage("Needs --quote TEXT with the owner's words for a question to the owner.")
    end
    local recorder, wrong = agent_name()
    if wrong then
        return wrong
    end
    local held = claims.read(card.id)
    local fence = held and held.fence

    -- Find the owner questions this answer leaves open, which keep the card held
    local settled: { [string]: boolean } = {}
    for _, comment in ipairs(answer_rows) do
        settled[comment.id] = true
    end
    local still_open: { string } = {}
    for _, comment in ipairs(answerable(comments, nil)) do
        local addressee = if comment.question then comment.question.addressee else nil
        if not settled[comment.id] and (addressee == nil or addressee == "") then
            still_open[#still_open + 1] = comment.id:sub(1, core.MIN_PREFIX)
        end
    end
    if request.file and #still_open > 0 then
        return failure(
            `Card {prefix} keeps {#still_open} other open owner {if #still_open == 1
                then "question"
                else "questions"}: {table.concat(still_open, ", ")}. The description waits for the last answer, so pass --unchanged REASON now and --file with the last one.`
        )
    end
    local answer: { choice: number?, other: string? } = if choice
        then { choice = tonumber(choice) }
        else { other = request.other }
    local receipts, message =
        backend:answer(card.id, answer, quote, fence, question_prefix, request.seen)
    if not receipts then
        return failure(message)
    end
    local how = if choice then `choice {choice}` else "other text"
    local lines = { `answered {prefix} with {how}` }
    if #answer_rows == 0 then
        local stays = `The card stays in {card.column}.`
        local move = `Move it with: dev board move {prefix} COLUMN`
        lines[1] = `{lines[1]}. {stays} {move}`
    end
    for _, receipt in ipairs(receipts) do
        local stored =
            `stored {receipt.id:sub(1, core.MIN_PREFIX)}: answered_by {receipt.answered_by or "unknown"}, answered_at {receipt.answered_at or "unknown"}`
        if receipt.recovered then
            stored ..= ", found by reading the question again after Pomb sent no reply"
        end
        lines[#lines + 1] = stored
    end

    -- Keep the card held while another owner question waits
    if #still_open > 0 then
        lines[#lines + 1] = `The card stays held on {#still_open} open owner {if #still_open
                == 1
            then "question"
            else "questions"}: {table.concat(still_open, ", ")}. Pomb takes no note on a held card, so post the reason after the last answer.`
        return { output = table.concat(lines, "\n") }
    end

    -- Record who answered and on what source, and label an answer the owner did not give
    local recorded = record_answers(backend, card, {
        request = request,
        by = recorder or "unknown",
        fence = fence,
        settled = settled,
    }, receipts, comments)
    if recorded then
        return recorded
    end
    if request.decided_by then
        local labelled = label_decided(backend, card, request, fence)
        if labelled then
            return labelled
        end
    end

    -- Sync the description the answer settles, or say it stands
    return sync_answer(backend, card, request, fence, lines)
end

---Escalate a card that waits on a planner to the lead.
---@param backend the board
---@param opts the parsed flags, which only carry the refused question flags
---@param args the parsed card and the reason
---@return result the output, or a message and the exit code
function M.escalate(backend: core.Backend, opts: command.Opts, args: command.Args): Result
    local refused_flags: { { flag: string, value: unknown } } = {
        { flag = "--question", value = opts.question },
        { flag = "--choice", value = opts.choice },
        { flag = "--recommend", value = opts.recommend },
        { flag = "--why", value = opts.why },
    }
    for _, one in ipairs(refused_flags) do
        if one.value ~= nil then
            return usage(
                `Escalate takes a card and the note text, not {one.flag}, so put a question for the owner through dev board ask.`
            )
        end
    end
    local why = table.concat(shape.words(args.text), " ")
    local card_word = shape.text(args.card)
    if not card_word or not why:find("%S") then
        return usage("Needs a card and the reason.")
    end
    local card, err = find_card(backend, card_word)
    if not card then
        return err or failure(nil)
    end
    local prefix = card.id:sub(1, core.MIN_PREFIX)
    if not index_of(card.labels, core.NEEDS_PLANNER) then
        return failure(`Card {prefix} is not {core.NEEDS_PLANNER}. There is nothing to escalate.`)
    end
    if card.column ~= stages_of(backend).blocked then
        return failure(
            `Card {prefix} is in {card.column}. A {core.NEEDS_PLANNER} card waits in Blocked, so move it there first.`
        )
    end
    if core.reserved(why) then
        return failure(common.RESERVED_NOTE)
    end
    local held = claims.read(card.id)
    local ok, message = backend:escalate(card.id, "lead", why, held and held.fence)
    if not ok then
        return failure(message)
    end
    return { output = `escalated {prefix} to {core.NEEDS_LEAD}` }
end

M.move_card = move_card
M.clean_up = clean_up
M.workspace_work = read_workspace

return M

--!strict
local board = require("@dev/board")
local cmd_board = require("@dev/cmd/board")
local config = require("@dev/config")
local guards = require("@dev/board/guards")
local land = require("@dev/board/land")
local scm = require("@dev/scm")
local text = require("@dev/text")
local command = require("@dev/command")

---The flags of `dev land`.
export type Flags = {
    ---the card to land, the workspace's own when nil
    card: string?,
    ---seconds to wait for the landing turn
    wait: number?,
    ---the reason to land past a failed change run
    ignore_change_run: string?,
}

---The workspace a land works on, as `scm.workspace` opens it.
type Landing = {
    ---the checkout's absolute path
    root: string,
    ---the checkout's directory name, which names the card
    name: (self: Landing) -> string,
    ---rebase the change onto trunk, with the problem when it could not
    rebase: (self: Landing) -> (boolean?, string?, { string }?),
    ---land the change, with the output and one line for each change dropped
    merge_into_trunk: (self: Landing) -> (boolean, string, { string }),
}

---The board's card lookup, which the analyzer cannot read from `board.find`.
type Finder = {
    ---find the card an id or a unique prefix of one names, with why none matched
    find_card: (self: Finder, word: string) -> (board.CardHandle?, string?),
}

---How `guards.agent_name` reads, which the analyzer cannot read from its returns.
type AgentName = (flag: string?) -> (string?, cmd_board.Result?)

local M = {}

local function read_flags(opts: { [string]: unknown }): Flags
    local card, wait, reason = opts.card, opts.wait, opts.ignore_change_run
    return {
        card = if type(card) == "string" then card else nil,
        wait = if type(wait) == "number" then wait else nil,
        ignore_change_run = if type(reason) == "string" then reason else nil,
    }
end

local function land_plain(ctx: command.Ctx, workspace: Landing, flags: Flags): number
    if flags.card or flags.wait or flags.ignore_change_run then
        command.usage_error(
            ctx,
            "The "
                .. "--card"
                .. ", "
                .. "--wait"
                .. " and "
                .. "--ignore-change-run"
                .. " flags need a project with a board."
        )
    end
    local _, problem = workspace:rebase()
    if problem then
        command.note(text.sentence(problem))
        return 1
    end
    local ok, output, dropped = workspace:merge_into_trunk()
    command.relay(output)
    for _, line in ipairs(dropped) do
        command.relay(line)
    end
    return ok and 0 or 1
end

---Land the change of the workspace dev runs in.
---
---In a project with a board the workspace's name is the card. The card's own proof refusal stops an
---unproven card, and the `board land` command lands the rest with its turn, note and move. A
---project with no board gets a rebase onto trunk and a land of the change. A `.dev/land.lua`
---replaces all of it.
---@param opts the flags
---@param ctx the command's context
---@return the exit code
function M.run(opts: { [string]: unknown }, ctx: command.Ctx): number
    -- Read the flags
    local flags = read_flags(opts)

    -- the generated declaration for the nonstrict scm module does not type its workspace
    local workspace = scm.workspace(ctx.root) :: Landing
    if config.get(ctx.root, "board.backend") == nil then
        return land_plain(ctx, workspace, flags)
    end
    local found: board.Board?, message: string? = board.find(workspace)
    if not found then
        command.note(text.sentence(message or ""))
        return 1
    end

    -- the generated declaration for the nonstrict board module does not type its finder
    local finder = found :: unknown
    local card, why = (finder :: Finder):find_card(
        flags.card or land.workspace_card(workspace:name())
    )
    if not card then
        local named = flags.card and ""
            or "Cannot land the workspace " .. workspace:name() .. " as a card. "
        command.note(named .. text.sentence(why or ""))
        return 1
    end

    -- the generated declaration for the nonstrict guards module does not type its agent_name
    local agent_name = guards.agent_name :: unknown
    local agent, bad = (agent_name :: AgentName)()
    if bad or not agent then
        command.note(bad and bad.message or "Needs DEV_AGENT, the name that lands the card.")
        return 1
    end
    local problem = card:land_problem(flags.ignore_change_run)
    if problem then
        command.note(
            "Card " .. card.card.id:sub(1, board.MIN_PREFIX) .. " cannot land. " .. problem
        )
        return 1
    end
    local landing = table.clone(ctx)
    landing.name = "board land"
    landing.argv = { card.card.id }
    if flags.wait then
        landing.argv[#landing.argv + 1] = "--wait"
        landing.argv[#landing.argv + 1] = tostring(flags.wait)
    end
    if flags.ignore_change_run then
        landing.argv[#landing.argv + 1] = "--ignore-change-run"
        landing.argv[#landing.argv + 1] = flags.ignore_change_run
    end
    return cmd_board.invoke("land", landing)
end

return M

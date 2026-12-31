--!strict
local command = require("@dev/command")
local config = require("@dev/config")
local os = require("@dev/os")
local scm = require("@dev/scm")
local text = require("@dev/text")
local vcs = require("@dev/vcs")

---The flags of `dev vcs land`.
export type Flags = {
    ---print what `jj land` would land and land nothing
    dry_run: boolean,
    ---undo the last `jj land`
    undo: boolean,
}

---The workspace a land works on, as `scm.workspace` opens it.
type Landing = {
    ---the checkout's absolute path
    root: string,
    ---rebase the change onto trunk, with the problem when it could not
    rebase: (self: Landing) -> (boolean?, string?, { string }?),
    ---land the change, with the output and one line for each change dropped
    merge_into_trunk: (self: Landing) -> (boolean, string, { string }),
}

local M = {}

local function read_flags(opts: command.Opts): Flags
    return {
        dry_run = opts.dry_run == true,
        undo = opts.undo == true,
    }
end

local function refusal(root: string, flags: Flags): string?
    local own = config.get(root, "board.land.command")
    if type(own) == "string" and own ~= "" then
        return `This repo lands cards with \`{own}\`, so \`dev vcs land\` refuses. Run \`{own}\` instead.`
    end
    if config.get(root, "board.backend") == nil then
        return nil
    end
    if os.getenv("DEV_BOARD_LAND") == "1" or flags.dry_run or flags.undo then
        return nil
    end
    return "This repo has a board, so land a card with `dev board land CARD`."
end

local function jj_land(ctx: command.Ctx, flags: Flags): number
    if vcs.backend(ctx.root) == vcs.GIT then
        command.usage_error(ctx, "The --dry-run and --undo flags need a jj repo.")
    end
    local word = if flags.undo then "--undo" else "--dry-run"
    local out, code =
        os.capture(vcs.with(vcs.base(ctx.root, vcs.JJ), "land", word), { stderr = "stdout" })
    command.relay(out)
    return code
end

local function land_plain(ctx: command.Ctx, workspace: Landing): number
    if vcs.backend(ctx.root) == vcs.GIT then
        local _, problem = workspace:rebase()
        if problem then
            command.note(text.sentence(problem))
            return 1
        end
    end
    local ok, output, dropped = workspace:merge_into_trunk()
    command.relay(output)
    for _, line in ipairs(dropped) do
        command.relay(line)
    end
    return ok and 0 or 1
end

---Land the change of the workspace dev runs in, in a repo with no board.
---
---A repo with a board lands a card with `dev board land`, so this refuses there unless
---`DEV_BOARD_LAND=1` is set or the call is `--dry-run` or `--undo`. A repo that sets
---`board.land.command` refuses with no exception. A `.dev/commands/vcs/land.luau` replaces all of
---it.
---@param opts the flags
---@param ctx the command's context
---@return the exit code
function M.run(opts: command.Opts, ctx: command.Ctx): number
    -- Read the flags and refuse what the board owns
    local flags = read_flags(opts)
    local refused = refusal(ctx.root, flags)
    if refused then
        command.note(refused)
        return 1
    end

    -- Pass a dry run or an undo to jj
    if flags.dry_run or flags.undo then
        return jj_land(ctx, flags)
    end

    -- the generated declaration for the nonstrict scm module does not type its workspace
    return land_plain(ctx, scm.workspace(ctx.root) :: Landing)
end

return M

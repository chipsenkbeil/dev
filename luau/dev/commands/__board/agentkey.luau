--!strict
local command = require("@dev/command")
local config = require("@dev/config")
local core = require("@dev/board/core")
local open = require("@dev/board/open")
local os = require("@dev/os")
local pomb = require("@dev/board/pomb")
local review = require("@dev/board/review")
local tokenfile = require("@dev/board/tokenfile")

local KEY_PREFIX = "agent-key"
local HANDLE_BYTES = 16
local VERIFIER = "verifier"
local NO_KEYS = "A local board issues no agent keys."

---The role each kind is issued as, and the kinds in the order they are listed
local ROLES: { [string]: string } = { [VERIFIER] = pomb.REVIEW_ROLES.VERIFIER }
local KINDS: { string } = {}
for _, kind in ipairs(review.OF_KINDS) do
    ROLES[kind] = pomb.REVIEW_ROLES.REVIEWER
    KINDS[#KINDS + 1] = kind
end
KINDS[#KINDS + 1] = VERIFIER

---Name the child token of an agent.
---@param kind the kind of agent
---@param agent the agent's id
---@return the name Pomb holds the child under
local function child_name(kind: string, agent: string): string
    return `{KEY_PREFIX}/{kind}/{agent}`
end

---Refuse a kind that has no role, before any request.
---@param ctx the command context
---@param kind the kind of agent
---@return the role the kind is issued as
local function role_of(ctx: command.Ctx, kind: string): string
    local role = ROLES[kind]
    if not role then
        return command.usage_error(
            ctx,
            `The kind {kind} is no agent kind. The kinds are {table.concat(KINDS, ", ")}.`
        )
    end
    return role
end

---Open the board with the lead's token, which the hook that dispatches an agent holds.
---@param ctx the command context
---@return the board
local function open_lead(ctx: command.Ctx): core.Backend
    local found = open.settings(ctx)
    if found.backend ~= core.Backend.POMB then
        return command.die(NO_KEYS)
    end
    if config.user("board.pomb." .. open.LEAD_TOKEN_KEY) == nil then
        return command.die(
            "The `lead_token` setting of `[board.pomb]` is not set in `~/.config/dev/config.toml`."
        )
    end
    local backend, message = open.open(found, { token_key = open.LEAD_TOKEN_KEY })
    if not backend then
        return command.die(message or "")
    end
    return backend
end

---Draw a handle from the system's random bytes.
---@return the handle, as hex
local function new_handle(): string
    local bytes = assert(os.random_bytes(HANDLE_BYTES))
    return (
        bytes:gsub(".", function(char: string): string
            return string.format("%02x", char:byte())
        end)
    )
end

---Say what became of a key whose index file could not be written.
---@param backend the board, opened with the lead's token
---@param name the name Pomb holds the child under
---@param handle the handle of the key's file
---@return what became of the file and the child
local function undo(backend: core.Backend, name: string, handle: string): string
    local gone = tokenfile.remove(handle)
    local drop = backend.revoke
    local undone, why
    if drop then
        undone, why = drop(backend, name)
    end
    local child = if undone then "The key was revoked." else `The key stays issued. {why or ""}`
    return if gone then child else `{child} Its token file stays.`
end

---Issue an agent key and print the handle of its file.
---@param ctx the command context
---@param kind the kind of agent
---@param agent the agent's id
---@return code the exit code
local function mint(ctx: command.Ctx, kind: string, agent: string): number
    -- Refuse an unknown kind before any request
    local role = role_of(ctx, kind)

    -- Issue the child and keep its token in the file of a random handle
    local backend = open_lead(ctx)
    local issue = backend.mint
    if not issue then
        return command.die(NO_KEYS)
    end
    local name = child_name(kind, agent)
    local handle = new_handle()
    local issued, message = issue(backend, role, name, { file = handle })
    if not issued then
        return command.die(message or "")
    end

    -- Index the handle by the agent, so the revoke finds the file without the handle
    local ok, why, reason, detail = tokenfile.write(name, handle, issued.expires)
    if not ok then
        local kept = core.file_refusal(reason, why, detail)
        return command.die(`{kept} {undo(backend, name, handle)}`)
    end
    command.say(handle)
    return 0
end

---Delete the key of an agent from Pomb and its files.
---@param ctx the command context
---@param kind the kind of agent
---@param agent the agent's id
---@return code the exit code
local function revoke(ctx: command.Ctx, kind: string, agent: string): number
    -- Refuse an unknown kind before any request
    role_of(ctx, kind)

    -- Delete the child on Pomb, which keeps both files when Pomb refuses
    local backend = open_lead(ctx)
    local drop = backend.revoke
    if not drop then
        return command.die(NO_KEYS)
    end
    local name = child_name(kind, agent)
    local indexed = tokenfile.read(name)
    local done, message = drop(backend, name)
    if not done then
        return command.die(message or "")
    end

    -- Delete the file the index names
    if indexed and not tokenfile.remove(indexed.token) then
        return command.die("The child is revoked, but its token file could not be deleted.")
    end
    return 0
end

return command({
    summary = "Issue or revoke the Pomb key of one reviewer or verifier agent",
    hidden = true,
    remote = false,
    args = {
        { name = "subcommand", required = true },
        { name = "kind", required = true },
        { name = "agent", required = true },
    },
    run = function(_: command.Opts, args: command.Args, ctx: command.Ctx)
        local kind, agent = tostring(args.kind), tostring(args.agent)
        if args.subcommand == "mint" then
            return mint(ctx, kind, agent)
        elseif args.subcommand == "revoke" then
            return revoke(ctx, kind, agent)
        end
        return command.usage_error(ctx, "The subcommands are mint and revoke.")
    end,
})

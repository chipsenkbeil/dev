--!strict
local core = require("@dev/board/core")
local setup = require("@dev/board/setup")
local config = require("@dev/config")
local command = require("@dev/command")
local cmd_config = require("@dev/cmd/config")
local os = require("@dev/os")
local fs = require("@dev/fs")
local guards = require("@dev/board/guards")
local localboard = require("@dev/board/localboard")
local pomb = require("@dev/board/pomb")
local store = require("@dev/board/store")

local NO_BOARD = "This project has no board."
local LOCAL_NAME_PATTERN = "^[%w][%w._-]*$"
local PATH_PATTERN = "^[%w._][%w._/-]*$"

---How a project's board is configured and opened.
local M = {}

M.LEAD_TOKEN_KEY = "lead_token"
M.REVIEWER_TOKEN_KEY = "reviewer_token"
M.VERIFIER_TOKEN_KEY = "verifier_token"

---The sentence for each reason `pomb.new` refuses with
M.POMB_REFUSALS = {
    [pomb.Reason.BAD_URL] = "The `url` setting of `[board.pomb]` must be an http or "
        .. "https address in ~/.config/dev/config.toml. Run `dev config` to set it.",
}

export type Settings = {
    ---`pomb` or `local`
    backend: string,
    ---the board's name
    name: string,
    ---the file of a local board, in the state directory when nil
    path: string?,
    ---the project's root, which a tracked path is under
    root: string?,
    ---the `[board.columns]` map, keyed by stage
    columns: { [string]: string }?,
}

export type OpenOpts = {
    ---the `[board.pomb]` key that names the token, `token` when nil
    token_key: string?,
    ---true to send that key's token whatever the agent's name, and never an issued or filed one
    named: boolean?,
}

---The standing `[board.pomb]` token key a name sends in place of its own token.
---@param token_key the token key the caller asked for
---@param agent the agent name
---@return the standing key, nil when the name sends none
local function standing_key(token_key: string, agent: string): string?
    if token_key == M.LEAD_TOKEN_KEY then
        return nil
    end
    if guards.is_verifier(agent) then
        return M.VERIFIER_TOKEN_KEY
    end
    if guards.is_reviewer(agent) then
        return M.REVIEWER_TOKEN_KEY
    end
    return nil
end

local function new_local(opts: { name: string, path: string, private: boolean? }): core.Backend
    -- The local Backend takes its own class as self, which the analyzer cannot match to core's
    return localboard.new(opts) :: core.Backend
end

local function open_backend(
    settings: Settings,
    token_key: string,
    named: boolean?
): (core.Backend?, string?)
    if settings.backend == core.Backend.LOCAL then
        if settings.path then
            return new_local({ name = settings.name, path = settings.path }), nil
        end
        if not settings.name:find(LOCAL_NAME_PATTERN) or #settings.name > setup.NAME_CHARS then
            return nil,
                "A local board's name must be letters, digits, dots, dashes and underscores to name its file. Otherwise set the `path` setting of `[board]`."
        end
        return new_local({
            name = settings.name,
            path = store.dir() .. "/" .. settings.name .. ".json",
            private = true,
        }),
            nil
    end
    local key = standing_key(token_key, os.getenv("DEV_AGENT") or "")
    if named and token_key ~= M.LEAD_TOKEN_KEY then
        key = token_key
    end
    local standing = key ~= nil and config.user("board.pomb." .. key) ~= nil
    local url = config.user("board.pomb.url")
    if url == nil then
        url = cmd_config.prompt("board.pomb.url")
    end
    if type(url) ~= "string" then
        return nil, M.POMB_REFUSALS[pomb.Reason.BAD_URL]
    end
    local token = config.user("board.pomb." .. (if standing and key then key else token_key))
    local backend, reason = pomb.new({
        url = url,
        token = if type(token) == "string" then token else nil,
        name = settings.name,
        lead = token_key == M.LEAD_TOKEN_KEY,
        standing = standing,
        setting = if standing then key else token_key,
    })
    if not backend then
        return nil, M.POMB_REFUSALS[reason or pomb.Reason.BAD_URL]
    end

    -- The pomb Backend takes its own class as self, which the analyzer cannot match to core.Backend
    return backend :: core.Backend, nil
end

---Build the backend a project's board uses.
---@param settings the board's backend and name
---@param opts the token key to read, token when nil
---@return the backend
---@return why there is none
function M.open(settings: Settings, opts: OpenOpts?): (core.Backend?, string?)
    local TOKEN_KEY = "token"
    local token_key = opts and opts.token_key or TOKEN_KEY
    local backend, message = open_backend(settings, token_key, opts and opts.named)
    if backend then
        core.retarget(backend, settings.columns, settings.root)
    end
    return backend, message
end

---Read the column names a project's `[board.columns]` sets.
---@param root the project root
---@return the configured name of each stage
function M.column_map(root: string): { [string]: string }
    local columns: { [string]: string } = {}
    for _, stage in ipairs(core.STAGES) do
        local name = config.get(root, "board.columns." .. stage)
        if type(name) == "string" then
            columns[stage] = name
        end
    end
    local done = config.get(root, "board.columns.done")
    if type(done) == "string" then
        columns.done = done
    end
    return columns
end

---Read the board a project configures, and stop the command when the setting is wrong.
---@param ctx the command's context
---@return the board's backend and name
function M.settings(ctx: { root: string }): Settings
    local backend = config.get(ctx.root, "board.backend")
    if backend == nil then
        return command.die(NO_BOARD)
    end
    if
        type(backend) ~= "string"
        or (backend ~= core.Backend.POMB and backend ~= core.Backend.LOCAL)
    then
        return command.die(
            'The `backend` setting of `[board]` must be "pomb" or "local" in `.dev/config.toml`.'
        )
    end
    local name = config.get(ctx.root, "board.name")
    if name == nil then
        name = fs.basename(ctx.root)
    end
    if type(name) ~= "string" or name == "" then
        return command.die(
            "The `name` setting of `[board]` must be a non-empty string in `.dev/config.toml`."
        )
    end
    local setting = config.get(ctx.root, "board.path")
    local path: string? = nil
    if setting ~= nil then
        if backend ~= core.Backend.LOCAL then
            return command.die(
                'The `path` setting of `[board]` only applies to `backend = "local"`.'
            )
        end
        if
            type(setting) ~= "string"
            or not setting:find(PATH_PATTERN)
            or setting:find("..", 1, true)
            or setting:find("//", 1, true)
        then
            return command.die(
                "The `path` setting of `[board]` must be a relative path inside the project, such as `.dev/board.json`."
            )
        end
        path = ctx.root .. "/" .. setting
    end
    local columns = M.column_map(ctx.root)
    local collision = core.column_collision(columns)
    if collision then
        return command.die(collision)
    end
    return {
        backend = backend,
        name = name,
        path = path,
        root = ctx.root,
        columns = columns,
    }
end

---Build the backend of the board a project root configures.
---@param root the project root
---@return the board's backend
---@return why there is none
function M.backend_at(root: string): (core.Backend?, string?)
    if config.get(root, "board.backend") == nil then
        return nil, "The project at " .. root .. " has no `[board]` section."
    end
    return M.open(M.settings({ root = root }))
end

---List the cards of a project's board that sit in a done column.
---@param root absolute path of the project root
---@return the short ids of the done cards, nil when unread
---@return why the board was not read
function M.finished(root: string): ({ [string]: boolean }?, string?)
    if config.get(root, "board.backend") == nil then
        return nil, NO_BOARD
    end
    local backend, message = M.open(M.settings({ root = root }))
    if not backend then
        return nil, message
    end
    local cards, why = backend:cards()
    if not cards then
        return nil, why
    end
    local finished: { [string]: boolean } = {}
    for _, card in ipairs(cards) do
        if card.done then
            finished[card.id:sub(1, core.MIN_PREFIX)] = true
        end
    end
    return finished, nil
end

return M

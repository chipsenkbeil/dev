--!strict
local forge = require("@dev/forge")
local json = require("@dev/json")
local vcs = require("@dev/vcs")
local command = require("@dev/command")

---A change as `gerrit query --format=JSON` prints it.
export type Change = {
    ---the change's status, such as `NEW` or `MERGED`
    status: string,
    ---the change's current patch set
    currentPatchSet: {
        ---the patch set's commit
        revision: string?,
    },
}

local M = {}

---Parse `ssh://[user@]host[:port]/project` into the ssh arguments and the project.
---@param url the gerrit remote's URL
---@return the ssh port, 22 when the URL has none
---@return the host, with its user
---@return the project name
function M.parse_url(url: string): (string?, string?, string?)
    local authority, project = url:match("^ssh://([^/]+)/(.*)$")
    if not authority or not project then
        return nil, nil, nil
    end
    local host, port = authority:match("^(.-):(%d+)$")
    host = host or authority
    project = project:gsub("%.git$", "")
    if host == "" or not project:match("^[%w._/-]+$") then
        return nil, nil, nil
    end
    return port or "22", host, project
end

local function quote_message(reason: string): string
    local escaped = reason:gsub("'", [['\'']])
    return "'" .. escaped .. "'"
end

local function ssh(
    ctx: command.Ctx,
    port: string,
    host: string,
    args: { string }
): (string, number?, string)
    local argv = { "ssh", "-o", "BatchMode=yes", "-p", port, host, "gerrit" }
    for _, arg in ipairs(args) do
        argv[#argv + 1] = arg
    end
    command.show(ctx, argv)
    return vcs.read(argv, { cwd = ctx.root })
end

local function as_change(decoded: unknown): Change?
    -- Refuse a row that is not a table
    if type(decoded) ~= "table" then
        return nil
    end

    -- type() proved a table, and a lookup in any table is safe
    local row = decoded :: { [string]: unknown }
    local status, patch = row.status, row.currentPatchSet
    if type(status) ~= "string" or type(patch) ~= "table" then
        return nil
    end

    -- type() proved a table, and a lookup in any table is safe
    local revision = (patch :: { [string]: unknown }).revision
    return {
        status = status,
        currentPatchSet = { revision = if type(revision) == "string" then revision else nil },
    }
end

local function find_change(out: string): Change?
    local first: Change? = nil
    for line in out:gmatch("[^\n]+") do
        local decoded: unknown = json.decode(line)
        local row = as_change(decoded)
        if row then
            if row.status == "NEW" then
                return row
            end
            first = first or row
        end
    end
    return first
end

---Abandon an open change on the project's gerrit.
---
---It queries the change for its current revision, refuses one that is missing or not NEW, then
---sends `gerrit review --abandon`, with `--reason TEXT` as the message.
---@param change the change number or Change-Id
---@param reason the message to abandon with
---@param ctx the command's context
---@return 0 when the change was abandoned, 1 otherwise
function M.run(change: string, reason: string?, ctx: command.Ctx): number
    if not change:match("^[%w]+$") then
        command.usage_error(ctx, change .. " is not a change number or Change-Id.")
    end
    local backend, err = vcs.require(ctx.root)
    if not backend then
        return command.die(command.vcs_sentence(err or "", ctx.root))
    end
    local found, ferr = forge.resolve(ctx.root)
    if not found then
        return command.die(command.vcs_sentence(ferr or "", ctx.root))
    end
    if found.kind ~= forge.Kind.GERRIT then
        return command.die(
            "The forge is " .. found.kind .. ", and only a gerrit change can be abandoned."
        )
    end
    local url = vcs.config(ctx.root, backend, "remote." .. found.remote .. ".url")
    local port, host, project = M.parse_url(url)
    if not port or not host or not project then
        return command.die(
            "The remote "
                .. found.remote
                .. " has the URL "
                .. url
                .. ", which is not ssh://host[:port]/project."
        )
    end
    local out, code, errtext = ssh(ctx, port, host, {
        "query",
        "--format=JSON",
        "--current-patch-set",
        "project:" .. project,
        "change:" .. change,
    })
    if code ~= 0 then
        command.die(`The query of change {change} failed.\n{errtext}{out}`)
    end
    local row = find_change(out)
    if not row then
        return command.die("Gerrit has no change " .. change .. " in project " .. project .. ".")
    end
    if row.status ~= "NEW" then
        command.die(
            "Change " .. change .. " is " .. row.status .. ", not NEW. Nothing was abandoned."
        )
    end
    local review = { "review", "--abandon" }
    if reason then
        review[#review + 1] = "--message"
        review[#review + 1] = quote_message(reason)
    end
    local revision = row.currentPatchSet.revision
    if revision then
        review[#review + 1] = revision
    end
    out, code, errtext = ssh(ctx, port, host, review)
    if code ~= 0 then
        command.die(`The abandon of change {change} failed.\n{errtext}{out}`)
    end
    command.say("Abandoned change " .. change .. ".")
    return 0
end

return M

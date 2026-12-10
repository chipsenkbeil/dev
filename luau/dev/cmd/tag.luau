--!strict
local os = require("@dev/os")
local command = require("@dev/command")
local push = require("@dev/cmd/push")
local text = require("@dev/text")
local vcs = require("@dev/vcs")

---Tag name prefixes that mark a release
local RELEASE_PREFIXES = { "v", "batch-" }

local M = {}

type Holder = {
    ---the remote that holds the tag
    remote: string,
    ---the commit the tag points at
    sha: string,
}

local function release_prefix(name: string): string?
    for _, prefix in ipairs(RELEASE_PREFIXES) do
        if name:sub(1, #prefix) == prefix then
            return prefix
        end
    end
    return nil
end

local function holders(store: push.Store, name: string): ({ Holder }, { string })
    local ref = `refs/tags/{name}`
    local held: { Holder }, lacking: { string } = {}, {}
    for _, remote in ipairs(store.remotes) do
        local out, code, err = vcs.read(vcs.with(store.git, "ls-remote", remote, ref, ref .. "^{}"))
        if code ~= 0 then
            local detail = if err ~= "" then err else out
            command.die(`The tags of {remote} cannot be read. No tag was deleted.\n{detail}`)
        end
        local sha = push.peeled(out, ref)
        if sha then
            held[#held + 1] = { remote = remote, sha = sha }
        else
            lacking[#lacking + 1] = remote
        end
    end
    return held, lacking
end

---Delete a tag on every remote that holds it, after printing the commit it points at.
---
---It refuses a tag that starts with `v` or `batch-`, and a tag no remote holds, and deletes
---nothing then. It never touches the local tag.
---@param name the tag to delete
---@param ctx the command's context
---@return 0, or 1 when a delete fails
function M.rm(name: string, ctx: command.Ctx): number
    local prefix = release_prefix(name)
    if prefix then
        command.die(
            `Tag {name} matches the release pattern {prefix}*. Dev never deletes a release tag.`
        )
    end
    local store, why = push.store(ctx.root)
    if not store then
        return command.die(why or "")
    end
    local held, lacking = holders(store, name)
    if #held == 0 then
        local checked = table.concat(store.remotes, " ")
        command.die(`No remote holds tag {name} (checked {checked}). Nothing was deleted.`)
    end
    for _, remote in ipairs(lacking) do
        command.say(`Tag {name} is not on {remote}.`)
    end
    local status = 0
    for _, found in ipairs(held) do
        command.say(`Tag {name} on {found.remote} points at {found.sha}.`)
        local argv = vcs.git_push(found.remote, { `:refs/tags/{name}` }, { git_dir = store.dir })
        command.show(ctx, argv)
        local out, code = os.capture(argv, { cwd = ctx.root, stderr = "stdout" })
        if code == 0 then
            command.say(`Deleted tag {name} from {found.remote}.`)
        else
            command.say(`The delete of tag {name} from {found.remote} failed.`)
            status = 1
        end
        out = text.trim(out)
        if out ~= "" then
            os.stdout:write("    ", (out:gsub("\n", "\n    ")), "\n")
        end
    end
    return status
end

return M

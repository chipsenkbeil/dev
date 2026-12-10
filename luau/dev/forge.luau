--!strict
local os = require("@dev/os")
local text = require("@dev/text")
local vcs = require("@dev/vcs")

export type Kind = "gerrit" | "github" | "plain"
type KindSet = {
    ---a Gerrit server
    GERRIT: Kind,
    ---a GitHub host
    GITHUB: Kind,
    ---a remote with no review forge
    PLAIN: Kind,
}
local Kind: KindSet = { GERRIT = "gerrit", GITHUB = "github", PLAIN = "plain" }

export type Forge = {
    ---the forge
    kind: Kind,
    ---the remote of record
    remote: string,
    ---where the choice came from
    why: string,
    ---every remote the project has
    remotes: { string },
}

local M = { Kind = Kind }

local KINDS: { [string]: Kind } = { gerrit = Kind.GERRIT, github = Kind.GITHUB, plain = Kind.PLAIN }

---Find the forge and the remote of record.
---
---The kind is the first of the `JJ_FORGE` environment variable, `git config forge.kind`
---and detection. The remote is `git config forge.remote`, else `gerrit` for a gerrit
---forge, else `origin`, and it must be a remote of the project.
---@param root absolute path of the project root
---@return nil on failure
---@return a `vcs.Reason`, or why there is no forge, nil when the forge resolved
---@return the project's remotes, when they were read before the failure, nil when they were not
function M.resolve(root: string): (Forge?, string?, { string }?)
    local backend, err = vcs.require(root)
    if not backend then
        return nil, err, nil
    end
    local remotes = vcs.remotes(root, backend)
    local kind = os.getenv("JJ_FORGE") or ""
    local why = ""
    if kind ~= "" then
        why = "JJ_FORGE=" .. kind
    else
        kind = vcs.config(root, backend, "forge.kind")
        if kind ~= "" then
            why = "git config forge.kind=" .. kind
        end
    end
    if kind == "" then
        if text.contains(remotes, "gerrit") then
            kind, why = Kind.GERRIT, "detected: the project has a gerrit remote"
        elseif vcs.config(root, backend, "remote.origin.url"):find("github.com", 1, true) then
            kind, why = Kind.GITHUB, "detected: origin is on github.com"
        else
            kind = Kind.PLAIN
            why = "detected: no gerrit remote and origin is not on github.com"
        end
    end
    local resolved = KINDS[kind]
    if not resolved then
        return nil,
            "forge must be gerrit, github or plain (got: " .. kind .. ", from " .. why .. ")",
            remotes
    end
    local remote = vcs.config(root, backend, "forge.remote")
    if remote ~= "" then
        why = why .. "; remote from git config forge.remote"
    elseif resolved == Kind.GERRIT then
        remote = "gerrit"
    else
        remote = "origin"
    end
    if not text.contains(remotes, remote) then
        return nil,
            "the remote of record " .. remote .. " is not a remote of this project (" .. why .. ")",
            remotes
    end
    return { kind = resolved, remote = remote, why = why, remotes = remotes }, nil, nil
end

return M

--!strict
local os = require("@dev/os")
local fs = require("@dev/fs")

export type Backend = "jj" | "git"

type BaseOpts = {
    ---add `--color never` for jj
    quiet: boolean?,
}

type ReadOpts = {
    ---the folder to run in
    cwd: string?,
    ---variables to set over dev's own
    env: { [string]: string | number }?,
}

type GitPushOpts = {
    ---the git folder to push from, the working folder's when unset
    git_dir: string?,
}

export type Reason = "no_checkout" | "no_jj"

type ReasonSet = {
    ---the folder holds no checkout
    NO_CHECKOUT: Reason,
    ---the checkout has no jj
    NO_JJ: Reason,
}

---The reasons a project has no usable backend
local Reason: ReasonSet = { NO_CHECKOUT = "no_checkout", NO_JJ = "no_jj" }

local LABEL: { [Backend]: string } = { jj = "jj", git = "Git" }

local JJ: "jj" = "jj"
local GIT: "git" = "git"

local M = {
    JJ = JJ,
    GIT = GIT,
    LABEL = LABEL,
    Reason = Reason,
    ---the name of the workspace `jj git init` makes
    DEFAULT_WORKSPACE = "default",
}

local IGNORE_WORKING_COPY = "--ignore-working-copy"

local function lines_of(text: string): { string }
    local out = {}
    for line in text:gmatch("[^\n]+") do
        out[#out + 1] = line
    end
    return out
end

---Run a jj or git read and return its standard output alone.
---
---A line on standard error, such as a jj config warning, never reaches the caller's parse. When the
---command fails, `err` holds what it printed on standard error for the refusal.
---When standard error cannot be captured the read fails with a nil code, so a caller never takes a
---missed warning for a clean read.
---@param argv the command and its arguments
---@param opts the folder and environment
---@return out standard output
---@return code the exit status
---@return err standard error
function M.read(argv: { string }, opts: ReadOpts?): (string, number?, string)
    local errfile = fs.mktemp({ prefix = "vcs-stderr" })
    if not errfile then
        return "", nil, "standard error could not be captured"
    end
    local out, code =
        os.capture(argv, { cwd = opts and opts.cwd, env = opts and opts.env, stderr = errfile })
    local err = fs.read(errfile) or ""
    fs.remove(errfile)
    return out, code, err
end

---Name the first non-blank line of `text`, or of `fallback` when `text` has none.
---@param text the text to read, such as the standard error of a failed read
---@param fallback the text to read when `text` has no line, such as its standard output
---@return line nil when neither has a line
function M.first_line(text: string, fallback: string?): string?
    for _, source in ipairs({ text, fallback or "" }) do
        for line in source:gmatch("[^\n]+") do
            if line:find("%S") then
                return line
            end
        end
    end
    return nil
end

---Pick the backend a project uses.
---
---A project with `.jj` uses jj when jj is installed or `.git` is missing. Otherwise a project with
---`.git` uses git.
---@param root absolute path of the project root
---@return backend nil when the project has neither
---@return err `Reason.NO_CHECKOUT` when there is no backend
function M.backend(root: string): (Backend?, Reason?)
    local git = fs.exists(root .. "/.git")
    if fs.is_dir(root .. "/.jj") and (os.which("jj") or not git) then
        return M.JJ, nil
    end
    if git then
        return M.GIT, nil
    end
    return nil, Reason.NO_CHECKOUT
end

---Pick the backend and check its tool is installed.
---@param root absolute path of the project root
---@return nil on failure
---@return a reason when no usable backend exists
function M.require(root: string): (Backend?, Reason?)
    local backend, err = M.backend(root)
    if backend == M.JJ and not os.which("jj") then
        return nil, Reason.NO_JJ
    end
    return backend, err
end

---Add words to the end of a command.
---@param base the command so far
---@param ... the words to add
---@return a new command
function M.with(base: { string }, ...: string): { string }
    local argv = { table.unpack(base) }
    for _, word in ipairs({ ... }) do
        argv[#argv + 1] = word
    end
    return argv
end

---Build a plain `git push` of refspecs to a remote.
---@param remote the remote to push to
---@param refspecs the refspecs to send
---@param opts where to push from
---@return the command line
function M.git_push(remote: string, refspecs: { string }, opts: GitPushOpts?): { string }
    local argv = { "git" }
    if opts and opts.git_dir then
        argv = M.with(argv, "--git-dir", opts.git_dir)
    end
    argv = M.with(argv, "push", "--", remote)
    for _, refspec in ipairs(refspecs) do
        argv[#argv + 1] = refspec
    end
    return argv
end

---The argv prefix that runs jj or git on a project.
---@param root absolute path of the project root
---@param backend the project's backend
---@param opts how to run it
---@return the command words before the subcommand
function M.base(root: string, backend: Backend, opts: BaseOpts?): { string }
    if backend == M.JJ then
        if opts and opts.quiet then
            return { "jj", "--no-pager", "--color", "never", "-R", root }
        end
        return { "jj", "--no-pager", "-R", root }
    end
    return { "git", "-C", root }
end

---List the project's remotes by name.
---@param root absolute path of the project root
---@param backend the project's backend
---@return the remotes, empty when the listing fails
function M.remotes(root: string, backend: Backend): { string }
    local base = M.base(root, backend, { quiet = true })
    local argv = backend == M.JJ and M.with(base, IGNORE_WORKING_COPY, "git", "remote", "list")
        or M.with(base, "remote")
    local out, code = os.capture(argv)
    if code ~= 0 then
        return {}
    end
    local names: { string } = {}
    for _, line in ipairs(lines_of(out)) do
        local name = line:match("^%S+")
        if name then
            names[#names + 1] = name
        end
    end
    return names
end

---List the project's branches or bookmarks by name.
---@param root absolute path of the project root
---@param backend the project's backend
---@return the branches, empty when the listing fails
function M.branches(root: string, backend: Backend): { string }
    local base = M.base(root, backend, { quiet = true })
    local argv: { string }
    if backend == M.JJ then
        argv = M.with(base, "bookmark", "list", "-T", 'name ++ "\\n"')
    else
        argv = M.with(base, "for-each-ref", "--format=%(refname:short)", "refs/heads")
    end
    local out, code = os.capture(argv)
    if code ~= 0 then
        return {}
    end
    return lines_of(out)
end

---Delete the branch or bookmark `name`, when the project lists it.
---@param root absolute path of the project root
---@param backend the project's backend
---@param name the branch or bookmark
---@return true when deleted, false when no branch has the name, nil when the delete failed
---@return what the tool printed when the delete failed
function M.delete_branch(root: string, backend: Backend, name: string): (boolean?, string?)
    local listed = false
    for _, branch in ipairs(M.branches(root, backend)) do
        listed = listed or branch == name
    end
    if not listed then
        return false, nil
    end
    local base = M.base(root, backend, { quiet = true })
    local argv: { string }
    if backend == M.JJ then
        argv = M.with(base, "bookmark", "delete", name)
    else
        argv = M.with(base, "branch", "-D", name)
    end
    local out, code = os.capture(argv, { stderr = "stdout" })
    if code ~= 0 then
        return nil, (out:gsub("\n$", ""))
    end
    return true, nil
end

---List the project's tracked files.
---@param root absolute path of the project root
---@param backend the project's backend
---@return the paths, each ended by NUL, nil on failure
---@return why the listing failed
function M.files(root: string, backend: Backend): (string?, string?)
    local argv = { "git", "ls-files", "-z" }
    if backend == M.JJ then
        argv = { "jj", "file", "list", "-T", [[path.display() ++ "\0"]] }
    end
    local out, code = os.capture(argv, { cwd = root })
    if code ~= 0 then
        return nil, "Cannot list the tracked files with " .. backend .. "."
    end
    return out, nil
end

---The working-copy change of a project, read once.
export type Change = {
    ---the paths the change touches, relative to the root, in the order the diff lists them
    files: { string },
    ---the change as a git-format patch, empty for a change that touches nothing
    diff: string,
}

---Read the working-copy change: `@` in jj and `HEAD` in git.
---
---One read gives the patch, and the touched files come from its headers. A deleted file is listed
---with the files it touches.
---@param root absolute path of the project root
---@return the change, nil when the project has no history to read
---@return why nothing was read
function M.change(root: string): (Change?, string?)
    -- Pick the backend, which a project with no checkout or no jj cannot give
    local backend, reason = M.require(root)
    if backend == nil then
        return nil,
            if reason == Reason.NO_JJ then "jj is not installed" else "the project has no history"
    end

    -- Read the patch of the working-copy change in one call
    local base = M.base(root, backend, { quiet = true })
    local argv = M.with(base, "diff", "-r", "@", "--git")
    if backend == M.GIT then
        argv = M.with(
            base,
            "-c",
            "core.quotepath=false",
            "show",
            "--format=",
            "--no-color",
            "--no-ext-diff",
            "--no-renames",
            "-m",
            "--first-parent",
            "HEAD"
        )
    end
    local diff, code, err = M.read(argv)
    if code ~= 0 then
        return nil, M.first_line(err, diff) or `{backend} exited with {code or "no status"}`
    end

    -- Take each touched path from the headers of the patch
    local files: { string } = {}
    for line in diff:gmatch("[^\n]+") do
        local path = line:match("^diff %-%-git a/.- b/(.+)$")
        if path then
            files[#files + 1] = path
        end
    end
    return { files = files, diff = diff }, nil
end

---Pick `master` or `main`, whichever the list holds.
---@param names branch names
---@return the trunk's name, nil when the list holds neither
function M.trunk(names: { string }): string?
    for _, want in ipairs({ "master", "main" }) do
        for _, name in ipairs(names) do
            if name == want then
                return want
            end
        end
    end
    return nil
end

---Name the trunk branch of a git remote, as `remote/branch`.
---@param root absolute path of the project root
---@param remote the remote of record
---@return the remote-tracking ref of its master or main branch, nil when the remote has none
---@return why the remote has none
function M.remote_trunk(root: string, remote: string): (string?, string?)
    local prefix = remote .. "/"
    local argv = M.with(
        M.base(root, M.GIT, { quiet = true }),
        "for-each-ref",
        "--format=%(refname:short)",
        "refs/remotes/" .. remote
    )
    local out, code = os.capture(argv, { stderr = "null" })
    local names: { string } = {}
    for line in (code == 0 and out or ""):gmatch("[^\n]+") do
        if line:sub(1, #prefix) == prefix then
            names[#names + 1] = line:sub(#prefix + 1)
        end
    end
    local trunk = M.trunk(names)
    if trunk == nil then
        return nil, string.format("%s has no master or main branch", remote)
    end
    return prefix .. trunk, nil
end

---Read a git config value from the repository's own store.
---
---For a jj project that is the git store under `.jj`.
---@param root absolute path of the project root
---@param backend the project's backend
---@param key the config key
---@return the value, empty when unset
function M.config(root: string, backend: Backend, key: string): string
    local argv: { string }
    if backend == M.JJ then
        local dir = os.capture(M.with(M.base(root, backend), IGNORE_WORKING_COPY, "git", "root"))
        argv = { "git", "--git-dir=" .. dir:gsub("\n$", ""), "config", "--get", key }
    else
        argv = { "git", "-C", root, "config", "--get", key }
    end
    local out, code = os.capture(argv, { stderr = "null" })
    if code ~= 0 then
        return ""
    end
    return (out:gsub("\n$", ""))
end

---Find the main folder of a project, whichever workspace or worktree root is in.
---@param root absolute path of a workspace or worktree of the project
---@param backend the project's backend
---@return the absolute path of the main folder, root itself when it cannot be told
function M.main_root(root: string, backend: Backend): string
    if backend == M.JJ then
        local link = fs.join(root, ".jj", "repo")
        local target = fs.is_file(link) and fs.read(link) or nil
        local repo = target and fs.realpath(fs.join(root, ".jj", (target:gsub("%s+$", ""))))
        return repo and fs.dirname(fs.dirname(repo)) or root
    elseif backend == M.GIT then
        local argv =
            M.with(M.base(root, M.GIT), "rev-parse", "--path-format=absolute", "--git-common-dir")
        local out, code = os.capture(argv, { stderr = "null" })
        if code == 0 then
            return (out:gsub("\n$", ""):gsub("/%.git$", ""))
        end
    end
    return root
end

return M

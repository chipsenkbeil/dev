--!strict
local command = require("@dev/command")
local core = require("@dev/board/core")
local common = require("@dev/board/cli/common")
local guards = require("@dev/board/guards")
local review = require("@dev/board/review")
local shape = require("@dev/shape")
local vcs = require("@dev/vcs")
local ws = require("@dev/cmd/ws")

local usage = guards.usage
local failure = guards.failure

type Result = common.Result

local M = {}

---The note printed when `--from` names a commit in a git project.
M.GIT_FROM_NOTE =
    "Git has no change ids, so --from takes any commit and does not check that it belongs to the card's change."

local function escaped(path: string): string
    return (path:gsub('[\\"]', "\\%0"))
end

---Wrap paths so the version control tool reads each one literally, from the workspace root.
---@param backend the project's backend
---@param paths the paths a person gave
---@return words the words that name them, in order
function M.path_words(backend: vcs.Backend, paths: { string }): { string }
    local words: { string } = {}
    for _, path in ipairs(paths) do
        if backend == vcs.JJ then
            words[#words + 1] = `root:"{escaped(path)}"`
        else
            words[#words + 1] = `:(top,literal){path}`
        end
    end
    return words
end

---What a diff of a card's change prints.
export type Options = {
    ---an earlier commit to print the interdiff from, nil for the change itself
    from: string?,
    ---print the file list and its counts only
    stat: boolean,
    ---the paths to limit the diff to
    paths: { string },
}

---Build the command that prints a change's diff in a workspace.
---@param folder the workspace folder
---@param backend the backend of the workspace
---@param opts what to print
---@return argv the command line
function M.argv(folder: string, backend: vcs.Backend, opts: Options): { string }
    local words = M.path_words(backend, opts.paths)
    local argv: { string }
    if backend == vcs.JJ then
        argv = vcs.base(folder, vcs.JJ, { quiet = true })
        if opts.from then
            argv = vcs.with(argv, "interdiff", "--from", opts.from, "--to", "@")
        else
            argv = vcs.with(argv, "diff", "-r", "@")
        end
        if opts.stat then
            argv[#argv + 1] = "--stat"
        end
        for _, word in ipairs(words) do
            argv[#argv + 1] = word
        end
        return argv
    end
    argv = vcs.with(vcs.base(folder, vcs.GIT), "--no-pager")
    if opts.from then
        argv = vcs.with(argv, "diff", "--no-color", opts.from, "HEAD")
    else
        argv = vcs.with(argv, "show", "--no-color", "--format=", "HEAD")
    end
    if opts.stat then
        argv[#argv + 1] = "--stat"
    end
    if #words > 0 then
        argv[#argv + 1] = "--"
        for _, word in ipairs(words) do
            argv[#argv + 1] = word
        end
    end
    return argv
end

---Refuse a commit that belongs to another change than the workspace's.
---@param folder the workspace folder
---@param from the commit word given to `--from`
---@return commit the commit id to print from, nil when refused
---@return refused the failure
local function from_commit(folder: string, from: string): (string?, Result?)
    local older, why = review.resolve(folder, from)
    if not older then
        return nil, failure(why)
    end
    local head, head_why = review.resolve(folder, "@")
    if not head then
        return nil, failure(head_why)
    end
    if older.change ~= head.change then
        return nil,
            failure(
                `{from} belongs to another change than the card's, so it has no interdiff with it.`
            )
    end
    return older.commit, nil
end

---Print the diff or the interdiff of a card's change from its workspace.
---@param backend the board
---@param opts the flags of `diff`
---@param args the named arguments
---@return result the diff, or the reason it cannot be printed
function M.run(backend: core.Backend, opts: command.Opts, args: command.Args): Result
    local card_word = shape.text(args.card)
    if not card_word then
        return usage("Needs a card.")
    end
    local card, err = common.find_card(backend, card_word)
    if not card then
        return err or failure(nil)
    end
    local root = backend.root
    if not root then
        return failure("The project's root is missing, and `dev board diff` needs it.")
    end
    local short = card.id:sub(1, core.MIN_PREFIX)
    local folder = ws.path(root, short)
    if not folder then
        return failure(`Card {short} has no workspace. Make one with \`dev vcs ws new {short}\`.`)
    end
    local kind, reason = vcs.require(folder)
    if not kind then
        return failure(command.vcs_sentence(reason or "", folder))
    end
    local from = shape.text(opts.from)
    local warnings: { string } = {}
    if from and kind == vcs.JJ then
        local commit, refused = from_commit(folder, from)
        if not commit then
            return refused or failure(nil)
        end
        from = commit
    elseif from then
        local older, why = review.resolve(folder, from)
        if not older then
            return failure(why)
        end
        from = older.commit
        warnings[1] = M.GIT_FROM_NOTE
    end
    local argv = M.argv(folder, kind, {
        from = from,
        stat = opts.stat == true,
        paths = shape.words(args.path),
    })
    local out, code, why = vcs.read(argv, { cwd = folder })
    if code ~= 0 then
        local line = vcs.first_line(why, out) or "the version control command failed"
        return failure(`The diff of card {short} could not be read ({line}).`)
    end
    return { output = (out:gsub("\n+$", "")), warnings = warnings }
end

return M

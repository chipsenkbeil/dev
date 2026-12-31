--!nonstrict
-- Strict typing is adopted folder by folder.
local command = require("@dev/command")
local os = require("@dev/os")
local runtime = require("@dev/runtime")
local text = require("@dev/text")
local vcs = require("@dev/vcs")

local FIRST_TAG = "v0.1.0"

local function release_tags(root, backend)
    local base = vcs.base(root, backend, { quiet = true })
    local argv = if backend == vcs.JJ
        then vcs.with(base, "tag", "list", "-T", 'name ++ "\\n"')
        else vcs.with(base, "tag", "--list", "v*")
    local out, code = os.capture(argv, { stderr = "stdout" })
    if code ~= 0 then
        command.die(`The tags of {root} cannot be read: {text.trim(out)}`)
    end
    local found = {}
    for line in out:gmatch("[^\n]+") do
        local major, minor, patch = line:match("^v(%d+)%.(%d+)%.(%d+)$")
        if major then
            found[#found + 1] = { tonumber(major), tonumber(minor), tonumber(patch) }
        end
    end
    return found
end

local function newest(found)
    local best
    for _, one in ipairs(found) do
        if
            not best
            or one[1] > best[1]
            or (
                one[1] == best[1] and (one[2] > best[2] or (one[2] == best[2] and one[3] > best[3]))
            )
        then
            best = one
        end
    end
    return best
end

local function step(ctx, argv, failure, undo)
    command.show(ctx, argv)
    local out, code = os.capture(argv, { cwd = ctx.root, stderr = "stdout" })
    if code ~= 0 then
        if undo then
            command.show(ctx, undo)
            os.capture(undo, { cwd = ctx.root, stderr = "stdout" })
        end
        command.die(`{failure}: {text.trim(out)}`)
    end
    return out
end

local function execute(opts, args, ctx)
    local backend, err = vcs.require(ctx.root)
    if not backend then
        command.die(err)
    end
    if opts.next and opts.expect then
        command.die("The flags `--next` and `--expect` cannot be used together.")
    end
    local rev = args.rev
        or os.getenv("DEV_SHIP_REV")
        or (if backend == vcs.JJ then "trunk()" else "HEAD")
    local best = newest(release_tags(ctx.root, backend))
    if not best then
        local by_hand = if backend == vcs.JJ
            then `jj tag set {FIRST_TAG} -r REV`
            else `git tag {FIRST_TAG} REV`
        command.die(
            `No release tag vMAJOR.MINOR.PATCH exists. Set the first one by hand, {by_hand}, `
                .. `and push it with dev push --tag {FIRST_TAG}.`
        )
    end
    local tag = `v{best[1]}.{best[2]}.{best[3] + 1}`
    if opts.next then
        command.say(tag)
        return 0
    end
    if opts.expect and opts.expect ~= tag then
        command.die(`The next patch tag is {tag}, not {opts.expect}. Nothing was pushed.`)
    end

    local base = vcs.base(ctx.root, backend, { quiet = true })
    local set = if backend == vcs.JJ
        then vcs.with(base, "tag", "set", tag, "-r", rev)
        else vcs.with(base, "tag", tag, rev)
    step(ctx, set, `The tag {tag} could not be set on {rev}`)
    local unset = if backend == vcs.JJ
        then vcs.with(base, "tag", "delete", tag)
        else vcs.with(base, "tag", "-d", tag)
    step(
        ctx,
        { runtime.exe, "-C", ctx.root, "push", "--tag", tag },
        `The push of {tag} failed and the local tag was removed`,
        unset
    )
    command.say(tag)
    return 0
end

return command({
    summary = "Tag REV with the next patch version and push the tag",
    group = "Release",
    remote = false,
    long = table.concat({
        "Reads the newest `vMAJOR.MINOR.PATCH` tag, sets the next patch version on REV ",
        "and pushes it with `dev push --tag`. A pre-release tag such as ",
        "`v0.1.12-pre.1` is skipped.",
        "",
        "- REV defaults to the commit `DEV_SHIP_REV` names, which `dev board ship` sets, ",
        "else `trunk()` with jj and `HEAD` with git.",
        "- A minor or major bump is a tag set by hand, and the next run counts from it.",
        "- It prints the new tag. With no release tag it exits 1 and names the first ",
        "tag to set by hand.",
        "- `--next` prints the next patch tag and sets and pushes nothing. `dev board ",
        "ship` runs it as the last `[board.release]` checks row, so the rows only name ",
        "the tag.",
        "- `--expect TAG` sets and pushes only while TAG is still the next patch tag, ",
        "else it exits 1 naming both and pushes nothing. `dev board ship` runs it ",
        "after the release pipeline passed and its artifacts were pulled, so a red ",
        "ship pushes no tag.",
        "",
        "```",
        "dev release tag",
        "dev release tag --next",
        "dev release tag --expect v0.1.96",
        "```",
    }, "\n"),
    args = { { name = "rev", help = "The revision to tag" } },
    flags = {
        { name = "next", kind = "boolean", help = "Print the next patch tag and push nothing" },
        { name = "expect", kind = "string", help = "Push only while TAG is still the next patch" },
    },
    run = execute,
})

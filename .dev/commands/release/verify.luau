--!nonstrict
-- Strict typing is adopted folder by folder.
local command = require("@dev/command")
local os = require("@dev/os")
local fs = require("@dev/fs")
local releasefile = require("@dev/releasefile")
local version = require("@dev/version")

local function bare(tag)
    return (tag:gsub("^v", ""))
end

-- Run the old binary's upgrade pinned to TAG with only the older dev's own helpers
local function upgraded(binary, dir, tag)
    local repo = os.getenv("GITHUB_REPOSITORY")
    if repo == nil or repo == "" then
        repo = releasefile.REPO
    end
    local pinned = { DEV_RELEASE_API = `https://api.github.com/repos/{repo}/releases/tags/{tag}` }
    local out, code = os.capture(
        { binary, "upgrade" },
        { stderr = "stdout", cwd = dir, env = pinned }
    )
    if code ~= 0 then
        command.die(`The binary did not run upgrade: {out}`)
    end
    return (out:gsub("%s+$", ""))
end

local function upgrade_from(from, tag)
    -- Skip tags that upgrade never installs
    if bare(tag):find("-", 1, true) then
        command.say(
            "upgrade skipped: " .. tag .. " is a pre-release, which `dev upgrade` never installs"
        )
        return
    end
    local order, _, detail = version.compare(bare(from), bare(tag))
    if not order then
        command.die("The version " .. detail .. " is not a MAJOR.MINOR.PATCH version.")
    end
    if order >= 0 then
        command.say("upgrade skipped: no release before " .. tag .. " has `dev upgrade`")
        return
    end

    -- Fetch the older release into a directory removed on exit
    local dir = assert(fs.mktemp({ prefix = "upgrade", dir = true }))
    os.on_exit(function()
        fs.remove(dir, { recursive = true })
    end)
    local binary, got, name = releasefile.download(from, dir)
    command.say("checksum " .. got .. "  " .. name)

    -- Upgrade the old binary and check it lands on the new tag
    releasefile.make_runnable(binary)
    local start = releasefile.run_binary(binary, { "--version" }, "--version", dir)
    if start ~= "dev " .. from then
        command.die("The binary prints " .. start .. " from --version, not dev " .. from .. ".")
    end
    command.say(upgraded(binary, dir, tag))
    local printed = releasefile.run_binary(binary, { "--version" }, "--version", dir)
    if printed ~= "dev " .. tag then
        command.die(
            "After upgrade from "
                .. from
                .. " the binary prints "
                .. printed
                .. ", not dev "
                .. tag
                .. "."
        )
    end
    command.say("upgraded " .. from .. " to " .. printed)
end

local function execute(opts, args, ctx)
    -- Work in a directory removed on exit
    local tag = args.tag
    local dir = assert(fs.mktemp({ prefix = "verify", dir = true }))
    os.on_exit(function()
        fs.remove(dir, { recursive = true })
    end)

    -- Show the checksum so a mismatch against the published list is visible
    local binary, got, name = releasefile.download(tag, dir)
    command.say("checksum " .. got .. "  " .. name)

    -- Check the binary reports the tag it was published under
    releasefile.make_runnable(binary)
    local printed = releasefile.run_binary(binary, { "--version" }, "--version")
    if printed ~= "dev " .. tag then
        command.die("The binary prints " .. printed .. " from --version, not dev " .. tag .. ".")
    end
    command.say(printed)
    releasefile.run_binary(binary, { "help" }, "help")
    command.say("help ran")
    if opts.upgrade_from then
        upgrade_from(opts.upgrade_from, tag)
    end
    return 0
end

return command({
    summary = "Check the released binary for this machine against SHA256SUMS and run it",
    group = "Release",
    remote = false,
    long = table.concat({
        "Downloads `SHA256SUMS` and the asset of the release TAG that matches this ",
        "machine, checks the asset against its line there, then runs it with ",
        "`--version` and `help`.",
        "",
        "- `--version` must print `dev TAG`.",
        "- It exits 1 on a checksum mismatch, a missing asset, a download that fails ",
        "or a binary that does not run.",
        "- It needs no `gh`. `GITHUB_REPOSITORY` names the repository, else ",
        "`chipsenkbeil/dev`, and `DEV_RELEASE_URL` replaces the base URL of the ",
        "folder that holds the assets.",
        "- `--upgrade-from FROM` then downloads release FROM into its own folder ",
        "and runs its `upgrade` with `DEV_RELEASE_API` set to the call that names ",
        "TAG, so a newer release changes nothing. `--version` must then print ",
        "`dev TAG`. It skips the step, and says so, when TAG is a pre-release or ",
        "FROM is not older than TAG.",
        "",
        "```",
        "dev release verify v0.1.0-pre.9",
        "dev release verify v0.1.15 --upgrade-from v0.1.13",
        "```",
    }, "\n"),
    args = { { name = "tag", required = true, help = "A published release tag" } },
    flags = {
        {
            name = "upgrade-from",
            kind = "string",
            help = "An older release whose `upgrade` must reach TAG",
        },
    },
    run = execute,
})

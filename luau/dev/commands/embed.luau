--!nonstrict
-- Strict typing is adopted folder by folder.
local dev_command = require("@dev/command")
local embed = require("@dev/cmd/embed")

return dev_command({
    summary = "Give a repo a launcher that fetches a pinned dev release",
    group = "Set up a machine or project",
    remote = false,
    flags = {
        { name = "tag", kind = "string", help = "The release to pin, such as v0.1.0" },
    },
    args = { { name = "dir", required = true, help = "The project folder to write into" } },
    long = table.concat({
        "Writes `DIR/vendor/dev/bin/dev`, a POSIX sh launcher, and ",
        "`DIR/vendor/dev/VERSION`, which holds the pinned release tag. The tag is ",
        "the release of the running dev, or `--tag`. A dev with no release tag, such ",
        "as a build from source, needs `--tag`. A second run rewrites both files.",
        "",
        "- The launcher downloads the binary for its machine and `SHA256SUMS`, ",
        "checks the digest, keeps the binary in the user's cache folder under the ",
        "tag, and runs it with its arguments. A cached binary is not downloaded ",
        "again.",
        "- It exits 1 before it runs anything when a download fails or the checksum ",
        "does not match, and it refuses a cache folder that another user owns or ",
        "can write to.",
        "- `DEV_RELEASE_URL` replaces the folder that holds the assets, and ",
        "`XDG_CACHE_HOME` the cache folder. It needs `curl`. It reads no ",
        "`GITHUB_REPOSITORY`, which ci sets to the project's own repository.",
        "- It exits 1 when `DIR` is not a directory.",
        "- Windows is not supported.",
        "",
        "Pin the running release in this folder, or a named one in another:",
        "",
        "```",
        "dev embed .",
        "dev embed --tag v0.1.0 ../app",
        "```",
    }, "\n"),
    run = function(opts, args)
        return embed.run(args.dir, opts.tag)
    end,
})

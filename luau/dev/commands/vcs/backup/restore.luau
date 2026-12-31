--!strict
local backup = require("@dev/cmd/backup")
local command = require("@dev/command")

return command({
    summary = "Rebuild one repository of a backup into a new folder",
    group = "Set up a machine or project",
    remote = false,
    long = table.concat({
        "Clones the mirror of `repo` from the newest finished copy that holds it, or from the ",
        "copy named by `--from`, into `dest`, and exits 1 when `dest` exists. The new ",
        "repository has the recorded remotes and the same bookmarks or branches. A jj ",
        "repository is colocated with its working copy on the recorded commit of the ",
        "`default` workspace, else the first workspace. A git repository has the recorded ",
        "HEAD checked out.",
        "",
        "A restore brings back no unsnapshotted or ignored file, no jj operation log and ",
        "no other workspace. To go back to an older state of a repository that still ",
        "exists, run `jj op restore OPID` there, with an operation id from `jj op log`. ",
        "`dev vcs backup ls` lists the copies.",
        "",
        "```",
        "dev vcs backup restore myrepo ~/restored/myrepo",
        "```",
    }, "\n"),
    flags = {
        { name = "from", kind = "string", help = "Restore from this finished copy, by its stamp" },
    },
    args = {
        { name = "repo", required = true, help = "The repository's folder name" },
        { name = "dest", required = true, help = "The new folder, which must not exist" },
    },
    run = backup.restore,
})

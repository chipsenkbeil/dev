--!strict
local command = require("@dev/command")
local doctor = require("@dev/cmd/doctor")

return command({
    summary = "Check a node's tailnet, board, credential and offline queue, writing nothing",
    group = "Set up a machine or project",
    remote = false,
    flags = {
        {
            name = "profile",
            kind = "string",
            choices = { "full", "bootstrap" },
            default = "full",
            help = "The checks to run, full or bootstrap",
        },
    },
    long = table.concat({
        "Prints one line per check, `STATUS ID DETAIL`, with the FAIL lines first. It installs, ",
        "logs in, refetches and posts nothing, and it never replays the offline queue. A detail ",
        "names a setting or a path and never a token.",
        "",
        "Checks:",
        "",
        "- `tailnet`: `tailscale status --json` reports a `BackendState` of `Running`. Any ",
        "other state fails, and no answer is UNPROVEN.",
        "- `board-reachable`: Pomb answers the board's credential read. A project with no ",
        "`[board]` section is SKIP.",
        "- `token-valid`: Pomb accepts the credential the node holds.",
        "- `token-scope`: WARN when the credential reaches every board or never expires. The ",
        "line names its kind, boards and expiry.",
        "- `queue`: WARN when changes wait in the offline queue, which `dev board sync` ",
        "sends. Doctor only counts them.",
        "",
        "Statuses:",
        "",
        "- `PASS`: the check held.",
        "- `WARN`: it held with a caveat. A WARN does not change the exit code.",
        "- `FAIL`: it failed.",
        "- `UNPROVEN`: it could not be run to a conclusion, such as `tailscale` missing from ",
        "PATH or Pomb not answering.",
        "- `SKIP`: it does not apply, or it is not in the profile.",
        "",
        "The exit code is 0 only when no check is FAIL or UNPROVEN, and 1 otherwise.",
        "",
        "`--profile bootstrap` runs only the local checks. The four network rows, `tailnet`, ",
        "`board-reachable`, `token-valid` and `token-scope`, print SKIP and ",
        "`not in this profile`, never PASS, and `queue` still runs. The default profile is ",
        "`full`.",
    }, "\n"),
    run = function(opts, _, ctx)
        return doctor.run(opts, ctx)
    end,
})

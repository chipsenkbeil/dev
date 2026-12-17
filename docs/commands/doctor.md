# dev doctor

Check a node's tailnet, board, credential and offline queue, writing nothing

**Usage**

```
dev doctor [flags]
```

**Flags**

- `--profile <string>`: The checks to run, full or bootstrap (default full; one of full, bootstrap)

Prints one line per check, `STATUS ID DETAIL`, with the FAIL lines first. It installs, 
logs in, refetches and posts nothing, and it never replays the offline queue. A detail 
names a setting or a path and never a token.

Checks:

- `tailnet`: `tailscale status --json` reports a `BackendState` of `Running`. Any 
other state fails, and no answer is UNPROVEN.
- `board-reachable`: Pomb answers the board's credential read. A project with no 
`[board]` section is SKIP.
- `token-valid`: Pomb accepts the credential the node holds.
- `token-scope`: WARN when the credential reaches every board or never expires. The 
line names its kind, boards and expiry.
- `queue`: WARN when changes wait in the offline queue, which `dev board sync` 
sends. Doctor only counts them.

A wrong `[board]` setting does not end the run. `board-reachable` is FAIL and names the 
setting, `token-valid`, `token-scope` and `queue` are UNPROVEN, and the `tailnet` row 
still prints. The same happens when `board.pomb.url` is unset in the user config, and 
doctor asks nothing and sends Pomb nothing. Under `--profile bootstrap` the `queue` row 
is the FAIL.

Statuses:

- `PASS`: the check held.
- `WARN`: it held with a caveat. A WARN does not change the exit code.
- `FAIL`: it failed.
- `UNPROVEN`: it could not be run to a conclusion, such as `tailscale` missing from 
PATH or Pomb not answering.
- `SKIP`: it does not apply, or it is not in the profile.

The exit code is 0 only when no check is FAIL or UNPROVEN, and 1 otherwise.

`--profile bootstrap` runs only the local checks. The four network rows, `tailnet`, 
`board-reachable`, `token-valid` and `token-scope`, print SKIP and 
`not in this profile`, never PASS, and `queue` still runs. The default profile is 
`full`.

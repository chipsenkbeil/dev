# forge: How dev push and dev pull pick a remote and a command

`dev push` pushes the trunk bookmark (jj) or the current branch (git) to the
remote of record. `dev push origin` or `dev push gerrit` pushes to the one
remote named.

A name is accepted when it is `origin` or `gerrit` and the project has that
remote, or when it is the remote of record. Any other name exits 2.
`dev help push` shows the exact commands for this repo.

`dev push --tag NAME` pushes an existing tag instead of the trunk, and the flag
repeats for several tags. A tag named twice is pushed once. It goes to the
remote of record, or to the remote named.

Before anything is pushed, dev refuses a tag that does not exist locally
(`There is no local tag NAME. No tag was pushed.`) and a tag the remote
holds at another commit. It never forces, and it reports and skips a tag the
remote holds at the same commit.

A tag push needs no trunk bookmark or branch, so a detached HEAD is fine. dev
only sends tags and never creates or signs one.

```
dev push
dev push origin
dev push --tag v1.2.0 --tag batch-7
dev help push
```

## dev vcs abandon

`dev vcs abandon CHANGE` abandons an open change on the project's Gerrit, for a
draft that was pushed and is no longer wanted. CHANGE is a change number or a
Change-Id. `--reason TEXT` sends TEXT as the abandon message.

It refuses a forge that is not gerrit with exit 1. It reads
`remote.<remote of record>.url`, which must be
`ssh://[user@]host[:port]/project`, and runs over
`ssh -o BatchMode=yes -p PORT HOST`. Gerrit's `review` command
takes a revision and not a Change-Id, so dev first runs
`gerrit query --format=JSON --current-patch-set` for the change. A change that
is missing or not NEW exits 1 and sends no review call. Otherwise dev sends
`gerrit review --abandon [--message TEXT] REVISION` with the current patch
set's revision. It never restores a change.

```
dev vcs abandon 101
dev vcs abandon I8473b95934b5732ac55d26311a706c9c2bde9940
dev vcs abandon I8473b95934b5732ac55d26311a706c9c2bde9940 --reason "superseded"
```

## dev vcs branch

`dev vcs branch ls`, `dev vcs branch archive REV` and
`dev vcs branch prune NAME` clean a repo to one trunk without losing unlanded
work. They run git on the project's store (the git store under `.jj` on jj, the
repo itself on git) and use the remotes the project has.

The trunk is the remote of record's `master` or `main`, else the local one.
A branch is landed by content when every commit of `trunk..BRANCH` has its
`git patch-id --stable` among the patch-ids of the commits between the merge
base and the trunk. A squash or a rebase gives a landed commit a new hash but
the same patch-id, so only this comparison says what is on the trunk.

`dev vcs branch ls` lists the local branches, the remote branches per remote
from the last fetch and, on jj, the non-empty heads no bookmark holds, each
marked `landed` or `unlanded`.

`dev vcs branch archive REV` takes a branch, a bookmark, a jj change id or any
revision. It pushes the commit to `refs/archive/YYYY-MM-DD/NAME` on every
remote. `NAME` is the bookmark or branch name, else the change id (jj) or the
short commit id (git). It never uses `refs/tags`, which jj treats as immutable
heads that would freeze the archived commits. Then it reads each remote with
`git ls-remote` and exits 1 naming a remote that lacks the ref.

The flag `--to NAME` pushes to the one remote `NAME` and reads only that remote
back. A `NAME` the project has no remote for refuses before anything is pushed.

`dev vcs branch prune NAME` deletes the local branch and the remote branches
named `NAME`. It refuses, deleting nothing, while any of them is neither landed
by content nor held by an archive ref of `NAME` on every remote, at that commit
or a descendant of it. It refuses the trunk. It reads a remote branch from the
last fetch, so fetch first.

Pushes never carry a plus or `--force`, so a
remote that denies creating or deleting a ref, as Gerrit does without those
permissions, makes the command fail and say which remote refused.

```
dev vcs branch ls
dev vcs branch archive my-topic
dev vcs branch archive my-topic --to gerrit
dev vcs branch archive kkmpptxzrspx
dev vcs branch prune my-topic
```

## dev vcs tag

`dev vcs tag rm NAME` deletes the tag `NAME` on every remote the project has
among `origin`, `gerrit` and the remote of record. It runs git on the project's
store, as `dev vcs branch` does, so it works in a jj repo and in a plain git
repo.

For each remote that holds the tag it prints `Tag NAME on REMOTE points at SHA.`
and then pushes the delete. `SHA` is the commit the tag points at, so an
annotated tag shows its commit and not the tag object. A remote without the tag
is named and skipped. The local tag stays.

It refuses, deleting nothing, a tag that starts with `v` or `batch-` (a release
tag) and a tag no remote holds. A remote whose tags cannot be read refuses
before anything is deleted. A remote that denies the delete, as Gerrit does
without the permission, makes the command exit 1 and name that remote.

```
dev vcs tag rm archive/a48ef4b6
```

## The forge setting

The forge is `gerrit`, `github` or `plain`. dev takes the first of:

1. the `JJ_FORGE` environment variable.
2. `git config forge.kind` in the repo's own store.
3. detection: `gerrit` when a remote named gerrit exists, `github` when
   origin's URL names github.com, else `plain`.

The remote of record is `git config forge.remote`, else `gerrit` for a gerrit
forge, else `origin`. It must be a remote of the project, or push stops.

`dev push` prints the forge, the remote and why before it pushes.

## Backends

A repo with `.jj` uses jj, and a repo with only `.git` uses git.

On jj, `dev push` sends the trunk bookmark to the remote through jj's own
push, where trunk is the `master` or `main` bookmark. `dev push` refuses a
detached HEAD on git.

## The pushed commit

A push on jj can leave trunk at another commit id than the one before it.
The step that does it is jj's own signing at push. The shared jj config sets
`git-sign-on-push` to `~signed() & mine()`, so `jj git push` (which `dev push`
and `jj land` run) signs each unsigned commit you authored first. A signature is
part of the commit, so the commit gets a new id. The change id, the tree and
the description stay the same, so `jj interdiff` between the two is empty.
Neither Gerrit nor the Change-Id derivation rewrites it. Gerrit stores the
pushed id as it is, and a push to a branch adds no trailer.

The rewrite happens only where signing is on. The fleet box's config sets
`git-sign-on-push` to `none()`, so a push there keeps the commit id.

A deploy that records the commit it ships records it after the push, by
reading the commit that holds its change id on trunk. Before the push the
record can name a commit that trunk never holds, which reads as a rollback.
`dev board land` does the same: it fetches and reads the change on trunk after
`jj land`.

## dev vcs pull

`dev pull` and `dev push` are short forms of `dev vcs pull` and `dev vcs push`.
On jj, `dev pull` holds the whole sync and reads no jj alias. It runs
`jj git fetch --all-remotes`, and when that fails it warns and fetches the
default remote. It then moves the trunk bookmark to its origin bookmark, warning
when jj refuses, and rebases the whole branch of the working copy onto
`trunk()`. Before the rebase it refuses, names the workspace and moves nothing
when another workspace's working copy sits in the set that rebase would move.
Move that workspace off the branch, or rebase the branch by hand, first. A root
already on `trunk()` moves nothing, and a working copy off a trunk ancestor
keeps its commit id. With `JJ_WORKSPACE_ROOT` set to a jj workspace, it syncs
that workspace whatever the folder it runs in.

On git it runs `git pull --rebase origin <branch>`. It refuses a detached HEAD
and a tree with uncommitted changes.

## trunk()

The shared jj config redefines `trunk()` as jj's builtin with the `gerrit`
remote added: the newest of `main`, `master` or `trunk` on `gerrit`, `origin`
or `upstream`, else `root()`. A commit pushed to gerrit stays immutable before
the mirror reaches origin. A repo's own `trunk()` alias still wins.

While gerrit is ahead of origin, `dev pull` rebases onto the gerrit trunk and
leaves the local bookmark where it is.

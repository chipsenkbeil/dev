# dev vcs

Pull, push, follow, land, abandon, make workspaces and clean up branches and tags

## dev vcs abandon

Abandon an open Gerrit change by its number or Change-Id

**Usage**

```
dev vcs abandon [flags] <change>
```

**Flags**

- `--reason <string>`: The message to abandon with

**Arguments**

- `<change>`: Change number or Change-Id (required)

## dev vcs follow

Move the main checkout onto trunk

**Usage**

```
dev vcs follow
```

## dev vcs land

Land the workspace's change on trunk, in a repo with no board

**Usage**

```
dev vcs land [flags]
```

**Flags**

- `--dry-run`: Print what the land would do and land nothing
- `--undo`: Undo the last land

## dev vcs pull

Fetch the remote and rebase local work onto it

**Usage**

```
dev vcs pull
```

## dev vcs push

Push the trunk or current branch to the remote of record

**Usage**

```
dev vcs push [flags] [remote...]
```

**Flags**

- `--tag <string>`: Push only this tag (repeatable)

**Arguments**

- `[remote...]`: Remotes to push to (list)

## dev vcs backup

Copy the working repositories into dated git mirrors, list the copies and restore one

### dev vcs backup ls

List the finished backups, newest first

**Usage**

```
dev vcs backup ls
```

Prints each finished copy as its stamp, a tab and the repositories it holds. 
A `.partial` folder and a folder with no `manifest.json` are not finished and 
are left out. `dev vcs backup new` makes a copy.

### dev vcs backup new

Copy the working repositories into one new dated backup

**Usage**

```
dev vcs backup new
```

Makes a copy of every repository that sits directly under a folder of `[backup] roots` 
in the user config. A folder with `.jj` or `.git` is a repository, and a secondary 
jj workspace or a git worktree is skipped, and the copy of its main 
checkout holds its store. `dir` names the folder that holds the copies, 
`dev/backups` under the data folder by default, and `keep` is how many 
finished copies stay, 7 by default. A 
`[backup]` table in a project `.dev/config.toml` changes nothing.

A copy holds:

- A git mirror of each store, with every ref, so every commit that jj or git 
still holds. jj keeps a `refs/jj/keep` ref for each commit, which includes the 
working-copy commit of each workspace as jj last recorded it.
- A `manifest.json` with the jj operation id, the working-copy commit of each 
workspace, the remotes, and the ref counts of the store and of the mirror. For 
git it holds the HEAD of each worktree and whether the worktree had changes.

A copy leaves out:

- Files that jj has not snapshotted or git has not committed, and ignored files.
- The jj operation log, so `jj op restore OPID` on the live repository is the 
way back to an older state, not a restore from a copy.
- The other workspaces of a jj repository on restore.

jj runs only with `--ignore-working-copy`, so a copy writes no jj operation. 
The run fills `STAMP.partial`, checks that each mirror holds at least the refs 
the store held and passes `git fsck --connectivity-only`, then renames the 
folder to `STAMP` and removes the oldest finished copies beyond `keep`. A repository 
that fails a step exits 1 and names it, removes the partial folder and prunes 
nothing. The path of the new copy is printed.

```
dev vcs backup new
```

### dev vcs backup restore

Rebuild one repository of a backup into a new folder

**Usage**

```
dev vcs backup restore [flags] <repo> <dest>
```

**Flags**

- `--from <string>`: Restore from this finished copy, by its stamp

**Arguments**

- `<repo>`: The repository's folder name (required)
- `<dest>`: The new folder, which must not exist (required)

Clones the mirror of `repo` from the newest finished copy that holds it, or from the 
copy named by `--from`, into `dest`, and exits 1 when `dest` exists. The new 
repository has the recorded remotes and the same bookmarks or branches. A jj 
repository is colocated with its working copy on the recorded commit of the 
`default` workspace, else the first workspace. A git repository has the recorded 
HEAD checked out.

A restore brings back no unsnapshotted or ignored file, no jj operation log and 
no other workspace. To go back to an older state of a repository that still 
exists, run `jj op restore OPID` there, with an operation id from `jj op log`. 
`dev vcs backup ls` lists the copies.

```
dev vcs backup restore myrepo ~/restored/myrepo
```

## dev vcs branch

List, archive and prune branches by content

### dev vcs branch archive

Push a revision to refs/archive/DATE/NAME on every remote

**Usage**

```
dev vcs branch archive [flags] <rev>
```

**Flags**

- `--to <string>`: Archive to this one remote

**Arguments**

- `<rev>`: The revision to archive (required)

### dev vcs branch ls

List branches, remote branches and anonymous jj heads as landed or unlanded

**Usage**

```
dev vcs branch ls
```

### dev vcs branch prune

Delete a branch that is landed by content or archived everywhere

**Usage**

```
dev vcs branch prune <name>
```

**Arguments**

- `<name>`: The branch to delete (required)

## dev vcs tag

Delete a tag on the remotes

### dev vcs tag rm

Delete a tag on every remote that holds it

**Usage**

```
dev vcs tag rm <name>
```

**Arguments**

- `<name>`: The tag to delete (required)

## dev vcs ws

Make, list and remove workspaces under one central root

### dev vcs ws adopt

Move a workspace folder of this project into the central root

**Usage**

```
dev vcs ws adopt <path>
```

**Arguments**

- `<path>` (required)

### dev vcs ws ls

List this project's workspaces with their paths

**Usage**

```
dev vcs ws ls
```

### dev vcs ws new

Make a workspace for this project and print its path

**Usage**

```
dev vcs ws new <name>
```

**Arguments**

- `<name>` (required)

### dev vcs ws prune

Forget finished workspaces, abandon empty heads and purge trash over one day old

**Usage**

```
dev vcs ws prune [flags]
```

**Flags**

- `--dry-run`: Print the plan and remove nothing
- `--idle`: Also remove a workspace that holds no change and is in trunk

### dev vcs ws rm

Remove a workspace of this project and keep its folder in the trash for one day

**Usage**

```
dev vcs ws rm [flags] <name>
```

**Flags**

- `--forgotten`: Trash a folder jj no longer lists

**Arguments**

- `<name>` (required)

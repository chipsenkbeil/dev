--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local fs = require("@dev/fs")
local land = require("@dev/board/land")
local support = require("./support")
local wiring = require("@dev/board/wiring")

local COMMIT = ("a"):rep(40)
local OTHER = ("b"):rep(40)
local GERRIT = "ssh://c@g:29418/dotfiles"
local STUB = table.concat({
    "#!/bin/sh",
    'dir=$(dirname "$0")',
    '[ "$*" != "--json --version" ] || { echo \'{"protocol":147}\'; exit 0; }',
    'echo "$*" >>"$dir/calls"',
    'case "$*" in',
    '*"ps -a"*) cat "$dir/all.json" ;;',
    '*) cat "$dir/run.json" ;;',
    "esac",
    "",
}, "\n")
local FAILED_JOBS = '{"run":"r1","status":"failed","jobs":['
    .. '{"job":"lint:linux-x86-dev:1","state":"passed"},'
    .. '{"job":"test:windows:1","state":"failed"},'
    .. '{"job":"test:linux-x86-rust:1","state":"failed"}]}'
local ORIGINAL_PATH = os.getenv("PATH")

local function run(id, source, status, created)
    return string.format(
        '{"run":"%s","repo":"dotfiles","source":"%s","status":"%s","created_at":%d}',
        id,
        source,
        status,
        created
    )
end

local function local_run(id: string, commit: string, status: string, created: number)
    return string.format(
        '{"run":"%s","repo":"dotfiles","source":"local@%s","commit":null,"status":"%s",'
            .. '"created_at":%d}',
        id,
        commit:sub(1, 12),
        status,
        created
    )
end

local function listing(...)
    return '{"protocol":99,"runs":[' .. table.concat({ ... }, ",") .. "]}"
end

local function must(code, what)
    assert(code == 0, what .. " failed")
end

local function project(remote_url, all)
    -- Make a git repo with the remote that names the forge
    local root = assert(fs.realpath(support.tempdir()))
    must(os.run({ "git", "-C", root, "init", "-q" }, { stdout = "null" }), "git init")
    local name = remote_url:find("^ssh:") and "gerrit" or "origin"
    must(
        os.run({ "git", "-C", root, "remote", "add", name, remote_url }, { stdout = "null" }),
        "git remote add"
    )

    -- Put a fake ci on the path that answers from canned run files
    local bin = assert(fs.realpath(support.tempdir()))
    assert(fs.write(bin .. "/ci", STUB))
    must(os.run({ "chmod", "755", bin .. "/ci" }), "chmod")
    assert(fs.write(bin .. "/all.json", all))
    assert(fs.write(bin .. "/run.json", FAILED_JOBS))

    -- Run every child process against the fake ci and a bare git config
    os.defaults.env = {
        GIT_CONFIG_GLOBAL = "/dev/null",
        GIT_CONFIG_NOSYSTEM = "1",
        PATH = bin .. ":" .. ORIGINAL_PATH,
    }
    return root, bin
end

local function calls(bin)
    return fs.read(bin .. "/calls") or ""
end

test("change_run_problem refuses a failed run and names the run and its failed jobs", function()
    -- Serve a failed run of the commit
    local root, bin =
        project(GERRIT, listing(run("r1", "pushed@" .. COMMIT:sub(1, 12), "failed", 5)))

    -- Ask whether the commit may land
    local problem, seen = land.change_run_problem(root, COMMIT)

    -- Check the refusal names the run, its failed jobs and the way past it
    ok(problem:find("change run r1", 1, true), problem)
    ok(problem:find("test:windows:1, test:linux-x86-rust:1", 1, true), problem)
    ok(problem:find("--ignore-change-run REASON", 1, true), problem)
    eq(seen, nil)
    ok(calls(bin):find("ps -a --project dotfiles -n 1000 --json", 1, true), calls(bin))
end)

test("change_run_problem judges the newest run of the commit and no other commit's run", function()
    -- Serve two runs of the commit and one of another commit
    local mine = COMMIT:sub(1, 12)
    local root = project(
        GERRIT,
        listing(
            run("old", "pushed@" .. mine, "failed", 1),
            run("new", "pushed@" .. mine, "passed", 9),
            run("other", "pushed@" .. OTHER:sub(1, 12), "failed", 20)
        )
    )

    -- Ask whether the commit may land
    local problem, seen = land.change_run_problem(root, COMMIT)

    -- Check the newest passed run of the commit decides
    eq(problem, nil)
    ok(seen:find("change run new", 1, true), seen)
    ok(seen:find("is passed", 1, true), seen)
end)

test("a run still going lands without the opt-in, and a line says it was seen", function()
    -- Serve a run that is still going
    local root = project(GERRIT, listing(run("r2", "pushed@" .. COMMIT:sub(1, 12), "running", 5)))

    -- Ask whether the commit may land
    local problem, seen = land.change_run_problem(root, COMMIT)

    -- Check nothing refuses and the line names the run
    eq(problem, nil)
    ok(seen:find("change run r2", 1, true), seen)
    ok(seen:find("is running", 1, true), seen)
end)

test("with the opt-in a run still going refuses and names the run", function()
    -- Serve a run that is still going
    local root = project(GERRIT, listing(run("r2", "pushed@" .. COMMIT:sub(1, 12), "running", 5)))

    -- Ask whether the commit may land when a run is required
    local problem, seen = land.change_run_problem(root, COMMIT, { require_run = true })

    -- Check the refusal names the run and the way past it
    ok(problem:find("change run r2", 1, true), problem)
    ok(problem:find("still going", 1, true), problem)
    ok(problem:find("--ignore-change-run REASON", 1, true), problem)
    eq(seen, nil)
end)

test("change_run_problem reads a local run of the commit as no change run", function()
    -- Serve a failed local run of the commit and nothing else
    local root = project(GERRIT, listing(local_run("r10", COMMIT, "failed", 5)))

    -- Ask whether the commit may land
    local problem, seen, found = land.change_run_problem(root, COMMIT)

    -- Check the local run refuses nothing and the line says no change run was found
    eq(problem, nil)
    eq(found, false)
    ok(seen:find("No change run of commit " .. COMMIT:sub(1, 12), 1, true), seen)
end)

test("a newer passed local run does not hide a failed change run", function()
    -- Serve a failed change run and a newer passed local run of the commit
    local root = project(
        GERRIT,
        listing(
            run("r1", "pushed@" .. COMMIT:sub(1, 12), "failed", 5),
            local_run("r11", COMMIT, "passed", 9)
        )
    )

    -- Ask whether the commit may land
    local problem = land.change_run_problem(root, COMMIT)

    -- Check the failed change run still refuses
    ok(problem:find("change run r1 of commit", 1, true), problem)
    ok(problem:find("test:windows:1", 1, true), problem)
end)

test("a rebased commit with only a local run refuses as one with no change run", function()
    -- Serve a passed local run of the commit and no change run
    local root = project(GERRIT, listing(local_run("r12", COMMIT, "passed", 5)))

    -- Ask whether the rebased commit may land
    local problem = land.rebased_run_problem(root, COMMIT)

    -- Check the refusal says no change run exists
    ok(problem:find("no change run of the rebased commit " .. COMMIT:sub(1, 12), 1, true), problem)
end)

test("failed_local_run finds the newest local run of the commit when it failed", function()
    -- Serve an older passed and a newer failed local run, and a failed change run
    local root = project(
        GERRIT,
        listing(
            local_run("old", COMMIT, "passed", 1),
            local_run("new", COMMIT, "failed", 9),
            run("pushed", "pushed@" .. COMMIT:sub(1, 12), "failed", 20),
            local_run("other", OTHER, "failed", 30)
        )
    )

    -- Ask for the failed local run of the commit
    local failed = land.failed_local_run(root, COMMIT)

    -- Check it is the newest local run of that commit and no other run
    eq(failed, { run = "new", commit = COMMIT:sub(1, 12) })
end)

test("failed_local_run finds nothing when the newest local run passed or none is local", function()
    -- Serve an older failed local run beneath a newer passed one
    local root = project(
        GERRIT,
        listing(
            local_run("old", COMMIT, "failed", 1),
            local_run("new", COMMIT, "passed", 9),
            run("pushed", "pushed@" .. COMMIT:sub(1, 12), "failed", 20)
        )
    )

    -- Check the newest local run decides, and a failed change run is no local run
    eq(land.failed_local_run(root, COMMIT), nil)
    eq(land.failed_local_run(root, OTHER), nil)
end)

test("failed_local_run never asks ci outside gerrit", function()
    local root, bin =
        project("git@github.com:o/r.git", listing(local_run("r13", COMMIT, "failed", 5)))
    eq(land.failed_local_run(root, COMMIT), nil)
    eq(calls(bin), "")
end)

test("local_run_problem names the run, its jobs and the way past, and never says upload", function()
    -- Read the refusal for a failed local run
    local root = project(GERRIT, listing(local_run("r14", COMMIT, "failed", 5)))
    local failed = assert(land.failed_local_run(root, COMMIT))
    local problem = land.local_run_problem(root, failed)

    -- Check it says whose run it is, that trunk has not moved and how to land anyway
    ok(problem:find("local run r14 of commit " .. COMMIT:sub(1, 12), 1, true), problem)
    ok(problem:find("test:windows:1, test:linux-x86-rust:1", 1, true), problem)
    ok(problem:find("It is a local run and trunk has not moved since", 1, true), problem)
    ok(problem:find("--ignore-change-run REASON", 1, true), problem)
    eq(problem:lower():find("upload", 1, true), nil)
end)

test("local_run_line names the run, its commit and the base before and after", function()
    local failed = { run = "r15", commit = COMMIT:sub(1, 12) }
    local line = land.local_run_line(failed, OTHER, ("c"):rep(40))
    ok(line:find("local run r15 of commit " .. COMMIT:sub(1, 12), 1, true), line)
    ok(line:find("the base " .. OTHER:sub(1, 12), 1, true), line)
    ok(line:find("onto " .. ("c"):rep(12), 1, true), line)
end)

test("an absent run lands, and a line says none was found", function()
    -- Serve a run of another commit only
    local root = project(GERRIT, listing(run("r3", "pushed@" .. OTHER:sub(1, 12), "failed", 5)))

    -- Ask whether the commit may land
    local problem, seen, found = land.change_run_problem(root, COMMIT)

    -- Check nothing refuses and the line says no run was found
    eq(problem, nil)
    eq(found, false)
    ok(seen:find("No change run of commit " .. COMMIT:sub(1, 12), 1, true), seen)
end)

test("a rebased commit with no change run refuses", function()
    -- Serve a run of another commit only
    local root = project(GERRIT, listing(run("r3", "pushed@" .. OTHER:sub(1, 12), "failed", 5)))

    -- Ask whether the rebased commit may land
    local problem = land.rebased_run_problem(root, COMMIT)

    -- Check the refusal says to submit again and names the way past it
    ok(problem:find("rebased commit " .. COMMIT:sub(1, 12), 1, true), problem)
    ok(problem:find("`jj submit`", 1, true), problem)
    ok(problem:find("--ignore-change-run REASON", 1, true), problem)
end)

test("a rebased commit with a passed run lands", function()
    -- Serve a passed run of the commit
    local root = project(GERRIT, listing(run("r8", "pushed@" .. COMMIT:sub(1, 12), "passed", 5)))

    -- Ask whether the rebased commit may land
    local problem, seen = land.rebased_run_problem(root, COMMIT)

    -- Check nothing refuses and the line names the run
    eq(problem, nil)
    ok(seen:find("change run r8", 1, true), seen)
end)

test("a failed ci listing lands, and a line says nothing was looked up", function()
    -- Serve a listing that is not json
    local root = project(GERRIT, "not json")

    -- Ask whether the commit may land
    local problem, seen = land.change_run_problem(root, COMMIT)

    -- Check nothing refuses and the line says no lookup happened
    eq(problem, nil)
    ok(seen:find("No change run was looked up", 1, true), seen)
end)

test("a repo that is not on gerrit never asks ci", function()
    local root, bin = project(
        "git@github.com:o/r.git",
        listing(run("r4", "pushed@" .. COMMIT:sub(1, 12), "failed", 5))
    )
    eq({ land.change_run_problem(root, COMMIT) }, {})
    eq(calls(bin), "")
end)

local function land_backend(root)
    local backend = { root = root, notes = {} }
    backend.stages = {
        verify = support.COLUMN_NAME.VERIFY,
        release = support.COLUMN_NAME.RELEASE,
        done_column = function()
            return support.COLUMN_NAME.DONE
        end,
    }
    return backend
end

local function committed(root)
    -- Stage a file in the repo
    assert(fs.write(root .. "/file.txt", "x\n"))
    local function run_git(...)
        local argv =
            { "git", "-C", root, "-c", "user.name=t", "-c", "user.email=t@example.com", ... }
        must(os.run(argv, { stdout = "null" }), "git")
    end
    run_git("add", "file.txt")

    -- Commit it under a fixed identity
    run_git("commit", "-q", "-m", "feat: x")

    -- Report the commit it made
    return (os.capture({ "git", "-C", root, "rev-parse", "HEAD" }):gsub("%s+$", ""))
end

local function land_lines(root, who)
    -- Describe a card in the verify column
    local card = {
        id = "81f0e017-0000-4000-8000-000000000000",
        column = support.COLUMN_NAME.VERIFY,
        labels = {},
        outcomes = {},
        checks = {},
    }

    -- Name the lander the card is judged for
    who.name = "dotfiles/lander"
    who.comments = {}

    -- Join the problems that stand in the way of landing
    local problems = wiring.land_problems(land_backend(root), card, who)
    return table.concat(problems, "\n")
end

local function listed_at(root, bin, id, status)
    local head = committed(root)
    assert(fs.write(bin .. "/all.json", listing(run(id, "pushed@" .. head:sub(1, 12), status, 5))))
end

test("land_problems refuses the failed run of the commit to land", function()
    -- Serve a failed run of the head commit
    local root, bin = project(GERRIT, listing())
    listed_at(root, bin, "r5", "failed")

    -- List the problems that stand in the way of landing
    local text = land_lines(root, {})

    -- Check the failed run is named, and silenced once the lander has read it
    ok(text:find("The change run r5 of commit", 1, true), text)
    eq(land_lines(root, { change_run_read = true }):find("change run", 1, true), nil)
end)

test("land_problems names a failed change run and never a failed local run", function()
    -- Serve a failed local run of the head commit
    local root, bin = project(GERRIT, listing())
    local head = committed(root)
    assert(fs.write(bin .. "/all.json", listing(local_run("r16", head, "failed", 5))))

    -- Check the list of problems holds no change run and no local run
    local text = land_lines(root, {})
    eq(text:find("change run", 1, true), nil)
    eq(text:find("r16", 1, true), nil)

    -- Serve a failed change run beside it and check that one is named
    assert(
        fs.write(
            bin .. "/all.json",
            listing(
                local_run("r16", head, "failed", 5),
                run("r17", "pushed@" .. head:sub(1, 12), "failed", 4)
            )
        )
    )
    text = land_lines(root, {})
    ok(text:find("The change run r17 of commit", 1, true), text)
    eq(text:find("r16", 1, true), nil)
end)

test("land_problems lands past a run that is going without the opt-in", function()
    local root, bin = project(GERRIT, listing())
    listed_at(root, bin, "r6", "running")
    eq(land_lines(root, {}):find("The change run r6", 1, true), nil)
end)

test("with the opt-in land_problems refuses a run that is going", function()
    -- Opt in to requiring a finished run
    local root, bin = project(GERRIT, listing())
    must(os.run({ "mkdir", root .. "/.dev" }), "mkdir")
    assert(fs.write(root .. "/.git/info/exclude", ".dev/\n"))
    assert(fs.write(
        root .. "/.dev/config.toml",
        table.concat({
            "[board.land]",
            "require_change_run = true",
            "",
        }, "\n")
    ))

    -- Serve a run that is still going
    listed_at(root, bin, "r6", "running")

    -- List the problems that stand in the way of landing
    local text = land_lines(root, {})

    -- Check the unfinished run is named as a refusal
    ok(text:find("The change run r6 of commit", 1, true), text)
    ok(text:find("still going", 1, true), text)
end)

test("without the opt-in a commit with no change run lands", function()
    local root, bin = project(GERRIT, listing())
    committed(root)
    eq(land_lines(root, {}):find("change run", 1, true), nil)
    ok(calls(bin):find("ps -a", 1, true), calls(bin))
end)

test("ignore-change-run skips the lookup and the reason reaches the done note", function()
    -- Serve a failed run of the head commit
    local root, bin = project(GERRIT, listing())
    listed_at(root, bin, "r7", "failed")

    -- Land while ignoring the change run, and check ci was never asked
    local text = land_lines(root, { ignore_change_run = "ci is down" })
    eq(text:find("change run", 1, true), nil)
    eq(calls(bin), "")

    -- Check the done note carries the reason, or stays plain without one
    local note = land.ignored_run_note("Landed commit abc.", "windows runner is down.")
    eq(note, "Landed commit abc. The change run check was skipped: windows runner is down.")
    eq(land.ignored_run_note("Landed commit abc.", nil), "Landed commit abc.")
end)

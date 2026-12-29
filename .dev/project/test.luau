--!nonstrict
-- Strict typing is adopted folder by folder
local checks = require("@lib/devrepo/checks")
local command = require("@dev/command")
local os = require("@dev/os")
local fs = require("@dev/fs")
local lintset = require("@dev/lintset")
local runtime = require("@dev/runtime")
local supervise = require("@lib/devrepo/supervise")
local suitepath = require("@lib/devrepo/suitepath")

local SKIPPED = 3
local SIGINT = 2
local POLL_SECS = 0.1
local ALIVE_POLLS = 50
local DEFAULT_TIMEOUT_SECS = 2400
local DIRECTIVE_LINES = 20
local SLOWEST_SHOWN = 10

---Suites run per reserved ci CPU. A suite is a chain of short child processes and uses about 0.73
---of a CPU, and four of them side by side use 2.5 of 4 CPUs, so one per CPU leaves the job idle.
local SUITES_PER_CPU = 1.5

---The suites that cannot run beside another one.
local SERIAL = {
    ["tests/dev/term.bats"] = true,
    ["tests/dev/picker.bats"] = true,
    ["tests/dev/confirm.bats"] = true,
    ["tests/dev/pager.bats"] = true,
    ["tests/dev/progress.bats"] = true,
    ["tests/dev/help_test.sh"] = true,
    ["tests/lua/help_test.luau"] = true,
}

local function execute(ctx: command.Ctx, words: { string }): (number?, boolean?)
    -- Run the native suites once on the default features, which nextest's --all-features skips
    if
        (#words == 0 or table.find(lintset.test_filters(words), lintset.MANIFEST_WORD))
        and fs.is_file(fs.join(ctx.root, "Cargo.toml"))
    then
        local argv = { "cargo", "nextest", "run", "--locked", "every_native_suite_should_pass" }
        local code = os.run(argv, { cwd = ctx.root })
        if code ~= 0 then
            return code or 1, true
        end
    end

    -- Leave a run that only filters Rust tests to nextest, and say no suite was selected
    local paths = suitepath.paths(words)
    if #words > 0 and #paths == 0 then
        return 0, false
    end
    command.need("bats", "Install bats and put it on PATH.")

    -- Keep the tallies the summary and the rerun hint read
    local root = ctx.root
    local stdout = os.stdout
    local passed, failed, skipped = 0, 0, 0
    local failed_names = {}

    -- Count a suite as passed, skipped or failed by its exit code
    local function record_result(name, code, why, secs)
        if why then
            command.say(`FAIL {name} ({why})`)
            failed += 1
            failed_names[#failed_names + 1] = name
        elseif code == 0 then
            command.say(`PASS {name} in {secs}s`)
            passed += 1
        elseif code == SKIPPED then
            command.say(`SKIP {name} (every case skipped) in {secs}s`)
            skipped += 1
        else
            command.say(`FAIL {name} in {secs}s`)
            failed += 1
            failed_names[#failed_names + 1] = name
        end
    end

    -- A bats file whose cases all skip must not count as a pass
    local function ran_a_case(output)
        for line in output:gmatch("[^\n]+") do
            if line:find("^ok ") and not line:find("# skip", 1, true) then
                return true
            end
        end
        return false
    end

    -- Size the pool from DEV_TEST_JOBS, CI_CPUS or the core count, and name which one set it
    local function job_count()
        local set = os.getenv("DEV_TEST_JOBS")
        if set and set ~= "" then
            local jobs = set:match("^%d+$") and tonumber(set)
            if not jobs or jobs < 1 then
                command.die(`DEV_TEST_JOBS must be a whole number of 1 or more, got {set}.`)
            end
            return jobs, "DEV_TEST_JOBS"
        end
        local width = os.getenv("CI_CPUS")
        local ci_jobs = width and width:match("^%d+$") and tonumber(width)
        if ci_jobs and ci_jobs >= 1 then
            return math.max(math.floor(ci_jobs * SUITES_PER_CPU), 1), "CI_CPUS"
        end
        local probe = if os.name() == "Darwin" then { "sysctl", "-n", "hw.ncpu" } else { "nproc" }
        local out, code = os.capture(probe, { stderr = "null" })
        local cores = if code == 0 then tonumber(out:match("%d+")) or 1 else 1
        return math.max(cores, 1), "the core count"
    end

    -- Refuse a limit that is not a whole number of seconds, which would never fire
    local function whole_seconds(text, what)
        local secs = text:match("^%d+$") and tonumber(text)
        if not secs or secs < 1 then
            command.die(`{what} must be a whole number of 1 or more, got {text}.`)
        end
        return secs
    end

    -- Let DEV_TEST_TIMEOUT override the default suite limit
    local function default_timeout()
        local set = os.getenv("DEV_TEST_TIMEOUT")
        if set and set ~= "" then
            return whole_seconds(set, "DEV_TEST_TIMEOUT")
        end
        return DEFAULT_TIMEOUT_SECS
    end

    -- Let a suite raise its own limit with a dev-test-timeout line near the top
    local function timeout_of(suite, default)
        local text = suite.file and fs.read(fs.join(root, suite.file))
        if text then
            local seen = 0
            for line in (text .. "\n"):gmatch("([^\n]*)\n") do
                seen += 1
                local secs = line:match("^[#-]+%s*dev%-test%-timeout:%s*(%S+)%s*$")
                if secs then
                    return whole_seconds(secs, `The dev-test-timeout of {suite.name}`)
                end
                if seen >= DIRECTIVE_LINES then
                    break
                end
            end
        end
        return default
    end

    -- Describe a bats suite, which reports its cases in TAP
    local function bats_suite(file)
        return {
            name = file,
            file = file,
            argv = { "bats", "--tap", file },
            bats = true,
        }
    end

    -- Describe a suite that is a plain command whose exit code is its result
    local function script_suite(file, argv)
        return { name = file, file = file, argv = argv }
    end

    -- Queue each bats file with TAP output so the cases can be counted
    local suites = {}
    for _, file in ipairs(checks.bats_files(root)) do
        suites[#suites + 1] = bats_suite(file)
    end

    -- Queue each shell test script under bash
    local scripts = { "*_test.sh", "test-*.sh" }
    for _, file in ipairs(checks.find(root, { "tests" }, scripts)) do
        suites[#suites + 1] = script_suite(file, { "bash", file })
    end

    -- Match a path against a folder by whole segments, so tests/a never picks tests/ab
    local function under(path, dir)
        return path == dir or path:sub(1, #dir + 1) == dir .. "/"
    end

    -- Queue each Luau suite through the repo's own runner
    for _, file in ipairs(checks.find(root, { "tests/lua" }, { "*_test.luau" })) do
        suites[#suites + 1] = script_suite(file, { runtime.exe, "-l", "tests/lua/run.luau", file })
    end

    -- Keep only the suites the named paths select, and refuse a path that selects none
    if #paths > 0 then
        local chosen = {}
        for _, arg in ipairs(paths) do
            local path = suitepath.clean(arg)
            local found = false
            for _, suite in ipairs(suites) do
                if under(suite.name, path) then
                    chosen[suite] = true
                    found = true
                end
            end
            if not found then
                command.usage_error(ctx, suitepath.sentence(root, arg))
            end
        end
        local kept = {}
        for _, suite in ipairs(suites) do
            if chosen[suite] then
                kept[#kept + 1] = suite
            end
        end
        suites = kept
    end

    -- Give each suite its serial flag and its timeout
    local default = default_timeout()
    for _, suite in ipairs(suites) do
        suite.serial = SERIAL[suite.name] == true
        suite.timeout = timeout_of(suite, default)
    end

    -- Size the worker pool and start the process supervisor
    local jobs, jobs_source = job_count()
    local supervisor = supervise.new(root)

    -- Say how many suites run and how wide the pool is before the first one starts
    local noun = if #suites == 1 then "suite" else "suites"
    command.say(`Running {#suites} {noun}, {jobs} at a time, set by {jobs_source}.`)
    stdout:flush()

    -- Print a finished suite and count it, treating a bats file that ran no case as skipped
    local function report(suite, code)
        local output = fs.read(suite.out) or ""
        command.say(`> {suite.name}`)
        if suite.bats or output ~= "" then
            command.say((output:gsub("\n$", "")))
        end
        if suite.bats and code == 0 and not ran_a_case(output) then
            code = SKIPPED
        end
        local why = if suite.timed_out then `timed out after {suite.timeout}s` else nil
        record_result(suite.name, code, why, suite.seconds)
    end

    -- Poll the running suites, start more up to the job limit and print results in order
    local function run_all()
        local running, serial_busy, shown, done, polls = 0, false, 0, 0, 0
        local total = #suites
        while done < total do
            polls = polls + 1
            local check_alive = polls % ALIVE_POLLS == 0
            for _, suite in ipairs(suites) do
                if suite.started and not suite.code then
                    suite.code = supervisor:finished(suite, check_alive)
                    if not suite.code and os.monotonic() - suite.started_at > suite.timeout then
                        supervisor:expire(suite)
                        suite.timed_out = true
                        suite.code = 1
                    end
                    if suite.code then
                        suite.seconds = math.floor(os.monotonic() - suite.started_at)
                        running = running - 1
                        done = done + 1
                        serial_busy = serial_busy and not suite.serial
                    end
                end
            end
            for index, suite in ipairs(suites) do
                if running >= jobs then
                    break
                end
                if not suite.started and not (suite.serial and serial_busy) then
                    supervisor:start(index, suite)
                    running = running + 1
                    serial_busy = serial_busy or suite.serial
                end
            end
            while shown < total and suites[shown + 1].code do
                shown = shown + 1
                report(suites[shown], suites[shown].code)
                stdout:flush()
            end
            if done < total then
                os.nap(POLL_SECS)
            end
        end
    end

    -- Stop every child on an error so no suite outlives the run
    local ok, err = pcall(run_all)
    if not ok then
        supervisor:stop_all()
    end
    supervisor:cleanup()
    if not ok then
        if tostring(err):find("interrupted!", 1, true) then
            os.exit(os.SIGNAL_EXIT_BASE + SIGINT)
        end
        error(err, 0)
    end

    -- Summarize the run and say what the laptop could not cover
    command.say(string.format("\n%d passed, %d failed, %d skipped", passed, failed, skipped))

    -- List the slowest suites of a long run, slowest first, breaking ties by discovery order
    if #suites > SLOWEST_SHOWN then
        local ranked = table.clone(suites)
        local position = {}
        for index, suite in ipairs(suites) do
            position[suite] = index
        end
        table.sort(ranked, function(a: any, b: any): boolean
            if a.seconds ~= b.seconds then
                return a.seconds > b.seconds
            end
            return position[a] < position[b]
        end)
        command.say(`\nThe {SLOWEST_SHOWN} slowest suites:`)
        for rank = 1, SLOWEST_SHOWN do
            command.say(`{ranked[rank].name} in {ranked[rank].seconds}s`)
        end
    end
    stdout:flush()
    if os.getuid() ~= 0 or os.name() ~= "Linux" then
        command.note(
            `The real-root cases of tests/dev/root_test.sh and tests/dev/tools_test.sh were skipped. Run \`dev --remote test\` for them.`
        )
    end
    if failed > 0 then
        local words = {}
        for _, name in ipairs(failed_names) do
            words[#words + 1] = if name:find(" ", 1, true) then `'{name}'` else name
        end
        command.say("\nRerun only the failed suites with `dev --remote test -- PATHS`:")
        command.say(table.concat(words, " "))
        stdout:flush()
    end
    return if failed == 0 then 0 else 1, true
end

return execute

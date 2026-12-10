--!nonstrict
-- Strict typing is adopted folder by folder
local checks = require("@lib/devrepo/checks")
local command = require("@dev/command")
local os = require("@dev/os")
local fs = require("@dev/fs")
local runtime = require("@dev/runtime")
local supervise = require("@lib/devrepo/supervise")

local SKIPPED = 3
local SIGINT = 2
local POLL_SECS = 0.1
local ALIVE_POLLS = 50
local DEFAULT_TIMEOUT_SECS = 2400
local DIRECTIVE_LINES = 20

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

---The words that name a suite file or folder. The other words are nextest's.
local function suite_paths(words: { string }): { string }
    local paths = {}
    for _, word in ipairs(words) do
        local is_file = word:find("%.bats$") or word:find("%.sh$") or word:find("%.luau$")
        if word:find("/", 1, true) or is_file then
            paths[#paths + 1] = word
        end
    end
    return paths
end

local function execute(ctx: command.Ctx, words: { string }): (number?, boolean?)
    -- Leave a run that only filters Rust tests to nextest, and say no suite was selected
    local paths = suite_paths(words)
    if #words > 0 and #paths == 0 then
        return 0, false
    end
    command.need("bats", "brew install bats-core")

    -- Keep the tallies the summary and the rerun hint read
    local root = ctx.root
    local stdout = os.stdout
    local passed, failed, skipped = 0, 0, 0
    local failed_names = {}

    -- Count a suite as passed, skipped or failed by its exit code
    local function record_result(name, code, why)
        if why then
            command.say(`FAIL {name} ({why})`)
            failed += 1
            failed_names[#failed_names + 1] = name
        elseif code == 0 then
            command.say(`PASS {name}`)
            passed += 1
        elseif code == SKIPPED then
            command.say(`SKIP {name} (every case skipped)`)
            skipped += 1
        else
            command.say(`FAIL {name}`)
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

    -- Default the pool to CI_CPUS or the core count unless DEV_TEST_JOBS sets it
    local function job_count()
        local set = os.getenv("DEV_TEST_JOBS")
        if set and set ~= "" then
            local jobs = set:match("^%d+$") and tonumber(set)
            if not jobs or jobs < 1 then
                command.die(`DEV_TEST_JOBS must be a whole number of 1 or more, got {set}.`)
            end
            return jobs
        end
        local width = os.getenv("CI_CPUS")
        local ci_jobs = width and width:match("^%d+$") and tonumber(width)
        if ci_jobs and ci_jobs >= 1 then
            return ci_jobs
        end
        local probe = if os.name() == "Darwin" then { "sysctl", "-n", "hw.ncpu" } else { "nproc" }
        local out, code = os.capture(probe, { stderr = "null" })
        local cores = if code == 0 then tonumber(out:match("%d+")) or 1 else 1
        return math.max(cores, 1)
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
    local scripts = { "(", "-name", "*_test.sh", "-o", "-name", "test-*.sh", ")" }
    for _, file in ipairs(checks.find(root, { "tests" }, scripts)) do
        suites[#suites + 1] = script_suite(file, { "bash", file })
    end

    -- Match a path against a folder by whole segments, so tests/a never picks tests/ab
    local function under(path, dir)
        return path == dir or path:sub(1, #dir + 1) == dir .. "/"
    end

    -- Queue each Luau suite through the repo's own runner
    for _, file in ipairs(checks.find(root, { "tests/lua" }, { "-name", "*_test.luau" })) do
        suites[#suites + 1] = script_suite(file, { runtime.exe, "-l", "tests/lua/run.luau", file })
    end

    -- Keep only the suites the named paths select, and refuse a path that selects none
    if #paths > 0 then
        local chosen = {}
        for _, arg in ipairs(paths) do
            local path = arg:gsub("^%./", ""):gsub("/+$", "")
            local found = false
            for _, suite in ipairs(suites) do
                if under(suite.name, path) then
                    chosen[suite] = true
                    found = true
                end
            end
            if not found then
                command.usage_error(ctx, `There is no suite at {arg}.`)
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
    local jobs = job_count()
    local supervisor = supervise.new(root)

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
        record_result(suite.name, code, why)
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

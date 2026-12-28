--!strict
local fs = require("@dev/fs")
local os = require("@dev/os")
local runtime = require("@dev/runtime")
local testenv = require("@dev/testenv")
local testing = require("@dev/testing")

local M = {}

local ran: { [testing.Case]: boolean } = {}

local function clean_up(dirs: { string })
    local keep = os.getenv("DEV_TEST_KEEP") == "1"
    for _, dir in ipairs(dirs) do
        if keep then
            os.stderr:write(`kept {dir}\n`)
        else
            fs.remove(dir, { recursive = true })
        end
    end
end

local function run_case(case: testing.Case): number
    ran[case] = true
    testenv.begin_case()
    local ok, raised = pcall(case.fn)
    clean_up(testenv.drain())
    if ok then
        print("ok - " .. case.name)
        return 0
    end
    local err: unknown = raised
    if type(err) == "table" and getmetatable(err) == testing.Skip then
        -- the metatable is testing.Skip, which only skip() sets
        local skipped = err :: testing.Skipped
        print(`ok - {case.name} # skip {skipped.reason}`)
        return 0
    end
    print("not ok - " .. case.name)
    print("    " .. tostring(err))
    return 1
end

---Run the registered cases from the one after `from` and print each result.
---@param from how many cases to skip, as counted in registration order
---@param only keep the cases whose name contains this text
---@return failed how many cases raised
function M.execute(from: number, only: string?): number
    local failed = 0
    for index, case in ipairs(testing.tests()) do
        if index > from and (not only or case.name:find(only, 1, true)) then
            failed += run_case(case)
        else
            ran[case] = true
        end
    end
    clean_up(testenv.drain_suite())
    return failed
end

---Run the cases a file run with `dev -l` registered and did not already run, after the file has
---finished.
---@return code 1 when a case failed, 0 when all passed, nil when no case was left to run
function M.finish(): number?
    local pending = false
    local failed = 0
    for _, case in ipairs(testing.tests()) do
        if not ran[case] then
            pending = true
            failed += run_case(case)
        end
    end
    clean_up(testenv.drain_suite())
    if not pending then
        return nil
    end
    return if failed == 0 then 0 else 1
end

---Run every `*_test.luau` file under a project's `.dev/tests`.
---@param root absolute path of the project root
---@return code 1 when a case failed or a file failed to load, else 0
function M.run(root: string): number
    local dir = root .. "/.dev/tests"
    if not fs.is_dir(dir) then
        print("SKIP .dev/tests (none)")
        return 0
    end
    local names, message, reason = fs.list(dir)
    if not names then
        print("not ok - list .dev/tests")
        if reason == fs.Reason.LIST then
            message = "Cannot list " .. dir .. "."
        end
        print("    " .. tostring(message))
        return 1
    end
    local failed = 0
    for _, name in ipairs(names) do
        if name:find("_test%.luau$") then
            local from = #testing.tests()
            local ok, err = pcall(runtime.dofile, dir .. "/" .. name)
            if ok then
                failed = failed + M.execute(from)
            else
                failed = failed + 1
                print("not ok - load " .. name)
                print("    " .. tostring(err))
            end
        end
    end
    return if failed == 0 then 0 else 1
end

return M

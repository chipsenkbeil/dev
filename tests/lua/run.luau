--!nonstrict
-- Strict typing is adopted folder by folder.
local os = require("@dev/os")
local runtime = require("@dev/runtime")

local testrun = require("@dev/testrun")

local file = arg[1]
local only = arg[2]
if not file then
    os.stderr:write("usage: dev -l tests/lua/run.luau <file> [name]\n")
    os.exit(2)
end

runtime.dofile(file)

os.exit(testrun.execute(0, only) == 0 and 0 or 1)

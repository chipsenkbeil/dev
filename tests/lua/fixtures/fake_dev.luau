--!nonstrict
-- Strict typing is adopted folder by folder.
local os = require("@dev/os")
local runtime = require("@dev/runtime")

local here = arg[0]:match("^(.*)/fixtures/[^/]*$") or "."
runtime.dofile(here .. "/fake_env.luau")

local parsed, message = runtime.parse_globals({ table.unpack(arg) })
if not parsed then
    os.stderr:write(message, "\n")
    os.exit(2)
end
os.exit(require("@dev/cli").main(parsed))

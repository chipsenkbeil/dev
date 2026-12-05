--!nonstrict
-- Strict typing is adopted folder by folder.
local cli = require("@dev/cli")
local os = require("@dev/os")
local runtime = require("@dev/runtime")

local repo = arg[0]:match("^(.*)/tests/dev/fixtures/[^/]*$") or "."
runtime.dofile(repo .. "/tests/lua/fake_env.luau")

local parsed, message = runtime.parse_globals({ table.unpack(arg) })
if not parsed then
    os.stderr:write(message, "\n")
    os.exit(2)
end
os.exit(cli.main(parsed))

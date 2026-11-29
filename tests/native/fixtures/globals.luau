--!nonstrict
-- Strict typing is adopted folder by folder.
local globals = require("@dev/globals")
local runtime = require("@dev/runtime")
runtime.assets("docs")
print(globals.level, #globals.args, globals.remote, runtime.version)

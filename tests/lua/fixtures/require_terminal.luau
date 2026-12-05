--!nonstrict
-- Strict typing is adopted folder by folder.
local os = require("@dev/os")

local ui = require("@dev/ui")
ui.require_terminal(ui.context(), { command = "dev connect", missing = "box", hint = "a box name" })
os.stdout:write("reached\n")

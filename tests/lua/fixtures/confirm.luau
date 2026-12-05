--!nonstrict
-- Strict typing is adopted folder by folder.
local os = require("@dev/os")

local ui = require("@dev/ui")

local yes =
    ui.confirm(ui.context(), arg[1] or "Delete box?", arg[2] or "Its projects are archived first.")
os.exit(yes and 0 or 1)

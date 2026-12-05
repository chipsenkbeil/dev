--!nonstrict
-- Strict typing is adopted folder by folder.
local os = require("@dev/os")

local ui = require("@dev/ui")

os.exit(ui.spin(ui.context(), "Working", { table.unpack(arg) }))

--!nonstrict
-- Strict typing is adopted folder by folder.
local os = require("@dev/os")

local ui = require("@dev/ui")

local code, out = ui.spin(ui.context(), "Working", { table.unpack(arg) }, { capture = true })
print("[" .. out .. "]")
os.exit(code)

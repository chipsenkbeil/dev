--!nonstrict
-- Strict typing is adopted folder by folder.
local os = require("@dev/os")

os.exit(os.run({ table.unpack(arg) }))

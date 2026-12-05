--!nonstrict
-- Strict typing is adopted folder by folder.
local os = require("@dev/os")

for _, name in ipairs(arg) do
    os.stdout:write(name, "=", os.getenv(name) or "<unset>", "\n")
end

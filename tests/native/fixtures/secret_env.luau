--!nonstrict
-- Strict typing is adopted folder by folder.
local secret = require("@dev/secret")

local value, reason = secret.get("env:" .. arg[1])
print(value == nil, reason)

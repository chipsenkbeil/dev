--!nonstrict
-- Strict typing is adopted folder by folder.
local secret = require("@dev/secret")

local value, reason = secret.get(arg[1])
print(value == nil, reason)
local stored, why = secret.set(arg[1], arg[2])
print(stored == nil, why)

--!nonstrict
-- Strict typing is adopted folder by folder.
local runtime = require("@dev/runtime")
runtime.assets("nowhere")
local reexport = require("./lib/reexport")
local calls = require("./lib/calls")
print(reexport.twice(calls.one()), calls.name, reexport == calls)

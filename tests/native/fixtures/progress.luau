--!nonstrict
-- Strict typing is adopted folder by folder.
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local http = require("@dev/http")
local progress = require("@dev/progress")

local mode = arg[1]

if mode == "steps" then
    local step = progress.start("copy", { total = 3 })
    step:add(1)
    step:update(2)
    step:add(1)
    step:finish("done")
elseif mode == "say" then
    local step = progress.start("copy", { total = 3, unit = "bytes" })
    dev_os.stdout:write("hello\n")
    step:update(3)
    step:finish()
elseif mode == "download" then
    local dir = assert(fs.mktemp({ prefix = "progress-fixture", dir = true }))
    assert(fs.write(dir .. "/in.bin", string.rep("x", 2048)))
    local step = progress.start("fetch", { unit = "bytes" })
    local ok, reply = pcall(http.download, {
        url = "file://" .. dir .. "/in.bin",
        path = dir .. "/out.bin",
        progress = step,
    })
    fs.remove(dir, { recursive = true })
    assert(ok and reply.status == 200, tostring(reply))
    step:finish()
end

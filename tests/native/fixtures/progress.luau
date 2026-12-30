--!nonstrict
-- Strict typing is adopted folder by folder.
local os = require("@dev/os")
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
    os.stdout:write("hello\n")
    step:update(3)
    step:finish()
elseif mode == "details" then
    local step = progress.start("work")
    step:detail("one")
    step:detail("two")
    step:finish("ok")
elseif mode == "spin" then
    local step = progress.start("work")
    step:detail("fetching index")
    step:finish("ok")
elseif mode == "failing" then
    local step = progress.start("work")
    for number = 1, 12 do
        step:detail(`d{number}`)
    end
    step:fail("boom")
elseif mode == "out" then
    local step = progress.start("work")
    step:detail("one")
    os.stdout:write("data\n")
    step:finish("ok")
elseif mode == "outbare" then
    os.stdout:write("data\n")
elseif mode == "pipe" then
    local step = progress.start("pipe", { unit = arg[3] or "bytes" })
    local from_code, to_code = os.pipe(
        { "head", "-c", arg[2], "/dev/zero" },
        { "sh", "-c", "cat > /dev/null" },
        { progress = step }
    )
    step:finish()
    os.stdout:write(from_code, " ", to_code, "\n")
elseif mode == "early" then
    local step = progress.start("early", { unit = "items" })
    local from_code, to_code = os.pipe({ "yes" }, { "sh", "-c", "exit 5" }, { progress = step })
    step:finish()
    os.stdout:write(from_code, " ", to_code, "\n")
elseif mode == "dropped" then
    local step = progress.start("dropped", { unit = "bytes" })
    local from_code, to_code = os.pipe(
        { "head", "-c", "50000000", "/dev/zero" },
        { "sh", "-c", "head -c 1048576 > /dev/null; exit 5" },
        { progress = step }
    )
    step:finish()
    os.stdout:write(from_code, " ", to_code, "\n")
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

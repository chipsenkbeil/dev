--!nonstrict
-- Strict typing is adopted folder by folder.
local fs = require("@dev/fs")
local host = require("@dev/host")
local os = require("@dev/os")
local runtime = require("@dev/runtime")

local failed = false
local function check(name, fn)
    local ok, err = pcall(fn)
    if not ok then
        failed = true
        print(`FAIL {name}: {tostring(err)}`)
    else
        print(`ok   {name}`)
    end
end

-- Only Windows has a Git Bash and a pwsh to prove, and the Linux suites cover the rules there
if os.name() ~= host.Kernel.WINDOWS then
    return
end

-- Make a project that holds one command file, and a data file the command reads
local root = assert(fs.mktemp({ prefix = "shell-test", dir = true }))
local commands = root .. "/.dev/commands"
assert(fs.mkdir(commands, { parents = true }))
assert(fs.write(root .. "/data.txt", "from a file\n"))
local greet = table.concat({
    "#!/usr/bin/env bash",
    "# Read a file.",
    "uname -o",
    'cat "$1"',
    "",
}, "\n")
local say = table.concat({ "# Say the words.", "Write-Output ($args -join ',')", "" }, "\n")
assert(fs.write(commands .. "/greet.sh", greet))
assert(fs.write(commands .. "/say.ps1", say))

local function dev(args)
    local argv = { runtime.exe }
    for _, word in ipairs(args) do
        argv[#argv + 1] = word
    end
    return os.capture(argv, { cwd = root, stderr = "stdout", env = { DEV_REMOTE = "0" } })
end

check("a .sh command lists and runs through Git Bash on a Windows path", function()
    -- Expect the command in dev help although a Windows file has no exec bit
    local help = dev({ "help" })
    assert(help:find("greet", 1, true), help)

    -- Run it on a path with backslashes and expect an MSYS shell that read the file
    local path = fs.realpath(root .. "/data.txt"):gsub("/", "\\")
    local out, code = dev({ "greet", path })
    assert(code == 0, out)
    assert(out:find("Msys", 1, true), out)
    assert(out:find("from a file", 1, true), out)
end)

check("a .ps1 command runs through pwsh with its words", function()
    -- Run it with two words and expect pwsh to have joined them
    local out, code = dev({ "say", "a", "b" })
    assert(code == 0, out)
    assert(out:find("a,b", 1, true), out)
end)

fs.remove(root, { recursive = true })

if failed then
    os.exit(1)
end

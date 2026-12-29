--!strict
local command = require("@dev/command")
local os = require("@dev/os")
local lintset = require("@dev/lintset")

local M = {}

local BINARY = "luau-lsp"
local INSTALL = "Install it with `dev tools install luau-lsp`."

---Say whether a line is luau-lsp's own log noise and no finding.
local function is_log(line: string): boolean
    return line:find("^%[INFO%] ") ~= nil or line:find("^%[WARN%] No definitions file") ~= nil
end

---Type-check the project's `.luau` files with `luau-lsp analyze`.
---
---The findings print as luau-lsp wrote them, minus its log lines, and the exit code is luau-lsp's.
---The `dev` alias of the project's `.luaurc` gives the files their declarations of the dev modules.
---A project with no `.luau` file passes, and a machine with no luau-lsp is refused.
---@param ctx the command's context
function M.run(ctx: command.Ctx): number
    command.need(BINARY, INSTALL)
    local files = lintset.new(ctx):files({ "*.luau" }, { hidden = true })
    if #files == 0 then
        command.say("No .luau file lies under the project root. Nothing to check.")
        return 0
    end
    table.sort(files)
    local base = { BINARY, "analyze", "--platform=standard" }
    local folder = lintset.dev_alias(ctx.root)
    if folder then
        table.insert(base, "--ignore")
        local bare = folder:gsub("^%./", "")
        table.insert(base, `{bare}/**`)
    end
    local argv = lintset.with_files(base, files)
    command.show(ctx, argv)
    local out, code = os.capture(argv, { cwd = ctx.root, stderr = "stdout" })
    local findings: { string } = {}
    for line in out:gmatch("[^\n]+") do
        if not is_log(line) then
            findings[#findings + 1] = line
        end
    end
    command.relay(table.concat(findings, "\n"))
    return code or 1
end

return M

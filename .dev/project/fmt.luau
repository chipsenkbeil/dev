--!nonstrict
-- Strict typing is adopted folder by folder
local checks = require("@lib/devrepo/checks")
local dev_command = require("@dev/command")
local dev_os = require("@dev/os")

return function(ctx: dev_command.Ctx): number?
    local files = {}
    for _, file in ipairs(checks.lua_files(ctx.root)) do
        if not file:find("^%.dev/") and not file:find("^%.ci/") then
            files[#files + 1] = file
        end
    end
    if #files == 0 then
        return 0
    end
    dev_command.need("stylua", "brew install stylua")
    local prefix = { "stylua", "--config-path", "stylua.toml" }
    return dev_os.run(checks.with_files(prefix, files), { cwd = ctx.root })
end

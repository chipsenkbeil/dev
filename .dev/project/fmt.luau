--!nonstrict
-- Strict typing is adopted folder by folder
local checks = require("@lib/devrepo/checks")
local command = require("@dev/command")
local lintset = require("@dev/lintset")
local os = require("@dev/os")

return function(ctx: command.Ctx): number?
    local ok, err = checks.fix_summary_periods(lintset.new(ctx), ctx.root)
    if not ok then
        command.die(err)
    end
    local files = {}
    for _, file in ipairs(checks.lua_files(ctx.root)) do
        if not file:find("^%.dev/") and not file:find("^%.ci/") then
            files[#files + 1] = file
        end
    end
    if #files == 0 then
        return 0
    end
    command.need("stylua", "Install stylua and put it on PATH.")
    local prefix = { "stylua", "--config-path", "stylua.toml" }
    return os.run(checks.with_files(prefix, files), { cwd = ctx.root })
end

--!nonstrict
-- Strict typing is adopted folder by folder
local checks = require("@lib/devrepo/checks")
local command = require("@dev/command")
local os = require("@dev/os")

local function reflow_docs(root: string)
    -- Leave the docs alone under a dev that predates the reflow
    local loaded, markdown = pcall(require, "@dev/lintset/markdown")
    if not loaded then
        command.say("Skipped the doc reflow. This dev has no `@dev/lintset/markdown`.")
        return
    end

    -- Refill each paragraph the doc width check would fail
    for _, file in ipairs(checks.doc_files(root)) do
        if not markdown.skipped(root, file) then
            local ok, err = markdown.fix_reflow(root, file, checks.DOC_COLUMNS)
            if not ok then
                command.die(tostring(err))
            end
        end
    end
end

return function(ctx: command.Ctx): number?
    reflow_docs(ctx.root)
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

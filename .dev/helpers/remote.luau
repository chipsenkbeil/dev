--!nonstrict
-- Strict typing is adopted folder by folder.
local command = require("@dev/command")
local remote = require("@dev/remote")
local suitepath = require("@lib/devrepo/suitepath")

local PIPELINES = { soak = "soak" }
local USAGE = 2

return function(run: remote.Run)
    local opts = { verbosity = run.verbose }
    if #run.words == 1 then
        opts.pipeline = PIPELINES[run.words[1]]
    end

    -- Refuse a missing suite path here, before ci queues a run that only fails on it
    if #run.words == 1 and run.words[1] == "test" then
        local missing = suitepath.refusal(run.root, run.args)
        if missing then
            command.note(`dev test: {missing}`)
            return USAGE
        end
    end
    return remote.ci_runner(run, opts)
end

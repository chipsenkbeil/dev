--!nonstrict
-- Strict typing is adopted folder by folder.
local os = require("@dev/os")
local source = require("@dev/pkg/source")

os.exit(source.main({
    tool = "bats",
    binary = "bats",
    needs = { "bash" },
    build = function(prefix)
        return { { "bash", "./install.sh", prefix } }
    end,
}, arg))

--!nonstrict
-- Strict typing is adopted folder by folder.
local os = require("@dev/os")

local script = table.concat({
    "n=0",
    "sleep 30 &",
    "sleeper=$!",
    [[trap 'n=$((n + 1)); echo "int $n" >> "$1"; kill "$sleeper"' INT]],
    [[echo ready >> "$1"]],
    [[if [ -n "$2" ]; then kill -INT "$PPID"; fi]],
    [[wait "$sleeper"]],
    [[echo "count $n" >> "$1"]],
}, "\n")

os.run({ "sh", "-c", script, "sh", os.getenv("DEV_TEST_LOG"), os.getenv("DEV_TEST_SELF") or "" }, {
    stdout = "null",
})
os.stdout:write("not interrupted\n")

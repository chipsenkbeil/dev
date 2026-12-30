--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq = testing.test, testing.eq
local fs = require("@dev/fs")
local runtime = require("@dev/runtime")

local REPO = arg[0]:match("^(.*)/tests/lua/") or "."

-- Run a pipeline's lint job against a recording ci and return the commands it ran
local function lint_steps(file)
    local steps = {}
    local fake = {
        args = {},
        sh = function(command: string)
            steps[#steps + 1] = command
        end,
    }
    local previous = _G.ci
    _G.ci = fake
    local ok, err = pcall(function()
        local pipeline = runtime.dofile(`{REPO}/.ci/{file}`)
        pipeline.jobs.lint.run()
    end)
    _G.ci = previous
    assert(ok, err)
    return steps
end

-- Return the index of the first step that contains the text
local function find_step(steps, text)
    for index, step in ipairs(steps) do
        if step:find(text, 1, true) then
            return index
        end
    end
    return nil
end

test("the ci lint job installs the pinned stylua", function()
    for _, file in ipairs({ "jobs.lua", "trunk.lua" }) do
        local steps = lint_steps(file)
        local step = find_step(steps, "read -r version sha < .dev/stylua-version")
        local lint = find_step(steps, "dev lint")
        assert(step, `{file} installs no pinned stylua: {table.concat(steps, " | ")}`)
        assert(lint, `{file} runs no dev lint step`)
        assert(step < lint, `{file} installs stylua after the lint step`)

        -- Require each part, chained with && so a failed download or sum stops the install
        local parts = {
            'grep -qx "stylua $version" || {',
            "releases/download/v$version/stylua-linux-x86_64.zip && echo",
            "sha256sum -c - && mkdir -p",
            '"$HOME/.cargo/bin" && unzip -o -q "$tmp/stylua.zip"',
        }
        local from = 1
        for _, part in ipairs(parts) do
            local at = steps[step]:find(part, from, true)
            assert(at, `{file} install lacks {part}`)
            from = at
        end
    end
end)

test("the pinned stylua version is a release number and its sha256", function()
    local pin = fs.read(`{REPO}/.dev/stylua-version`)
    assert(pin, "the .dev/stylua-version file is missing")
    eq(pin:match("^%d+%.%d+%.%d+ " .. ("%x"):rep(64) .. "\n$"), pin)
end)

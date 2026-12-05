--!nonstrict
-- Strict typing is adopted folder by folder.
local dev_command = require("@dev/command")
local dev_os = require("@dev/os")
local dev_text = require("@dev/text")
local fs = require("@dev/fs")
local releasefile = require("@dev/releasefile")
local runtime = require("@dev/runtime")

local LAUNCHER = "init/embed-launcher.sh"

---The mode of the pin file, 0644.
local PIN_MODE = 420

local M = {}

---Tell whether `tag` is a name the launcher accepts as a pin.
---@param tag the tag given with `--tag`
---@return whether it looks like `vMAJOR.MINOR.PATCH`, with an optional pre-release
function M.valid_tag(tag: string): boolean
    return tag:match("^v%d+%.%d+%.%d+[%w%.%-]*$") ~= nil
end

---Read the release tag a `--version` line names.
---@param printed what `dev --version` prints, such as `dev v0.2.0`
---@return the release tag, nil for a build that has no release tag behind it
function M.release_tag(printed: string): string?
    local tag = printed:gsub("^dev%s+", ""):gsub("%s+$", "")
    if M.valid_tag(tag) then
        return tag
    end
    return nil
end

---Write the launcher and the pin into `dir`.
---@param dir the project folder
---@param tag_flag the tag given with `--tag`
---@return the exit code
function M.run(dir: string, tag_flag: string?): number
    -- Refuse a DIR that is not a folder
    if not fs.is_dir(dir) then
        dev_command.die(`{dir} is not a directory.`)
    end

    -- Pick the release to pin
    local tag = tag_flag
    if tag == nil then
        local printed = dev_os.capture({ runtime.exe, "--version" }, { stderr = "null" })
        tag = M.release_tag(printed)
        if tag == nil then
            dev_command.die(
                "This dev has no release tag, so name the release to pin with --tag, as in --tag v0.1.0."
            )
        end
    elseif not M.valid_tag(tag) then
        dev_command.die(`{tag} is not a release tag such as v0.1.0.`)
    end

    -- Write both files by rename, so a link left in place is replaced and never followed
    local launcher = assert(runtime.asset(LAUNCHER), `cannot read {LAUNCHER}`)
    local home = `{dir}/vendor/dev`
    local ok, why = fs.mkdir(`{home}/bin`, { parents = true })
    if not ok then
        dev_command.die(dev_text.sentence(`Could not make {home}/bin: {why}`))
    end
    local wrote, wrote_why = fs.write(`{home}/VERSION`, tag .. "\n", {
        atomic = true,
        mode = PIN_MODE,
    })
    if not wrote then
        dev_command.die(dev_text.sentence(`Could not write {home}/VERSION: {wrote_why}`))
    end
    wrote, wrote_why = fs.write(`{home}/bin/dev`, launcher, {
        atomic = true,
        mode = releasefile.EXECUTABLE_MODE,
    })
    if not wrote then
        dev_command.die(dev_text.sentence(`Could not write {home}/bin/dev: {wrote_why}`))
    end
    assert(fs.chmod(`{home}/bin/dev`, releasefile.EXECUTABLE_MODE))
    dev_command.say(`Pinned dev {tag} in {home}. Run {home}/bin/dev in place of dev.`)
    return 0
end

return M

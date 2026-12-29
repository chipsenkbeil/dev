--!nonstrict
-- Strict typing is adopted folder by folder.
local os = require("@dev/os")
local fs = require("@dev/fs")

local uid = os.getenv("FAKE_UID")
if uid and os.getuid() ~= 0 then
    os.getuid = function()
        return tonumber(uid)
    end
end

local name = os.getenv("FAKE_OS")
if name then
    os.name = function()
        return name
    end
end

local hidden = os.getenv("FAKE_HIDE")
if hidden then
    local which = os.which
    os.which = function(tool: string)
        if (" " .. hidden .. " "):find(" " .. tool .. " ", 1, true) then
            return nil
        end
        return which(tool)
    end
end

local pick = os.getenv("FAKE_PICK")
if pick then
    local ui = require("@dev/ui")
    local picker = require("@dev/ui/picker")
    local queue = {}
    for word in pick:gmatch("%S+") do
        queue[#queue + 1] = word
    end
    local used = 0
    picker.run = function(_: ui.Context, items: { picker.Item }, opts: picker.Opts)
        -- Log the picker and its rows when asked
        local log = os.getenv("PICK_LOG")
        if log then
            local lines = { "picker title=" .. opts.title .. " auto=" .. tostring(opts.auto) }
            if opts.note then
                lines[1] ..= " note=" .. opts.note
            end
            if opts.initial then
                lines[1] ..= " initial=" .. opts.initial
            end
            lines[1] ..= "\n"
            for _, item in ipairs(items) do
                local line = item.value .. "\t" .. table.concat(item.cells, "\t")
                if item.disabled then
                    line ..= "\t!" .. item.disabled
                end
                lines[#lines + 1] = line .. "\n"
            end
            assert(fs.append(log, table.concat(lines)))
        end

        -- Cancel the picker when told to
        if pick == "CANCEL" then
            return nil
        end

        -- Answer a series of single pickers one word at a time
        if not opts.multi and #queue > 1 then
            used = used + 1
            return queue[used]
        end

        -- Answer a multi picker with every word and the toggles
        if opts.multi then
            local values, toggles = {}, {}
            for word in pick:gmatch("%S+") do
                values[#values + 1] = word
            end
            for word in (os.getenv("FAKE_PICK_TOGGLES") or ""):gmatch("%S+") do
                toggles[#toggles + 1] = word
            end
            return { values = values, toggles = toggles }
        end

        -- Answer a lone single picker with the word
        return pick
    end
end

local tty = os.getenv("FAKE_TTY")
if tty then
    require("@dev/cmd/box").interactive = function()
        return tty == "1"
    end
    local real_isatty = os.isatty
    os.isatty = function(fd: number)
        if fd == 0 then
            return tty == "1"
        end
        return real_isatty(fd)
    end
end

if os.getenv("FAKE_SAFE_EXE") then
    require("@dev/cmd/tools").unsafe_binary = function()
        return nil
    end
end

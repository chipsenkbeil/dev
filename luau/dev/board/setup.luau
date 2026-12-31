--!strict
local core = require("@dev/board/core")
local config = require("@dev/config")
local os = require("@dev/os")
local fs = require("@dev/fs")
local toml = require("@dev/toml")
local vcs = require("@dev/vcs")
local command = require("@dev/command")

---The settings and checks `dev board init` and the first board of a project share.
local M = { NAME_CHARS = 100, NAME_PATTERN = '^[^%c"\\]+$' }

---Report whether the project's config has a `[board]` section.
---@param root the project root
---@return whether the section exists
function M.has_section(root: string): boolean
    local text = fs.exists(root .. "/.dev/config.toml") and fs.read(root .. "/.dev/config.toml")
    local tree = text and toml.parse(text)
    return type(tree) == "table" and tree.board ~= nil
end

---Report whether a name can name a board.
---@param name the candidate
---@return whether it is 1 to 100 characters, with no control character, quote or backslash
function M.valid_name(name: unknown): boolean
    return type(name) == "string"
        and #name > 0
        and #name <= M.NAME_CHARS
        and name:find(M.NAME_PATTERN) ~= nil
end

---Read the board's name from the config and the `--name` flag, or die.
---@param ctx the command context
---@param flags the parsed flags
---@return the board's name
---@return whether the project has no `[board]` section yet
function M.board_name(ctx: command.Ctx, flags: { [string]: string }): (string, boolean)
    local backend = config.get(ctx.root, "board.backend")
    local name: unknown = config.get(ctx.root, "board.name")
    if backend == nil and M.has_section(ctx.root) then
        command.die('The `[board]` section needs `backend = "pomb"` in `.dev/config.toml`.')
    end
    if backend ~= nil and backend ~= core.Backend.POMB then
        command.die(
            'The `backend` setting of `[board]` must be "pomb" or "local" in `.dev/config.toml`.'
        )
    end
    local asked = flags["--name"]
    if backend == nil then
        if not asked then
            command.die(
                "This project has no `[board]` section. Pass `--name N` to make a board and write it."
            )
        end
        name = asked
    else
        name = name or fs.basename(ctx.root)
        if asked and asked ~= name then
            command.usage_error(
                ctx,
                "--name " .. asked .. " is not the [board] name " .. tostring(name)
            )
        end
    end
    local valid = if type(name) == "string" and M.valid_name(name)
        then name
        else command.die(
            "The board's name must be 1 to 100 characters with no quote or backslash."
        )
    return valid, backend == nil
end

---Append a `[board]` section for a Pomb board to the project's config.
---@param root the project root
---@param name the board's name
---@return whether the section was written, nil when the write failed
---@return the system's text when the write failed
function M.write_section(root: string, name: string): (true?, string?)
    local path = root .. "/.dev/config.toml"
    local existing = fs.exists(path) and fs.read(path) or ""
    local gap = existing == "" and "" or (existing:sub(-1) == "\n" and "\n" or "\n\n")
    local section = '[board]\nbackend = "pomb"\nname = ' .. string.format("%q", name) .. "\n"
    assert(toml.parse(existing .. gap .. section), ".dev/config.toml would not parse")
    local ok: boolean? = true
    local message: string? = nil
    if not fs.is_dir(root .. "/.dev") then
        ok, message = fs.mkdir(root .. "/.dev")
    end
    if ok then
        ok, message = fs.write(path, existing .. gap .. section)
    end
    if not ok then
        return nil, tostring(message)
    end
    return true, nil
end

local function without_comment(line: string): string
    local bare = line:gsub("%s*#.*$", "")
    return (bare:gsub("%s+$", ""))
end

local function is_header(line: string): boolean
    return without_comment(line):find("^%s*%[.*%]$") ~= nil
end

local function is_board_header(line: string): boolean
    return without_comment(line):find("^%s*%[%s*board%s*%]$") ~= nil
end

local function is_owned_key(line: string): boolean
    return line:find("^%s*backend%s*=") ~= nil or line:find("^%s*name%s*=") ~= nil
end

---Rewrite the `backend` and `name` keys of the `[board]` table in the project's config, keeping
---every other key, every `[board.*]` subtable and every other table.
---@param root the project root
---@param name the board's name
---@param dry whether nothing may be written
---@return whether the keys were written, or would be on a dry run, nil when they were not
---@return why they were not written
function M.rewrite_section(root: string, name: string, dry: boolean): (true?, string?)
    -- Read the config as it is
    local path = root .. "/.dev/config.toml"
    local existing = fs.read(path) or ""

    -- Replace the two keys inside the table, and copy every other line as it is
    local lines: { string } = {}
    local found = false
    local inside = false
    for line in (existing .. "\n"):gmatch("([^\n]*)\n") do
        if is_board_header(line) and not found then
            found = true
            inside = true
            lines[#lines + 1] = line
            lines[#lines + 1] = 'backend = "pomb"'
            lines[#lines + 1] = "name = " .. string.format("%q", name)
        elseif inside and is_header(line) then
            inside = false
            lines[#lines + 1] = line
        elseif not (inside and is_owned_key(line)) then
            lines[#lines + 1] = line
        end
    end
    if not found then
        return nil, "the file has no plain [board] table header"
    end

    -- Write the file only when it still parses with the new name
    local text = table.concat(lines, "\n")
    local tree = toml.parse(text)
    local board = type(tree) == "table" and tree.board
    if type(board) ~= "table" or board.name ~= name then
        return nil, "the file would not parse with the new [board] table"
    end
    if not dry then
        local ok, message = fs.write(path, text)
        if not ok then
            return nil, tostring(message)
        end
    end
    return true, nil
end

---Name this machine.
---@return the short hostname
function M.host(): string
    return (os.capture({ "hostname", "-s" }, { stderr = "null" }):gsub("%s+$", ""))
end

---Read the stages whose columns the limit group holds, or die when the list is not valid.
---@param ctx the command context
---@return the stage words in the config's order, nil when the config names none
function M.config_limit_stages(ctx: command.Ctx): { string }?
    local stages = config.get(ctx.root, "board.limits.stages")
    if stages == nil then
        return nil
    end
    if type(stages) ~= "table" then
        command.die(
            "The `stages` setting of `[board.limits]` must be a list of stage words in `.dev/config.toml`."
        )
    end
    local known: { [string]: boolean } = {}
    for _, stage in ipairs(core.STAGES) do
        known[stage] = true
    end
    local seen: { [string]: boolean } = {}
    local words: { string } = {}

    -- A decoded config list holds anything, and each item is checked as it is read
    for _, stage in ipairs(stages :: { unknown }) do
        if stage == core.WAITING_STAGE then
            command.die(
                "The stage `waiting` in the `stages` setting of `[board.limits]` has no limit in `.dev/config.toml`."
            )
        elseif type(stage) == "string" and known[stage] then
            seen[stage] = true
            words[#words + 1] = stage
        else
            command.die(
                `The stage \`{stage}\` in the \`stages\` setting of \`[board.limits]\` is not a stage word in \`.dev/config.toml\`.`
            )
        end
    end
    if not seen.progress then
        command.die(
            "The `stages` setting of `[board.limits]` must list the stage `progress` in `.dev/config.toml`."
        )
    end
    return words
end

---Read the lanes the project's config names, or die when they are not a list of names.
---@param ctx the command context
---@return the lane names
function M.config_lanes(ctx: command.Ctx): { string }
    local lanes = config.get(ctx.root, "board.lanes")
    if lanes == nil then
        return {}
    end
    local names: { string } = {}
    local ok = type(lanes) == "table"
    if type(lanes) == "table" then
        -- A decoded config list holds anything, and each item is checked as it is read
        for _, lane in ipairs(lanes :: { unknown }) do
            ok = ok and type(lane) == "string" and lane ~= ""
            if type(lane) == "string" then
                names[#names + 1] = lane
            end
        end
    end
    if not ok then
        command.die(
            "The `lanes` setting of `[board]` must be a list of lane names in `.dev/config.toml`."
        )
    end
    return names
end

local function private_project(root: string): boolean
    local backend = vcs.backend(root)
    if not backend then
        return true
    end
    local origin = vcs.config(root, backend, "remote.origin.url")
    if origin == "" then
        return true
    end
    if not origin:find("github.com", 1, true) then
        return false
    end
    local out, code = os.capture(
        { "gh", "repo", "view", "--json", "isPrivate", "-q", ".isPrivate" },
        { cwd = root, stderr = "null" }
    )
    return code == 0 and out:find("^true") ~= nil
end

---Make the board of a private project that has none, or die when the project may be public.
---@param ctx the command context
---@param init_board runs `dev board init` and returns its exit code
function M.ensure_board(ctx: command.Ctx, init_board: (command.Ctx) -> number)
    if config.get(ctx.root, "board.backend") ~= nil then
        return
    end
    if not private_project(ctx.root) then
        command.die(
            "This project has no board and is public or not known to be private, so dev makes none. Once it is known to be private, `dev board init --name N` makes one."
        )
    end
    local name = fs.basename(ctx.root)
    print("This project is private and has no board. Making " .. name .. ".")
    local making = table.clone(ctx)
    making.argv = { "--name", name }
    local code = init_board(making)
    if code ~= 0 then
        os.exit(code)
    end
end

return M

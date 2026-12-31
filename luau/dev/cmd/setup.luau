--!strict
local pomb = require("@dev/board/pomb")
local config = require("@dev/config")
local os = require("@dev/os")
local fs = require("@dev/fs")
local http = require("@dev/http")
local json = require("@dev/json")
local luautypes = require("@dev/luautypes")
local pipelines = require("@dev/pipelines")
local project = require("@dev/project")
local vcs = require("@dev/vcs")
local command = require("@dev/command")
local shape = require("@dev/shape")
local text = require("@dev/text")
local setup = require("@dev/board/setup")

local BOARD_SECONDS = 5
local BOARD_REFUSED = 401
local LIB_FOLDER = "./.dev/lib"
---The folders `workspace.library` of a `.luarc.json` must list.
local LUARC_LIBRARY = { luautypes.FOLDER .. "/luals", ".dev/lib" }

local M = {}

type Run = {
    ---the command's context
    ctx: command.Ctx,
    ---the project root
    root: string,
    ---whether nothing may be written
    dry: boolean,
    ---whether a file the command owns is overwritten
    force: boolean,
    ---the project's name
    name: string,
    ---the command that adds a remote, `jj git remote add` or `git remote add`
    hint: string,
    ---what is left for the owner
    human: { string },
}

---What `write_luaurc`, `write_luarc` or `write_jobs` did to the file. A file that was missing is
---`created`, one that held other content and was changed is `refreshed`, and one that was not
---changed is `kept` or `left`, with the reason in the second result.
export type Outcome = "created" | "kept" | "refreshed" | "left"

local function created(item: string)
    command.say("created: " .. item)
end

local function refreshed(item: string)
    command.say("refreshed: " .. item)
end

local function kept(item: string, reason: string)
    command.say(`kept: {item} ({reason})`)
end

local function leave(run: Run, item: string)
    run.human[#run.human + 1] = item
end

local function run_or_exit(run: Run, argv: { string }, opts: os.RunOpts?)
    command.show(run.ctx, argv)
    local code = os.run(argv, opts)
    if code ~= 0 then
        os.exit(code or 1)
    end
end

local function has(list: { string }, want: string): boolean
    for _, item in ipairs(list) do
        if item == want then
            return true
        end
    end
    return false
end

local function init_vcs(run: Run)
    local root = run.root
    if vcs.backend(root) == vcs.JJ then
        run.hint = "jj git remote add"
        kept(".jj", "exists")
    elseif fs.is_file(root .. "/.git") then
        run.hint = "git remote add"
        kept(".jj", "this is a git worktree, colocate jj in the main checkout")
    else
        if fs.exists(root .. "/.git") then
            kept(".git", "exists")
        else
            if not run.dry then
                run_or_exit(run, { "git", "-C", root, "init", "-q" })
            end
            created(".git")
        end
        if os.which("jj") then
            run.hint = "jj git remote add"
            if not run.dry then
                run_or_exit(
                    run,
                    { "jj", "git", "init", "--colocate" },
                    { cwd = root, stdout = "null", stderr = "null" }
                )
            end
            created(".jj")
        else
            run.hint = "git remote add"
            kept(".jj", "jj not installed, git only")
        end
    end
end

---Add the aliases `lib` for `.dev/lib` and `dev` for the declarations folder to a project's
---`.luaurc`, keeping every key already there.
---
---An existing file is read as plain JSON and written back as compact JSON. A file that holds
---comments is left as it is, and so is a file that sets one of the two aliases to another value.
---@param root the project root
---@param dry whether nothing may be written
---@return one of `created`, `kept`, `refreshed` or `left`
---@return the reason a file was kept or left, or the failure of the write, nil otherwise
function M.write_luaurc(root: string, dry: boolean): (Outcome, string?)
    local path = root .. "/.luaurc"
    local existed = fs.exists(path)
    local doc: { [string]: unknown } = {}
    local aliases: { [string]: unknown } = {}
    if existed then
        local decoded: unknown = json.decode(fs.read(path) or "")
        local left = "it is not plain JSON with an aliases object, or it holds comments"
        if type(decoded) ~= "table" then
            return "left", left
        end

        -- type() proved a table, and a lookup in any table is safe
        local fields = decoded :: { [string]: unknown }
        local existing = fields.aliases or {}
        if type(existing) ~= "table" then
            return "left", left
        end
        doc = fields

        -- type() proved a table, and a lookup in any table is safe
        aliases = existing :: { [string]: unknown }
    end
    doc.aliases = aliases

    -- Leave the file when an alias is set to another value, and add each alias it does not set
    local added = false
    local wanted: { { string } } = { { "lib", LIB_FOLDER }, { "dev", luautypes.ALIAS } }
    for _, pair in wanted do
        local current = aliases[pair[1]]
        if current ~= nil and current ~= pair[2] then
            return "left", `the alias {pair[1]} is set to {tostring(current)}`
        end
    end
    for _, pair in wanted do
        if aliases[pair[1]] == nil then
            aliases[pair[1]] = pair[2]
            added = true
        end
    end
    if not added then
        return "kept", "aliases lib and dev exist"
    end
    if not dry then
        local ok, message = fs.write(path, assert(json.encode(doc)) .. "\n")
        if not ok then
            return "left", tostring(message)
        end
    end
    return if existed then "refreshed" else "created", nil
end

local function init_luaurc(run: Run)
    local outcome, message = M.write_luaurc(run.root, run.dry)
    if outcome == "created" then
        created(".luaurc")
    elseif outcome == "refreshed" then
        refreshed(".luaurc")
    else
        kept(".luaurc", tostring(message))
        if outcome == "left" then
            local aliases = `lib = {LIB_FOLDER} and dev = {luautypes.ALIAS}`
            leave(run, `set the aliases {aliases} in .luaurc, since {tostring(message)}`)
        end
    end
end

---Add the `luals` folder of the declarations folder and `.dev/lib` to `workspace.library` of a
---project's `.luarc.json`, keeping every key already there.
---
---An existing file is read as plain JSON and written back as compact JSON. A file that holds
---comments, whose root is not an object or whose `workspace.library` is not a list is left as it
---is, and so is an entry the list already holds, with or without a leading `./`.
---@param root the project root
---@param dry whether nothing may be written
---@return one of `created`, `kept`, `refreshed` or `left`
---@return the reason a file was kept or left, or the failure of the write, nil otherwise
function M.write_luarc(root: string, dry: boolean): (Outcome, string?)
    -- Start from empty defaults, then read what an existing file holds
    local path = root .. "/.luarc.json"
    local existed = fs.exists(path)
    local doc: { [string]: unknown } = {}
    local workspace: { [string]: unknown } = {}
    local library: { unknown } = {}
    if existed then
        local decoded: unknown = json.decode(fs.read(path) or "")
        local left = "it is not plain JSON with a workspace.library list, or it holds comments"
        if not json.is_object(decoded) then
            return "left", left
        end

        -- is_object proved a table, and a lookup in any table is safe
        doc = decoded :: { [string]: unknown }
        local existing = doc.workspace
        if existing ~= nil then
            if not json.is_object(existing) then
                return "left", left
            end
            workspace = existing :: { [string]: unknown }
        end
        local listed = workspace.library
        if listed ~= nil then
            if type(listed) ~= "table" or json.is_object(listed) or json.present(listed) == nil then
                return "left", left
            end
            library = listed :: { unknown }
        end
    end

    -- Put the list into the document
    doc.workspace = workspace
    workspace.library = library

    -- Add each folder the list does not hold
    local added = false
    for _, folder in LUARC_LIBRARY do
        local held = false
        for _, entry in library do
            if type(entry) == "string" and string.gsub(entry, "^%./", "") == folder then
                held = true
            end
        end
        if not held then
            library[#library + 1] = folder
            added = true
        end
    end
    if not added then
        return "kept", `workspace.library holds {table.concat(LUARC_LIBRARY, " and ")}`
    end

    -- Write the merged file
    if not dry then
        local ok, message = fs.write(path, assert(json.encode(doc)) .. "\n")
        if not ok then
            return "left", tostring(message)
        end
    end
    return if existed then "refreshed" else "created", nil
end

local function init_luarc(run: Run)
    local outcome, message = M.write_luarc(run.root, run.dry)
    if outcome == "created" then
        created(".luarc.json")
    elseif outcome == "refreshed" then
        refreshed(".luarc.json")
    else
        kept(".luarc.json", tostring(message))
        if outcome == "left" then
            local folders = table.concat(LUARC_LIBRARY, " and ")
            leave(run, `add {folders} to workspace.library in .luarc.json, since {message}`)
        end
    end
end

---Write the project's default pipeline to `.ci/jobs.lua`. A file that is already there is kept,
---and rewritten only when `force` is set.
---@param root the project root
---@param dry whether nothing may be written
---@param rust whether the project is a Rust one
---@param target the ci target the jobs run on, the placeholder when nil
---@param force whether a file that is already there is overwritten
---@return one of `created`, `kept`, `refreshed` or `left`
---@return the reason the file was kept, or the failure of the write, nil otherwise
function M.write_jobs(
    root: string,
    dry: boolean,
    rust: boolean,
    target: string?,
    force: boolean
): (Outcome, string?)
    local path = root .. "/.ci/jobs.lua"
    local existed = fs.exists(path)
    if existed and not force then
        return "kept", "exists"
    end
    if not dry then
        local made, made_message = fs.mkdir(root .. "/.ci", { parents = true })
        if not made then
            return "left", tostring(made_message)
        end
        local wrote, message = fs.write(path, pipelines.jobs(rust, target))
        if not wrote then
            return "left", tostring(message)
        end
    end
    return if existed then "refreshed" else "created", nil
end

local function init_jobs(run: Run)
    local rust = project.detect_type(run.root) == project.Kind.RUST
    local outcome, message =
        M.write_jobs(run.root, run.dry, rust, pipelines.target(rust), run.force)
    if outcome == "created" then
        created(".ci/jobs.lua")
    elseif outcome == "refreshed" then
        refreshed(".ci/jobs.lua")
    else
        kept(".ci/jobs.lua", tostring(message))
        if outcome == "left" then
            leave(run, `write .ci/jobs.lua, since {tostring(message)}`)
        end
    end
end

local function refresh_board_section(run: Run)
    local item = ".dev/config.toml [board]"
    local wrote, message = setup.rewrite_section(run.root, run.name, run.dry)
    if not wrote then
        kept(item, tostring(message))
        leave(run, `rewrite the [board] table of .dev/config.toml by hand, since {message}`)
        return
    end
    refreshed(item)
end

local function init_board_section(run: Run)
    local exists = setup.has_section(run.root)
    if exists and not run.force then
        kept(".dev/config.toml [board]", "exists")
        return
    end
    if not setup.valid_name(run.name) then
        leave(
            run,
            `{run.name} is not a board name, so init wrote no [board] section. `
                .. "Add one to .dev/config.toml with a name of 1 to 100 characters."
        )
        return
    end
    if exists then
        refresh_board_section(run)
        return
    end
    if not run.dry then
        local ok, wrote, message = pcall(setup.write_section, run.root, run.name)
        if not ok then
            message = wrote
        end
        if not (ok and wrote) then
            command.die("Cannot write .dev/config.toml. " .. text.sentence(tostring(message)))
        end
    end
    created(".dev/config.toml [board]")
end

local function remote_names(run: Run): { string }
    local backend = vcs.backend(run.root)
    if not backend then
        return {}
    end
    if backend == vcs.JJ then
        command.need("jj", "Install jj and put it on PATH.")
    end
    return vcs.remotes(run.root, backend)
end

local function init_remotes(run: Run)
    local remotes = remote_names(run)
    if has(remotes, "origin") then
        command.say("remote origin exists")
    else
        local configured = config.user("github.owner")
        local owner = "OWNER"
        if type(configured) == "string" and configured ~= "" then
            owner = configured
        end
        local remote = "git@github.com:" .. owner .. "/" .. run.name .. ".git"
        command.say(
            "remote origin is missing, create the GitHub repo and run: "
                .. run.hint
                .. " origin "
                .. remote
        )
        leave(run, "create the GitHub repo, then run: " .. run.hint .. " origin " .. remote)
    end
end

local function init_board_hint(run: Run)
    local url: unknown = os.getenv("POMB_URL")
    if url == nil or url == "" then
        url = config.user("board.pomb.url")
    end
    local ref = config.user("board.pomb.token")
    if type(url) ~= "string" or url == "" or type(ref) ~= "string" or ref == "" then
        return
    end
    local token: string? = pomb.token(ref)
    if not token then
        return
    end
    local reply = http.request({
        method = "GET",
        url = url .. "/api/boards",
        headers = { Authorization = "Bearer " .. token },
        timeout = BOARD_SECONDS,
    })
    if reply and reply.status == BOARD_REFUSED then
        leave(
            run,
            "Pomb refused the worker token, so the board check was skipped. "
                .. "A dev board command replaces a stale Keychain token, "
                .. "but a revoked token needs a new one in its store."
        )
        return
    end
    if not reply or reply.status < 200 or reply.status >= 300 then
        return
    end
    local boards: unknown = json.decode(reply.body)
    if type(boards) ~= "table" then
        return
    end

    -- type() proved a table, and ipairs reads only its array part
    for _, board in ipairs(boards :: { unknown }) do
        -- type() proved a table, and a lookup in any table is safe
        if type(board) == "table" and (board :: { [string]: unknown }).name == run.name then
            return
        end
    end
    leave(
        run,
        "No Pomb board for " .. run.name .. ". Run `dev board init` to create one in " .. url .. "."
    )
end

local function summarize(run: Run)
    if run.dry then
        command.say("\nDry run, nothing written.")
    end
    if #run.human > 0 then
        command.say("\nLeft for you:")
        for _, item in ipairs(run.human) do
            command.say("  " .. item)
        end
    end
end

---Seed a project with version control, remotes and a board hint.
---
---It takes `--name`, `--dry-run` and `--force`. It prints one `created:`, `kept:` or `refreshed:`
---line for each file. A file it owns is kept when it exists and rewritten with `--force`, and a
---shared file is merged or left as it is, whatever `--force` says. A dry run prints the same
---lines and writes nothing.
---@param opts the flags
---@param ctx the command's context
---@return 0
function M.run(opts: command.Opts, ctx: command.Ctx): number
    local root = ctx.root
    local name = shape.text(opts.name)
    local run: Run = {
        ctx = ctx,
        root = root,
        dry = opts.dry_run == true,
        name = if name and name ~= "" then name else fs.basename(root),
        force = opts.force == true,
        hint = "git remote add",
        human = {},
    }
    command.say("init " .. run.name .. ": dry run " .. (run.dry and "1" or "0"))
    init_vcs(run)
    init_luaurc(run)
    init_luarc(run)
    init_jobs(run)
    init_board_section(run)
    init_remotes(run)
    init_board_hint(run)
    summarize(run)
    return 0
end

return M

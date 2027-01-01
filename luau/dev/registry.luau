--!strict
local command = require("@dev/command")
local fs = require("@dev/fs")
local header = require("@dev/header")
local host = require("@dev/host")
local runtime = require("@dev/runtime")
local os = require("@dev/os")
local dirs = require("@dev/dirs")

local WORD = "^[A-Za-z0-9_]+$"
local HYPHENATED = "^[A-Za-z0-9_-]*%-[A-Za-z0-9_-]*$"
local stderr = os.stderr
local HIDDEN_GROUP = "hidden"
local BUILTIN_BASE = "luau/dev/commands"
local BARE_FLAGS = {
    "-v",
    "--verbose",
    "-vv",
    "-q",
    "--quiet",
    "-qq",
    "--silent",
    "--remote",
    "--local",
    "--detach",
    "--priority",
    "--version",
    "-V",
}
local VALUE_FLAGS = { "-C", "--agent", "--agent-key", "--job-timeout" }
local GLOBAL_FLAGS: { string } = {}
local EXTENSIONS: { [string]: number } = { luau = 1, sh = 2, ps1 = 3 }

export type Lang = "luau" | "sh" | "ps1"
local Lang: { LUAU: "luau", SH: "sh", PS1: "ps1" } = { LUAU = "luau", SH = "sh", PS1 = "ps1" }
---language by file extension
local LANGS: { [string]: Lang } = { luau = Lang.LUAU, sh = Lang.SH, ps1 = Lang.PS1 }

export type Source = "builtin" | "global" | "project"
local Source: { BUILTIN: "builtin", GLOBAL: "global", PROJECT: "project" } =
    { BUILTIN = "builtin", GLOBAL = "global", PROJECT = "project" }
---layer by name
local LAYER_OF: { [string]: Source } =
    { builtin = Source.BUILTIN, global = Source.GLOBAL, project = Source.PROJECT }

export type Kind = "builtin" | "override" | "local"
local Kind: { BUILTIN: "builtin", OVERRIDE: "override", LOCAL: "local" } =
    { BUILTIN = "builtin", OVERRIDE = "override", LOCAL = "local" }
---The layers from the one that wins to the one that loses
local LAYERS: { Source } = { Source.PROJECT, Source.GLOBAL, Source.BUILTIN }

---The global flags that take no value, keyed by flag
local BARE_SET: { [string]: boolean } = {}

---The global flags that take a value, keyed by flag
local VALUE_SET: { [string]: boolean } = {}
for _, flag in ipairs(BARE_FLAGS) do
    GLOBAL_FLAGS[#GLOBAL_FLAGS + 1] = flag
    BARE_SET[flag] = true
end
for _, flag in ipairs(VALUE_FLAGS) do
    GLOBAL_FLAGS[#GLOBAL_FLAGS + 1] = flag
    VALUE_SET[flag] = true
end

export type Script = {
    ---path of the script, or the embedded asset path of a builtin command
    path: string,
    ---language of the script
    lang: Lang,
    ---the layer the script sits in
    source: Source,
    ---the nearest lower layer with a script of the same words
    replaces: Source?,
}

---What `spec` needs to know about a command file.
export type SpecRow = {
    ---path of the file behind the row, or its embedded asset path
    script: string?,
    ---language of that file
    lang: Lang?,
    ---which layer answers
    source: Source,
    ---why the file's spec could not be loaded
    broken: string?,
    ---the words of the command a short form stands for, whose spec answers for the row
    short_for: { string }?,
}

export type Row = {
    ---the command words, with the parent command first in a subcommand's
    words: { string },
    ---the words joined by a space
    name: string,
    ---`override` for a script that replaces a builtin command, `builtin` for a builtin one
    kind: Kind,
    ---which layer answers
    source: Source,
    ---the nearest lower layer with a script of the same words
    replaces: Source?,
    ---whether the row is a command with subcommands
    parent: boolean,
    ---description shown in `dev help`, the spec's summary
    desc: string,
    ---heading in `dev help`
    group: string?,
    ---whether `dev help` keeps the row to `-a`
    hidden: boolean?,
    ---false when the command never runs on a remote runner
    remote: false?,
    ---the preconditions the command declares, `workspace` and `lead`
    requires: { string }?,
    ---path of the file behind the row, or its embedded asset path
    script: string?,
    ---language of that file
    lang: Lang?,
    ---why the file's spec could not be loaded
    broken: string?,
    ---the layers with a folder of subcommands, for a parent command
    folders: { Source }?,
    ---the words of the command a short form stands for
    short_for: { string }?,
}

type Dir = {
    ---the scripts in the folder by name
    scripts: { [string]: Script },
    ---names in `scripts` in listing order
    order: { string },
    ---names of the folders inside it in listing order
    subs: { string },
    ---the layer the folder sits in
    source: Source,
    ---the folder's path
    path: string,
}

type Resolved = {
    ---the script that answers, nil for a parent command
    script: Script?,
    ---the layers with a folder of subcommands at the path
    folders: { Source },
    ---whether the path is both a script and a folder of scripts
    clash: boolean?,
}

type Placement = {
    ---heading in `dev help`
    group: string?,
    ---whether `dev help` keeps the row to `-a`
    hidden: boolean?,
}

type SubsOpts = {
    ---whether the hidden subcommands are listed too
    all: boolean?,
}

type RegistryFields = {
    ---project root
    root: string,
    ---the global commands folder
    global: string,
    ---receives each warning about a command file
    warn: (message: string) -> (),
    ---the folders read so far by layer and path
    dirs: { [string]: Dir | false },
    ---resolved command rows by name
    rows: { [string]: Row | false },
    ---loaded specs by file path
    specs: { [string]: command.Spec | false },
    ---why a spec failed to load, by file path
    reasons: { [string]: string? },
    ---the `dev.spec` `Reason` of a failed load, by file path
    codes: { [string]: string? },
    ---the layers a view answers from, nil for the whole registry
    __layers: { Source }?,
    ---the views made so far by source
    __views: { [string]: Registry },
}

type RegistryMethods = {
    ---the commands, the builtin ones first
    commands: (self: Registry) -> { Row },
    ---the subcommands of a command, none for words that are not a parent command
    subs: (self: Registry, path: string | { string }, opts: SubsOpts?) -> { Row },
    ---the row the words name, nil with a reason when nothing answers to them
    find: (self: Registry, words: { string }) -> (Row?, string?),
    ---whether a word is a parent command, one that has subcommands
    is_parent: (self: Registry, word: string | { string }) -> boolean,
    ---the spec behind a row, nil with a reason and a code when the row has none
    spec: (self: Registry, row: SpecRow) -> (command.Spec?, string?, string?),
    ---the registry that answers from one layer
    view: (self: Registry, source: string) -> Registry,
    ---the registry that answers from the project and the builtin layers
    without_global: (self: Registry) -> Registry,
    ---what a command and the commands above it declare
    declared: (self: Registry, words: { string }) -> (false?, { string }),
    ---every command file of the project and the global folder
    scripts: (self: Registry) -> { Script },
    ---the flags a command takes
    flags: (self: Registry, words: { string }) -> { string },
    ---the flags of the builtin command a command replaces
    shadowed_flags: (self: Registry, words: { string }) -> { string },
    ---the layers a view answers from
    __layer_list: (self: Registry) -> { Source },
    ---the folder at a path in one layer
    __dir: (self: Registry, source: Source, rel: string) -> Dir?,
    ---whether a layer has a folder of subcommands at a path
    __has_subs: (self: Registry, source: Source, rel: string) -> boolean,
    ---the script and the folders that answer at a path
    __resolve: (self: Registry, rel: string) -> Resolved?,
    ---whether a path is hidden from `dev help`
    __is_hidden: (self: Registry, rel: string) -> boolean,
    ---the description of a parent command
    __parent_desc: (self: Registry, rel: string, folders: { Source }) -> string,
    ---the description a folder of subcommands gives
    __description: (self: Registry, rel: string, folders: { Source }) -> string?,
    ---the names of the subcommands of a path
    __sub_names: (self: Registry, rel: string, folders: { Source }) -> { string },
    ---the heading of a parent command and whether it was set
    __first_group: (self: Registry, rel: string, folders: { Source }) -> (string?, boolean),
    ---set the heading and the hidden flag of a row
    __place: (self: Registry, row: Row, placed: Placement?) -> (),
    ---the row at a path, nil when nothing answers
    __row: (self: Registry, rel: string) -> Row?,
}

export type Registry = RegistryFields & RegistryMethods

local Impl = {}

local function build(fields: RegistryFields): Registry
    -- The checker cannot see the methods that Impl adds to the fields
    return setmetatable(fields, Impl) :: Registry
end

local M = {}

M.Lang = Lang
M.Source = Source
M.Kind = Kind

---The flags dev takes before any command's own, in the order completion lists them.
M.GLOBAL_FLAGS = GLOBAL_FLAGS

---The name of the command that prints help.
M.HELP = "help"

---The global flags that take a value, the word after one of them being its value.
M.VALUE_FLAGS = VALUE_SET

---Count the verbosity a word adds, one for `--verbose` and one per `v` of a run such as `-vv`.
---@param word the word to check
---@return the count, nil when the word is no verbosity flag
function M.verbose_count(word: string): number?
    if word == "--verbose" then
        return 1
    end
    if word:find("^%-v+$") then
        return #word - 1
    end
    return nil
end

---Check whether a word is a global flag that takes no value, any run of `v` or `q` included.
---@param word the word to check
function M.is_bare(word: string): boolean
    return BARE_SET[word] == true or M.verbose_count(word) ~= nil or word:find("^%-q+$") ~= nil
end

---Find the folder of the user's global commands.
---@return dir `dev/commands` under the user config folder
function M.global_dir(): string
    return fs.join(dirs.config(), "dev", "commands")
end

---Show a script's path the way `-v` prints it.
---@param row a row with a script
---@param root project root
---@return path relative to the project root, or to the global folder for a global script, or the embedded path of a builtin one
function M.relative(row: { source: Source, script: string }, root: string): string
    local script = row.script
    if row.source == Source.BUILTIN then
        return script
    end
    local base = row.source == Source.GLOBAL and M.global_dir() or root
    return script:sub(#base + 2)
end

local function base_of(self: Registry, source: Source): string
    if source == Source.PROJECT then
        return fs.join(self.root, ".dev", "commands")
    end
    if source == Source.GLOBAL then
        return self.global
    end
    return BUILTIN_BASE
end

local function is_folder(source: Source, path: string): boolean
    if source == Source.BUILTIN then
        return #runtime.assets(path) > 0
    end
    return fs.is_dir(path)
end

local function names_in(source: Source, path: string): { string }
    if source == Source.BUILTIN then
        return runtime.assets(path)
    end
    local names = fs.list(path) or {}
    table.sort(names)
    return names
end

local function join_rel(rel: string, word: string): string
    if rel == "" or word == "" then
        return rel .. word
    end
    return rel .. "/" .. word
end

local function split_rel(rel: string): (string, string)
    return rel:match("^(.*)/[^/]*$") or "", rel:match("([^/]*)$") or ""
end

function Impl.__layer_list(self: Registry): { Source }
    return self.__layers or LAYERS
end

local function hyphen_refused(source: Source, file: string, stem: string?, full: string): boolean
    local named = stem or file
    if source == Source.BUILTIN or not named:find(HYPHENATED) then
        return false
    end
    if stem then
        return fs.is_file(full)
    end
    return fs.is_dir(full)
end

local function read_dir(self: Registry, source: Source, rel: string): Dir?
    local path = join_rel(base_of(self, source), rel)
    if not is_folder(source, path) then
        return nil
    end
    local dir: Dir = { scripts = {}, order = {}, subs = {}, source = source, path = path }
    local rank: { [string]: number } = {}
    for _, file in ipairs(names_in(source, path)) do
        local full = path .. "/" .. file
        local name, ext = file:match("^(.+)%.(%w+)$")
        local lang = ext and LANGS[ext]
        if name and ext == "lua" and source ~= Source.BUILTIN and fs.is_file(full) then
            self.warn("Command files end in .luau, not .lua: " .. full .. ".")
        elseif hyphen_refused(source, file, lang and name or nil, full) then
            self.warn(
                `Command words have no hyphen, so {full} is no command. `
                    .. "Rename it, and make a longer idea a subcommand."
            )
        elseif name and ext and lang and name:find(WORD) then
            local runs = ext ~= Lang.SH or host.kernel() == host.Kernel.WINDOWS or fs.is_exec(full)
            local usable = source == Source.BUILTIN or (fs.is_file(full) and runs)
            local ranked = rank[name]
            if usable and (not ranked or EXTENSIONS[ext] < ranked) then
                if not ranked then
                    dir.order[#dir.order + 1] = name
                end
                rank[name] = EXTENSIONS[ext]
                dir.scripts[name] = { path = full, lang = lang, source = source }
            end
        elseif file:find(WORD) and is_folder(source, full) then
            dir.subs[#dir.subs + 1] = file
        end
    end
    return dir
end

function Impl.__dir(self: Registry, source: Source, rel: string): Dir?
    local key = source .. ":" .. rel
    local cached = self.dirs[key]
    if cached ~= nil then
        return cached or nil
    end
    local dir = read_dir(self, source, rel)
    self.dirs[key] = dir or false
    return dir
end

function Impl.__has_subs(self: Registry, source: Source, rel: string): boolean
    local dir = self:__dir(source, rel)
    if not dir then
        return false
    end
    if #dir.order > 0 then
        return true
    end
    for _, sub in ipairs(dir.subs) do
        if self:__has_subs(source, join_rel(rel, sub)) then
            return true
        end
    end
    return false
end

---Pick what answers to a path: a script from the highest layer that has one, or a parent command.
---
---A name is a script or a folder of scripts, never both, in one layer or across layers. A name
---with both answers with the highest script and `clash` set, and its row is broken.
function Impl.__resolve(self: Registry, rel: string): Resolved?
    local up, word = split_rel(rel)
    local folders: { Source } = {}
    local found: Script?
    for _, source in ipairs(self:__layer_list()) do
        local dir = self:__dir(source, up)
        found = found or (dir and dir.scripts[word])
        if self:__has_subs(source, rel) then
            folders[#folders + 1] = source
        end
    end
    if found then
        return { script = found, folders = folders, clash = #folders > 0 }
    end
    if #folders > 0 then
        return { folders = folders }
    end
    return nil
end

---The spec behind a row, loaded on first use.
---
---A short form answers with the spec of the command it stands for, whichever layer that is in.
---@param row a row from `find`, `commands` or `subs`
---@return spec nil when the row has no file or the file does not load
---@return reason why the file does not load
---@return code a `dev.spec` `Reason` when the reason has one
function Impl.spec(self: Registry, row: SpecRow): (command.Spec?, string?, string?)
    if not row.script then
        return nil, "the row has no file", nil
    end
    if row.broken then
        return nil, row.broken, nil
    end
    if row.short_for then
        local target = self:find(row.short_for)
        if not target then
            return nil, "the command the short form stands for is gone", nil
        end
        return self:spec(target)
    end
    local path = row.script
    local cached = self.specs[path]
    if cached ~= nil then
        if cached then
            return cached, nil, nil
        end
        return nil, self.reasons[path], self.codes[path]
    end
    local spec: command.Spec?
    local reason: string?
    local code: string?
    if row.lang == Lang.LUAU then
        spec, reason, code = command.load(path, row.source == Source.BUILTIN)
    else
        local text, why = fs.read(path)
        if text then
            spec, reason, code = header.parse(text, path)
        else
            reason = "cannot read " .. path .. ": " .. tostring(why)
        end
    end
    self.specs[path] = spec or false
    self.reasons[path] = reason
    self.codes[path] = code
    return spec, reason, code
end

local function declare(row: Row, spec: command.Spec)
    if spec.remote == false then
        row.remote = false
    end
    if spec.requires and #spec.requires > 0 then
        row.requires = { table.unpack(spec.requires) }
    end
end

local function inherit(row: Row, spec: command.Spec, base: command.Spec?)
    if not base then
        return
    end
    if spec.remote == nil and base.remote == false then
        row.remote = false
    end
    local words: { string } = {}
    local seen: { [string]: boolean } = {}
    for _, list in ipairs({ base.requires or {}, spec.requires or {} }) do
        for _, word in ipairs(list) do
            if not seen[word] then
                seen[word] = true
                words[#words + 1] = word
            end
        end
    end
    row.requires = if #words > 0 then words else nil
end

function Impl.__place(self: Registry, row: Row, placed: Placement?)
    local group = if placed then placed.group or "" else ""
    local hidden = if placed then placed.hidden or false else false
    if group == HIDDEN_GROUP then
        hidden = true
    end
    if group == "" or group == HIDDEN_GROUP then
        group = fs.basename(self.root)
    end
    row.group, row.hidden = group, hidden
end

function Impl.__description(self: Registry, rel: string, folders: { Source }): string?
    for _, source in ipairs(folders) do
        local path = join_rel(base_of(self, source), rel) .. "/DESCRIPTION"
        local text = source == Source.BUILTIN and runtime.asset(path) or fs.read(path)
        local line = text and text:match("^[^\n]*") or ""
        if line ~= "" then
            return line
        end
    end
    return nil
end

function Impl.__sub_names(self: Registry, rel: string, folders: { Source }): { string }
    local names: { string } = {}
    local seen: { [string]: boolean } = {}
    local order: { Source } = {}
    for _, source in ipairs({ Source.BUILTIN, Source.PROJECT, Source.GLOBAL }) do
        for _, kept in ipairs(folders) do
            if kept == source then
                order[#order + 1] = source
            end
        end
    end
    for _, source in ipairs(order) do
        local dir = self:__dir(source, rel)
        for _, sub in ipairs(dir and dir.order or {}) do
            if not seen[sub] then
                seen[sub] = true
                names[#names + 1] = sub
            end
        end
        for _, sub in ipairs(dir and dir.subs or {}) do
            if not seen[sub] and self:__has_subs(source, join_rel(rel, sub)) then
                seen[sub] = true
                names[#names + 1] = sub
            end
        end
    end
    return names
end

local function hides(spec: command.Spec?): boolean
    return spec ~= nil and (spec.hidden == true or spec.group == HIDDEN_GROUP)
end

---Report whether the command at `rel` stays out of its parent's listing: a script marked hidden,
---or a folder whose subcommands are all hidden.
---@private
function Impl.__is_hidden(self: Registry, rel: string): boolean
    local found = self:__resolve(rel)
    if not found then
        return false
    end
    local script = found.script
    if script then
        local spec = self:spec({ script = script.path, lang = script.lang, source = script.source })
        return hides(spec)
    end
    local _, hidden = self:__first_group(rel, found.folders)
    return hidden
end

function Impl.__parent_desc(self: Registry, rel: string, folders: { Source }): string
    local line = self:__description(rel, folders)
    if line then
        return line
    end
    local shown: { string } = {}
    for _, sub in ipairs(self:__sub_names(rel, folders)) do
        if not self:__is_hidden(join_rel(rel, sub)) then
            shown[#shown + 1] = sub
        end
    end
    return table.concat(shown, ", ")
end

function Impl.__first_group(self: Registry, rel: string, folders: { Source }): (string?, boolean)
    local group: string?
    local names = self:__sub_names(rel, folders)
    local all_hidden = #names > 0
    for _, sub in ipairs(names) do
        local child = join_rel(rel, sub)
        local found = self:__resolve(child)
        local script = found and found.script
        local spec = script
            and self:spec({ script = script.path, lang = script.lang, source = script.source })
        local hidden = hides(spec)
        if
            spec
            and spec.group
            and spec.group ~= ""
            and spec.group ~= HIDDEN_GROUP
            and not group
        then
            group = spec.group
        end
        if found and not script then
            local below, below_hidden = self:__first_group(child, found.folders)
            group = group or below
            hidden = below_hidden
        end
        all_hidden = all_hidden and hidden
    end
    return group, all_hidden
end

local function lower_script(
    self: Registry,
    source: Source,
    rel: string,
    layers: { Source }?
): (Script?, Script?)
    local up, word = split_rel(rel)
    local below = false
    local found: Script?
    local builtin: Script?
    for _, layer in ipairs(layers or self:__layer_list()) do
        if layer == source then
            below = true
        elseif below then
            local dir = self:__dir(layer, up)
            local script = dir and dir.scripts[word]
            if script then
                found = found or script
                if layer == Source.BUILTIN then
                    builtin = builtin or script
                end
            end
        end
    end
    return found, builtin
end

---Find the command a short form stands for, or say why it cannot.
---
---The target is checked from its resolved script, never its row, so two short forms that name each
---other end as a reason and not a loop.
local function short_target(
    self: Registry,
    words: { string },
    script: Script,
    short_for: { string }
): (Row?, string?)
    local lead = `The short form {script.path}`
    if #words > 1 then
        return nil, `{lead} sits below the top level, and a short form is a top-level file.`
    end
    local target = table.concat(short_for, " ")
    local found = self:__resolve(table.concat(short_for, "/"))
    local leaf = found and found.script
    if not found then
        return nil, `{lead} names {target}, which is no command.`
    elseif not leaf then
        return nil, `{lead} names {target}, which is a group, not one command.`
    end
    local leaf_spec = self:spec({ script = leaf.path, lang = leaf.lang, source = leaf.source })
    if leaf_spec and leaf_spec.short_for then
        return nil, `{lead} names {target}, which is a short form itself.`
    end
    local row = self:find(short_for)
    if not row or row.broken then
        local why = if row then row.broken else "no command answers to it"
        local reason = tostring(why):gsub("%.$", "")
        return nil, `{lead} names {target}, which does not load: {reason}.`
    end
    return row, nil
end

function Impl.__row(self: Registry, rel: string): Row?
    local cached = self.rows[rel]
    if cached ~= nil then
        return cached or nil
    end
    local words: { string } = {}
    for word in rel:gmatch("[^/]+") do
        words[#words + 1] = word
    end
    local up = #words > 1 and table.concat(words, "/", 1, #words - 1) or nil
    local parent = up and self:__row(up)
    if up and not (parent and parent.parent) then
        self.rows[rel] = false
        return nil
    end
    local found = self:__resolve(rel)
    local row: Row?
    if found and found.script and found.clash then
        local script = found.script
        local name = table.concat(words, " ")
        local folder = join_rel(base_of(self, found.folders[1]), rel)
        local clash_row: Row = {
            words = words,
            name = name,
            kind = if script.source == Source.BUILTIN then Kind.BUILTIN else Kind.LOCAL,
            source = script.source,
            parent = false,
            script = script.path,
            lang = script.lang,
            desc = "",
            broken = `The name {name} is both the command file {script.path} and the folder {folder}. A name is a command or a group, never both, so rename one.`,
        }
        row = clash_row
        self:__place(clash_row, nil)
    elseif found and found.script then
        local script = found.script
        local lower, builtin = lower_script(self, script.source, rel)
        local script_row: Row = {
            words = words,
            name = table.concat(words, " "),
            kind = if script.source == Source.BUILTIN
                then Kind.BUILTIN
                else (if builtin then Kind.OVERRIDE else Kind.LOCAL),
            source = script.source,
            replaces = lower and lower.source or nil,
            parent = false,
            script = script.path,
            lang = script.lang,
            desc = "",
        }
        row = script_row
        local _, base_script = lower_script(self, script.source, rel, LAYERS)
        local spec, reason = self:spec(script_row)
        if spec and spec.inherit and not base_script then
            reason = "The command "
                .. rel:gsub("/", " ")
                .. " declares `inherit`, but it replaces no built-in command."
            spec = nil
        end
        local target: Row?
        if spec and spec.short_for then
            target, reason = short_target(self, words, script, spec.short_for)
            spec = if target then spec else nil
        end
        if target then
            script_row.short_for = { table.unpack(target.words) }
            script_row.desc = target.desc
            local never_remote, needs = self:declared(target.words)
            script_row.remote = never_remote
            script_row.requires = if #needs > 0 then needs else nil
        elseif spec then
            script_row.desc = spec.summary or ""
            declare(script_row, spec)
            if spec.inherit and base_script then
                local base = self:spec({
                    script = base_script.path,
                    lang = base_script.lang,
                    source = base_script.source,
                })
                inherit(script_row, spec, base)
            end
        else
            script_row.broken = reason
        end
        local placed: Placement? = spec
        if builtin and not (spec and spec.group and spec.group ~= "") then
            placed = self:spec({
                script = builtin.path,
                lang = builtin.lang,
                source = builtin.source,
            }) or spec
        end
        self:__place(script_row, placed)
        if target then
            script_row.group, script_row.hidden = target.group, target.hidden
        end
    elseif found then
        local parent_row: Row = {
            words = words,
            name = table.concat(words, " "),
            kind = if found.folders[1] == Source.BUILTIN then Kind.BUILTIN else Kind.LOCAL,
            source = found.folders[1],
            parent = true,
            folders = found.folders,
            desc = self:__parent_desc(rel, found.folders),
        }
        row = parent_row
        local group, hidden = self:__first_group(rel, found.folders)
        self:__place(parent_row, { group = group, hidden = hidden })
    end
    if row and parent then
        row.group, row.hidden = parent.group, row.hidden
        if not row.parent and row.script then
            row.group = parent.group
        end
    end
    self.rows[rel] = row or false
    return row
end

---Read the command folders of a project, the global folder and the builtin commands.
---
---Each layer is noun folders plus `.luau`, `.sh` and `.ps1` files. A `.sh` command needs its exec
---bit, except on Windows. For one name `.luau` beats `.sh`, which beats `.ps1`. A `.lua` file is
---refused with a warning.
---@param root project root
---@param opts `warn` receives the warnings and writes to standard error by default
---@return the registry of the project
function M.load(root: string, opts: { warn: ((message: string) -> ())? }?): Registry
    return build({
        root = root,
        global = M.global_dir(),
        warn = if opts and opts.warn
            then opts.warn
            else function(message: string)
                stderr:write(message, "\n")
            end,
        dirs = {},
        specs = {},
        reasons = {},
        codes = {},
        rows = {},
        __views = {},
    })
end

local function make_view(self: Registry, key: string, layers: { Source }): Registry
    local view = self.__views[key]
    if not view then
        view = build({
            root = self.root,
            global = self.global,
            warn = self.warn,
            dirs = self.dirs,
            specs = self.specs,
            reasons = self.reasons,
            codes = self.codes,
            rows = {},
            __views = {},
            __layers = layers,
        })
        self.__views[key] = view
    end
    return view
end

---The builtin view holds the builtin rows and no other. The global view holds the commands of the
---global folder and no builtin row, so a global command of a builtin's name is a local row there.
---@param source `builtin` or `global`
---@return the registry of that layer
function Impl.view(self: Registry, source: string): Registry
    local layer = LAYER_OF[source]
    if not layer then
        error("unknown source " .. source)
    end
    return make_view(self, source, { layer })
end

---Make the registry that answers from the project and the builtin layers and never the global one.
---@return the registry a machine without global commands would load
function Impl.without_global(self: Registry): Registry
    return make_view(self, "without_global", { Source.PROJECT, Source.BUILTIN })
end

local PREFIXED = "^([A-Za-z0-9_-]+):([A-Za-z0-9_-]+)$"

---Split a word such as `builtin:board` into its source and its bare word.
---@param word the command word
---@return source nil when the word has no prefix
---@return bare the word without the prefix
function M.split(word: string): (string?, string?)
    local source, bare = word:match(PREFIXED)
    return source, bare
end

---Split a first word such as `builtin:board` and pick the view it names.
---@param self the registry
---@param words the command words
---@return view the registry to ask, `self` for an unprefixed word, nil on a reason
---@return bare the words without the prefix
---@return note the prefix, nil for an unprefixed word, or the reason when the view is nil
local function scope(self: Registry, words: { string }): (Registry?, { string }, string?)
    local source, first = M.split(words[1] or "")
    if not source or not first then
        return self, words, nil
    end
    if source ~= Source.BUILTIN and source ~= Source.GLOBAL then
        return nil, words, "unknown source " .. source
    end
    local bare = { first }
    for i = 2, #words do
        bare[i] = words[i]
    end
    return self:view(source), bare, source
end

---Turn a reason from `find` into the sentence `dev` prints.
---@param reason the reason, `unknown source NAME`, `no builtin command WORD` or `no global command WORD`
---@return the sentence for standard error
function M.sentence(reason: string): string
    local name = reason:match("^unknown source (.+)$")
    if name then
        return "The source " .. name .. " is not builtin or global."
    end
    local source, word = reason:match("^no (%a+) command (.+)$")
    if source == Source.BUILTIN then
        return "The built-in commands have no command " .. (word or "") .. "."
    end
    return "The " .. (source or "") .. " commands have no command " .. (word or "") .. "."
end

---Find the row for a command.
---
---A project command beats a global one, which beats a builtin one. A name that is a command file
---in one layer and a folder of command files in any layer gives a broken row, and no word below it
---is a command. A first word `builtin:WORD` or `global:WORD` answers from that layer alone, and the
---row's words are the bare ones. A short form's row takes the summary, group and remote facts of
---its command, and is broken when that command is missing, a group or a short form itself.
---@param words one word for a command, then one for each level of subcommand
---@return row the match, or nil when nothing answers to the words
---@return reason `unknown source NAME`, `no builtin command WORDS` or `no global command WORDS` for a prefixed word the registry cannot answer
function Impl.find(self: Registry, words: { string }): (Row?, string?)
    local view, bare, note = scope(self, words)
    if not view then
        return nil, note
    end
    if note then
        local row = view:find(bare)
        if row then
            return row, nil
        end
        return nil, "no " .. note .. " command " .. table.concat(bare, " ")
    end
    if #words == 0 then
        return nil, nil
    end
    for _, word in ipairs(words) do
        if not word:find(WORD) then
            return nil, nil
        end
    end
    return self:__row(table.concat(words, "/")), nil
end

---Collect what a command and the commands above it declare.
---
---A `remote: false` or a `requires` word on a parent command covers its subcommands.
---@param words the command words
---@return remote false when the command or a parent command above it never runs on a remote runner
---@return requires the preconditions the command and the parent commands above it declare
function Impl.declared(self: Registry, words: { string }): (false?, { string })
    local remote: false? = nil
    local requires: { string } = {}
    local seen: { [string]: boolean } = {}
    for count = 1, #words do
        local row = self:find({ table.unpack(words, 1, count) })
        if row and row.remote == false then
            remote = false
        end
        for _, word in ipairs(row and row.requires or {}) do
            if not seen[word] then
                seen[word] = true
                requires[#requires + 1] = word
            end
        end
    end
    return remote, requires
end

local function top_names(self: Registry): { string }
    local names: { string } = {}
    local seen: { [string]: boolean } = {}
    for _, source in ipairs({ Source.BUILTIN, Source.PROJECT, Source.GLOBAL }) do
        local kept = false
        for _, layer in ipairs(self:__layer_list()) do
            kept = kept or layer == source
        end
        local dir = kept and self:__dir(source, "")
        for _, name in ipairs(dir and dir.order or {}) do
            if not seen[name] then
                seen[name] = true
                names[#names + 1] = name
            end
        end
        for _, name in ipairs(dir and dir.subs or {}) do
            if not seen[name] and self:__has_subs(source, name) then
                seen[name] = true
                names[#names + 1] = name
            end
        end
    end
    return names
end

---List the commands.
---
---The builtin ones come first, then the project's and the global ones.
---@return the rows, with a builtin one overridden by a script in a higher layer
function Impl.commands(self: Registry): { Row }
    local rows: { Row } = {}
    for _, name in ipairs(top_names(self)) do
        local row = self:__row(name)
        if row then
            rows[#rows + 1] = row
        end
    end
    return rows
end

---List the subcommands of a command, leaving out the hidden ones unless `opts.all` is set.
---@param path the parent command's words, or its name when it is one word
---@param opts the options
---@return the subcommands, none for words that are not a parent command
function Impl.subs(self: Registry, path: string | { string }, opts: SubsOpts?): { Row }
    local words = if type(path) == "string" then { path } else path
    local view, bare = scope(self, words)
    if not view then
        return {}
    end
    if view ~= self then
        return view:subs(bare, opts)
    end
    local found = self:find(words)
    local rows: { Row } = {}
    if not (found and found.parent and found.folders) then
        return rows
    end
    local rel = table.concat(found.words, "/")
    for _, sub in ipairs(self:__sub_names(rel, found.folders)) do
        local row = self:__row(join_rel(rel, sub))
        if row and ((opts and opts.all) or not row.hidden) then
            rows[#rows + 1] = row
        end
    end
    return rows
end

local function collect(
    self: Registry,
    source: Source,
    rel: string,
    out: { Script },
    seen: { [Dir]: boolean }
)
    local dir = self:__dir(source, rel)
    if not dir or seen[dir] then
        return
    end
    seen[dir] = true
    for _, script in ipairs(dir.order) do
        out[#out + 1] = dir.scripts[script]
    end
    for _, sub in ipairs(dir.subs) do
        collect(self, source, join_rel(rel, sub), out, seen)
    end
end

---List every command file of the project and the global folder, each folder's own before the ones
---inside it.
---@return the files
function Impl.scripts(self: Registry): { Script }
    local out: { Script } = {}
    for _, source in ipairs({ Source.PROJECT, Source.GLOBAL }) do
        collect(self, source, "", out, {})
    end
    return out
end

---Check whether a word is a parent command, one that has subcommands.
---@param word the words to check, or the name when it is one word
---@return parent true for a folder of commands whose name no command file in any layer shares
function Impl.is_parent(self: Registry, word: string | { string }): boolean
    local row = self:find(if type(word) == "string" then { word } else word)
    return row ~= nil and row.parent
end

local function flag_words(spec: command.Spec?): { string }
    local flags: { string } = {}
    for _, flag in ipairs(spec and spec.flags or {}) do
        flags[#flags + 1] = "--" .. flag.name
        if flag.short then
            flags[#flags + 1] = "-" .. flag.short
        end
    end
    return flags
end

---List the flags a command takes, a long name then its short one.
---@param words the command words
---@return flags the flags, empty when nothing answers to the words
function Impl.flags(self: Registry, words: { string }): { string }
    local view, bare = scope(self, words)
    if not view then
        return {}
    end
    if view ~= self then
        return view:flags(bare)
    end
    local row = self:find(words)
    if not (row and row.script) then
        return {}
    end
    return flag_words((self:spec(row)))
end

---List the flags of the builtin command a project or global command replaces.
---@param words the command words
---@return flags the builtin command's flags, empty unless a command of kind `override` answers to the words
function Impl.shadowed_flags(self: Registry, words: { string }): { string }
    local row = self:find(words)
    if not (row and row.kind == Kind.OVERRIDE) then
        return {}
    end
    local below = self:view(Source.BUILTIN):find(row.words)
    return flag_words(below and self:view(Source.BUILTIN):spec(below))
end

-- Typing the table as RegistryMethods fails the analysis when a method drifts from its signature
local methods: RegistryMethods = Impl
Impl.__index = methods

return M

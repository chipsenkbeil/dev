--!strict
local fs = require("@dev/fs")
local json = require("@dev/json")
local runtime = require("@dev/runtime")
local version = require("@dev/version")
local dirs = require("@dev/dirs")
local shape = require("@dev/shape")

type Signature = {
    ---the module the signature belongs to
    module: string,
    ---the function or value name
    name: string,
    ---the signature text
    signature: string,
    ---the doc lines above the signature
    docs: { string },
    ---whether the entry is a plain value and not a function
    value: boolean,
}

local M = {}

---The folder of a project, relative to its root, that holds the generated declarations
M.FOLDER = ".dev/types"

---The value of the `dev` alias in a project's `.luaurc`, which luau-analyze reads
M.ALIAS = "./.dev/types"

local EMBEDDED = "luau/dev"

---The embedded folders, by name under `luau/dev`, that hold no module
local SKIPPED_TOP = { commands = true }

---The `.luaurc` of the declarations folder, which turns the style lints off for its files
local LUAURC = '{ "lint": { "*": false } }\n'

---The `.gitignore` of the declarations folder, which also marks the folder as written by dev
local IGNORE = "*\n"

---The file of the declarations folder that records the dev version that wrote it
local STAMP = ".version"
M.STAMP = STAMP

---The opening lines of a declaration file, with the dev version to fill in
local HEADER = "--!strict\n-- Written by `dev luautypes` from dev %s. Edit nothing here.\n"

---The Luau keywords, which a field name needs quoting to use
local KEYWORDS = {
    ["and"] = true,
    ["break"] = true,
    ["do"] = true,
    ["else"] = true,
    ["elseif"] = true,
    ["end"] = true,
    ["false"] = true,
    ["for"] = true,
    ["function"] = true,
    ["if"] = true,
    ["in"] = true,
    ["local"] = true,
    ["nil"] = true,
    ["not"] = true,
    ["or"] = true,
    ["repeat"] = true,
    ["return"] = true,
    ["then"] = true,
    ["true"] = true,
    ["until"] = true,
    ["while"] = true,
}

---Tell whether an entry of the modules folder belongs in the declarations: a `.luau` file, or a
---folder other than a top-level skipped one.
local function wanted(top: boolean, name: string, is_folder: boolean): boolean
    if is_folder then
        return not (top and SKIPPED_TOP[name])
    end
    return name:find("%.luau$") ~= nil
end

---Collect the embedded Luau modules as they are, keyed by their path under the declarations folder.
local function embedded_modules(dir: string, prefix: string, files: { [string]: string })
    for _, name in ipairs(runtime.assets(dir)) do
        local path = `{dir}/{name}`
        local text = runtime.asset(path)
        if wanted(dir == EMBEDDED, name, text == nil) then
            if text then
                files[prefix .. name] = text
            else
                embedded_modules(path, `{prefix}{name}/`, files)
            end
        end
    end
end

---The module of the working tree that marks a project as dev's own repo, the path the binary
---embeds its modules from
local TREE_MARKER = `{EMBEDDED}/luautypes.luau`

---Tell whether a project root holds dev's own modules, so its declarations follow the working tree.
local function in_tree(root: string): boolean
    return fs.is_file(`{root}/{TREE_MARKER}`)
end

---Collect the Luau modules of the working tree as they are, keyed by their path under the
---declarations folder, with the filter `embedded_modules` applies.
local function tree_modules(dir: string, prefix: string, files: { [string]: string }, top: boolean)
    for _, name in ipairs(fs.list(dir) or {}) do
        local path = `{dir}/{name}`
        local is_folder = fs.is_dir(path)
        if wanted(top, name, is_folder) then
            if is_folder then
                tree_modules(path, `{prefix}{name}/`, files, false)
            else
                local text = fs.read(path)
                if text then
                    files[prefix .. name] = text
                end
            end
        end
    end
end

---The embedded folder that holds the LuaLS file of each Luau module, written by the build
local LUALS_EMBEDDED = "luals"

---Collect the LuaLS files of the embedded Luau modules, keyed by their path under the declarations
---folder.
local function embedded_luals(dir: string, prefix: string, files: { [string]: string })
    for _, name in ipairs(runtime.assets(dir)) do
        local path = `{dir}/{name}`
        local text = runtime.asset(path)
        if text then
            files[prefix .. name] = text
        else
            embedded_luals(path, `{prefix}{name}/`, files)
        end
    end
end

---Move each module `X.luau` that sits beside a folder `X` to `X/init.luau`.
---
---luau-analyze resolves `@dev/X/Y` only when `X` is the folder, so a file beside its folder hides
---the modules in it. The folder's own `init.luau` is dropped for it, as `@dev/X/init` is not a
---require name luau-analyze accepts.
local function beside_folders(files: { [string]: string })
    local folders: { [string]: boolean } = {}
    for path in pairs(files) do
        for folder in path:gmatch("()/") do
            folders[path:sub(1, folder - 1)] = true
        end
    end
    local moved: { [string]: string } = {}
    for path, text in pairs(files) do
        local stem = path:match("^(.*)%.luau$")
        if stem and folders[stem] then
            moved[`{stem}/init.luau`] = text
            files[path] = nil
        end
    end
    for path, text in pairs(moved) do
        files[path] = text
    end
end

---The doc type names that stand for a Luau type of their own
local BUILTIN: { [string]: string } = {
    string = "string",
    boolean = "boolean",
    number = "number",
    integer = "number",
    any = "any",
    ["nil"] = "nil",
    table = "{ [any]: any }",
}

type Cursor = {
    ---the doc type text being read
    text: string,
    ---the offset of the next character to read, from 1
    pos: number,
    ---the module source, which names the types it declares
    source: string,
}

---Tell whether a doc type name stands for a type the module can name.
---
---A name is kept only when the module declares it, so a word of a description never reads as a
---type and a type of another module, which a require cycle can leave unknown, is left open.
local function resolves(source: string, name: string): boolean
    return source:find(`\ntype {name} =`, 1, true) ~= nil
        or source:find(`\nexport type {name} =`, 1, true) ~= nil
end

local parse_union: (Cursor) -> string?

---Read one doc type with no union, optional or array marks.
local function parse_primary(cursor: Cursor): string?
    local text = cursor.text
    if text:find("^table<", cursor.pos) then
        cursor.pos += 6
        local key = parse_union(cursor)
        if not key or text:sub(cursor.pos, cursor.pos) ~= "," then
            return nil
        end
        cursor.pos = text:find("%S", cursor.pos + 1) or #text + 1
        local value = parse_union(cursor)
        if not value or text:sub(cursor.pos, cursor.pos) ~= ">" then
            return nil
        end
        cursor.pos += 1
        return `\{ [{key}]: {value} \}`
    end
    local name = text:match("^[%a_][%w_%.]*", cursor.pos)
    if not name then
        return nil
    end
    local mapped = BUILTIN[name]
    if not mapped and not resolves(cursor.source, name) then
        return nil
    end
    cursor.pos += #name
    return mapped or name
end

---Read one doc type with its optional and array marks.
local function parse_postfix(cursor: Cursor): string?
    local out = parse_primary(cursor)
    while out do
        local mark = cursor.text:sub(cursor.pos, cursor.pos + 1)
        if mark == "[]" then
            out = `\{ {out} \}`
            cursor.pos += 2
        elseif mark:sub(1, 1) == "?" then
            out = `{out}?`
            cursor.pos += 1
        else
            break
        end
    end
    return out
end

function parse_union(cursor: Cursor): string?
    local out = parse_postfix(cursor)
    while out and cursor.text:sub(cursor.pos, cursor.pos) == "|" do
        cursor.pos += 1
        local nxt = parse_postfix(cursor)
        out = if nxt then `{out} | {nxt}` else nil
    end
    return out
end

---Turn the type at the start of a doc line into Luau, nil when it does not translate.
local function luau_type(text: string, source: string): string?
    local cursor = { text = text, pos = 1, source = source }
    local out = parse_union(cursor)
    if out and (cursor.pos > #text or text:sub(cursor.pos, cursor.pos):find("%s")) then
        return out
    end
    return nil
end

type SignatureLine = {
    ---the text up to the opening parenthesis
    head: string,
    ---the text between the parentheses
    params: string,
    ---the text after the closing parenthesis
    rest: string,
}

---Split a one-line function signature into its head, its parameters and what follows them.
local function split_signature(line: string): SignatureLine?
    local head, params, rest = line:match("^(function [%w_%.:]+)%(([^()]*)%)(.*)$")
    if not head then
        head, params, rest = line:match("^(local function [%w_]+)%(([^()]*)%)(.*)$")
    end
    if head and params and rest then
        return { head = head, params = params, rest = rest }
    end
    return nil
end

---Rewrite one unannotated function line from the `---@param` and `---@return` lines above it.
---
---A parameter whose doc type does not translate is left open. A line that already names a type is
---left as it is.
local function typed_line(line: string, docs: { string }, source: string): string
    local split = split_signature(line)
    if not split or split.params:find("[{<]") then
        return line
    end
    local head, params, rest = split.head, split.params, split.rest
    local declared: { [string]: string } = {}
    local returns: { string } = {}
    local complete = true
    for _, doc in ipairs(docs) do
        local name, optional, text = doc:match("^%-%-%-@param ([%w_]+)(%??)%s+(.*)$")
        if name and optional and text then
            local typed: string = luau_type(text, source) or "any"
            local marked = optional ~= "" and not typed:find("%?$") and typed ~= "any"
            declared[name] = if marked then typed .. "?" else typed
        end
        local ret = doc:match("^%-%-%-@return%s+(.*)$")
        if ret then
            local typed = luau_type(ret, source)
            if typed then
                returns[#returns + 1] = typed
            else
                complete = false
            end
        end
    end
    local names: { string } = {}
    for raw in params:gmatch("[^,]+") do
        local name = raw:match("^%s*(.-)%s*$") or raw
        if name == "..." or name:find(":", 1, true) then
            names[#names + 1] = name
        else
            names[#names + 1] = `{name}: {declared[name] or "any"}`
        end
    end
    local out = `{head}({table.concat(names, ", ")})`
    if rest:find("%S") then
        return out .. rest
    end
    if complete and #returns == 1 then
        out ..= `: {returns[1]}`
    elseif complete and #returns > 1 then
        out ..= `: ({table.concat(returns, ", ")})`
    end
    return out
end

---Give every function of a module source the types its doc lines state.
---
---The shipped source is checked as it is, so a parameter with no type would read to a strict caller
---as a structural type that its own body infers.
---@param source the module source
---@return the source with each function signature typed, a wrapped one on one line
function M.typed_source(source: string): string
    -- Pad the source so a type on its first line is found like any other
    local padded = `\n{source}`

    -- Split the source into lines
    local all: { string } = {}
    for line in (source .. "\n"):gmatch("(.-)\n") do
        all[#all + 1] = line
    end

    -- Type each function line from the doc lines above it
    local lines: { string } = {}
    local block: { string } = {}
    local at = 1
    while at <= #all do
        local line = all[at]
        at += 1
        if line:find("^%-%-%-") then
            block[#block + 1] = line
        elseif line:find("^function ") or line:find("^local function ") then
            -- Join a signature that wraps over lines into one
            if line:find("%($") then
                local params: { string } = {}
                local stop = at
                while stop <= #all and not all[stop]:find("^%)") do
                    params[#params + 1] = all[stop]:match("^%s*(.-),?$") or ""
                    stop += 1
                end
                if stop <= #all and not table.concat(params):find("[{<(]") then
                    line = line .. table.concat(params, ", ") .. all[stop]
                    at = stop + 1
                end
            end
            line = typed_line(line, block, padded)
            block = {}
        else
            block = {}
        end
        lines[#lines + 1] = line
    end
    return table.concat(lines, "\n")
end

---Write the doc lines of a native member as `---` lines, up to its first heading.
local function doc_text(docs: { string }, indent: string): string
    local lines: { string } = {}
    for _, line in ipairs(docs) do
        if line:find("^#") then
            break
        end
        lines[#lines + 1] = if line == "" then `{indent}---` else `{indent}--- {line}`
    end
    while lines[#lines] == `{indent}---` do
        lines[#lines] = nil
    end
    if #lines == 0 then
        return ""
    end
    return table.concat(lines, "\n") .. "\n"
end

---Write the members of one module or handle type as table fields.
local function fields_text(entries: { Signature }): string
    local out: { string } = {}
    for _, entry in ipairs(entries) do
        local key = if KEYWORDS[entry.name] then `["{entry.name}"]` else entry.name
        out[#out + 1] = `{doc_text(entry.docs, "    ")}    {key}: {entry.signature},\n`
    end
    return table.concat(out)
end

---Tell whether a type name appears in a piece of Luau type text.
local function mentions(text: string, name: string): boolean
    return text:find(`%f[%w_]{name}%f[^%w_]`) ~= nil
end

---Find the handle types a module names, and the ones those names in turn.
local function used_types(
    entries: { Signature },
    types: { [string]: { Signature } }
): { [string]: boolean }
    local used: { [string]: boolean } = {}
    local queue: { { Signature } } = { entries }
    while #queue > 0 do
        local members = table.remove(queue) or {}
        for name, typed in pairs(types) do
            if not used[name] then
                for _, entry in ipairs(members) do
                    if mentions(entry.signature, name) then
                        used[name] = true
                        queue[#queue + 1] = typed
                        break
                    end
                end
            end
        end
    end
    return used
end

---Write the declaration file of one native module.
local function native_text(
    entries: { Signature },
    types: { [string]: { Signature } },
    version: string
): string
    -- Name the handle types the module uses, in order
    local names: { string } = {}
    for name in pairs(used_types(entries, types)) do
        names[#names + 1] = name
    end
    table.sort(names)

    -- Declare each handle type, then return the module's table
    local out: { string } = { string.format(HEADER, version) }
    for _, name in ipairs(names) do
        out[#out + 1] = `export type {name} = \{\n{fields_text(types[name])}\}\n`
    end
    out[#out + 1] = `return (nil :: any) :: \{\n{fields_text(entries)}\}\n`
    return table.concat(out)
end

---Group the registered native signatures into module members and handle type members.
---
---A record whose module starts with an uppercase letter belongs to a handle type, and one whose
---module starts with an underscore is left out.
local function grouped(): ({ [string]: { Signature } }, { [string]: { Signature } })
    local modules: { [string]: { Signature } } = {}
    local types: { [string]: { Signature } } = {}
    for _, entry in ipairs(runtime.signatures()) do
        local name = entry.module
        if not name:find("^_") then
            local into = name:find("^%u") and types or modules
            into[name] = into[name] or {}
            table.insert(into[name], entry)
        end
    end
    for _, group in ipairs({ modules, types }) do
        for _, entries in pairs(group) do
            table.sort(entries, function(a: Signature, b: Signature)
                return a.name < b.name
            end)
        end
    end
    return modules, types
end

---Build every declaration file for the dev that is running.
---
---The embedded Luau modules are written with the types their doc lines state, and each native
---module is written from the signature that sits beside each of its Rust functions. The folder
---also holds a `.luaurc` that turns luau-analyze's style lints off for those files and a
---`.gitignore` that ignores the folder. Under `luals` it holds one LuaLS `---@meta` file for each
---embedded Luau module and each native module, and one for the native handle types.
---
---A project whose root holds `luau/dev/luautypes.luau` is dev's own repo, and its Luau modules come
---from that working tree and not from the running dev.
---@param root the project root, nil for the modules built into the running dev
---@return files the file text keyed by path under the declarations folder
function M.files(root: string?): { [string]: string }
    local files: { [string]: string } = {}
    if root and in_tree(root) then
        tree_modules(`{root}/{EMBEDDED}`, "", files, true)
    else
        embedded_modules(EMBEDDED, "", files)
    end
    beside_folders(files)
    for path, text in pairs(files) do
        files[path] = M.typed_source(text)
    end
    local modules, types = grouped()
    for name, entries in pairs(modules) do
        files[`{name}.luau`] = native_text(entries, types, runtime.version)
    end
    embedded_luals(LUALS_EMBEDDED, `{LUALS_EMBEDDED}/`, files)
    for name, text in pairs(runtime.luals_meta()) do
        files[`{LUALS_EMBEDDED}/{name}`] = text
    end
    files[".luaurc"] = LUAURC
    files[".gitignore"] = IGNORE
    files[STAMP] = `{runtime.version}\n`
    return files
end

---Read the folder a project's `.luaurc` gives the `dev` alias.
---@param root the project root
---@return the folder, nil when the project sets no dev alias
local function alias(root: string): string?
    local text = fs.read(`{root}/.luaurc`)
    local doc: unknown = text and json.decode(text)
    local folder = shape.field(shape.field(doc, "aliases"), "dev")
    return if type(folder) == "string" then folder else nil
end

---Read the folder a project's `.luaurc` gives the `dev` alias, `FOLDER` when it sets none.
---@param root the project root
---@return the folder, relative to the root
function M.folder(root: string): string
    return alias(root) or M.FOLDER
end

---Tell why a folder is not one dev wrote: it holds files and its `.gitignore` is not dev's.
---@return the state of the `.gitignore`, nil when the folder is empty or dev's
local function foreign(dest: string): string?
    if #(fs.list(dest) or {}) == 0 then
        return nil
    end
    local path = `{dest}/.gitignore`
    local text = fs.read(path)
    if text == IGNORE then
        return nil
    elseif text ~= nil then
        return "its .gitignore holds other text"
    elseif fs.stat(path) then
        return "its .gitignore cannot be read"
    end
    return "its .gitignore is missing"
end

---List the files below a folder, as paths relative to it.
local function listed(dir: string, prefix: string, out: { string })
    for _, name in ipairs(fs.list(dir) or {}) do
        if fs.is_dir(`{dir}/{name}`) then
            listed(`{dir}/{name}`, `{prefix}{name}/`, out)
        else
            out[#out + 1] = prefix .. name
        end
    end
end

---Write one file of the declarations folder when it is missing or differs.
---@return true when the file was written, false when it was current, nil when the write failed
---@return why the write failed
local function synced(dest: string, path: string, text: string): (boolean?, string?)
    local target = `{dest}/{path}`
    if fs.read(target) == text then
        return false, nil
    end
    local made, why = fs.mkdir(fs.dirname(target), { parents = true })
    if made and fs.stat(target) then
        made, why = fs.remove(target)
    end
    if made then
        made, why = fs.write(target, text)
    end
    if not made then
        return nil, why
    end
    return true, nil
end

---Bring a declarations folder up to date, writing only the files that differ.
---
---A file the folder holds that dev no longer writes is removed. A folder that holds files and no
---`.gitignore` dev wrote is refused, so a wrong alias cannot clear a folder dev does not own.
---@param dest the declarations folder, made when it is missing
---@param root the project root, nil for the modules built into the running dev
---@return how many files were written or removed, nil when the write failed
---@return why the write failed
function M.write(dest: string, root: string?): (number?, string?)
    -- Refuse a folder dev does not own before touching it
    local files = M.files(root)
    local refusal = foreign(dest)
    if refusal then
        return nil, `The folder {dest} holds files dev did not write, and {refusal}.`
    end

    -- Make the folder before writing into it
    local ok, reason = fs.mkdir(dest, { parents = true })
    if not ok then
        return nil, reason
    end

    -- Write each file that is missing or differs, the stamp apart
    local changed = 0
    local paths: { string } = {}
    for path in pairs(files) do
        if path ~= STAMP then
            paths[#paths + 1] = path
        end
    end
    table.sort(paths)
    for _, path in ipairs(paths) do
        local wrote, why = synced(dest, path, files[path])
        if wrote == nil then
            return nil, why
        end
        changed += wrote and 1 or 0
    end

    -- Remove each file dev no longer writes
    local present: { string } = {}
    listed(dest, "", present)
    for _, path in ipairs(present) do
        if files[path] == nil then
            local removed, why = fs.remove(`{dest}/{path}`)
            if not removed then
                return nil, why
            end
            changed += 1
        end
    end

    -- Stamp the folder last, so an interrupted write is tried again
    local stamped, why = synced(dest, STAMP, files[STAMP])
    if stamped == nil then
        return nil, why
    end
    return changed + (if stamped then 1 else 0), nil
end

---Find the folder that holds one shared copy of the declarations for each dev version.
---@return the folder, `dev/types` under the data home
function M.shared_root(): string
    return `{dirs.data()}/dev/types`
end

---Tell whether a shared copy holds every file as dev declares it.
local function whole(dir: string): boolean
    if fs.read(`{dir}/{STAMP}`) ~= `{runtime.version}\n` then
        return false
    end
    for path, text in pairs(M.files()) do
        if fs.read(`{dir}/{path}`) ~= text then
            return false
        end
    end
    return true
end

---Write the shared copy for the running dev unless it is whole, and make its files read-only.
---
---A project's hard link shares the file, so a read-only file turns a write through the link into
---an error and keeps the shared copy as dev wrote it. A copy whose stamp is current but whose
---file was edited is written again.
---@return the shared copy's folder, nil when it cannot be written
local function shared_copy(): string?
    local dir = `{M.shared_root()}/{runtime.version}`
    if whole(dir) then
        return dir
    end
    if not M.write(dir) then
        return nil
    end

    local READ_ONLY_MODE = 292
    local files: { string } = {}
    listed(dir, "", files)
    for _, path in ipairs(files) do
        fs.chmod(`{dir}/{path}`, READ_ONLY_MODE)
    end
    return dir
end

---Make a project's declarations folder from hard links to the files of a shared copy.
---
---A file is replaced by removing it and linking again, so the shared copy is never written through
---a link. A link that cannot be made, as across two filesystems, is found out before a file is
---removed, so the folder is left as it was. The stamp is linked last, so an interrupted build is
---tried again.
---@param source the shared copy's folder
---@param dest the project's declarations folder, made when it is missing
---@return true when the folder is linked, nil when a link could not be made
---@return why the link failed
local function linked(source: string, dest: string): (boolean?, string?)
    ---The file linked and removed again to prove the folder can hold a link to the shared copy
    local LINK_PROBE = ".link-probe"

    -- Make the folder before linking into it
    local ok, reason = fs.mkdir(dest, { parents = true })
    if not ok then
        return nil, reason
    end

    -- Prove a link can be made before any file of the folder is removed
    local probe = `{dest}/{LINK_PROBE}`
    if fs.stat(probe) then
        fs.remove(probe)
    end
    ok, reason = fs.hardlink(`{source}/{STAMP}`, probe)
    if not ok then
        return nil, reason
    end
    fs.remove(probe)

    -- Link each file of the shared copy, the stamp apart
    local files: { string } = {}
    listed(source, "", files)
    table.sort(files)
    local wanted: { [string]: boolean } = {}
    for _, path in ipairs(files) do
        wanted[path] = true
        if path ~= STAMP then
            local target = `{dest}/{path}`
            ok, reason = fs.mkdir(fs.dirname(target), { parents = true })
            if ok and fs.stat(target) then
                ok, reason = fs.remove(target)
            end
            if ok then
                ok, reason = fs.hardlink(`{source}/{path}`, target)
            end
            if not ok then
                return nil, reason
            end
        end
    end

    -- Remove each file the shared copy does not hold
    local present: { string } = {}
    listed(dest, "", present)
    for _, path in ipairs(present) do
        if not wanted[path] then
            ok, reason = fs.remove(`{dest}/{path}`)
            if not ok then
                return nil, reason
            end
        end
    end

    -- Stamp the folder last
    local stamp = `{dest}/{STAMP}`
    if fs.stat(stamp) then
        ok, reason = fs.remove(stamp)
    end
    if ok then
        ok, reason = fs.hardlink(`{source}/{STAMP}`, stamp)
    end
    return ok or nil, reason
end

---Remove the shared copies of every older dev version but the newest one.
---
---A copy of the running version and of a newer one is left, which lets two dev builds used in turn
---keep each other's copy. A project's links keep their data after a prune, and a folder whose name
---is no version is left.
local function prune()
    local root = M.shared_root()
    local older: { string } = {}
    for _, name in ipairs(fs.list(root) or {}) do
        if version.compare(name, runtime.version) == -1 then
            older[#older + 1] = name
        end
    end
    table.sort(older, function(a: string, b: string)
        return version.compare(a, b) == 1
    end)
    for index = 2, #older do
        fs.remove(`{root}/{older[index]}`, { recursive = true })
    end
end

---Bring a project's declarations folder up to date when its `.luaurc` sets the `dev` alias.
---
---A folder whose stamp names the running dev is left alone after one small read. A project with no
---alias and a folder that holds files dev did not write are skipped. The folder is built from hard
---links to one shared copy per dev version, and a link that cannot be made gives the project its
---own copy. A project that holds `luau/dev/luautypes.luau` gets its own copy at once, written from
---its working tree, which belongs to one checkout.
---@param root the project root
---@return why the write failed, nil when the folder is current or was skipped
function M.refresh(root: string): string?
    local folder = alias(root)
    if not folder then
        return nil
    end
    local dest = `{root}/{folder}`
    if fs.read(`{dest}/{STAMP}`) == `{runtime.version}\n` or foreign(dest) ~= nil then
        return nil
    end
    if in_tree(root) then
        local changed, reason = M.write(dest, root)
        return if changed then nil else tostring(reason)
    end
    local source = shared_copy()
    if source then
        prune()
        if linked(source, dest) then
            return nil
        end
    end
    local changed, reason = M.write(dest)
    return not changed and tostring(reason) or nil
end

return M

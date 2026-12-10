--!strict
local os = require("@dev/os")
local fs = require("@dev/fs")

local M = {}

export type Kind = "rust" | "love2d" | "godot" | "node" | "lua" | "make" | "none"
type KindSet = {
    ---a Cargo project
    RUST: Kind,
    ---a LOVE project
    LOVE2D: Kind,
    ---a Godot project
    GODOT: Kind,
    ---a Node project
    NODE: Kind,
    ---a plain Lua project
    LUA: Kind,
    ---a Make project
    MAKE: Kind,
    ---a project of no known kind
    NONE: Kind,
}
local Kind: KindSet = {
    RUST = "rust",
    LOVE2D = "love2d",
    GODOT = "godot",
    NODE = "node",
    LUA = "lua",
    MAKE = "make",
    NONE = "none",
}

local LUA_SEARCH_DEPTH = 4

local function physical_cwd(): string
    local path = fs.realpath(".")
    if not path then
        local pwd = os.getenv("PWD")
        local where = "The current directory"
        if pwd and pwd:sub(1, 1) == "/" then
            where = "The working directory " .. pwd
        end
        os.stderr:write(where, " cannot be read.\n")
        return os.exit(1)
    end
    return path
end

local function ancestor_with(
    markers: { string },
    cwd: string,
    test: (marker: string) -> boolean
): string?
    local dir = cwd
    while dir ~= "/" and dir ~= "." do
        for _, marker in ipairs(markers) do
            if test(dir .. "/" .. marker) then
                return dir
            end
        end
        dir = fs.dirname(dir)
    end
    return nil
end

local function vcs_root(argv: { string }): string?
    if not os.which(argv[1]) then
        return nil
    end
    local out, code = os.capture(argv, { stderr = "null" })
    if code == 0 then
        return (out:gsub("\n$", ""))
    end
    return nil
end

local function inside(path: string, dir: string): boolean
    return path ~= dir and path:sub(1, #dir + 1) == dir .. "/"
end

local function absolute(path: string?, cwd: string): string?
    if path and path:sub(1, 1) ~= "/" then
        return cwd .. "/" .. path
    end
    return path
end

local function owns_git_dir(jj_real: string, common: string): boolean
    local common_real = fs.realpath(common) or common
    return common_real == jj_real .. "/.git" or inside(common_real, jj_real .. "/.git")
end

local function deeper_root(jj: string?, git: string?, common: string?): string?
    if not (jj and git) then
        return jj or git
    end
    local jj_real = fs.realpath(jj) or jj
    local git_real = fs.realpath(git) or git
    if inside(git_real, jj_real) and common and owns_git_dir(jj_real, common) then
        return git
    end
    return jj
end

---The project types dev knows.
M.Kind = Kind

---Find the project root.
---
---1. As root we only test that `.jj`, `.git` or `.dev` exists, walking up from
---   the current directory, and run no command.
---2. Otherwise it is the deeper of `jj root` and `git rev-parse --show-toplevel`
---   when both answer and git's common directory is the jj checkout's own
---   `.git`, making a linked git worktree nested under a colocated jj checkout
---   its own root, while an unrelated clone nested there leaves the jj root.
---   With one answer it is that one, and with none it is the nearest
---   directory holding `.dev`.
---3. With none of those it is the current directory.
---@return string root absolute path of the project
function M.root()
    local cwd = physical_cwd()
    if os.getuid() == 0 then
        return ancestor_with({ ".jj", ".git", ".dev" }, cwd, fs.exists) or cwd
    end
    return deeper_root(
        vcs_root({ "jj", "root" }),
        vcs_root({ "git", "rev-parse", "--show-toplevel" }),
        absolute(vcs_root({ "git", "rev-parse", "--git-common-dir" }), cwd)
    ) or ancestor_with({ ".dev" }, cwd, fs.is_dir) or cwd
end

local function has_lua_file(root: string): boolean
    local out = os.capture({
        "find",
        "-H",
        root,
        "-mindepth",
        "1",
        "-maxdepth",
        tostring(LUA_SEARCH_DEPTH),
        "(",
        "-name",
        ".*",
        "-o",
        "-name",
        "node_modules",
        "-o",
        "-name",
        "target",
        ")",
        "-prune",
        "-o",
        "-type",
        "f",
        "-name",
        "*.lua",
        "-print",
        "-quit",
    }, { stderr = "null" })
    return out ~= ""
end

---Name the project's language by the files in its root.
---@param root project root
---@return nil when no file points to a type
function M.detect_type(root: string): Kind?
    if fs.is_file(root .. "/Cargo.toml") then
        return Kind.RUST
    elseif fs.is_file(root .. "/main.lua") and fs.is_file(root .. "/conf.lua") then
        return Kind.LOVE2D
    elseif fs.is_file(root .. "/project.godot") then
        return Kind.GODOT
    elseif fs.is_file(root .. "/package.json") then
        return Kind.NODE
    elseif has_lua_file(root) then
        return Kind.LUA
    elseif fs.is_file(root .. "/Makefile") then
        return Kind.MAKE
    end
    return nil
end

return M

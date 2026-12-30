--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local fs = require("@dev/fs")

local ROOTS = { "luau", ".dev/project", ".dev/commands", ".dev/lib", "tests" }

local RETIRED = {
    devos = true,
    dev_command = true,
    dev_text = true,
    dev_lock = true,
    dev_project = true,
    dev_remote = true,
    dev_spec = true,
    spec_check = true,
}

local TEST_CALLS = { "test", "eq", "ok", "raises" }
local BUILTIN_OS = { "time", "date", "clock", "difftime" }

type Binding = {
    ---the line of the require call
    line: number,
    ---the local name the module is bound to
    name: string,
    ---the module path inside the require call
    module: string,
}

---Collect every .luau file under a path, sorted.
local function luau_files(path: string, found: { string })
    if fs.is_dir(path) then
        local names = fs.list(path) or {}
        table.sort(names)
        for _, name in ipairs(names) do
            luau_files(`{path}/{name}`, found)
        end
    elseif path:find("%.luau$") then
        found[#found + 1] = path
    end
end

---Read the module bindings of a source, as `local NAME = require("@dev/MODULE")` lines.
local function bindings(source: string): { Binding }
    local found = {}
    local number = 0
    for line in (source .. "\n"):gmatch("(.-)\n") do
        number += 1
        local name, module = line:match('^%s*local ([%w_]+) = require%("@dev/([%w_/]+)"%)%s*$')
        if name then
            found[#found + 1] = { line = number, name = name, module = module }
        end
    end
    return found
end

---Tell whether a source calls the built-in `os` for a time or a date.
local function calls_builtin_os(source: string): boolean
    for _, name in ipairs(BUILTIN_OS) do
        if (" " .. source):find(`[^%w_.\"'@/]os%.{name}%(`) then
            return true
        end
    end
    return false
end

---Name what is wrong with a binding, or nil when the name is allowed.
---
---A name is allowed when it is the module's last path segment, or the parent and last segment
---joined by an underscore in a file that also binds another module with the same last segment.
---`dev_os` is the one name that must go with a call to the built-in `os`, and `os` must not.
local function wrong_name(binding: Binding, all: { Binding }, builtin: boolean): string?
    local parent, last = binding.module:match("([%w_]+)/([%w_]+)$")
    last = last or binding.module
    if binding.module == "os" then
        if binding.name == "dev_os" and not builtin then
            return "dev_os is for a file that calls the built-in os, bind os"
        end
        if binding.name == "os" and builtin then
            return "os hides the built-in os this file calls, bind dev_os"
        end
        if binding.name == "os" or binding.name == "dev_os" then
            return nil
        end
    end
    if binding.name == last then
        return nil
    end
    if RETIRED[binding.name] then
        return `{binding.name} is a retired alias, bind {last}`
    end
    if parent and binding.name == `{parent}_{last}` then
        for _, other in ipairs(all) do
            if other ~= binding and other.name == last then
                return nil
            end
        end
    end
    return `{binding.name} binds @dev/{binding.module}, bind {last}`
end

---List the problems of one source as `path:line: reason`, in line order.
local function file_problems(path: string, source: string): { string }
    local all = bindings(source)
    local builtin = calls_builtin_os(source)
    local bound: { [string]: boolean } = {}
    local problems = {}
    for _, binding in ipairs(all) do
        local why = wrong_name(binding, all, builtin)
        if why then
            problems[#problems + 1] = `{path}:{binding.line}: {why}`
        end
        bound[binding.name] = true
    end
    local number = 0
    for line in (source .. "\n"):gmatch("(.-)\n") do
        number += 1
        local name = line:match("^local function ([%w_]+)") or line:match("^local ([%w_]+)[ ,=]")
        if name and bound[name] and not line:find('= require%("@dev/') then
            problems[#problems + 1] = `{path}:{number}: {name} hides the require bound to it`
        end
    end
    table.sort(problems)
    return problems
end

---Blank every line of a Markdown source outside its lua and luau fences, to keep line numbers.
local function fenced_luau(source: string): string
    local kept = {}
    local fence: string? = nil
    for line in (source .. "\n"):gmatch("(.-)\n") do
        local info = line:match("^%s*```(%w*)")
        local code = false
        if fence == nil and info then
            fence = info
        elseif fence ~= nil and line:find("^%s*```%s*$") then
            fence = nil
        else
            code = fence == "lua" or fence == "luau"
        end
        kept[#kept + 1] = code and line or ""
    end
    return table.concat(kept, "\n")
end

---List the Markdown files dev ships.
local function shipped_markdown(): { string }
    local found = { "init/README.md", ".dev/README.md" }
    local names = fs.list("docs") or {}
    table.sort(names)
    for _, name in ipairs(names) do
        if name:find("%.md$") then
            found[#found + 1] = `docs/{name}`
        end
    end
    return found
end

local files: { string } = {}
for _, root in ipairs(ROOTS) do
    luau_files(root, files)
end

test("every require local binds its module's last path segment", function()
    -- Check each source under the roots
    local problems = {}
    for _, path in ipairs(files) do
        for _, problem in ipairs(file_problems(path, assert(fs.read(path)))) do
            problems[#problems + 1] = problem
        end
    end

    -- Expect no misnamed or hidden binding, and a tree that was really read
    eq(problems, {})
    ok(#files > 300, `only {#files} files were read`)
end)

test("no test file starts a line with a testing call or binds the t alias", function()
    -- Check every line of every test file, fixtures that feed the runner aside
    local problems = {}
    for _, path in ipairs(files) do
        if path:find("^tests/lua/") and not path:find("^tests/lua/fixtures/") then
            local number = 0
            for line in (assert(fs.read(path)) .. "\n"):gmatch("(.-)\n") do
                number += 1
                for _, call in ipairs(TEST_CALLS) do
                    if line:find(`^%s*testing%.{call}%f[%W]`) then
                        problems[#problems + 1] =
                            `{path}:{number}: pick {call} from testing on one line`
                    end
                end
                if line:find('^%s*local t = require%("@dev/testing"%)') then
                    problems[#problems + 1] = `{path}:{number}: the t alias is gone, bind testing`
                end
            end
        end
    end

    -- Expect no test file to call through testing at the start of a line
    eq(problems, {})
end)

test("a bad binding is named by path, line and reason", function()
    -- Write a source that breaks each rule once, and one that follows them
    local clock = "os." .. "time()"
    local bad = table.concat({
        'local dev_command = require("@dev/command")',
        'local board = require("@dev/board/core")',
        'local cmd_config = require("@dev/cmd/config")',
        'local dev_os = require("@dev/os")',
        'local fs = require("@dev/fs")',
        "local function fs() end",
        "",
    }, "\n")
    local good = table.concat({
        'local config = require("@dev/config")',
        'local cmd_config = require("@dev/cmd/config")',
        'local dev_os = require("@dev/os")',
        `local now = {clock}`,
        "",
    }, "\n")
    local shadowed = table.concat({
        'local os = require("@dev/os")',
        `local now = {clock}`,
        "",
    }, "\n")

    -- Expect the exact lines for the bad source, and the rest to pass or fail as named
    eq(file_problems("bad.luau", bad), {
        "bad.luau:1: dev_command is a retired alias, bind command",
        "bad.luau:2: board binds @dev/board/core, bind core",
        "bad.luau:3: cmd_config binds @dev/cmd/config, bind config",
        "bad.luau:4: dev_os is for a file that calls the built-in os, bind os",
        "bad.luau:6: fs hides the require bound to it",
    })
    eq(file_problems("good.luau", good), {})
    eq(file_problems("shadowed.luau", shadowed), {
        "shadowed.luau:1: os hides the built-in os this file calls, bind dev_os",
    })
end)

test("every luau code fence in a shipped Markdown file binds the allowed names", function()
    -- Check the fences of each shipped Markdown file
    local problems = {}
    local markdown = shipped_markdown()
    for _, path in ipairs(markdown) do
        for _, problem in ipairs(file_problems(path, fenced_luau(assert(fs.read(path))))) do
            problems[#problems + 1] = problem
        end
    end

    -- Expect no misnamed binding, and fences that were really read
    eq(problems, {})
    ok(#markdown > 8, `only {#markdown} Markdown files were listed`)
    local samples = bindings(fenced_luau(assert(fs.read("init/README.md"))))
    ok(#samples > 5, `only {#samples} requires were read from the init README`)
end)

test("a bad binding in a luau fence is named by line, and other text is skipped", function()
    -- Write a page that binds the retired name in prose, a shell fence and a luau fence
    local page = table.concat({
        'local dev_command = require("@dev/command")',
        "```sh",
        'local dev_command = require("@dev/command")',
        "```",
        "```luau",
        'local dev_text = require("@dev/text")',
        'local text = require("@dev/text")',
        "```",
        'local dev_lock = require("@dev/lock")',
        "```lua",
        'local board = require("@dev/board/core")',
        "```",
        "",
    }, "\n")

    -- Expect only the two luau fences to report, at their own lines
    eq(file_problems("page.md", fenced_luau(page)), {
        "page.md:11: board binds @dev/board/core, bind core",
        "page.md:6: dev_text is a retired alias, bind text",
    })
end)

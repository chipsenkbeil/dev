--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local fs = require("@dev/fs")
local os = require("@dev/os")
local support = require("./support")

local SKIPS = {
    "--skip",
    "fmt",
    "--skip",
    "stylua",
    "--skip",
    "luau-analyze",
    "--skip",
    "clippy",
    "--skip",
    "ast-grep",
    "--skip",
    "sort",
    "--skip",
    "deny",
}

local function script(name: string): string
    return table.concat({ "--!strict", `return require("@dev/lintset/rust").{name}()`, "" }, "\n")
end

local function manifest(edition: string): string
    return table.concat({
        "[package]",
        'name = "demo"',
        'version = "0.1.0"',
        `edition = "{edition}"`,
        "publish = false",
        "",
    }, "\n")
end

local function lines(...: string): string
    return table.concat({ ... }, "\n")
end

local function lint_args(): { string }
    local args = { "lint" }
    for _, word in ipairs(SKIPS) do
        args[#args + 1] = word
    end
    return args
end

local function contains(text: string, part: string)
    ok(text:find(part, 1, true), `missing {part} in {text}`)
end

test("lint fails a wrong edition, a derive list out of order and a bare doc summary", function()
    local root = support.sandbox({
        [".dev/commands/lint.luau"] = script("lint"),
        ["Cargo.toml"] = manifest("2021"),
        ["src/lib.rs"] = lines("#[derive(Debug, Clone)]", "pub struct A;", ""),
        ["src/doc.luau"] = lines("---Add a thing", "local function add() end", ""),
    }, {})

    local out, code = support.dev(root, lint_args())
    fs.remove(root, { recursive = true })
    eq(code, 1)
    contains(out, "Cargo.toml: edition is '2021', want 2024")
    contains(out, "src/lib.rs:1: derive list out of order")
    contains(out, "src/doc.luau:1: a doc summary must end in a period, add one")
    contains(out, "These checks failed: manifests, derive order, luau summaries.")
end)

test("lint passes a project whose edition, derive list and doc summary are right", function()
    local root = support.sandbox({
        [".dev/commands/lint.luau"] = script("lint"),
        ["Cargo.toml"] = manifest("2024"),
        ["src/lib.rs"] = lines("#[derive(Clone, Debug)]", "pub struct A;", ""),
        ["src/doc.luau"] = lines("---Add a thing.", "local function add() end", ""),
    }, {})

    local out, code = support.dev(root, lint_args())
    fs.remove(root, { recursive = true })
    eq(code, 0)
    ok(not out:find("These checks failed", 1, true), out)
end)

test("fmt adds the summary period outside hidden folders and drops a one-liner period", function()
    local bare = lines("---Add a thing", "local function add() end", "")
    local root = support.sandbox({
        [".dev/commands/fmt.luau"] = script("fmt"),
        [".dev/rust-nightly"] = "nightly-2026-01-01\n",
        ["src/lib.rs"] = lines("// say it.", "fn a() {}", ""),
        ["src/doc.luau"] = bare,
        [".hidden/bad.luau"] = bare,
    }, { "cargo", "stylua" })

    local out, code = support.dev(root, { "fmt" })
    local rust = fs.read(root .. "/src/lib.rs")
    local luau = fs.read(root .. "/src/doc.luau")
    local hidden = fs.read(root .. "/.hidden/bad.luau")
    fs.remove(root, { recursive = true })
    eq(code, 0)
    contains(out, "cargo +nightly-2026-01-01 fmt")
    contains(out, "stylua --config-path stylua.toml")
    eq(rust, lines("// say it", "fn a() {}", ""))
    eq(luau, lines("---Add a thing.", "local function add() end", ""))
    eq(hidden, bare)
end)

test("fmt gives the reason when a Luau file cannot be read", function()
    if os.capture({ "id", "-u" }):match("^0") then
        print("skip - root reads every file")
        return
    end
    local root = support.sandbox({
        [".dev/commands/fmt.luau"] = script("fmt"),
        [".dev/rust-nightly"] = "nightly-2026-01-01\n",
        ["src/doc.luau"] = lines("---Add a thing", "local function add() end", ""),
    }, { "cargo", "stylua" })
    assert(os.run({ "chmod", "000", root .. "/src/doc.luau" }) == 0, "chmod failed")

    local out, code = support.dev(root, { "fmt" })
    fs.remove(root, { recursive = true })
    eq(code, 1)
    contains(out, "src/doc.luau")
end)

test("fmt fails when the pinned nightly file is missing", function()
    local root = support.sandbox({ [".dev/commands/fmt.luau"] = script("fmt") }, { "cargo" })

    local out, code = support.dev(root, { "fmt" })
    fs.remove(root, { recursive = true })
    eq(code, 1)
    contains(out, "The `.dev/rust-nightly` file is missing or empty.")
end)

test("a script can replace a field of the spec the module builds", function()
    local call = 'return require("@dev/lintset/rust").fmt({ summary = "Format it my way" })'
    local root = support.sandbox({
        [".dev/commands/fmt.luau"] = lines("--!strict", call, ""),
    }, {})

    local out, code = support.dev(root, { "fmt", "--help" })
    fs.remove(root, { recursive = true })
    eq(code, 0)
    contains(out, "Format it my way")
end)

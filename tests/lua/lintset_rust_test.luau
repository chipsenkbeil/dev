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

local function lint_args(keep: string?): { string }
    local args = { "lint" }
    for index, word in ipairs(SKIPS) do
        if keep == nil or (word ~= keep and SKIPS[index + 1] ~= keep) then
            args[#args + 1] = word
        end
    end
    return args
end

local function contains(text: string, part: string)
    ok(text:find(part, 1, true), `missing {part} in {text}`)
end

-- Lint a project with a stylua stub that prints `reported`, and a pin file when `pin` is set
local function lint_with_stylua(pin: string?, reported: string): (string, number)
    -- Lay out the project, with the pin file only when asked for
    local files = {
        [".dev/commands/lint.luau"] = script("lint"),
        ["Cargo.toml"] = manifest("2024"),
    }
    if pin then
        files[".dev/stylua-version"] = `{pin}\n`
    end
    local root = support.sandbox(files, {})

    -- Put the stylua stub on the sandbox's PATH
    assert(fs.write(root .. "/bin/stylua", lines("#!/bin/sh", `echo "{reported}"`, "")))
    assert(os.run({ "chmod", "755", root .. "/bin/stylua" }) == 0, "chmod failed")

    -- Run lint with the stylua check kept
    local out, code = support.dev(root, lint_args("stylua"))
    fs.remove(root, { recursive = true })
    return out, code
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

test("the stylua check fails on a version other than the pin", function()
    local out, code = lint_with_stylua("2.7.0", "stylua 2.6.0")
    eq(code, 1)
    contains(out, "The installed stylua is 2.6.0, but `.dev/stylua-version` pins 2.7.0.")
    contains(out, "These checks failed: stylua.")
end)

test("the stylua check passes on the pinned version", function()
    local out, code = lint_with_stylua("2.7.0", "stylua 2.7.0")
    eq(code, 0)
    ok(not out:find("pins 2.7.0", 1, true), out)
end)

test("the stylua check fails when stylua prints no version", function()
    local out, code = lint_with_stylua("2.7.0", "no version here")
    eq(code, 1)
    contains(out, "The installed stylua has an unknown version")
end)

test("the stylua check passes when the repo pins no version", function()
    local out, code = lint_with_stylua(nil, "stylua 1.0.0")
    eq(code, 0)
    ok(not out:find("pins", 1, true), out)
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

local function failing_root(extra: { [string]: string }?)
    local files = {
        [".dev/commands/lint.luau"] = script("lint"),
        ["Cargo.toml"] = manifest("2021"),
        ["src/lib.rs"] = lines("#[derive(Debug, Clone)]", "pub struct A;", ""),
        ["src/doc.luau"] = lines("---Add a thing", "local function add() end", ""),
    }
    for name, text in pairs(extra or {}) do
        files[name] = text
    end
    return support.sandbox(files, {})
end

local function lint_with(words: { string }, extra: { [string]: string }?): (string, number?)
    local root = failing_root(extra)
    local args = { "lint" }
    for _, word in ipairs(words) do
        args[#args + 1] = word
    end
    local out, code = support.dev(root, args)
    fs.remove(root, { recursive = true })
    return out, code
end

test("--only runs the named check alone", function()
    local out, code = lint_with({ "--only", "derive-order" })

    eq(code, 1)
    contains(out, "src/lib.rs:1: derive list out of order")
    contains(out, "These checks failed: derive order.")
    ok(not out:find("edition is", 1, true), out)
    ok(not out:find("a doc summary must end", 1, true), out)
end)

test("--only runs every check of a named category", function()
    local out, code = lint_with({ "--only", "rust" })

    eq(code, 1)
    contains(out, "Cargo.toml: edition is '2021', want 2024")
    contains(out, "src/lib.rs:1: derive list out of order")
    contains(out, "These checks failed: manifests, derive order.")
    ok(not out:find("a doc summary must end", 1, true), out)
end)

test("a skipped word stays out even when only names it or its category", function()
    local named, named_code = lint_with({
        "--only",
        "manifests",
        "--only",
        "derive-order",
        "--skip",
        "derive-order",
    })
    eq(named_code, 1)
    contains(named, "These checks failed: manifests.")
    ok(not named:find("derive list out of order", 1, true), named)

    local category, category_code = lint_with({ "--only", "rust", "--skip", "manifests" })
    eq(category_code, 1)
    contains(category, "These checks failed: derive order.")
    ok(not category:find("edition is", 1, true), category)
end)

test("an unknown word exits 2 and names the words of the table", function()
    local out, code = lint_with({ "--only", "nosuchword" })
    eq(code, 2)
    contains(out, "nosuchword")
    contains(out, "cargo-clippy")
    contains(out, "luau-summaries")

    local skip_out, skip_code = lint_with({ "--skip", "nosuchword" })
    eq(skip_code, 2)
    contains(skip_out, "derive-order")
end)

test("a selection with no check exits 2", function()
    local out, code = lint_with({ "--only", "deny", "--skip", "deny" })

    eq(code, 2)
    contains(out, "The selection leaves no check to run.")
    ok(not out:find("These checks failed", 1, true), out)
end)

test("the skip words are the words of the table and no second list exists", function()
    -- A project that still sets [lint] skip and reads ctx.skip gets no second vocabulary
    local hook = lines(
        "--!strict",
        "return function(lint: any, ctx: any)",
        '    lint:step("hook ran")',
        "    if ctx.skip ~= nil then",
        '        lint:fail("hook", "ctx.skip is set")',
        "    end",
        "end",
        ""
    )
    local extra = {
        [".dev/project/lint.luau"] = hook,
        [".dev/config.toml"] = lines("[lint]", 'skip = ["derive-order"]', ""),
    }

    -- Expect a word the config lists to be refused as an unknown flag word
    local refused, refused_code = lint_with({ "--skip", "wasm-stamp" }, extra)
    eq(refused_code, 2)
    contains(refused, "wasm-stamp")

    -- Expect the config to skip nothing and the hook to get no skip map
    local out, code = lint_with({ "--only", "rust", "--only", "hook" }, extra)
    eq(code, 1)
    contains(out, "src/lib.rs:1: derive list out of order")
    contains(out, "> hook ran")
    ok(not out:find("ctx.skip is set", 1, true), out)
end)

test("the long help of lint lists the words of the table by category", function()
    local root = failing_root()
    local help, help_code = support.dev(root, { "lint", "--help" })
    fs.remove(root, { recursive = true })
    eq(help_code, 0)
    for _, word in ipairs({ "--only", "--skip", "tools:", "fmt,", "stylua,", "luau-analyze," }) do
        contains(help, word)
    end
    for _, word in ipairs({ "cargo-clippy", "ast-grep-scan", "sort,", "deny" }) do
        contains(help, word)
    end
end)

local LIST_MODULE = lines(
    "--!strict",
    "return {",
    "    {",
    '        word = "mine-one",',
    '        category = "mine",',
    "        run = function(lint: any, ctx: any)",
    '            lint:step("mine one ran")',
    "        end,",
    "    },",
    "    {",
    '        word = "mine-two",',
    '        category = "mine",',
    "        run = function(lint: any, ctx: any)",
    '            lint:step("mine two ran")',
    '            lint:fail("mine two", "two found a problem")',
    "        end,",
    "    },",
    "}",
    ""
)

test("a project module that returns a list adds its checks to the table", function()
    -- Give the project a module that lists two checks
    local extra = { [".dev/project/lint.luau"] = LIST_MODULE }

    -- Expect each check to run alone by its word, and both by their category
    local one, one_code = lint_with({ "--only", "mine-one" }, extra)
    eq(one_code, 0)
    contains(one, "> mine one ran")
    ok(not one:find("mine two ran", 1, true), one)
    local two, two_code = lint_with({ "--only", "mine-two" }, extra)
    eq(two_code, 1)
    contains(two, "two found a problem")
    contains(two, "These checks failed: mine two.")
    local both, both_code = lint_with({ "--only", "mine" }, extra)
    eq(both_code, 1)
    contains(both, "> mine one ran")
    contains(both, "> mine two ran")

    -- Expect a skip to leave one out while the built-in category still runs
    local mixed, mixed_code =
        lint_with({ "--only", "rust", "--only", "mine", "--skip", "mine-two" }, extra)
    eq(mixed_code, 1)
    contains(mixed, "> mine one ran")
    contains(mixed, "These checks failed: manifests, derive order.")
    ok(not mixed:find("mine two ran", 1, true), mixed)

    -- Expect the help to list the words under their category
    local root = failing_root(extra)
    local help, help_code = support.dev(root, { "lint", "--help" })
    fs.remove(root, { recursive = true })
    eq(help_code, 0)
    contains(help, "- mine: mine-one, mine-two")
end)

test("a project module that returns a function runs as one check under one word", function()
    -- Give the project a module that returns one function
    local hook = lines(
        "--!strict",
        "return function(lint: any, ctx: any)",
        '    lint:step("hook ran")',
        "end",
        ""
    )
    local extra = { [".dev/project/lint.luau"] = hook }

    -- Expect the word hook and its category project to pick it alone
    local named, named_code = lint_with({ "--only", "hook" }, extra)
    eq(named_code, 0)
    contains(named, "> hook ran")
    local category, category_code = lint_with({ "--only", "project" }, extra)
    eq(category_code, 0)
    contains(category, "> hook ran")

    -- Expect a skip to leave it out and the help to list it
    local skipped, skipped_code = lint_with({ "--only", "rust", "--skip", "hook" }, extra)
    eq(skipped_code, 1)
    ok(not skipped:find("hook ran", 1, true), skipped)
    local root = failing_root(extra)
    local help, help_code = support.dev(root, { "lint", "--help" })
    fs.remove(root, { recursive = true })
    eq(help_code, 0)
    contains(help, "- project: hook")
end)

test("a table that holds a word twice does not load", function()
    local function check(word: string, category: string): string
        return `\{ word = "{word}", category = "{category}", run = function() end },`
    end
    local function module(...: string): string
        return lines("--!strict", "return {", table.concat({ ... }, "\n"), "}", "")
    end

    -- Expect each module to stop the command and its error to name the word
    local cases = {
        { word = "derive-order", text = module(check("derive-order", "mine")) },
        { word = "mine-one", text = module(check("mine-one", "mine"), check("mine-one", "mine")) },
        { word = "rust", text = module(check("rust", "mine")) },
        { word = "fmt", text = module(check("mine-one", "fmt")) },
    }
    for _, case in ipairs(cases) do
        local out, code = lint_with({}, { [".dev/project/lint.luau"] = case.text })
        eq(code, 1)
        contains(out, `The word {case.word} names`)
        ok(not out:find("These checks failed", 1, true), out)
    end
end)

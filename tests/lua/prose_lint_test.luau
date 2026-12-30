--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local fs = require("@dev/fs")
local prose = require("@dev/prose")
local support = require("./support")

local function lines(...: string): string
    return table.concat({ ... }, "\n")
end

local MANIFEST = lines(
    "[package]",
    'name = "demo"',
    'version = "0.1.0"',
    'edition = "2024"',
    "publish = false",
    ""
)

local LINT_SCRIPT = lines("--!strict", 'return require("@dev/lintset/rust").lint()', "")

local function baseline(path: string, count: number): string
    return lines("[[row]]", 'check = "prose"', `path = "{path}"`, `count = {count}`, "")
end

local function prose_lint(files: { [string]: string }): (string, number?)
    local all = {
        [".dev/commands/lint.luau"] = LINT_SCRIPT,
        ["Cargo.toml"] = MANIFEST,
    }
    for name, text in pairs(files) do
        all[name] = text
    end
    local root = support.sandbox(all, {})
    local out, code = support.dev(root, { "lint", "--only", "prose" })
    fs.remove(root, { recursive = true })
    return out, code
end

local function contains(text: string, part: string)
    ok(text:find(part, 1, true), `missing {part} in {text}`)
end

test("the prose lint step fails only a file whose count rose", function()
    -- Give the docs one hit and two hits
    local one_hit = lines("# Notes", "", "This works because it is simple.", "")
    local two_hits =
        lines("# Notes", "", "This works because it is simple.", "It works since it is small.", "")
    local row = ".dev/project/lint-baseline.toml"

    -- Expect a README with a reason word and no row of its own to fail and name the hit
    local fresh, fresh_code = prose_lint({
        ["README.md"] = one_hit,
        [row] = baseline("docs/old.md", 1),
    })
    eq(fresh_code, 1)
    contains(fresh, `README.md:3: {prose.Rule.REASON_WORD} "because"`)
    contains(fresh, "the baseline holds no row for it")

    -- Expect a file at its row to pass
    local at_row, at_code = prose_lint({
        ["docs/guide.md"] = one_hit,
        [row] = baseline("docs/guide.md", 1),
    })
    eq(at_code, 0)
    ok(not at_row:find(prose.Rule.REASON_WORD, 1, true), at_row)

    -- Expect a file below its row to pass and point at the prune command
    local below, below_code = prose_lint({
        ["docs/guide.md"] = one_hit,
        [row] = baseline("docs/guide.md", 3),
    })
    eq(below_code, 0)
    contains(below, "dev baseline prune")

    -- Expect a file whose count rose above its row to fail and list every hit of the file
    local over, over_code = prose_lint({
        ["docs/guide.md"] = two_hits,
        [row] = baseline("docs/guide.md", 1),
    })
    eq(over_code, 1)
    contains(over, "docs/guide.md: 2 hits of the prose check, and the baseline allows 1")
    contains(over, `docs/guide.md:3: {prose.Rule.REASON_WORD} "because"`)
    contains(over, `docs/guide.md:4: {prose.Rule.REASON_WORD} "since"`)
end)

test("the prose lint step reads the README, docs and help pages and no other Markdown", function()
    -- Give every folder the same text with one hit
    local hit = lines("This works because it is simple.", "")

    -- Expect each prose folder to report its hit, and the other folders to report none
    local out, code = prose_lint({
        ["README.md"] = hit,
        ["docs/commands/run.md"] = hit,
        [".dev/help/overview.md"] = hit,
        ["notes/todo.md"] = hit,
        ["CHANGELOG.md"] = hit,
        [".dev/project/lint-baseline.toml"] = baseline("docs/old.md", 1),
    })
    eq(code, 1)
    contains(out, "README.md:1:")
    contains(out, "docs/commands/run.md:1:")
    contains(out, ".dev/help/overview.md:1:")
    ok(not out:find("notes/todo.md", 1, true), out)
    ok(not out:find("CHANGELOG.md", 1, true), out)
end)

test("the prose check passes with one line in a repo with no prose rows", function()
    -- Give the docs two hits and a baseline that holds a row for another check only
    local two_hits = lines("This works because it is simple.", "It works since it is small.", "")
    local other = lines("[[row]]", 'check = "other"', 'path = "docs/guide.md"', "count = 1", "")

    -- Expect a repo with no baseline file to pass and name the count and the adopt command
    local bare, bare_code = prose_lint({ ["docs/guide.md"] = two_hits })
    eq(bare_code, 0)
    contains(bare, "found 2 hits")
    contains(bare, "dev baseline adopt prose")
    ok(not bare:find("These checks failed", 1, true), bare)
    ok(not bare:find("docs/guide.md:1:", 1, true), bare)

    -- Expect a baseline with rows of another check only to give the same pass
    local rowless, rowless_code = prose_lint({
        ["docs/guide.md"] = two_hits,
        [".dev/project/lint-baseline.toml"] = other,
    })
    eq(rowless_code, 0)
    contains(rowless, "dev baseline adopt prose")
    ok(not rowless:find("docs/guide.md:1:", 1, true), rowless)
end)

test("dev baseline adopt prose records the hits of a repo with no prose rows", function()
    -- Give the docs two hits and adopt them
    local two_hits = lines("This works because it is simple.", "It works since it is small.", "")
    local root = support.sandbox({
        [".dev/commands/lint.luau"] = LINT_SCRIPT,
        ["Cargo.toml"] = MANIFEST,
        ["docs/guide.md"] = two_hits,
    }, {})
    local out, code = support.dev(
        root,
        { "--local", "baseline", "adopt", "prose" },
        { env = { CI = "", DEV_REMOTE = "0" } }
    )
    local rows = fs.read(fs.join(root, ".dev/project/lint-baseline.toml")) or ""
    fs.remove(root, { recursive = true })

    -- Expect the row to hold the file and its count
    eq(code, 0, out)
    contains(rows, 'check = "prose"')
    contains(rows, 'path = "docs/guide.md"')
    contains(rows, "count = 2")
end)

test("the prose lint step passes text that keeps every rule", function()
    -- Expect a README that breaks no rule to pass
    local out, code =
        prose_lint({ ["README.md"] = lines("# Notes", "", "Run the tests to check it.", "") })

    eq(code, 0)
    ok(not out:find(prose.Rule.REASON_WORD, 1, true), out)
end)

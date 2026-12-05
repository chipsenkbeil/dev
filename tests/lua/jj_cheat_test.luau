--!nonstrict
-- Strict typing is adopted folder by folder.
local fs = require("@dev/fs")
local os = require("@dev/os")
local testenv = require("@dev/testenv")
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok

local SHEET = table.concat({
    "# Cheat",
    "",
    "Some prose that is not a table.",
    "",
    "## git to jj",
    "",
    "| want | git | jj |",
    "|---|---|---|",
    "| status | `git status` | `jj st` |",
    "| stage | *(café, nothing)* | `jj new` |",
    "",
    "## Notes",
    "",
    "| topic | detail |",
    "|---|---|",
    "| wrapping | alpha beta gamma delta epsilon zeta eta theta iota kappa |",
    "",
}, "\n")

local GIT_TO_JJ = {
    "",
    "git to jj",
    "  want    git              jj",
    "  status  git status       jj st",
    "  stage   (café, nothing)  jj new",
}

local NOTES = {
    "",
    "Notes",
    "  topic     detail",
    "  wrapping  alpha beta gamma delta epsilon zeta eta theta iota kappa",
}

local function lines_of(...)
    local lines = {}
    for _, part in ipairs({ ... }) do
        for _, line in ipairs(part) do
            lines[#lines + 1] = line
        end
    end
    lines[#lines + 1] = ""
    return table.concat(lines, "\n")
end

local function workdir(sheet: string?)
    local root = testenv.tempdir()
    assert(fs.write(root .. "/sheet.md", sheet or SHEET))
    return root
end

local function recorder(root, name)
    local path = `{root}/bin/{name}`
    assert(fs.mkdir(`{root}/bin`, { parents = true }))
    local script = table.concat({
        "#!/bin/sh",
        `printf '%s\\n' "$*" >> {path}.log`,
        "",
    }, "\n")
    assert(fs.write(path, script))
    assert(os.run({ "chmod", "755", path }) == 0, "chmod failed")
end

local function cheat(root, words, env)
    local given = { JJ_CHEAT_FILE = root .. "/sheet.md" }
    for name, value in pairs(env or {}) do
        given[name] = value
    end
    local args = { "jj", "cheat" }
    for _, word in ipairs(words or {}) do
        args[#args + 1] = word
    end
    return testenv.command(root, args, { env = given, clean_env = true })
end

test("cheat prints every table aligned by characters, outside a dev project", function()
    local out, code, err = cheat(workdir())
    eq(code, 0, err)
    eq(out, lines_of(GIT_TO_JJ, NOTES))
end)

test("cheat keeps the tables with a row that matches the query, ignoring case", function()
    local out, code, err = cheat(workdir(), { "STATUS" })
    eq(code, 0, err)
    eq(
        out,
        lines_of({
            "",
            "git to jj",
            "  want    git         jj",
            "  status  git status  jj st",
        })
    )
end)

test("cheat joins several query words with a space", function()
    local out, code, err = cheat(workdir(), { "git", "status" })
    eq(code, 0, err)
    ok(out:find("  status  git status  jj st", 1, true), out)
    ok(not out:find("Notes", 1, true), out)
end)

test("cheat prints the no-match line when no row matches", function()
    local out, code, err = cheat(workdir(), { "zzz" })
    eq(code, 0, err)
    eq(out, 'No rows match "zzz".\n')
end)

test("cheat wraps the last column at JJ_CHEAT_COLS under its start column", function()
    local out, code, err = cheat(workdir(), {}, { JJ_CHEAT_COLS = "30" })
    eq(code, 0, err)
    eq(
        out,
        lines_of(GIT_TO_JJ, {
            "",
            "Notes",
            "  topic     detail",
            "  wrapping  alpha beta gamma",
            "            delta epsilon zeta",
            "            eta theta iota kappa",
        })
    )
end)

test("cheat exits 1 naming the path when the sheet is missing", function()
    local root = testenv.tempdir()
    local out, code, err = cheat(root, {}, { JJ_CHEAT_FILE = root .. "/none.md" })
    eq(code, 1)
    eq(out, "")
    eq(err, `The cheatsheet {root}/none.md was not found.\n`)
end)

test("cheat reads the sheet under HOME when JJ_CHEAT_FILE is empty", function()
    local root = testenv.tempdir()
    local out, code, err = cheat(root, {}, { JJ_CHEAT_FILE = "", HOME = root })
    eq(code, 1)
    eq(out, "")
    eq(err, `The cheatsheet {root}/.config/jj/cheatsheet.md was not found.\n`)
end)

test("cheat --complete prints -p, --page and the sheet's words, sorted", function()
    local out, code, err = cheat(workdir(), { "--complete" })
    eq(code, 0, err)
    eq(out, "-p\n--page\nnew\nst\nstage\nstatus\nwrapping\n")
end)

test("cheat --complete leaves out jj, git and the words a jj or git cell names first", function()
    local sheet = table.concat({
        "| want | cmd |",
        "|---|---|",
        "| git | `jj git push`, `jj rebase` |",
        "| hg | plain |",
        "",
    }, "\n")
    local out, code, err = cheat(workdir(sheet), { "--complete" })
    eq(code, 0, err)
    eq(out, "-p\n--page\nrebase\n")
end)

test("cheat -p pages the whole sheet through glow", function()
    local root = workdir()
    testenv.fake(root, "glow", { out = "paged" })
    local out, code, err = cheat(root, { "-p" })
    eq(code, 0, err)
    eq(out, "paged")
    eq(testenv.calls(root, "glow"), { `-p {root}/sheet.md` })
end)

test("cheat -p falls back to bat when glow is missing", function()
    local root = workdir()
    recorder(root, "bat")
    local _, code, err = cheat(root, { "-p" }, { PATH = `{root}/bin` })
    eq(code, 0, err)
    eq(testenv.calls(root, "bat"), { `--style=plain -l md {root}/sheet.md` })
end)

test("cheat -p runs PAGER when neither glow nor bat exists", function()
    local root = workdir()
    recorder(root, "mypager")
    local _, code, err = cheat(root, { "-p" }, { PATH = `{root}/bin`, PAGER = "mypager" })
    eq(code, 0, err)
    eq(testenv.calls(root, "mypager"), { `{root}/sheet.md` })
end)

test("cheat -p runs less when PAGER is empty", function()
    local root = workdir()
    recorder(root, "less")
    local _, code, err = cheat(root, { "-p" }, { PATH = `{root}/bin`, PAGER = "" })
    eq(code, 0, err)
    eq(testenv.calls(root, "less"), { `{root}/sheet.md` })
end)

test("cheat refuses a flag dev does not declare with a usage error", function()
    local out, code, err = cheat(workdir(), { "--bogus" })
    eq(code, 2)
    eq(out, "")
    ok(err:find("--bogus", 1, true), err)
end)

test("dev help lists the jj noun and its cheat subcommand", function()
    local root = workdir()
    local top, top_code = testenv.command(root, { "help" }, { clean_env = true })
    local jj, jj_code = testenv.command(root, { "help", "jj" }, { clean_env = true })
    eq(top_code, 0)
    ok(top:find("\n  jj  ", 1, true), top)
    eq(jj_code, 0)
    ok(jj:find("cheat", 1, true), jj)
end)

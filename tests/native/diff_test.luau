--!nonstrict
-- Strict typing is adopted folder by folder.
local diff = require("@dev/diff")
local fs = require("@dev/fs")
local os = require("@dev/os")

local failed = false
local function check(name, fn)
    local ok, err = pcall(fn)
    if not ok then
        failed = true
        print(`FAIL {name}: {tostring(err)}`)
    end
end

local OLD = "one\ntwo\nthree\nfour\nfive\nsix\nseven\neight\nnine\nten\neleven\ntwelve\n"
local NEW = "one\n2\nthree\nfour\nfive\nsix\nseven\neight\nnine\nten\neleven\ntwelve\nthirteen\n"

-- Real diff -u puts a timestamp after a tab on the two label lines, which unified never writes
local function without_timestamps(text)
    local lines = {}
    for line in string.gmatch(text, "[^\n]*\n") do
        if string.sub(line, 1, 4) == "--- " or string.sub(line, 1, 4) == "+++ " then
            line = string.gsub(line, "\t[^\n]*", "")
        end
        table.insert(lines, line)
    end
    return table.concat(lines)
end

local function reference(old, new, context)
    local dir = assert(fs.mktemp({ prefix = "diff-test", dir = true }))
    assert(fs.write(`{dir}/old`, old))
    assert(fs.write(`{dir}/new`, new))
    local argv = {
        "diff",
        `-U{context or 3}`,
        "--label",
        "a",
        "--label",
        "b",
        `{dir}/old`,
        `{dir}/new`,
    }
    local out, code = os.capture(argv)
    fs.remove(dir, { recursive = true })
    assert(code == 1, `diff -u exited {code}`)
    return without_timestamps(out)
end

check("unified matches diff -u for a pair with two hunks", function()
    assert(diff.unified(OLD, NEW) == reference(OLD, NEW), diff.unified(OLD, NEW))
end)

check("unified matches diff -u for a pair with a one-line range", function()
    assert(diff.unified("a\n", "b\n") == reference("a\n", "b\n"))
end)

check("unified matches diff -u when the new text drops its final newline", function()
    assert(diff.unified("a\nb\n", "a\nb") == reference("a\nb\n", "a\nb"))
end)

check("unified matches diff -u when the old text is empty", function()
    assert(diff.unified("", "a\nb\n") == reference("", "a\nb\n"))
end)

check("unified matches diff -u when the new text is empty", function()
    assert(diff.unified("a\nb\n", "") == reference("a\nb\n", ""))
end)

check("unified matches diff -u for multibyte and CRLF lines", function()
    local old = "α\r\nβ\r\nγ\r\n"
    local new = "α\r\nδ\r\nγ\r\n"
    assert(diff.unified(old, new) == reference(old, new), diff.unified(old, new))
end)

check("unified returns an empty diff for identical texts", function()
    assert(diff.unified(OLD, OLD) == "")
    assert(diff.unified("", "") == "")
end)

check("unified names the files from the labels", function()
    local out = diff.unified("a\n", "b\n", { old_label = "x/old", new_label = "x/new" })
    assert(string.sub(out, 1, 22) == "--- x/old\n+++ x/new\n@@", out)
end)

check("unified matches diff -U for a narrow and a wide context", function()
    assert(diff.unified(OLD, NEW, { context = 0 }) == reference(OLD, NEW, 0))
    assert(diff.unified(OLD, NEW, { context = 20 }) == reference(OLD, NEW, 20))
end)

check("unified raises on text that is not UTF-8", function()
    local ok = pcall(diff.unified, "\255", "a")
    assert(not ok)
end)

check("hunks raises on text that is not UTF-8", function()
    local ok = pcall(diff.hunks, "\255", "a")
    assert(not ok)
end)

check("hunks numbers a deletion down to an empty text by the line before", function()
    local hunks = diff.hunks("a\nb\n", "")
    assert(#hunks == 1)
    assert(hunks[1].old_start == 1 and hunks[1].old_len == 2)
    assert(hunks[1].new_start == 0 and hunks[1].new_len == 0)
end)

check("hunks returns no hunk for identical texts", function()
    assert(#diff.hunks(OLD, OLD) == 0)
end)

check("hunks numbers each hunk and lists its lines", function()
    local hunks = diff.hunks(OLD, NEW)
    assert(#hunks == 2, `{#hunks} hunks`)
    local first = hunks[1]
    assert(first.old_start == 1 and first.old_len == 5, `{first.old_start},{first.old_len}`)
    assert(first.new_start == 1 and first.new_len == 5)
    assert(first.lines[1].kind == "context" and first.lines[1].text == "one\n")
    assert(first.lines[2].kind == "delete" and first.lines[2].text == "two\n")
    assert(first.lines[3].kind == "insert" and first.lines[3].text == "2\n")
    local second = hunks[2]
    assert(second.old_start == 10 and second.old_len == 3, `{second.old_start},{second.old_len}`)
    assert(second.new_start == 10 and second.new_len == 4)
    assert(second.lines[4].kind == "insert" and second.lines[4].text == "thirteen\n")
end)

if failed then
    os.exit(1)
end

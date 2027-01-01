--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok, raises = testing.test, testing.eq, testing.ok, testing.raises
local os = require("@dev/os")
local fs = require("@dev/fs")
local command = require("@dev/command")
local support = require("./support")

local STYLE = ".dev/lib"
local here = os.capture({ "pwd" }):gsub("\n$", "")

local lintset = require("@dev/lintset")
local baseline = require("@dev/lintset/baseline")
local cmd_baseline = require("@dev/cmd/baseline")
local vcs = require("@dev/vcs")

local FIX = `; write the alias in .luaurc with a leading ./, as "./.dev/lib"`
local WIDE = `-- {("a"):rep(98)}\n`
local WIDTH, SPACING = lintset.CHECK_WIDTH, lintset.CHECK_SPACING

local function lint_for(root)
    return lintset.new({ root = root, verbose = 0 })
end

test("spacing flags a comment right under code and passes a blank line before it", function()
    eq(
        lintset.spacing(table.concat({ "local a = 1", "-- why", "local b = 2", "" }, "\n"), "--"),
        { 2 }
    )
    eq(
        lintset.spacing(
            table.concat({ "local a = 1", "", "-- why", "local b = 2", "" }, "\n"),
            "--"
        ),
        {}
    )
    eq(
        lintset.spacing(
            table.concat({ "f(function()", "    -- why", "    g()", "end)", "" }, "\n"),
            "--"
        ),
        {}
    )
end)

test("spacing passes a comment inside a method chain and flags one after the chain", function()
    eq(
        lintset.spacing(
            table.concat({
                "let a = x",
                "    .iter()",
                "    // keep",
                "    .map(f);",
                "",
            }, "\n"),
            "//"
        ),
        {}
    )
    eq(
        lintset.spacing(
            table.concat({
                "let a = x",
                "    .map(f);",
                "    // keep",
                "let b = 1;",
                "",
            }, "\n"),
            "//"
        ),
        { 3 }
    )
end)

test("spacing flags a comment between match arms and passes one in a literal", function()
    eq(
        lintset.spacing(
            table.concat({
                "match x {",
                "    0 => 1,",
                "    // rest",
                "    _ => 2,",
                "}",
                "",
            }, "\n"),
            "//"
        ),
        { 3 }
    )
    eq(
        lintset.spacing(
            table.concat({ "let l = vec![", "    1,", "    // two", "    2,", "];", "" }, "\n"),
            "//"
        ),
        {}
    )
end)

test("spacing in shell passes a comment heading the next case arm", function()
    eq(
        lintset.spacing(
            table.concat({
                "case b in",
                "a)",
                "    echo a",
                "    ;;",
                "# b arm",
                "b)",
                "    echo b",
                "    ;;",
                "esac",
                "",
            }, "\n"),
            "#"
        ),
        {}
    )
    eq(
        lintset.spacing(table.concat({ "run \\", "    --flag", "# then", "finish", "" }, "\n"), "#"),
        { 3 }
    )
end)

test("spacing in shell skips a heredoc body and flags a comment after it", function()
    eq(lintset.spacing(table.concat({ "cat <<EOF", "# data", "EOF", "" }, "\n"), "#"), {})
    eq(lintset.spacing(table.concat({ "cat <<'EOF'", "x", "# data", "EOF", "" }, "\n"), "#"), {})
    eq(lintset.spacing(table.concat({ "cat <<-EOF", "\t# data", "\tEOF", "" }, "\n"), "#"), {})
    eq(
        lintset.spacing(
            table.concat({ "cat <<EOF", "# data", "EOF", "# after", "next", "" }, "\n"),
            "#"
        ),
        { 4 }
    )
    eq(lintset.spacing(table.concat({ "cat <<< word", "# after", "next", "" }, "\n"), "#"), { 2 })
    eq(lintset.spacing(table.concat({ "cat <<\\EOF", "# data", "EOF", "" }, "\n"), "#"), {})
end)

test("spacing in shell ignores a heredoc marker in a string or a comment", function()
    eq(
        lintset.spacing(table.concat({ 'echo "cmd <<EOF"', "# after", "next", "" }, "\n"), "#"),
        { 2 }
    )
    eq(
        lintset.spacing(table.concat({ "foo # see <<EOF", "# after", "next", "" }, "\n"), "#"),
        { 2 }
    )
    eq(lintset.spacing(table.concat({ "x=$[1<<n]", "# after", "next", "" }, "\n"), "#"), { 2 })
end)

test("spacing in shell treats an unclosed heredoc as code", function()
    eq(lintset.spacing(table.concat({ "cat <<EOF", "# after", "next", "" }, "\n"), "#"), { 2 })
    eq(
        lintset.runs(table.concat({ "cat <<EOF", "# a", "# b", "# c", "" }, "\n"), "#"),
        { { line = 2, count = 3 } }
    )
end)

test("spacing in shell closes a dash heredoc on a tab terminator only", function()
    eq(
        lintset.spacing(
            table.concat({ "cat <<-EOF", "    EOF", "# data", "\tEOF", "next", "" }, "\n"),
            "#"
        ),
        {}
    )
    eq(
        lintset.spacing(table.concat({ "cat <<-EOF", "# data", "    EOF", "next", "" }, "\n"), "#"),
        { 2 }
    )
end)

test("spacing in shell reads a quoted heredoc word with spaces whole", function()
    eq(
        lintset.spacing(
            table.concat({ "cat <<'END OF'", "# data", "END OF", "# after", "next", "" }, "\n"),
            "#"
        ),
        { 4 }
    )
    eq(
        lintset.spacing(
            table.concat({ 'cat <<"END OF"', "# data", "END", "END OF", "next", "" }, "\n"),
            "#"
        ),
        {}
    )
end)

test("spacing in shell tracks two heredocs on one line in order", function()
    eq(
        lintset.spacing(
            table.concat({ "cat <<A <<B", "# a", "A", "# b", "B", "# after", "next", "" }, "\n"),
            "#"
        ),
        { 6 }
    )
end)

test("spacing in shell finds an opener after hash in a count or an escaped quote", function()
    eq(lintset.spacing(table.concat({ "cat ${#x} <<EOF", "# data", "EOF", "" }, "\n"), "#"), {})
    eq(lintset.spacing(table.concat({ 'echo \\" <<EOF', "# data", "EOF", "" }, "\n"), "#"), {})
end)

test("spacing skips doc comments and block comments", function()
    eq(lintset.spacing(table.concat({ "local a = 1", "--- doc", "local b", "" }, "\n"), "--"), {})
    eq(
        lintset.spacing(
            table.concat({ "local a = 1", "", "--[[", "note", "]]", "local b", "" }, "\n"),
            "--"
        ),
        {}
    )
end)

test("spacing passes a dash line inside a long string at any level", function()
    eq(
        lintset.spacing(
            table.concat({ "local a = [[", "-- text", "]]", "local b", "" }, "\n"),
            "--"
        ),
        {}
    )
    eq(
        lintset.spacing(
            table.concat({ "local a = [==[", "-- text", "]] still", "-- more", "]==]", "" }, "\n"),
            "--"
        ),
        {}
    )
end)

test("spacing flags a comment right after a closed long string or one-line pair", function()
    eq(
        lintset.spacing(
            table.concat({ "local a = [[", "text", "]]", "-- note", "local b", "" }, "\n"),
            "--"
        ),
        { 4 }
    )
    eq(
        lintset.spacing(table.concat({ "local a = [[x]]", "-- note", "local b", "" }, "\n"), "--"),
        { 2 }
    )
end)

test("spacing opens no long string from a bracket pair inside a quoted literal", function()
    for _, literal in ipairs({ `"[["`, `'[['`, "`[[`", `"\\"--[["`, `"x" .. "[["` }) do
        eq(
            lintset.spacing(
                table.concat({ `local a = {literal}`, "-- note", "local b", "" }, "\n"),
                "--"
            ),
            { 2 }
        )
    end
end)

test(
    "spacing opens nothing from a bracket pair on a line a backslash newline carries on",
    function()
        for _, quote in ipairs({ '"', "'", "`" }) do
            for _, opener in ipairs({ "[[", "--[[" }) do
                eq(
                    lintset.spacing(
                        table.concat({
                            `local a = {quote}x\\`,
                            `{opener} y{quote}`,
                            "-- note",
                            "local b",
                            "",
                        }, "\n"),
                        "--"
                    ),
                    { 3 }
                )
            end
        end
    end
)

test("spacing opens nothing from a bracket pair after a z escape and blank lines", function()
    for _, quote in ipairs({ '"', "'", "`" }) do
        for _, gap in ipairs({ {}, { "" }, { "", "  " } }) do
            local lines = { `local a = {quote}x\\z  `, table.unpack(gap) }
            table.insert(lines, `  [[ y{quote}`)
            table.insert(lines, "-- note")
            table.insert(lines, "local b")
            table.insert(lines, "")
            eq(lintset.spacing(table.concat(lines, "\n"), "--"), { #gap + 3 })
        end
    end
end)

test("spacing opens a long string after a line that ends in an escaped backslash", function()
    local lines = { 'local a = "x\\\\', "local b = [[", "-- text", "]]", "" }
    eq(lintset.spacing(table.concat(lines, "\n"), "--"), {})
end)

test("spacing opens a long string after the closing quote on a continued line", function()
    local lines = { 'local a = "x\\', 'y" .. [[', "-- text", "]]", "local b", "" }
    eq(lintset.spacing(table.concat(lines, "\n"), "--"), {})
end)

test("spacing keeps the line numbers below a quoted string carried over two line ends", function()
    local lines =
        { 'local a = "x\\', "y\\", 'z"', "local b = [[", "x", "-- last ]]", "local c", "" }
    eq(lintset.spacing(table.concat(lines, "\n"), "--"), {})
end)

test("spacing keeps the line numbers below a z escape that crosses blank lines", function()
    local lines =
        { 'local a = "x\\z', "", "  ", 'y"', "local b = [[", "x", "-- last ]]", "local c", "" }
    eq(lintset.spacing(table.concat(lines, "\n"), "--"), {})
end)

test("spacing and runs skip continued lines of help text that start with a dash", function()
    local lines =
        { 'local help = "usage\\z', "--flag a\\z", "--flag b\\z", '--flag c"', "local b", "" }
    local text = table.concat(lines, "\n")
    eq(lintset.spacing(text, "--"), {})
    eq(lintset.runs(text, "--"), {})
end)

test("spacing and runs treat an unclosed long opener and a --[=[ comment as data", function()
    eq(lintset.spacing(table.concat({ "local a = [[", "-- text", "" }, "\n"), "--"), {})
    eq(lintset.runs(table.concat({ "-- a", "-- b", "--[=[", "x", "]=]", "" }, "\n"), "--"), {})
end)

test("runs and width skip the lines of a long string and a long comment", function()
    local wide = "-- " .. ("a"):rep(120)
    eq(
        lintset.runs(
            table.concat({ "local a = [[", "-- one", "-- two", "-- three", "]]", "" }, "\n"),
            "--"
        ),
        {}
    )
    eq(lintset.width(table.concat({ "local a = [[", wide, "]]", "" }, "\n")), {})
    eq(lintset.width(table.concat({ "--[=[", wide, "]=]", "" }, "\n")), {})
    eq(lintset.width(table.concat({ "local a = [[x]]", wide, "" }, "\n")), { 2 })
end)

test("unheaded starts no stanza at a blank line inside a long string or comment", function()
    local text = table.concat({
        "local function f()",
        "    -- one",
        "    local a = ([[",
        "",
        "    text",
        "    ]])",
        "",
        "    -- two",
        "    local b = 1",
        "",
        "    --[[",
        "",
        "    note",
        "    ]]",
        "    return a, b",
        "end",
        "",
    }, "\n")
    eq(lintset.unheaded(text), {})
    eq(lintset.unheaded((text:gsub("%[%[", "[=["):gsub("%]%]", "]=]"))), {})
end)

test("a comment run of three lines fails and a run of two passes", function()
    -- Write a run of two, three and six comment lines, each in a file of its own
    local root = support.tempdir()
    local function source(count: number): string
        local entries = { "fn a() {}" }
        for _ = 1, count do
            entries[#entries + 1] = "// note"
        end
        table.insert(entries, "fn b() {}")
        table.insert(entries, "")
        return table.concat(entries, "\n")
    end
    for count, name in pairs({ [2] = "two.rs", [3] = "three.rs", [6] = "six.rs" }) do
        assert(fs.write(`{root}/{name}`, source(count)))
    end

    -- Expect only the file with two lines to pass, with no warning tier between
    local failed = {}
    for _, name in ipairs({ "two.rs", "three.rs", "six.rs" }) do
        local lint = lint_for(root)
        lint:comment_runs(name, "//")
        failed[name] = lint.failed
    end
    eq(
        failed,
        { ["two.rs"] = {}, ["three.rs"] = { "comment runs" }, ["six.rs"] = { "comment runs" } }
    )
    fs.remove(root, { recursive = true })
end)

test("one numbered line does not excuse a comment run", function()
    -- Expect a run with one numbered line among plain lines to fail
    eq(
        lintset.runs(table.concat({ "a", "// 1. one", "// two", "// three", "b", "" }, "\n"), "//"),
        { { line = 2, count = 3 } }
    )

    -- Expect a numbered list, with or without hang-indented continuation lines, to pass
    local items = { "// 1. one", "// 2. two", "// 3. three", "" }
    eq(lintset.runs(table.concat(items, "\n"), "//"), {})
    local hung = { "// 1. one", "//    more of one", "// 2. two", "//    more of two", "" }
    eq(lintset.runs(table.concat(hung, "\n"), "//"), {})
    local lead = { "// The steps:", "// 1. one", "//    more of one", "// 2. two", "" }
    eq(lintset.runs(table.concat(lead, "\n"), "//"), {})
    local paren = { "// 1) one", "// 2) two", "// 3) three", "" }
    eq(lintset.runs(table.concat(paren, "\n"), "//"), {})
    local wide = { "// 9. nine", "// 10. ten", "//     more of ten", "" }
    eq(lintset.runs(table.concat(wide, "\n"), "//"), {})

    -- Expect a continuation indented less than the text of its item to fail
    eq(
        lintset.runs(table.concat({ "// 1. one", "//  more", "// 2. two", "" }, "\n"), "//"),
        { { line = 1, count = 3 } }
    )

    -- Expect a list with a line that is no item and hangs under nothing to fail
    eq(
        lintset.runs(table.concat({ "// 1. one", "// 2. two", "// stray", "" }, "\n"), "//"),
        { { line = 1, count = 3 } }
    )

    -- Expect an indented run with no item before it, and a numbered `--` run, to fail
    eq(
        lintset.runs(table.concat({ "// plain", "//    indented", "//    more", "" }, "\n"), "//"),
        { { line = 1, count = 3 } }
    )
    eq(
        lintset.runs(table.concat({ "-- 1. one", "-- 2. two", "-- 3. three", "" }, "\n"), "--"),
        { { line = 1, count = 3 } }
    )
end)

test("runs flags three comment lines and passes two and doc comments", function()
    eq(
        lintset.runs(table.concat({ "a", "-- one", "-- two", "-- three", "b", "" }, "\n"), "--"),
        { { line = 2, count = 3 } }
    )
    eq(lintset.runs(table.concat({ "a", "-- one", "-- two", "b", "" }, "\n"), "--"), {})
    eq(
        lintset.runs(table.concat({ "a", "/// one", "/// two", "/// three", "b", "" }, "\n"), "//"),
        {}
    )
    eq(
        lintset.runs(table.concat({ "// one", "// two", "// three" }, "\n"), "//"),
        { { line = 1, count = 3 } }
    )
end)

test("width passes a 100 column comment and flags a 101 column one", function()
    local at = "---" .. ("a"):rep(97)
    local over = "---" .. ("a"):rep(98)
    eq(lintset.width(table.concat({ at, over, "-- " .. ("a"):rep(98), "" }, "\n")), { 2, 3 })
end)

test("width counts the indent of a comment", function()
    local line = "    -- " .. ("a"):rep(93)
    eq(lintset.width(line .. "\n"), {})
    eq(lintset.width(line .. "a\n"), { 1 })
end)

test("width skips a long annotation and code", function()
    local long = ("a"):rep(120)
    local lines = {
        "---@param x " .. long,
        "local x = '" .. long .. "'",
        "local y = 1 -- " .. long,
        "",
    }
    eq(lintset.width(table.concat(lines, "\n")), {})
end)

test("width counts characters, so a multibyte comment at 100 columns passes", function()
    local line = "-- " .. ("↑"):rep(97)
    eq(lintset.width(line .. "\n"), {})
    eq(lintset.width(line .. "↑\n"), { 1 })
end)

test("runs skips a heredoc body and counts real hash comments around it", function()
    eq(lintset.runs(table.concat({ "cat <<EOF", "# a", "# b", "# c", "EOF", "" }, "\n"), "#"), {})
    eq(
        lintset.runs(
            table.concat({ "cat <<-EOF", "\t# a", "\t# b", "\t# c", "\tEOF", "" }, "\n"),
            "#"
        ),
        {}
    )
    eq(
        lintset.runs(
            table.concat({ "cat <<EOF", "x", "EOF", "# one", "# two", "# three", "b", "" }, "\n"),
            "#"
        ),
        { { line = 4, count = 3 } }
    )
    eq(
        lintset.runs(table.concat({ "a", "# one", "# two", "# three", "b", "" }, "\n"), "#"),
        { { line = 2, count = 3 } }
    )
    eq(
        lintset.runs(table.concat({ "echo 'cmd <<EOF'", "# a", "# b", "# c", "" }, "\n"), "#"),
        { { line = 2, count = 3 } }
    )
end)

test("periods finds a lone one-liner ending in a period and fix drops only that", function()
    -- Write source with one removable one-liner period and several that must stay
    local text = table.concat({
        "fn a() {",
        "    // Drop it.",
        "    f();",
        "",
        "    // Keep.",
        "    // This.",
        "    f();",
        "    // Wait...",
        "    f();",
        "}",
        "",
        "/// Doc.",
        "fn b() {}",
        "",
    }, "\n")

    -- Expect only the lone one-liner to be found
    eq(lintset.periods(text), { 2 })

    -- Expect the fix to drop that period only, and a second fix to change nothing
    local fixed = lintset.fix_periods(text)
    eq(fixed, (text:gsub("Drop it%.", "Drop it")))
    eq(lintset.fix_periods(fixed), fixed)
end)

test("summaries finds a doc summary above a declaration that lacks a period", function()
    -- Write one bad summary above each declaration kind
    local text = table.concat({
        "---Add a thing",
        "function M.a() end",
        "",
        "---Add a thing",
        "local function b() end",
        "",
        "---A thing",
        "export type C = number",
        "",
        "---A thing",
        "type D = number",
        "",
        "---Add a thing",
        "M.e = function() end",
        "",
        "    ---Add `x` to the end of `list`",
        "    ---@param x the item",
        "    function M.f(x) end",
        "",
    }, "\n")
    eq(lintset.summaries(text), { 1, 4, 7, 10, 13, 16 })
end)

test("summaries skips a finished summary, a tag, a field doc and a multi-line summary", function()
    local text = table.concat({
        "---Add a thing.",
        "function M.a() end",
        "",
        "---Is it ready?",
        "function M.b() end",
        "",
        "---Stop now!",
        "function M.c() end",
        "",
        "---Add the parts:",
        "function M.d() end",
        "",
        "---@param x the item",
        "function M.e(x) end",
        "",
        "type F = {",
        "    ---the name",
        "    name: string,",
        "}",
        "",
        "---Add a thing that runs",
        "---on two lines",
        "function M.g() end",
        "",
        "---Add a thing",
        "local value = 1",
        "",
        "---Add a thing",
        "",
        "function M.h() end",
        "",
        "----- Banner",
        "function M.i() end",
        "",
    }, "\n")
    eq(lintset.summaries(text), {})
end)

test("fix_summaries appends the period and leaves every other line alone", function()
    -- Mix a bad summary, trailing space and a good one
    local text = table.concat({
        "local x = 1",
        "---Add a thing  ",
        "---@param y the item",
        "function M.a(y) end",
        "",
        "---Keep it.",
        "function M.b() end",
        "---Add `x`",
        "type T = number",
        "",
    }, "\n")
    local fixed = lintset.fix_summaries(text)
    eq(fixed, (text:gsub("Add a thing  ", "Add a thing.  "):gsub("Add `x`", "Add `x`.")))

    -- Expect a second fix to change nothing and no finding to remain
    eq(lintset.fix_summaries(fixed), fixed)
    eq(lintset.summaries(fixed), {})
    eq(lintset.fix_summaries("---Add"), "---Add")
end)

test("summaries flags a summary that a bare doc line separates from its details", function()
    local text = table.concat({
        "---Add a thing",
        "---",
        "---Details follow here.",
        "function M.a() end",
        "",
    }, "\n")
    eq(lintset.summaries(text), { 1 })
end)

test("fix_summary_periods rewrites a file and leaves a clean one alone", function()
    -- Write one file that needs the period and one that does not
    local root = support.tempdir()
    local bad = "---Add a thing\nfunction M.a() end\n"
    local good = "---Add a thing.\nfunction M.a() end\n"
    assert(fs.write(root .. "/bad.luau", bad), "write bad failed")
    assert(fs.write(root .. "/good.luau", good), "write good failed")

    -- Expect the bad file to gain the period and the good one to stay as it was
    eq(lintset.fix_summary_periods(root, "bad.luau"), true)
    eq(fs.read(root .. "/bad.luau"), good)
    eq(lintset.fix_summary_periods(root, "good.luau"), true)
    eq(fs.read(root .. "/good.luau"), good)

    -- Expect a missing file to give nil and a reason
    local fixed, err = lintset.fix_summary_periods(root, "missing.luau")
    eq(fixed, nil)
    ok(err ~= nil, "a missing file must report a reason")
end)

test("files honours lint-ignore and the hidden switch in a git work tree", function()
    -- Skip when git is not installed
    if not os.which("git") then
        print("skip - git is not installed")
        return
    end

    -- Make a git work tree with one evidence file and one source file
    local root = support.tempdir()
    assert(fs.mkdir(root .. "/.dev/evidence", { parents = true }), "mkdir evidence failed")
    assert(fs.mkdir(root .. "/src", { parents = true }), "mkdir src failed")
    assert(fs.write(root .. "/.dev/evidence/old.rs", ""), "fixture setup failed")
    assert(fs.write(root .. "/src/new.rs", ""), "fixture setup failed")
    assert(os.run({ "git", "-C", root, "init", "-q" }) == 0, "git init failed")

    -- Expect both files to be listed
    local lint = lint_for(root)
    local files = lint:files({ "*.rs" })
    table.sort(files)
    eq(files, { ".dev/evidence/old.rs", "src/new.rs" })

    -- Expect lint-ignore to hide the evidence folder
    assert(
        fs.write(
            root .. "/.dev/lint-ignore",
            table.concat({ "# note", "", ".dev/evidence/**", "" }, "\n")
        ),
        "fixture setup failed"
    )
    eq(lint:files({ "*.rs" }), { "src/new.rs" })

    -- Expect the hidden switch to hide it too once lint-ignore is gone
    fs.remove(root .. "/.dev/lint-ignore")
    lint.skip_hidden = true
    eq(lint:files({ "*.rs" }), { "src/new.rs" })
    fs.remove(root, { recursive = true })
end)

test("files lists a jj checkout with jj file list, not ignored files", function()
    -- Skip when jj is not installed
    if not os.which("jj") then
        print("skip - jj is not installed")
        return
    end

    -- Make a jj checkout with an ignored file and a build folder
    local root = support.tempdir()
    assert(fs.mkdir(root .. "/src", { parents = true }), "mkdir src failed")
    assert(fs.mkdir(root .. "/target", { parents = true }), "mkdir target failed")
    assert(fs.write(root .. "/src/new.rs", ""), "fixture setup failed")
    assert(fs.write(root .. "/src/skip.rs", ""), "fixture setup failed")
    assert(fs.write(root .. "/target/built.rs", ""), "fixture setup failed")
    assert(fs.write(root .. "/.gitignore", "src/skip.rs\n"), "fixture setup failed")
    assert(os.run({ "jj", "git", "init", root }) == 0, "jj git init failed")

    -- Expect only the tracked source file to be listed
    local lint = lint_for(root)
    eq(lint:files({ "*.rs" }), { "src/new.rs" })

    -- Add a hidden file and expect it to be listed
    assert(fs.mkdir(root .. "/.dev", { parents = true }), "mkdir dev failed")
    assert(fs.write(root .. "/.dev/hidden.rs", ""), "fixture setup failed")
    local files = lint:files({ "*.rs" })
    table.sort(files)
    eq(files, { ".dev/hidden.rs", "src/new.rs" })

    -- Expect skip_hidden and then lint-ignore to drop files
    lint.skip_hidden = true
    eq(lint:files({ "*.rs" }), { "src/new.rs" })
    assert(fs.write(root .. "/.dev/lint-ignore", "src/new.rs\n"), "fixture setup failed")
    eq(lint:files({ "*.rs" }), {})
    fs.remove(root, { recursive = true })
end)

test("files says why when jj file list fails and still lists the files", function()
    -- Skip when jj is not installed
    if not os.which("jj") then
        print("skip - jj is not installed")
        return
    end

    -- Make a jj checkout whose lint-ignore holds a bad glob
    local root = support.tempdir()
    assert(fs.mkdir(root .. "/src", { parents = true }), "mkdir src failed")
    assert(fs.mkdir(root .. "/.dev", { parents = true }), "mkdir dev failed")
    assert(fs.write(root .. "/src/new.rs", ""), "fixture setup failed")
    assert(fs.write(root .. "/.dev/lint-ignore", "{a\n"), "fixture setup failed")
    assert(os.run({ "jj", "git", "init", root }) == 0, "jj git init failed")

    -- Record the notes the lint raises instead of printing them
    local notes = {}
    local note = command.note
    command.note = function(text: string)
        notes[#notes + 1] = text
    end

    -- List the files, then restore the note function and clean up
    local passed, files = pcall(function()
        return lint_for(root):files({ "*.rs" })
    end)
    command.note = note
    fs.remove(root, { recursive = true })
    assert(passed, files)

    -- Expect the note to give the reason and the listing to fall back
    eq(notes, {
        "The jj file list command failed with exit 1. A bad glob in .dev/lint-ignore is the usual cause."
            .. " Lint falls back to git or rg.",
    })
    eq(files, { "src/new.rs" })
end)

test("dev_lua lists the Lua under .dev and .ci with skip_hidden set", function()
    -- Make a git work tree with Lua files in hidden and visible folders
    local root = support.tempdir()
    for _, dir in ipairs({ ".dev", ".ci", ".claude", "src" }) do
        assert(fs.mkdir(root .. "/" .. dir, { parents = true }), "mkdir failed")
    end
    assert(fs.write(root .. "/.dev/a.lua", ""), "fixture setup failed")
    assert(fs.write(root .. "/.ci/b.lua", ""), "fixture setup failed")
    assert(fs.write(root .. "/.claude/c.lua", ""), "fixture setup failed")
    assert(fs.write(root .. "/src/d.lua", ""), "fixture setup failed")
    assert(os.run({ "git", "-C", root, "init", "-q" }) == 0, "git init failed")

    -- List the Lua with hidden folders skipped
    local lint = lint_for(root)
    lint.skip_hidden = true
    local files = lint:dev_lua()
    table.sort(files)

    -- Expect only the .dev and .ci files, and skip_hidden restored
    eq(files, { ".ci/b.lua", ".dev/a.lua" })
    eq(lint.skip_hidden, true)
    fs.remove(root, { recursive = true })
end)

local function all_lua_fixture(): string
    local root = support.tempdir()
    for _, dir in ipairs({ ".dev", ".ci", ".claude", "src" }) do
        assert(fs.mkdir(root .. "/" .. dir, { parents = true }), "mkdir failed")
    end
    assert(fs.write(root .. "/.dev/a.lua", ""), "fixture setup failed")
    assert(fs.write(root .. "/.ci/b.luau", ""), "fixture setup failed")
    assert(fs.write(root .. "/.claude/c.lua", ""), "fixture setup failed")
    assert(fs.write(root .. "/src/d.lua", ""), "fixture setup failed")
    assert(os.run({ "git", "-C", root, "init", "-q" }) == 0, "git init failed")
    return root
end

test("all_lua lists each .dev, .ci and visible file once with skip_hidden false", function()
    -- List the Lua of a tree with .dev, .ci, another hidden folder and a visible folder
    local root = all_lua_fixture()
    local lint = lint_for(root)
    lint.skip_hidden = false
    local files = lint:all_lua()
    fs.remove(root, { recursive = true })

    -- Expect the files outside .dev and .ci first, then the .dev and .ci files, each once
    local outside = { files[1], files[2] }
    table.sort(outside)
    local inside = { files[3], files[4] }
    table.sort(inside)
    eq(#files, 4)
    eq(outside, { ".claude/c.lua", "src/d.lua" })
    eq(inside, { ".ci/b.luau", ".dev/a.lua" })
end)

test("all_lua lists each .dev, .ci and visible file once with skip_hidden true", function()
    -- List the Lua of the same tree with hidden folders skipped
    local root = all_lua_fixture()
    local lint = lint_for(root)
    lint.skip_hidden = true
    local files = lint:all_lua()
    fs.remove(root, { recursive = true })

    -- Expect the visible file first, then the .dev and .ci files, each once
    local inside = { files[2], files[3] }
    table.sort(inside)
    eq(#files, 3)
    eq(files[1], "src/d.lua")
    eq(inside, { ".ci/b.luau", ".dev/a.lua" })
    eq(lint.skip_hidden, true)
end)

test("files lists hidden paths with the hidden option when skip_hidden is set", function()
    -- Make a git work tree with one hidden and one visible file
    local root = support.tempdir()
    for _, dir in ipairs({ ".dev", "src" }) do
        assert(fs.mkdir(root .. "/" .. dir, { parents = true }), "mkdir failed")
    end
    assert(fs.write(root .. "/.dev/a.lua", ""), "fixture setup failed")
    assert(fs.write(root .. "/src/d.lua", ""), "fixture setup failed")
    assert(os.run({ "git", "-C", root, "init", "-q" }) == 0, "git init failed")

    -- Expect skip_hidden to list the visible file only
    local lint = lint_for(root)
    lint.skip_hidden = true
    eq(lint:files({ "*.lua" }), { "src/d.lua" })

    -- Expect the hidden option to list both files
    local files = lint:files({ "*.lua" }, { hidden = true })
    table.sort(files)
    eq(files, { ".dev/a.lua", "src/d.lua" })
    fs.remove(root, { recursive = true })
end)

test("files rg fallback honours gitignore without a git repository", function()
    -- Skip when rg is not installed
    if not os.which("rg") then
        print("skip - rg is not installed")
        return
    end

    -- Make a source tree with a gitignored file but no repository
    local root = support.tempdir()
    assert(fs.mkdir(root .. "/src", { parents = true }), "mkdir src failed")
    assert(fs.write(root .. "/src/new.rs", ""), "fixture setup failed")
    assert(fs.write(root .. "/src/skip.rs", ""), "fixture setup failed")
    assert(fs.write(root .. "/.gitignore", "src/skip.rs\n"), "fixture setup failed")

    -- Expect the ignored file to be left out
    eq(lint_for(root):files({ "*.rs" }), { "src/new.rs" })
    fs.remove(root, { recursive = true })
end)

test("files rg fallback matches a literal name, a dot and a question mark", function()
    -- Skip when rg is not installed
    if not os.which("rg") then
        print("skip - rg is not installed")
        return
    end

    -- Make files whose names nearly match the patterns
    local root = support.tempdir()
    assert(fs.mkdir(root .. "/sub", { parents = true }), "mkdir sub failed")
    local names = { "Cargo.toml", "sub/Cargo.toml", "CargoXtoml", "a.lua", "ab.lua", "fooxlua" }
    for _, name in ipairs(names) do
        assert(fs.write(root .. "/" .. name, ""), "fixture setup failed")
    end

    -- Expect a literal name to match itself and its copy in a subfolder only
    local lint = lint_for(root)
    local files = lint:files({ "Cargo.toml" })
    table.sort(files)
    eq(files, { "Cargo.toml", "sub/Cargo.toml" })

    -- Expect a question mark to match one character and a star to match a run
    eq(lint:files({ "?.lua" }), { "a.lua" })
    files = lint:files({ "*.lua" })
    table.sort(files)
    eq(files, { "a.lua", "ab.lua" })
    fs.remove(root, { recursive = true })
end)

test("an unreadable file fails the comment checks instead of reading as empty", function()
    local root = support.tempdir()
    local lint = lint_for(root)
    lint:comment_spacing("gone.lua", "--")
    lint:comment_runs("gone.lua", "--")
    lint:comment_width("gone.lua")
    eq(lint.failed, { "comment spacing", "comment runs", "comment width" })
    fs.remove(root, { recursive = true })
end)

test("comment_width fails a file that holds a comment wider than 100 columns", function()
    local root = support.tempdir()
    fs.write(fs.join(root, "wide.lua"), "-- " .. ("a"):rep(98) .. "\n")
    local lint = lint_for(root)
    lint:comment_width("wide.lua")
    eq(lint.failed, { "comment width" })
    fs.remove(root, { recursive = true })
end)

test("finish names the failed checks and returns 1", function()
    -- Expect a lint with no failures to finish with 0
    local lint = lint_for("/")
    eq(lint:finish(), 0)

    -- Fail two checks while recording the closing note
    lint.failed = { "a", "b" }
    local original = command.note
    local notes = {}
    command.note = function(text: string)
        notes[#notes + 1] = text
    end
    local passed, code = pcall(lint.finish, lint)
    command.note = original
    assert(passed, code)

    -- Expect exit code 1 and a note naming both checks
    eq(code, 1)
    eq(notes, { "These checks failed: a, b." })
end)

test("a check that fails twice is recorded once, in the order it first failed", function()
    local lint = lint_for("/")
    lint:check("a", { "false" })
    lint:fail("b", "b is wrong")
    lint:check("a", { "false" })
    lint:fail("b", "b is still wrong")
    lint:check("c", { "true" })
    lint:fail("d", "d is wrong")
    eq(lint.failed, { "a", "b", "d" })
end)

test("the closing note names each failed check once", function()
    -- Build a snippet that fails two checks, one of them twice
    local root = support.tempdir()
    local code = "local lint = require('@dev/lintset').new({ root = %q, verbose = 0 }); "
        .. "lint:fail('a', 'one'); lint:fail('b', 'two'); lint:fail('a', 'three'); "
        .. "require('@dev/os').exit(lint:finish())"
    local snippet = code:format(root)
    local stderr_path = root .. "/stderr.txt"

    -- Run it and capture its standard error
    os.capture(
        support.eval_aliased({ lib = here .. "/" .. STYLE }, snippet),
        { stderr = stderr_path }
    )

    -- Expect every reason, then one closing note naming each check once
    eq(
        assert(fs.read(stderr_path)),
        table.concat({ "one", "two", "three", "These checks failed: a, b.", "" }, "\n")
    )
    fs.remove(root, { recursive = true })
end)

local function quiet_finish(lint)
    local original = command.note
    local notes = {}
    command.note = function(text: string)
        notes[#notes + 1] = text
    end
    local passed, code = pcall(lint.finish, lint)
    command.note = original
    assert(passed, code)
    return code, notes
end

test("standalone fails the lint on a .sh outside .dev/standalone", function()
    -- Put a shell script outside .dev/standalone
    local root = support.tempdir()
    assert(fs.mkdir(root .. "/.dev", { parents = true }), "mkdir failed")
    assert(fs.write(root .. "/.dev/x.sh", "#!/bin/sh\n"), "fixture setup failed")

    -- Expect the standalone check to fail
    local lint = lint_for(root)
    lint:standalone()
    eq(lint.failed, { "standalone shell" })

    -- Expect the lint to finish with 1 and name the check
    local code, notes = quiet_finish(lint)
    eq(code, 1)
    eq(notes, { "These checks failed: standalone shell." })
    fs.remove(root, { recursive = true })
end)

test("standalone fails the lint on a bad standalone header", function()
    -- Put a standalone shell script with a bad header
    local root = support.tempdir()
    assert(fs.mkdir(root .. "/.dev/standalone", { parents = true }), "mkdir failed")
    assert(
        fs.write(
            root .. "/.dev/standalone/x.sh",
            table.concat({ "#!/bin/sh", "# runs somewhere", "" }, "\n")
        ),
        "fixture setup failed"
    )

    -- Expect the standalone check to fail
    local lint = lint_for(root)
    lint:standalone()
    eq(lint.failed, { "standalone shell" })

    -- Expect the lint to finish with 1 and name the check
    local code, notes = quiet_finish(lint)
    eq(code, 1)
    eq(notes, { "These checks failed: standalone shell." })
    fs.remove(root, { recursive = true })
end)

test("standalone writes each problem line to standard error", function()
    -- Put two shell scripts outside .dev/standalone
    local root = support.tempdir()
    assert(fs.mkdir(root .. "/.dev", { parents = true }), "mkdir failed")
    assert(fs.write(root .. "/.dev/x.sh", "#!/bin/sh\n"), "fixture setup failed")
    assert(fs.write(root .. "/.dev/y.sh", "#!/bin/sh\n"), "fixture setup failed")

    -- Run the standalone check and capture both output streams
    local code = "require('@dev/lintset').new({ root = %q, verbose = 0 }):standalone()"
    local snippet = code:format(root)
    local stderr_path = root .. "/stderr.txt"
    local out = os.capture(
        support.eval_aliased({ lib = here .. "/" .. STYLE }, snippet),
        { stderr = stderr_path }
    )

    -- Expect the check name on standard output and each problem on standard error
    eq(out, "> standalone shell\n")
    local reason = "shell outside .dev/standalone, port it to Lua (dev help porting)\n"
    eq(assert(fs.read(stderr_path)), ".dev/x.sh: " .. reason .. ".dev/y.sh: " .. reason)
    fs.remove(root, { recursive = true })
end)

test("with_files joins two file lists in order without changing either", function()
    local lua_files = { "a.lua", "b.lua" }
    local dev_files = { ".dev/c.lua" }
    eq(lintset.with_files(lua_files, dev_files), { "a.lua", "b.lua", ".dev/c.lua" })
    eq(lua_files, { "a.lua", "b.lua" })
    eq(dev_files, { ".dev/c.lua" })
end)

test("split_lua gives selene the .lua files and luau-analyze the .luau files", function()
    local lua, luau = lintset.split_lua({ "a.lua", "b.luau", "c.txt", ".ci/d.lua", "e/f.luau" })
    eq(lua, { "a.lua", ".ci/d.lua" })
    eq(luau, { "b.luau", "e/f.luau" })
end)

test("test_filters returns no filter for no words or for flags alone", function()
    eq(lintset.test_filters({}), {})
    eq(lintset.test_filters({ "--no-fail-fast", "-v" }), {})
end)

test("test_filters skips the value word of a flag that takes one", function()
    eq(lintset.test_filters({ "-j", "1" }), {})
    eq(lintset.test_filters({ "--test-threads", "2", "--color", "never" }), {})
end)

test("test_filters keeps a filter that follows a value flag", function()
    eq(lintset.test_filters({ "-j", "1", "module" }), { "module" })
end)

test("test_filters keeps several filters in order around a value flag", function()
    eq(
        lintset.test_filters({ "alpha", "-E", "kind(lib)", "beta", "--no-fail-fast", "gamma" }),
        { "alpha", "beta", "gamma" }
    )
end)

test("stanza headers flags the unheaded stanza of a three-stanza function", function()
    local mixed = table.concat({
        "local function f()",
        "    -- Make a",
        "    local a = 1",
        "",
        "    run(a)",
        "",
        "    -- Check a",
        "    check(a)",
        "end",
        "",
    }, "\n")
    eq(lintset.unheaded(mixed), { 5 })
    local root = support.tempdir()
    assert(fs.write(root .. "/mixed.luau", mixed))
    local lint = lint_for(root)
    local original = command.note
    local notes = {}
    command.note = function(text: string)
        notes[#notes + 1] = text
    end
    local passed, err = pcall(lint.stanza_headers, lint, "mixed.luau")
    command.note = original
    assert(passed, err)
    eq(lint.failed, { "stanza headers" })
    eq(notes, { "mixed.luau:5: stanza with no intent comment above it, add one" })
    fs.remove(root, { recursive = true })
end)

test("newline_entries flags a whole-literal entry and leaves joined or called ones", function()
    local fixture = table.concat({
        "return table.concat({",
        '    "a\\n",',
        '    "b\\\\n",',
        "    'c\\n',",
        '    "d\\n" .. "e",',
        '    f("g\\n", "h"),',
        '    -- "i\\n", it\'s {',
        '    "j\\n"',
        '}, "\\n")',
        "",
    }, "\n")
    eq(lintset.newline_entries(fixture), { 2, 4, 8 })
    eq(lintset.newline_entries('x = table.concat({ "d", "e\\n" }, "\\n")'), { 1 })
    eq(lintset.newline_entries('x = table.concat({ "d", "e", "" }, "\\n")'), {})
end)

test("stanza headers fails a newline entry in a _test.luau file only", function()
    local root = support.tempdir()
    local fixture = 'return table.concat({\n    "a\\n",\n}, "\\n")\n'
    assert(fs.mkdir(root .. "/tests", { parents = true }))
    assert(fs.mkdir(root .. "/.dev/tests", { parents = true }))
    assert(fs.write(root .. "/tests/x_test.luau", fixture))
    assert(fs.write(root .. "/tests/x.luau", fixture))
    assert(fs.write(root .. "/.dev/tests/z_test.luau", fixture))
    local lint = lint_for(root)
    local original = command.note
    local notes = {}
    command.note = function(text: string)
        notes[#notes + 1] = text
    end
    for _, file in ipairs({ "tests/x_test.luau", "tests/x.luau", ".dev/tests/z_test.luau" }) do
        local passed, err = pcall(lint.stanza_headers, lint, file)
        assert(passed, err)
    end
    command.note = original

    -- Expect a finding from each _test.luau file and none from the plain file
    local tail =
        ' a table.concat fixture entry ends in a newline, drop it and pass "\\n" as the joiner'
    eq(lint.failed, { "concat fixtures" })
    eq(notes, { "tests/x_test.luau:2:" .. tail, ".dev/tests/z_test.luau:2:" .. tail })
    fs.remove(root, { recursive = true })
end)

test("stanza headers passes a three-stanza function with every stanza headed", function()
    local headed = table.concat({
        "local function f()",
        "    -- Make a",
        "    local a = 1",
        "",
        "    -- Run a",
        "    run(a)",
        "",
        "    -- Check a",
        "    check(a)",
        "end",
        "",
    }, "\n")
    eq(lintset.unheaded(headed), {})
    local two = "local function f()\n    a()\n\n    b()\nend\n"
    eq(lintset.unheaded(two), {})
end)

test("stanza headers counts a line opening with a closing bracket as a continuation", function()
    for _, closer in ipairs({ ")", "]", "}" }) do
        local text = table.concat({
            "local function f()",
            "    -- Make a",
            "    local a = 1",
            "",
            "    -- Run a",
            "    run(a",
            "",
            "    " .. closer,
            "",
            "    -- Check a",
            "    check(a)",
            "end",
            "",
        }, "\n")
        eq(lintset.unheaded(text), {})
    end
end)

test("stanza headers judges a stanza under a multi-line signature by its body", function()
    local spread = table.concat({
        "local function f(",
        "    a: number,",
        "    b: number",
        "): number",
        "    -- Make a",
        "    local c = a + b",
        "",
        "    -- Return c",
        "    return c",
        "",
        "    -- Done",
        "    done()",
        "end",
        "",
    }, "\n")
    eq(lintset.unheaded(spread), {})
    local paren = table.concat({
        "local function f(",
        "    a: number,",
        "    b: number",
        ")",
        "    -- Make a",
        "    local c = a + b",
        "",
        "    -- Check c",
        "    check(c)",
        "",
        "    run(c)",
        "end",
        "",
    }, "\n")
    eq(lintset.unheaded(paren), { 11 })
end)

test("analyze_findings drops a dev type and keeps an unresolved require and the rest", function()
    local root = support.tempdir()
    local source =
        table.concat({ 'local dev = require("@dev/card")', "local x: dev.Card", "" }, "\n")
    assert(fs.write(root .. "/a.luau", source))
    local out = table.concat({
        "a.luau(1,15): (W000) Unknown require: unsupported path",
        "a.luau(2,10): (W000) Unknown type 'dev.Card'",
        "a.luau(3,1): (W000) Unknown global 'nope'",
        "    seen near here",
        "",
        "a.luau(4,1): (W000) Unknown type 'Card'",
        "",
    }, "\n")
    eq(lintset.analyze_findings(out, root), {
        "a.luau(1,15): (W000) Unknown require: unsupported path" .. FIX,
        "a.luau(3,1): (W000) Unknown global 'nope'\n    seen near here",
        "a.luau(4,1): (W000) Unknown type 'Card'",
    })
    fs.remove(root, { recursive = true })
end)

test("analyze_findings reports a misspelled alias and drops a bound one", function()
    local root = support.tempdir()
    local source =
        table.concat({ 'local types = require("@lib/types")', "local x: tpyes.Ctx", "" }, "\n")
    assert(fs.write(root .. "/a.luau", source))
    local out = table.concat({
        "./a.luau(1,15): TypeError: Unknown require: unsupported path",
        "a.luau(2,10): TypeError: Unknown type 'types.Ctx'",
        "a.luau(2,10): TypeError: Unknown type 'tpyes.Ctx'",
        "",
    }, "\n")
    eq(lintset.analyze_findings(out, root), {
        "./a.luau(1,15): TypeError: Unknown require: unsupported path" .. FIX,
        "a.luau(2,10): TypeError: Unknown type 'tpyes.Ctx'",
    })
    fs.remove(root, { recursive = true })
end)

local function analyze_in(root: string, output: string): ({ string }, { string })
    local lint = lint_for(root)
    local which, capture, say, note = os.which, os.capture, command.say, command.note
    local notes: { string } = {}
    os.which = function()
        return true
    end
    os.capture = function()
        return output, output == "" and 0 or 1
    end
    command.say = function() end
    command.note = function(text: string)
        notes[#notes + 1] = text
    end
    local passed, err = pcall(lint.luau_analyze, lint, { "a.luau" })
    os.which, os.capture, command.say, command.note = which, capture, say, note
    assert(passed, err)
    return lint.failed, notes
end

local function analyze_with(output: string): ({ string }, { string })
    local root = support.tempdir()
    local failed, notes = analyze_in(root, output)
    fs.remove(root, { recursive = true })
    return failed, notes
end

test("luau_analyze fails a stub analyzer that reports an unresolved @lib require", function()
    local failed, notes = analyze_with("a.luau(1,15): (W000) Unknown require: unsupported path\n")
    eq(failed, { "luau-analyze" })
    eq(notes, { "a.luau(1,15): (W000) Unknown require: unsupported path" .. FIX })
end)

test("luau_analyze fails a stub analyzer that reports a real finding", function()
    local failed = analyze_with(
        "a.luau(1,15): (W000) Unknown require: unsupported path\n"
            .. "a.luau(2,1): (W000) Unknown global 'nope'\n"
    )
    eq(failed, { "luau-analyze" })
end)

local function selene_in(
    files: { [string]: string },
    listed: { string },
    opts: { config: string? }?
)
    local root = support.tempdir()
    for name, text in files do
        assert(fs.write(`{root}/{name}`, text))
    end
    local lint = lint_for(root)
    local say, note = command.say, command.note
    local notes: { string } = {}
    local said: { string } = {}
    command.say = function(text: string)
        said[#said + 1] = text
    end
    command.note = function(text: string)
        notes[#notes + 1] = text
    end
    local passed, err = pcall(lint.selene, lint, listed, opts)
    command.say, command.note = say, note
    fs.remove(root, { recursive = true })
    assert(passed, err)
    return lint.failed, notes, said
end

test("selene fails the check once per finding as FILE:LINE:COLUMN: RULE: MESSAGE", function()
    local files = {
        ["a.lua"] = table.concat({ "local used = 1", "local unused = 2", "return used", "" }, "\n"),
        ["b.luau"] = table.concat({ "local x = 1", "" }, "\n"),
    }
    local failed, notes = selene_in(files, { "a.lua", "b.luau" })
    eq(failed, { "selene" })
    eq(notes, { "a.lua:2:7: unused_variable: unused is assigned a value, but never used" })
end)

test("selene passes a clean .lua file", function()
    local clean = table.concat({ "return 1", "" }, "\n")
    local failed, _, said = selene_in({ ["a.lua"] = clean }, { "a.lua" })
    eq(failed, {})
    eq(said, { "> selene" })
end)

test("selene runs nothing for a list with no .lua file", function()
    local luau = table.concat({ "local x = 1", "" }, "\n")
    local failed, _, said = selene_in({ ["b.luau"] = luau }, { "b.luau" })
    eq(failed, {})
    eq(said, {})
end)

test("selene fails once with a line naming a config that does not parse", function()
    local clean = table.concat({ "return 1", "" }, "\n")
    local files = { ["a.lua"] = clean, ["selene.toml"] = "std = [" }
    local failed, notes = selene_in(files, { "a.lua" })
    eq(failed, { "selene" })
    eq(#notes, 1)
    ok(notes[1]:find("selene.toml", 1, true), notes[1])
end)

test("selene reads the config path it is given", function()
    local files = {
        ["a.lua"] = table.concat({ "local unused = 1", "" }, "\n"),
        ["other.toml"] = table.concat({ "[lints]", 'unused_variable = "allow"', "" }, "\n"),
    }
    eq(selene_in(files, { "a.lua" }, { config = "other.toml" }), {})
    eq(selene_in(files, { "a.lua" }), { "selene" })
end)

test("dev_alias reads the folder the .luaurc gives the dev alias", function()
    -- Read a root with no .luaurc, then one with and without the alias
    local root = support.tempdir()
    eq(lintset.dev_alias(root), nil)
    assert(fs.write(`{root}/.luaurc`, '{ "aliases": { "lib": ".dev/lib" } }'))
    eq(lintset.dev_alias(root), nil)
    assert(fs.write(`{root}/.luaurc`, '{ "aliases": { "dev": "./.dev/types" } }'))
    eq(lintset.dev_alias(root), "./.dev/types")

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

test("luau_analyze writes the dev declarations when the .luaurc sets the alias", function()
    -- Set the alias in a project and run a stub analyzer
    local root = support.tempdir()
    assert(fs.write(`{root}/.luaurc`, '{ "aliases": { "dev": "./.dev/types" } }'))
    local failed = analyze_in(root, "")

    -- Expect no failure and the declarations on disk
    eq(failed, {})
    ok(fs.is_file(`{root}/.dev/types/os.luau`), "os.luau was not written")
    ok(fs.is_file(`{root}/.dev/types/command.luau`), "command.luau was not written")

    -- Remove the directory
    fs.remove(root, { recursive = true })
end)

test(
    "luau_analyze writes the tree modules in a project that holds luau/dev/luautypes.luau",
    function()
        -- Lay out a project with a small tree and the alias, and run a stub analyzer
        local root = support.tempdir()
        assert(fs.mkdir(`{root}/luau/dev`, { parents = true }))
        assert(fs.write(`{root}/luau/dev/luautypes.luau`, "return {}\n"))
        assert(fs.write(`{root}/luau/dev/extra.luau`, "return {}\n"))
        assert(fs.write(`{root}/.luaurc`, '{ "aliases": { "dev": "./.dev/types" } }'))
        local failed = analyze_in(root, "")

        -- Expect the tree module on disk and no built-in module the tree lacks
        eq(failed, {})
        ok(fs.is_file(`{root}/.dev/types/extra.luau`), "extra.luau was not written")
        eq(fs.exists(`{root}/.dev/types/command.luau`), false)

        -- Remove the directory
        fs.remove(root, { recursive = true })
    end
)

test("analyze_findings drops a finding in a file of the generated folder", function()
    local out = table.concat({
        "/work/.dev/types/board/check.luau(4,1): TypeError: Cyclic dependencies",
        "    more",
        "/work/a.luau(3,1): TypeError: Real finding",
        "",
    }, "\n")
    eq(lintset.analyze_findings(out, "/work", "./.dev/types"), {
        "/work/a.luau(3,1): TypeError: Real finding",
    })
    eq(#lintset.analyze_findings(out, "/work"), 2)
end)

test("analyze_findings keeps a finding in a project folder named like the alias", function()
    local out = table.concat({
        "lib/types/x.luau(2,1): TypeError: Real finding",
        "/work/lib/types/y.luau(3,1): TypeError: Another finding",
        "/work/types/z.luau(4,1): TypeError: Generated",
        "",
    }, "\n")
    eq(lintset.analyze_findings(out, "/work", "./types"), {
        "lib/types/x.luau(2,1): TypeError: Real finding",
        "/work/lib/types/y.luau(3,1): TypeError: Another finding",
    })
end)

test("analyze_findings resolves a relative finding path against the root", function()
    local out = table.concat({
        "types/board/check.luau(4,1): TypeError: Generated",
        "./types/x.luau(5,1): TypeError: Generated too",
        "a.luau(3,1): TypeError: Real finding",
        "",
    }, "\n")
    eq(lintset.analyze_findings(out, "/work", "./types"), {
        "a.luau(3,1): TypeError: Real finding",
    })
end)

test("project_module returns the function a project file returns", function()
    -- Write a project file that returns a function
    local root = support.tempdir()
    assert(fs.mkdir(`{root}/.dev/project`, { parents = true }))
    assert(
        fs.write(
            `{root}/.dev/project/fmt.luau`,
            table.concat({ "return function(ctx) return 7 end", "" }, "\n")
        )
    )

    -- Load it and call it
    local run = lintset.project_module(root, "fmt")
    eq(type(run), "function")
    eq(run({ root = root, verbose = 0 }), 7)
    fs.remove(root, { recursive = true })
end)

test("project_module returns nil when the project file is absent", function()
    local root = support.tempdir()
    eq(lintset.project_module(root, "lint"), nil)
    assert(fs.mkdir(`{root}/.dev/project`, { parents = true }))
    eq(lintset.project_module(root, "lint"), nil)
    fs.remove(root, { recursive = true })
end)

test("project_module fails naming the file when it returns a non-function", function()
    -- Write project files that return a table and nothing
    local root = support.tempdir()
    assert(fs.mkdir(`{root}/.dev/project`, { parents = true }))
    assert(fs.write(`{root}/.dev/project/test.luau`, table.concat({ "return {}", "" }, "\n")))
    assert(fs.write(`{root}/.dev/project/lint.luau`, table.concat({ "local x = 1", "" }, "\n")))

    -- Expect the message to name each file and the type it returned
    raises(function()
        lintset.project_module(root, "test")
    end, "^The file %.dev/project/test%.luau must return a function, not a table%.$")
    raises(function()
        lintset.project_module(root, "lint")
    end, "^The file %.dev/project/lint%.luau must return a function, not a nil%.$")
    fs.remove(root, { recursive = true })
end)

test("a strict project module names its ctx type from @dev/lintset", function()
    -- Skip when luau-analyze is not installed
    if not os.which("luau-analyze") then
        print("skip - luau-analyze is not installed")
        return
    end

    -- Write the dev declarations into a temp project
    local root = support.tempdir()
    assert(fs.write(`{root}/.luaurc`, '{ "aliases": { "dev": "./.dev/types" } }'))
    assert(require("@dev/luautypes").write(`{root}/.dev/types`))

    -- Write a strict module per command that types its ctx, and a loader that takes each
    local consumer = table.concat({
        "--!strict",
        'local lintset = require("@dev/lintset")',
        "local lint_run: lintset.LintProject = function(lint: lintset.Lint, ctx: lintset.LintCtx)",
        '    lint:fail("x", ctx.root)',
        "end",
        "local fmt_run: lintset.FmtProject = function(ctx: lintset.FmtCtx)",
        "    return ctx.verbose",
        "end",
        "local test_run: lintset.TestProject = function(ctx: lintset.TestCtx, args: { string })",
        "    return #args + #ctx.root, true",
        "end",
        'local loaded_lint: lintset.LintProject? = lintset.project_module(".", "lint")',
        'local loaded_fmt: lintset.FmtProject? = lintset.project_module(".", "fmt")',
        'local loaded_test: lintset.TestProject? = lintset.project_module(".", "test")',
        "return { lint_run, fmt_run, test_run, loaded_lint, loaded_fmt, loaded_test }",
        "",
    }, "\n")
    assert(fs.write(`{root}/consumer.luau`, consumer))

    -- Analyze it and expect no finding
    local out, code = os.capture(
        { "luau-analyze", "consumer.luau" },
        { cwd = root, stderr = "stdout" }
    )
    local findings = lintset.analyze_findings(out, root, "./.dev/types")
    eq({ code, findings }, { 0, {} })
    fs.remove(root, { recursive = true })
end)

test("a strict consumer calls every Lint method through the dev declarations", function()
    -- Skip when luau-analyze is not installed
    if not os.which("luau-analyze") then
        print("skip - luau-analyze is not installed")
        return
    end

    -- Write the dev declarations into a temp project
    local root = support.tempdir()
    assert(fs.write(`{root}/.luaurc`, '{ "aliases": { "dev": "./.dev/types" } }'))
    assert(require("@dev/luautypes").write(`{root}/.dev/types`))

    -- Write a strict consumer that calls every method
    local consumer = table.concat({
        "--!strict",
        'local lintset = require("@dev/lintset")',
        'local lint: lintset.Lint = lintset.new({ root = ".", verbose = 0 })',
        'lint:step("one")',
        'local plain: { string } = lint:files({ "*.lua" })',
        'local opened: { string } = lint:files({ "*.lua" }, { hidden = true })',
        'local unset: { string } = lint:files({ "*.lua" }, {})',
        'lint:check("two", { "true" })',
        'local found: boolean = lint:have("tool", "install tool")',
        'lint:missing("tool", "install tool", "three")',
        'lint:fail("four", "broke")',
        'lint:luau_analyze({ "a.luau" })',
        "local dev_files: { string } = lint:dev_lua()",
        "local all_files: { string } = lint:all_lua()",
        'local hits: { lintset.Hit } = lint:grep("x", { "a.lua" })',
        'lint:comment_spacing("a.lua", "--")',
        'lint:comment_runs("a.lua", "--")',
        'lint:comment_width("a.lua")',
        'lint:stanza_headers("a.lua")',
        "lint:standalone()",
        "local code: number = lint:finish()",
        "return { plain, opened, unset, found, dev_files, all_files, hits, code }",
        "",
    }, "\n")
    assert(fs.write(`{root}/consumer.luau`, consumer))

    -- Analyze it and expect no finding
    local out, code = os.capture(
        { "luau-analyze", "consumer.luau" },
        { cwd = root, stderr = "stdout" }
    )
    local findings = lintset.analyze_findings(out, root, "./.dev/types")
    eq({ code, findings }, { 0, {} })
    fs.remove(root, { recursive = true })
end)

local function noted(body: () -> ()): { string }
    local notes: { string } = {}
    local original = command.note
    local said = command.say
    command.note = function(text: string)
        notes[#notes + 1] = text
    end
    command.say = function(text: string)
        notes[#notes + 1] = text
    end
    local passed, err = pcall(body)
    command.note = original
    command.say = said
    assert(passed, err)
    return notes
end

local function baseline_root(rows: { baseline.Row }, files: { [string]: string }): string
    local root = support.tempdir()
    for path, text in pairs(files) do
        assert(fs.write(fs.join(root, path), text), "fixture setup failed")
    end
    assert(baseline.write(root, rows))
    return root
end

local function fixed_counts(counts: baseline.Counts): cmd_baseline.Counter
    return function(_: string): (baseline.Counts?, string?)
        return counts, nil
    end
end

test("a baselined check fails only a file whose count rose", function()
    -- Give one file its row, one a rise and one hits with no row
    local root = baseline_root({
        { check = WIDTH, path = "a.luau", count = 1 },
        { check = WIDTH, path = "b.luau", count = 1 },
    }, { ["a.luau"] = WIDE, ["b.luau"] = WIDE .. WIDE, ["c.luau"] = WIDE })
    local lint = lint_for(root)
    lint:baseline(WIDTH)
    local code
    local notes = noted(function()
        for _, file in ipairs({ "a.luau", "b.luau", "c.luau" }) do
            lint:comment_width(file)
        end
        code = lint:finish()
    end)

    -- Expect each rising file and every one of its hits, and no word on the file at its row
    eq(code, 1)
    eq(lint.failed, { WIDTH })
    eq(notes, {
        `b.luau: 2 hits of the {WIDTH} check, and the baseline allows 1`,
        "b.luau:1: comment wider than 100 columns, wrap it",
        "b.luau:2: comment wider than 100 columns, wrap it",
        `c.luau: 1 hits of the {WIDTH} check, and the baseline holds no row for it`,
        "c.luau:1: comment wider than 100 columns, wrap it",
        `These checks failed: {WIDTH}.`,
    })
    fs.remove(root, { recursive = true })

    -- Expect a file at its row to pass in silence
    local level = baseline_root(
        { { check = WIDTH, path = "a.luau", count = 1 } },
        { ["a.luau"] = WIDE }
    )
    local quiet = lint_for(level)
    quiet:baseline(WIDTH)
    local quiet_code
    local quiet_notes = noted(function()
        quiet:comment_width("a.luau")
        quiet_code = quiet:finish()
    end)
    eq({ quiet_code, quiet_notes }, { 0, {} })
    fs.remove(level, { recursive = true })
end)

test("a baselined check refuses a tool step and a bad baseline file", function()
    -- Expect a tool step under a baselined name to raise
    local lint = lint_for("/")
    lint:baseline("shellcheck")
    local passed, err = pcall(lint.check, lint, "shellcheck", { "true" })
    eq(passed, false)
    ok(tostring(err):find("runs a tool, so it cannot be baselined", 1, true))

    -- Expect a row with no count to fail the run and name the file
    local root = support.tempdir()
    assert(fs.mkdir(root .. "/.dev/project", { parents = true }))
    assert(fs.write(root .. "/" .. baseline.PATH, '[[row]]\ncheck = "x"\npath = "a"\n'))
    local broken = lint_for(root)
    broken:baseline("x")
    local code
    local notes = noted(function()
        code = broken:finish()
    end)
    eq(code, 1)
    ok(notes[1]:find(baseline.PATH .. ": row 1 has no count of one or more", 1, true))
    fs.remove(root, { recursive = true })
end)

test("a fallen count passes and names the pruning command", function()
    -- Give a file a row of three and one hit
    local root = baseline_root(
        { { check = WIDTH, path = "a.luau", count = 3 } },
        { ["a.luau"] = WIDE }
    )
    local lint = lint_for(root)
    lint:baseline(WIDTH)
    local code
    local notes = noted(function()
        lint:comment_width("a.luau")
        code = lint:finish()
    end)

    -- Expect a pass with exactly one line, which names dev baseline prune
    eq(code, 0)
    eq(#notes, 1)
    ok(notes[1]:find("dev baseline prune", 1, true))
    fs.remove(root, { recursive = true })
end)

test("the pruning command exits non zero rather than raise a row", function()
    -- Give three rows a fall, a drop to zero and a rise
    local rows = {
        { check = WIDTH, path = "a.luau", count = 3 },
        { check = WIDTH, path = "b.luau", count = 2 },
        { check = SPACING, path = "a.luau", count = 1 },
    }
    local root = baseline_root(rows, {})
    local before = fs.read(fs.join(root, baseline.PATH))
    local rising = {
        [WIDTH] = { ["a.luau"] = 1 },
        [SPACING] = { ["a.luau"] = 4 },
    }
    local code
    local notes = noted(function()
        code = cmd_baseline.prune(root, fixed_counts(rising))
    end)

    -- Expect a refusal that names the rising row and leaves the file as it was
    eq(code, 1)
    ok(notes[1]:find(`The row of a.luau allows 1 hits of {SPACING}, lint finds 4`, 1, true))
    eq(fs.read(fs.join(root, baseline.PATH)), before)

    -- Expect a run with no rise to lower the first row and drop the zero one
    local falling = {
        [WIDTH] = { ["a.luau"] = 1 },
        [SPACING] = { ["a.luau"] = 1 },
    }
    noted(function()
        code = cmd_baseline.prune(root, fixed_counts(falling))
    end)
    eq(code, 0)
    eq(baseline.read(root), {
        { check = SPACING, path = "a.luau", count = 1 },
        { check = WIDTH, path = "a.luau", count = 1 },
    })

    -- Expect a check that lint no longer baselines to refuse as well
    local only_spacing = { [SPACING] = { ["a.luau"] = 1 } }
    local gone = noted(function()
        code = cmd_baseline.prune(root, fixed_counts(only_spacing))
    end)
    eq(code, 1)
    ok(gone[1]:find(`Lint does not baseline the check {WIDTH}`, 1, true))
    fs.remove(root, { recursive = true })
end)

test("the pruning command reports the cases that need no write", function()
    -- Expect a file with no rows to say so and exit 0
    local empty = baseline_root({}, {})
    local code
    local none = noted(function()
        code = cmd_baseline.prune(empty, fixed_counts({}))
    end)
    eq({ code, none }, { 0, { "The baseline has no rows." } })
    fs.remove(empty, { recursive = true })

    -- Expect rows that match the hits to say the baseline is up to date and keep the file
    local root = baseline_root({ { check = WIDTH, path = "a.luau", count = 2 } }, {})
    local before = fs.read(fs.join(root, baseline.PATH))
    local level = noted(function()
        code = cmd_baseline.prune(root, fixed_counts({ [WIDTH] = { ["a.luau"] = 2 } }))
    end)
    eq({ code, level }, { 0, { "The baseline is up to date." } })
    eq(fs.read(fs.join(root, baseline.PATH)), before)

    -- Expect a counter that fails to stop the run with its reason and leave the file
    local failing = noted(function()
        code = cmd_baseline.prune(root, function(_: string): (baseline.Counts?, string?)
            return nil, "lint broke"
        end)
    end)
    eq({ code, failing }, { 1, { "lint broke" } })
    eq(fs.read(fs.join(root, baseline.PATH)), before)
    fs.remove(root, { recursive = true })
end)

test("adopting a check writes its first rows beside the rows of another check", function()
    -- Give another check a row, then adopt a check with two files of hits
    local root = baseline_root({ { check = SPACING, path = "z.luau", count = 4 } }, {})
    local counts = { [WIDTH] = { ["a.luau"] = 2, ["b.luau"] = 1 } }
    local code
    noted(function()
        code = cmd_baseline.adopt(root, WIDTH, fixed_counts(counts))
    end)

    -- Expect the new rows and the row that was there before
    eq(code, 0)
    eq(baseline.read(root), {
        { check = SPACING, path = "z.luau", count = 4 },
        { check = WIDTH, path = "a.luau", count = 2 },
        { check = WIDTH, path = "b.luau", count = 1 },
    })
    fs.remove(root, { recursive = true })
end)

test("adopting a check that has no hits or cannot be counted writes nothing", function()
    -- Adopt a check that has no hits
    local root = baseline_root({}, {})
    local code

    -- Expect a check with no hits to need no rows and leave no file
    local quiet = noted(function()
        code = cmd_baseline.adopt(root, WIDTH, fixed_counts({ [WIDTH] = {} }))
    end)
    eq(code, 0)
    eq(quiet, { `The check {WIDTH} has no hits, so it needs no rows.` })
    eq(baseline.read(root), {})

    -- Expect a counter that fails to stop the run with its reason
    local failing = noted(function()
        code = cmd_baseline.adopt(root, WIDTH, function(_: string): (baseline.Counts?, string?)
            return nil, "lint broke"
        end)
    end)
    eq({ code, failing }, { 1, { "lint broke" } })
    fs.remove(root, { recursive = true })
end)

test("adopting a check with rows is refused with a sentence", function()
    -- Give the check a row and ask to adopt it
    local root = baseline_root({ { check = WIDTH, path = "a.luau", count = 2 } }, {})
    local before = fs.read(fs.join(root, baseline.PATH))
    local code
    local notes = noted(function()
        code = cmd_baseline.adopt(root, WIDTH, fixed_counts({}))
    end)

    -- Expect a refusal that names the check and writes nothing
    eq(code, 1)
    eq(#notes, 1)
    ok(notes[1]:find(`The check {WIDTH} already has rows`, 1, true))
    eq(fs.read(fs.join(root, baseline.PATH)), before)

    -- Expect a check lint does not baseline to be refused with its name and no write
    local other = noted(function()
        code = cmd_baseline.adopt(root, "other", fixed_counts({}))
    end)
    eq(code, 1)
    eq(#other, 1)
    ok(other[1]:find("Lint does not baseline the check other", 1, true))
    eq(fs.read(fs.join(root, baseline.PATH)), before)
    fs.remove(root, { recursive = true })
end)

local PROJECT_LINT = table.concat({
    'local command = require("@dev/command")',
    'local lintset = require("@dev/lintset")',
    "return command({",
    '    summary = "Lint a baselined project",',
    "    remote = false,",
    "    run = function(_: command.Opts, _: command.Args, ctx: command.Ctx): number",
    "        local lint = lintset.new({ root = ctx.root, verbose = 0 })",
    "        lint:baseline(lintset.CHECK_WIDTH)",
    '        lint:check("failing tool", { "false" })',
    '        lint:comment_width("a.luau")',
    '        lint:comment_width("b.luau")',
    "        return lint:finish()",
    "    end,",
    "})",
    "",
}, "\n")

local function real_dev(root: string, args: { string }): (string, number?)
    local argv = { support.DEV, "--local", "-C", root }
    for _, word in ipairs(args) do
        argv[#argv + 1] = word
    end
    return os.capture(argv, {
        cwd = root,
        stderr = "stdout",
        env = { CI = "", DEV_REMOTE = "0", XDG_CONFIG_HOME = `{root}/config` },
    })
end

local function baselined_project(rows: { baseline.Row }): string
    local root = baseline_root(rows, { ["a.luau"] = WIDE .. WIDE, ["b.luau"] = WIDE })
    assert(fs.mkdir(`{root}/.dev/commands`, { parents = true }))
    assert(fs.write(`{root}/.dev/commands/lint.luau`, PROJECT_LINT))
    return root
end

test("dev baseline counts a project's hits through a real lint run", function()
    -- Give a project a row that is too high and one that is exact, with a tool step that fails
    local root = baselined_project({
        { check = WIDTH, path = "a.luau", count = 3 },
        { check = WIDTH, path = "b.luau", count = 1 },
    })

    -- Expect the pruning run to skip the failing tool step and lower the high row
    local out, code = real_dev(root, { "baseline", "prune" })
    eq(code, 0, out)
    eq(baseline.read(root), {
        { check = WIDTH, path = "a.luau", count = 2 },
        { check = WIDTH, path = "b.luau", count = 1 },
    })

    -- Expect adopting a check that has rows to exit 1 with the sentence
    local refused, refused_code = real_dev(root, { "baseline", "adopt", WIDTH })
    eq(refused_code, 1)
    ok(refused:find(`The check {WIDTH} already has rows`, 1, true), refused)
    fs.remove(root, { recursive = true })
end)

test("dev baseline adopt writes rows from a real lint run and keeps other rows", function()
    -- Give a project one row of another check
    local root = baselined_project({ { check = SPACING, path = "z.luau", count = 4 } })

    -- Expect the adopted check to get a row per file and the other row to stay
    local out, code = real_dev(root, { "baseline", "adopt", WIDTH })
    eq(code, 0, out)
    eq(baseline.read(root), {
        { check = SPACING, path = "z.luau", count = 4 },
        { check = WIDTH, path = "a.luau", count = 2 },
        { check = WIDTH, path = "b.luau", count = 1 },
    })
    fs.remove(root, { recursive = true })
end)

test("the counts a lint run reports are the ones the pruning command reads", function()
    -- Run a lint that reports to a file, as the pruning command asks it to
    local root = baseline_root({}, { ["a.luau"] = WIDE .. WIDE })
    local report = fs.join(root, "counts.json")
    os.setenv(baseline.REPORT_ENV, report)
    local made, lint = pcall(lint_for, root)
    os.setenv(baseline.REPORT_ENV, nil)
    assert(made, lint)
    lint:baseline(WIDTH)
    lint:comment_width("a.luau")
    eq(lint:finish(), 0)

    -- Expect the file to hold the count of the hit file under the check
    eq(baseline.read_counts(report), { [WIDTH] = { ["a.luau"] = 2 } })
    fs.remove(root, { recursive = true })
end)

test("a baselined check scan returns its hit lines", function()
    local stanzas = table.concat({
        "local function f()",
        "    -- Make a",
        "    local a = 1",
        "",
        "    run(a)",
        "",
        "    -- Check a",
        "    check(a)",
        "end",
        "",
    }, "\n")
    local cases = {
        { SPACING, "a.luau", "local a = 1\n-- why\nlocal b = 2\n" },
        { lintset.CHECK_RUNS, "a.luau", ("-- x\n"):rep(7) },
        { WIDTH, "a.luau", WIDE },
        { lintset.CHECK_STANZAS, "a.luau", stanzas },
        { lintset.CHECK_CONCAT, "a_test.luau", 'x = table.concat({ "d", "e\\n" }, "\\n")\n' },
    }
    for _, case in ipairs(cases) do
        -- Buffer the hits of the file through every in-process method
        local name, path, text = case[1], case[2], case[3]
        local root = baseline_root({}, { [path] = text })
        local lint = lint_for(root)
        lint:baseline(name)
        noted(function()
            lint:comment_spacing(path, "--")
            lint:comment_runs(path, "--")
            lint:comment_width(path)
            lint:stanza_headers(path)
        end)

        -- Expect the scan to return the same lines, and at least one
        local scan = lintset.scanner(name)
        ok(scan, name)
        eq(#scan(path, text) > 0, true)
        eq(scan(path, text), lint.baselined[name])
        fs.remove(root, { recursive = true })
    end

    -- Expect no scanner for a name that is no built-in check
    eq(lintset.scanner("shellcheck"), nil)
end)

local function table_of_checks()
    local function nothing(_: any) end
    return {
        {
            word = "fmt",
            category = "tools",
            judges = "tree",
            description = "Formats.",
            fix = "dev fmt",
            run = nothing,
        },
        {
            word = "stylua",
            category = "tools",
            judges = "files",
            globs = { "*.lua" },
            description = "Styles.",
            run = nothing,
        },
        {
            word = "derive-order",
            category = "rust",
            judges = "files",
            globs = { "*.rs" },
            description = "Orders.",
            run = nothing,
        },
        {
            word = "manifests",
            category = "rust",
            judges = "files",
            globs = { "Cargo.toml" },
            description = "Manifests.",
            needs = { { binary = "yq", hint = "Install yq." } },
            run = nothing,
        },
    }
end

local function words_of(checks)
    local words = {}
    for _, check in ipairs(checks) do
        words[#words + 1] = check.word
    end
    return words
end

test("check_words lists each category then each check once", function()
    eq(
        lintset.check_words(table_of_checks()),
        { "tools", "rust", "fmt", "stylua", "derive-order", "manifests" }
    )
end)

test("select_checks picks every check when no word is given", function()
    local picked = lintset.select_checks(table_of_checks(), {}, {})
    eq(words_of(picked), { "fmt", "stylua", "derive-order", "manifests" })
end)

test("select_checks picks the check a word names and every check of a category", function()
    local one = lintset.select_checks(table_of_checks(), { "stylua" }, {})
    eq(words_of(one), { "stylua" })
    local category = lintset.select_checks(table_of_checks(), { "rust", "fmt" }, {})
    eq(words_of(category), { "fmt", "derive-order", "manifests" })
end)

test("select_checks leaves out a skipped word even when only names it", function()
    local picked = lintset.select_checks(table_of_checks(), { "tools", "manifests" }, { "fmt" })
    eq(words_of(picked), { "stylua", "manifests" })
    local by_category = lintset.select_checks(table_of_checks(), { "fmt" }, { "tools" })
    eq(by_category, nil)
end)

test("select_checks names the words of the table for an unknown word", function()
    local only, why = lintset.select_checks(table_of_checks(), { "nope" }, {})
    eq(only, nil)
    ok(why:find("The word nope names no check and no category.", 1, true), why)
    ok(why:find("tools, rust, fmt, stylua, derive-order, manifests", 1, true), why)
    local skip, skip_why = lintset.select_checks(table_of_checks(), {}, { "nope" })
    eq(skip, nil)
    ok(skip_why:find("The word nope", 1, true), skip_why)
end)

test("select_checks with only skip words keeps every other check", function()
    local picked = lintset.select_checks(table_of_checks(), {}, { "fmt" })
    eq(words_of(picked), { "stylua", "derive-order", "manifests" })
end)

test("select_checks refuses a selection that leaves no check", function()
    local picked, why = lintset.select_checks(table_of_checks(), {}, { "tools", "rust" })
    eq(picked, nil)
    ok(why:find("The selection leaves no check to run.", 1, true), why)
end)

local function lint_file(body: string): string
    local root = support.tempdir()
    assert(fs.mkdir(`{root}/.dev/project`, { parents = true }))
    assert(fs.write(`{root}/.dev/project/lint.luau`, body))
    return root
end

test("lint_module returns the function or the list a project file returns", function()
    -- Load a file that returns a function, then one that returns a list
    local function_root = lint_file("return function(lint, ctx) end\n")
    eq(type(lintset.lint_module(function_root)), "function")
    fs.remove(function_root, { recursive = true })
    local list_root = lint_file(table.concat({
        "return {",
        '    { word = "one", category = "mine", run = function(lint, ctx) end },',
        '    { word = "two", category = "mine", run = function(lint, ctx) end },',
        "}",
        "",
    }, "\n"))
    local list = lintset.lint_module(list_root)
    fs.remove(list_root, { recursive = true })
    eq(words_of(list), { "one", "two" })
    eq(list[2].category, "mine")
    eq(type(list[2].run), "function")

    -- Expect nil for an absent file and an empty list for an empty table
    local bare = support.tempdir()
    eq(lintset.lint_module(bare), nil)
    fs.remove(bare, { recursive = true })
    local empty_root = lint_file("return {}\n")
    eq(lintset.lint_module(empty_root), {})
    fs.remove(empty_root, { recursive = true })
end)

test("lint_module fails naming the file or the check it cannot read", function()
    local function fails(body: string, message: string)
        local root = lint_file(body)
        raises(function()
            lintset.lint_module(root)
        end, message)
        fs.remove(root, { recursive = true })
    end

    -- Expect each message to name the file, the entry or the word at fault
    fails(
        "return 3\n",
        "^The file %.dev/project/lint%.luau must return a function or a list of checks, "
            .. "not a number%.$"
    )
    fails(
        'return { name = "x" }\n',
        "^The file %.dev/project/lint%.luau must return a function or a list of checks, "
            .. "not a table with other keys%.$"
    )
    fails(
        "return { 5 }\n",
        "^Check 1 of %.dev/project/lint%.luau needs a word, a category and a run function%.$"
    )
    fails(
        'return { { word = "a", category = "b" } }\n',
        "^Check 1 of %.dev/project/lint%.luau needs a word, a category and a run function%.$"
    )
    fails(
        'return { { word = "Bad", category = "b", run = function() end } }\n',
        "^The word Bad must be lowercase letters, digits and hyphens%.$"
    )
end)

test("join_checks puts the checks of a project after the table", function()
    local function nothing(_: any) end
    local joined = lintset.join_checks(table_of_checks(), {
        { word = "mine", category = "project", run = nothing },
        { word = "yours", category = "rust", run = nothing },
    })
    eq(words_of(joined), { "fmt", "stylua", "derive-order", "manifests", "mine", "yours" })
end)

test("a check without a description does not load, unless a project added it", function()
    -- Build a check that does nothing
    local function nothing(_: any) end

    -- Expect a table with an empty or a missing description to raise naming its word
    local empty = table_of_checks()
    empty[2].description = ""
    raises(function()
        lintset.join_checks(empty, {})
    end, "^The check stylua declares no description%.$")
    local missing = table_of_checks()
    missing[2].description = nil
    raises(function()
        lintset.join_checks(missing, {})
    end, "^The check stylua declares no description%.$")

    -- Expect an added check with no description to join
    local joined = lintset.join_checks(table_of_checks(), {
        { word = "mine", category = "project", run = nothing },
    })
    eq(joined[5].description, nil)
end)

test("explain_lines describes a check, a category and refuses an unknown word", function()
    -- Add a project check with no description to the table
    local checks = table_of_checks()
    table.insert(checks, { word = "mine", category = "project", run = function(_: any) end })

    -- Expect the fix line only for a check that declares one, and the tools of each
    eq(lintset.explain_lines(checks, "fmt"), {
        "fmt",
        "category: tools",
        "description: Formats.",
        "tools: none",
        "fix: dev fmt",
    })
    eq(lintset.explain_lines(checks, "manifests"), {
        "manifests",
        "category: rust",
        "description: Manifests.",
        "tools: yq",
    })

    -- Expect a check with no description to say so, and a category to list its checks
    eq(lintset.explain_lines(checks, "mine")[3], "description: no description")
    local category = lintset.explain_lines(checks, "rust")
    eq(category[1], "rust: 2 checks")
    ok(category[2]:find("^derive%-order%s+rust%s+light%s+files%s+Orders%.$"), category[2])
    ok(category[3]:find("^manifests%s+rust%s+light%s+files%s+Manifests%.$"), category[3])

    -- Expect an unknown word to name the words
    local lines, why = lintset.explain_lines(checks, "nope")
    eq(lines, nil)
    eq(
        why,
        "The word nope names no check and no category. The words are "
            .. "tools, rust, project, fmt, stylua, derive-order, manifests, mine."
    )
end)

test("list_lines writes one aligned row per check with its weight and what it judges", function()
    local checks = table_of_checks()
    checks[1].heavy = true
    table.insert(checks, {
        word = "audit",
        category = "history",
        judges = "change",
        description = "Audits.",
        run = function(_: any) end,
    })
    table.insert(checks, { word = "mine", category = "project", run = function(_: any) end })
    eq(lintset.list_lines(checks), {
        "fmt           tools    heavy  tree",
        "stylua        tools    light  files",
        "derive-order  rust     light  files",
        "manifests     rust     light  files",
        "audit         history  light  change",
        "mine          project  light  tree",
    })
end)

test(
    "join_checks refuses a table check that declares no judges or a files check no globs",
    function()
        -- Expect a missing judges value to raise naming the word
        local missing = table_of_checks()
        missing[1].judges = nil
        raises(function()
            lintset.join_checks(missing, {})
        end, "^The check fmt declares no judges%.$")

        -- Expect a files check with no globs, or an empty list, to raise naming the word
        local bare = table_of_checks()
        bare[2].globs = nil
        raises(function()
            lintset.join_checks(bare, {})
        end, "^The check stylua judges files and declares no globs%.$")
        local empty = table_of_checks()
        empty[2].globs = {}
        raises(function()
            lintset.join_checks(empty, {})
        end, "^The check stylua judges files and declares no globs%.$")

        -- Expect an added check to join with neither
        local joined = lintset.join_checks(table_of_checks(), {
            { word = "mine", category = "project", run = function(_: any) end },
        })
        eq(lintset.judges_of(joined[5]), "tree")
    end
)

test("narrow keeps the files checks and leaves the tree and change checks out", function()
    -- Add a change check to the table and narrow the whole selection
    local checks = table_of_checks()
    table.insert(checks, {
        word = "audit",
        category = "history",
        judges = "change",
        description = "Audits.",
        run = function(_: any) end,
    })
    local narrowed = lintset.narrow(checks, {})
    eq(words_of(narrowed.kept), { "stylua", "derive-order", "manifests" })
    eq(words_of(narrowed.left), { "fmt", "audit" })
    eq(lintset.words_of(narrowed.left), "fmt, audit")

    -- Expect a category word to leave its tree check out without a refusal
    local by_category = lintset.narrow(lintset.select_checks(checks, { "tools" }, {}), { "tools" })
    eq(words_of(by_category.kept), { "stylua" })
    eq(words_of(by_category.left), { "fmt" })
end)

test("narrow refuses a tree or change check that only names by its word", function()
    local checks = table_of_checks()
    table.insert(checks, {
        word = "audit",
        category = "history",
        judges = "change",
        description = "Audits.",
        run = function(_: any) end,
    })
    local tree, tree_why = lintset.narrow(checks, { "fmt" })
    eq(tree, nil)
    eq(tree_why, "The check fmt judges the tree and cannot run beside a path. Run it with no path.")
    local change, change_why = lintset.narrow(checks, { "audit" })
    eq(change, nil)
    ok(change_why:find("The check audit judges the change and cannot run", 1, true), change_why)
end)

test("narrow refuses a selection that holds no files check", function()
    local only_tree = lintset.select_checks(table_of_checks(), { "fmt" }, {})
    local narrowed, why = lintset.narrow(only_tree, {})
    eq(narrowed, nil)
    ok(why:find("The paths leave no check to run", 1, true), why)
end)

test("resolve_paths folds dots and refuses a path outside the project", function()
    -- Build a project with a nested folder and a file
    local root = assert(fs.realpath(support.tempdir()))
    assert(fs.mkdir(`{root}/src/deep`, { parents = true }))
    assert(fs.write(`{root}/src/a.rs`, "x\n"))

    -- Expect relative, dotted and absolute spellings to fold to one path under the root
    eq(lintset.resolve_paths(root, { "src", "./src/a.rs", "src/deep/..", `{root}/src/a.rs` }), {
        "src",
        "src/a.rs",
        "src",
        "src/a.rs",
    })
    eq(lintset.resolve_paths(root, { "." }), { "" })

    -- Expect a missing path, a climb out of the root and an outside absolute path to be refused
    for _, given in ipairs({ "nope", "../x", "src/../../x", "/etc" }) do
        local resolved, why = lintset.resolve_paths(root, { given })
        eq(resolved, nil)
        eq(why, `The path {given} is no file or folder of the project.`)
    end
    fs.remove(root, { recursive = true })
end)

test("a lint run with paths lists only the files at or under them", function()
    -- Build a project with two folders that share a prefix and a file at the root
    local root = assert(fs.realpath(support.tempdir()))
    assert(fs.mkdir(`{root}/src`, { parents = true }))
    assert(fs.mkdir(`{root}/srcx`, { parents = true }))
    assert(fs.write(`{root}/src/a.rs`, "x\n"))
    assert(fs.write(`{root}/srcx/b.rs`, "x\n"))
    assert(fs.write(`{root}/c.rs`, "x\n"))
    local lint = lintset.new({ root = root, verbose = 0 })

    -- Expect a folder path to keep its files and not a sibling that shares its prefix
    lint.paths = { "src", "c.rs" }
    local listed = lint:files({ "*.rs" })
    table.sort(listed)
    eq(listed, { "c.rs", "src/a.rs" })
    eq(lint:covers("src/a.rs"), true)
    eq(lint:covers("srcx/b.rs"), false)

    -- Expect the whole tree once the run has no paths, or the path for the project
    lint.paths = { "" }
    eq(#lint:files({ "*.rs" }), 3)
    lint.paths = nil
    eq(lint:covers("srcx/b.rs"), true)
    fs.remove(root, { recursive = true })
end)

test("lint_module reads the judges and the globs of a project check", function()
    -- Load a list with a files check and a change check
    local root = lint_file(table.concat({
        "return {",
        '    { word = "one", category = "mine", judges = "files", globs = { "*.md" },',
        "      run = function(lint, ctx) end },",
        '    { word = "two", category = "mine", judges = "change",',
        "      run = function(lint, ctx) end },",
        "}",
        "",
    }, "\n"))
    local list = lintset.lint_module(root)
    fs.remove(root, { recursive = true })
    eq(list[1].judges, "files")
    eq(list[1].globs, { "*.md" })
    eq(list[2].judges, "change")

    -- Expect a judges value that is none of the three, and a files check with no globs, to fail
    local function fails(body: string, message: string)
        local bad = lint_file(body)
        raises(function()
            lintset.lint_module(bad)
        end, message)
        fs.remove(bad, { recursive = true })
    end
    fails(
        'return { { word = "a", category = "b", judges = "all", run = function() end } }\n',
        "^Check 1 of %.dev/project/lint%.luau must give judges as tree, files or change%.$"
    )
    fails(
        'return { { word = "a", category = "b", judges = "files", run = function() end } }\n',
        "^Check 1 of %.dev/project/lint%.luau judges files, so it needs a list of globs%.$"
    )
    fails(
        'return { { word = "a", category = "b", globs = "*.md", run = function() end } }\n',
        "^Check 1 of %.dev/project/lint%.luau must give globs as a list of text%.$"
    )
end)

test(
    "join_checks raises naming a word that two checks, or a check and a category, share",
    function()
        -- Build a call that joins the added checks to the table
        local function nothing(_: any) end
        local function join(extra)
            return function()
                lintset.join_checks(table_of_checks(), extra)
            end
        end

        -- Two checks with one word, in the table and in the added list
        raises(
            join({ { word = "fmt", category = "mine", run = nothing } }),
            "^The word fmt names two checks%.$"
        )
        raises(
            join({
                { word = "mine", category = "mine", run = nothing },
            }),
            "^The word mine names a check and a category%.$"
        )
        raises(
            join({
                { word = "twice", category = "x", run = nothing },
                { word = "twice", category = "y", run = nothing },
            }),
            "^The word twice names two checks%.$"
        )

        -- A check word that a category holds, and a category that a check word holds
        raises(
            join({ { word = "rust", category = "mine", run = nothing } }),
            "^The word rust names a check and a category%.$"
        )
        raises(
            join({ { word = "mine", category = "fmt", run = nothing } }),
            "^The word fmt names a check and a category%.$"
        )
    end
)

local MISSING_TOOL = { binary = "dev-no-such-tool", hint = "Install it from nowhere." }

local function tooled(fields)
    local check = { word = "mine", category = "tools", run = function() end }
    for key, value in pairs(fields) do
        check[key] = value
    end
    return check
end

test("a check without a needs list runs with no tool check", function()
    local bare = tooled({})
    local off, off_line = lintset.tool_gap(bare, false)
    eq(off, "run")
    eq(off_line, nil)
    local on, on_line = lintset.tool_gap(bare, true)
    eq(on, "run")
    eq(on_line, nil)
    eq(lintset.tool_gap(tooled({ needs = {} }), true), "run")
    eq(
        lintset.tool_gap(tooled({ needs = { { binary = "sh", hint = "Install sh." } } }), false),
        "run"
    )
end)

test("a check is heavy only when it declares heavy", function()
    -- Expect a tool list to decide no weight, whichever way it goes
    eq(lintset.is_heavy(tooled({})), false)
    eq(lintset.is_heavy(tooled({ needs = { MISSING_TOOL } })), false)
    eq(lintset.is_heavy(tooled({ needs = {} })), false)

    -- Expect only the mark to make a check heavy
    eq(lintset.is_heavy(tooled({ heavy = true })), true)
    eq(lintset.is_heavy(tooled({ heavy = false, needs = { MISSING_TOOL } })), false)
end)

test("a light check with a missing tool goes to ci", function()
    -- Expect a light check, and a heavy one, to go to ci off ci with a line naming the tool
    for _, fields in ipairs({
        { needs = { MISSING_TOOL } },
        { needs = { MISSING_TOOL }, heavy = true },
    }) do
        local gap, line = lintset.tool_gap(tooled(fields), false)
        eq(gap, "ci")
        eq(
            line,
            "Tool dev-no-such-tool not found. The mine check goes to ci. Install it from nowhere."
        )
    end

    -- Expect a check bound to the caller to be skipped, since ci cannot run it for the caller
    local skipped, skipped_line =
        lintset.tool_gap(tooled({ needs = { MISSING_TOOL }, here = true }), false)
    eq(skipped, "skip")
    ok(skipped_line:find("The mine check is skipped.", 1, true), skipped_line)

    -- Expect a selected check on ci to fail and name the tool, a bound one included
    local failed, failed_line = lintset.tool_gap(tooled({ needs = { MISSING_TOOL } }), true)
    eq(failed, "fail")
    ok(failed_line:find("Tool dev-no-such-tool not found.", 1, true), failed_line)
    ok(failed_line:find("CI never skips a check.", 1, true), failed_line)
    local bound = lintset.tool_gap(tooled({ needs = { MISSING_TOOL }, here = true }), true)
    eq(bound, "fail")

    -- Expect a missing tool after a present one to be found
    local later = { { binary = "sh", hint = "Install sh." }, MISSING_TOOL }
    eq(lintset.tool_gap(tooled({ needs = later }), false), "ci")
    eq(lintset.missing_need(tooled({ needs = later })), MISSING_TOOL)
end)

test("a check that declares here is read as bound to the caller", function()
    eq(lintset.is_here(tooled({})), false)
    eq(lintset.is_here(tooled({ here = false })), false)
    eq(lintset.is_here(tooled({ here = true })), true)
    eq(lintset.is_here(tooled({ heavy = true, needs = { MISSING_TOOL } })), false)
end)

local function words_in(list: { { word: string } }): { string }
    local words = {}
    for _, check in ipairs(list) do
        words[#words + 1] = check.word
    end
    return words
end

test("place puts a light check here, a heavy one on ci and a bound one here", function()
    -- Place a table of one check of each weight with every tool present
    local checks = {
        tooled({ word = "light" }),
        tooled({ word = "heavy", heavy = true }),
        tooled({ word = "bound", here = true }),
        tooled({ word = "unpicked" }),
    }
    local picked = { checks[1], checks[2], checks[3] }
    local placement = lintset.place(checks, picked, { remote = false })
    eq(words_in(placement.here), { "light", "bound" })
    eq(words_in(placement.ci), { "heavy" })
    eq(words_in(placement.left), { "unpicked" })
    eq(placement.notes, {})

    -- Send every check but the bound one to ci under a remote run
    local remote = lintset.place(checks, picked, { remote = true })
    eq(words_in(remote.here), { "bound" })
    eq(words_in(remote.ci), { "light", "heavy" })
end)

test("place keeps a change check here under rev even when it is heavy", function()
    -- Place a heavy change check and a heavy files check under a revision and under none
    local change = tooled({ word = "change", judges = "change", heavy = true })
    local files = tooled({ word = "files", judges = "files", heavy = true })
    local placement = lintset.place(
        { change, files },
        { change, files },
        { remote = true, rev = true }
    )
    eq(words_in(placement.here), { "change" })
    eq(words_in(placement.ci), { "files" })
    local plain = lintset.place({ change, files }, { change, files }, { remote = true })
    eq(words_in(plain.ci), { "change", "files" })
end)

test("narrow_rev keeps the files and change checks and refuses a named tree check", function()
    -- Leave a tree check out of a run that names a category
    local files = tooled({ word = "files", judges = "files" })
    local change = tooled({ word = "change", judges = "change" })
    local tree = tooled({ word = "tree", judges = "tree" })
    local narrowed = assert(lintset.narrow_rev({ files, change, tree }, {}))
    eq(words_in(narrowed.kept), { "files", "change" })
    eq(words_in(narrowed.left), { "tree" })

    -- Refuse a tree check that `only` names, and a selection of tree checks alone
    local named, why = lintset.narrow_rev({ files, tree }, { "tree" })
    eq(named, nil)
    eq(why, "The check tree judges the tree and cannot run beside --rev. Run it with no --rev.")
    local alone, alone_why = lintset.narrow_rev({ tree }, {})
    eq(alone, nil)
    ok(alone_why:find("The revision leaves no check to run", 1, true), alone_why)
end)

test("a lint run over a revision lists its files and reads them from the commit", function()
    -- Hold a file in a commit that the tree has since changed, and a file the tree lacks
    local root = assert(fs.realpath(support.tempdir()))
    support.quietly({ "git", "init", "-q", "-b", "master", root })
    assert(fs.mkdir(`{root}/src`, { parents = true }))
    assert(fs.mkdir(`{root}/vendor`, { parents = true }))
    assert(fs.write(`{root}/src/a.rs`, "held\n"))
    assert(fs.write(`{root}/src/b.txt`, "text\n"))
    assert(fs.write(`{root}/vendor/c.rs`, "vendored\n"))
    assert(fs.mkdir(`{root}/.dev`, { parents = true }))
    assert(fs.mkdir(`{root}/gen`, { parents = true }))
    assert(fs.mkdir(`{root}/src/gen`, { parents = true }))
    assert(fs.write(`{root}/gen/d.rs`, "generated\n"))
    assert(fs.write(`{root}/src/gen/e.rs`, "generated\n"))
    assert(fs.write(`{root}/.dev/lint-ignore`, "vendor/**\n**/gen/**\n"))
    support.git(root, "add", "-A")
    support.git(root, "commit", "-q", "-m", "base")
    assert(fs.write(`{root}/src/a.rs`, "tree\n"))
    local change = assert(vcs.change_at(root, "HEAD"))

    -- Expect the listing to hold the matching files the commit touches, and not an ignored one
    local lint = lintset.new({ root = root, verbose = 0 })
    lint.at, lint.rev_files = change.at, vcs.present(change)
    local listed = lint:files({ "*.rs" })
    eq(listed, { "src/a.rs" })

    -- Expect a read to give the commit's text, and nil with a reason for a file it lacks
    eq(lint:read("src/a.rs"), "held\n")
    local text, why = lint:read("src/missing.rs")
    eq(text, nil)
    ok(why:find("holds no such file", 1, true), why)
    lint.at = nil
    eq(lint:read("src/a.rs"), "tree\n")
    fs.remove(root, { recursive = true })
end)

test("place sends a light check with a missing tool to ci and skips a bound one", function()
    -- Move the light check to ci and leave the bound one out, each with its line
    local light = tooled({ word = "light", needs = { MISSING_TOOL } })
    local bound = tooled({ word = "bound", needs = { MISSING_TOOL }, here = true })
    local placement = lintset.place({ light, bound }, { light, bound }, { remote = false })
    eq(words_in(placement.here), {})
    eq(words_in(placement.ci), { "light" })
    eq(words_in(placement.left), { "bound" })
    eq(#placement.notes, 2)
    ok(placement.notes[1]:find("The light check goes to ci.", 1, true), placement.notes[1])
    ok(placement.notes[2]:find("The bound check is skipped.", 1, true), placement.notes[2])

    -- Give a bound check with a missing tool no place under a remote run either
    local remote = lintset.place({ light, bound }, { light, bound }, { remote = true })
    eq(words_in(remote.ci), { "light" })
    eq(words_in(remote.left), { "bound" })
end)

test("place skips a change check with a missing tool under rev and never sends it to ci", function()
    -- Place a heavy change check whose tool is missing under a revision
    local change =
        tooled({ word = "change", judges = "change", heavy = true, needs = { MISSING_TOOL } })
    local placement = lintset.place({ change }, { change }, { remote = true, rev = true })
    eq(words_in(placement.here), {})
    eq(words_in(placement.ci), {})
    eq(words_in(placement.left), { "change" })
    ok(placement.notes[1]:find("The change check is skipped.", 1, true), placement.notes[1])
end)

test("lint_module keeps the needs, heavy and here a check declares", function()
    local root = lint_file(table.concat({
        "return {",
        '    { word = "one", category = "mine", run = function() end, heavy = true, here = true,',
        '      needs = { { binary = "rg", hint = "Install rg." } } },',
        "}",
        "",
    }, "\n"))
    local list = lintset.lint_module(root)
    fs.remove(root, { recursive = true })
    eq(list[1].heavy, true)
    eq(list[1].here, true)
    eq(list[1].needs, { { binary = "rg", hint = "Install rg." } })
end)

test("lint_module refuses a needs, heavy or here of the wrong shape", function()
    local function fails(fields: string, message: string)
        local root = lint_file(
            `return \{ \{ word = "one", category = "mine", run = function() end, {fields} } }\n`
        )
        raises(function()
            lintset.lint_module(root)
        end, message)
        fs.remove(root, { recursive = true })
    end

    -- Expect each message to name the check and the field at fault
    fails(
        'heavy = "yes"',
        "^Check 1 of %.dev/project/lint%.luau must give heavy as true or false%.$"
    )
    fails("here = 1", "^Check 1 of %.dev/project/lint%.luau must give here as true or false%.$")
    fails(
        "description = 1",
        "^Check 1 of %.dev/project/lint%.luau must give description as text%.$"
    )
    fails("fix = {}", "^Check 1 of %.dev/project/lint%.luau must give fix as text%.$")
    local shape = "^Check 1 of %.dev/project/lint%.luau must give needs as a list of tables "
        .. "with a binary and a hint%.$"
    fails('needs = "rg"', shape)
    fails('needs = { "rg" }', shape)
    fails('needs = { { binary = "rg" } }', shape)
end)

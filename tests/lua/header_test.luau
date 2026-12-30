--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local header = require("@dev/header")
local spec = require("@dev/spec")

local function sh(...)
    local entries = { "#!/usr/bin/env bash", ... }
    entries[#entries + 1] = ""
    return table.concat(entries, "\n")
end

local function parse(...)
    return assert(header.parse(sh(...), "/p/.dev/commands/x.sh"))
end

test("the summary is the first comment line after the shebang", function()
    local spec = parse("# Do the thing.", "# More words.", "", "echo hi")
    eq(spec.summary, "Do the thing.")
    eq(spec.long, "More words.")
end)

test("a summary line wins over the first comment and stays out of the long text", function()
    local spec = parse("# summary: Short", "# Longer words.")
    eq(spec.summary, "Short")
    eq(spec.long, "Longer words.")
end)

test("shellcheck, group and hidden lines never become the summary", function()
    local spec = parse(
        "# shellcheck disable=SC2034",
        "# group: Boxes",
        "# hidden",
        "# The real one.",
        "echo"
    )
    eq(spec.summary, "The real one.")
    eq(spec.group, "Boxes")
    eq(spec.hidden, true)
end)

test("blank lines before the first comment are skipped", function()
    eq(parse("", "  ", "# After blanks.", "echo").summary, "After blanks.")
end)

test("code before any comment leaves the summary empty", function()
    eq(parse("echo hi", "# Late.").summary, "")
end)

test("a flag line declares its short, kind, choices, default and help", function()
    -- Parse three flag lines
    local spec = parse(
        "# flag: wait short=w kind=number default=30 -- Seconds to wait",
        "# flag: mode choices=a,b required",
        "# flag: label repeatable"
    )

    -- Read the short, kind, default and help
    eq(spec.flags[1], {
        name = "wait",
        short = "w",
        kind = "number",
        default = 30,
        help = "Seconds to wait",
    })

    -- Read the choices and required
    eq(spec.flags[2].choices, { "a", "b" })
    eq(spec.flags[2].required, true)

    -- Read repeatable
    eq(spec.flags[3].repeatable, true)
end)

test("a flag line with list splits each value on commas and drops empty items", function()
    -- Parse a list flag and a repeatable text flag
    local declared = parse(
        "# flag: only short=o list -- Words to run",
        "# flag: text repeatable -- Free text",
        "echo"
    )
    eq(declared.flags[1].list, true)
    eq(declared.flags[2].list, nil)

    -- Give the list flag a,b once and c once, with empty items
    local opts = assert(spec.parse(declared, { "-o", "a,b,", "--only", ",c", "--text", "x,y" }))
    eq(opts.only, { "a", "b", "c" })

    -- Keep the text flag whole
    eq(opts.text, { "x,y" })
end)

test("a list default on a flag line splits on commas", function()
    local spec = parse("# flag: only list default=a,b -- Words")
    eq(spec.flags[1].default, { "a", "b" })
end)

test("an arg line declares required and list", function()
    local spec = parse("# arg: card required -- The card", "# arg: rest list")
    eq(spec.args[1].required, true)
    eq(spec.args[1].help, "The card")
    eq(spec.args[2].list, true)
end)

test("a flag that names help is refused", function()
    local spec, reason = header.parse(sh("# flag: help"), "/p/x.sh")
    eq(spec, nil)
    ok(reason:find("reserved", 1, true), reason)
end)

test("the old flags and local markers fail with their replacement", function()
    local _, flags_reason = header.parse(sh("# flags: --a"), "/p/x.sh")
    ok(flags_reason:find("# flag: NAME", 1, true), flags_reason)
    local _, local_reason = header.parse(sh("# local"), "/p/x.sh")
    ok(local_reason:find("# runs_local", 1, true), local_reason)
end)

test("a runs_local, passthrough and positional line set their fields", function()
    local spec = parse("# Desc.", "# runs_local", "# passthrough", "# positional")
    eq(spec.runs_local, true)
    eq(spec.passthrough, true)
    eq(spec.positional, true)
    eq(spec.summary, "Desc.")
end)

test("a see_also line lists its help page names", function()
    local spec = parse("# Desc.", "# see_also: boards  flags")
    eq(spec.see_also, { "boards", "flags" })
    eq(spec.long, nil)
end)

test("a fetch and a patch line name the job and the file", function()
    local spec = parse("# Desc.", "# fetch ci out.txt", "# patch job file.diff")
    eq(spec.fetch, { job = "ci", file = "out.txt" })
    eq(spec.patch, { job = "job", file = "file.diff" })
end)

test("a remote line and a requires line set their fields", function()
    local spec = parse("# Desc.", "# remote: false", "# requires: workspace")
    eq(spec.remote, false)
    eq(spec.requires, { "workspace" })
end)

test("an unknown word on a requires line fails the header", function()
    local spec, reason = header.parse(sh("# requires: workspace moon"), "/p/x.sh")
    eq(spec, nil)
    ok(reason:find("moon", 1, true), reason)
end)

test("CRLF line endings do not reach the fields", function()
    local text = table.concat({ "#!/bin/sh", "# flag: a -- A", "" }, "\r\n")
    local spec = assert(header.parse(text, "/p/x.sh"))
    eq(spec.flags[1].help, "A")
end)

test("a powershell header has no shebang", function()
    local text = table.concat({ "# summary: Hi", "Write-Host hi", "" }, "\n")
    local spec = assert(header.parse(text, "/p/x.ps1"))
    eq(spec.summary, "Hi")
end)

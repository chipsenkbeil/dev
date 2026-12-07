--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local fs = require("@dev/fs")
local support = require("./support")

local DOC = "docs/modules.md"
local HEADING = "### Modules a command may require"

local PROBE = table.concat({
    "local entries = %s",
    'return require("@dev/command")({',
    '    summary = "Check the modules a command may require.",',
    "    run = function()",
    "        local missing = {}",
    "        for _, entry in ipairs(entries) do",
    "            local ok, module = pcall(require, entry.module)",
    "            if not ok then",
    '                missing[#missing + 1] = entry.module .. " does not load"',
    "            else",
    "                for _, name in ipairs(entry.functions) do",
    '                    local constant = name:match("^%%u") ~= nil',
    "                    local value = module[name]",
    '                    local isfn = type(value) == "function"',
    "                    local good = if constant then value ~= nil and not isfn else isfn",
    "                    if not good then",
    '                        local expect = if constant then "a value" else "a function"',
    '                        local where = entry.module .. "." .. name',
    '                        missing[#missing + 1] = where .. " is " .. type(value) .. ", not " .. expect',
    "                    end",
    "                end",
    "            end",
    "        end",
    "        for _, line in ipairs(missing) do",
    "            print(line)",
    "        end",
    '        print("checked " .. #entries .. " modules")',
    "        return 0",
    "    end,",
    "})",
    "",
}, "\n")

local function section()
    local text = assert(fs.read(DOC))
    local start = assert(text:find(HEADING, 1, true), "the section is missing")
    local rest = text:sub(start + #HEADING)
    local finish = rest:find("\n#", 1, true)
    return finish and rest:sub(1, finish) or rest
end

local function entries()
    -- Track the bullet being built while its continuation lines arrive
    local items = {}
    local current

    -- Join each bullet with its continuation lines and refuse a malformed bullet
    for line in section():gmatch("[^\n]+") do
        local module, tail = line:match("^%- `([%w_./@]+)`:(.*)$")
        if module then
            current = { module = module, text = tail }
            items[#items + 1] = current
        elseif current and line:match("^  ") then
            current.text = current.text .. " " .. line
        else
            assert(not line:match("^%- "), "malformed bullet: " .. line)
            current = nil
        end
    end

    -- Pull the backticked function names out of each bullet
    for _, item in ipairs(items) do
        item.functions = {}
        for name in item.text:gmatch("`([%w_]+)`") do
            item.functions[#item.functions + 1] = name
        end
        item.text = nil
    end
    return items
end

local function literal(items)
    local parts = {}
    for _, item in ipairs(items) do
        local names = {}
        for _, name in ipairs(item.functions) do
            names[#names + 1] = string.format("%q", name)
        end
        parts[#parts + 1] = string.format(
            "{ module = %q, functions = { %s } }",
            item.module,
            table.concat(names, ", ")
        )
    end
    return "{\n" .. table.concat(parts, ",\n") .. ",\n}"
end

test("the modules topic lists at least one function for every module", function()
    local items = entries()
    ok(#items > 0, "no module is listed")
    for _, item in ipairs(items) do
        ok(#item.functions > 0, item.module .. " lists no function")
    end
end)

test("every module the modules topic lists loads from a project command", function()
    -- List the modules the topic names
    local items = entries()

    -- Put the probe command in a project
    local root = support.sandbox({
        [".dev/commands/contract.luau"] = string.format(PROBE, literal(items)),
    }, {})

    -- Run it through dev
    local out, code = support.dev(root, { "contract" })
    fs.remove(root, { recursive = true })
    eq(code, 0)
    eq(out, "checked " .. #items .. " modules\n")
end)

test("the modules probe names a missing constant and a missing function", function()
    local items = {
        {
            module = "@dev/lintset",
            functions = { "COMMENT_COLUMNS", "width", "MISSING_CONSTANT", "absent_function" },
        },
    }
    local root = support.sandbox({
        [".dev/commands/contract.luau"] = string.format(PROBE, literal(items)),
    }, {})
    local out, code = support.dev(root, { "contract" })
    fs.remove(root, { recursive = true })
    eq(code, 0)
    eq(
        out,
        "@dev/lintset.MISSING_CONSTANT is nil, not a value\n"
            .. "@dev/lintset.absent_function is nil, not a function\n"
            .. "checked 1 modules\n"
    )
end)

test("the modules probe names a function under a constant and a number under a function", function()
    local items = {
        { module = "@lib/fixture", functions = { "UPPER", "lower" } },
    }
    local root = support.sandbox({
        [".dev/commands/contract.luau"] = string.format(PROBE, literal(items)),
        [".dev/lib/fixture.luau"] = "return { UPPER = function() end, lower = 3 }\n",
        [".luaurc"] = '{"aliases":{"lib":"./.dev/lib"}}\n',
    }, {})
    local out, code = support.dev(root, { "contract" })
    fs.remove(root, { recursive = true })
    eq(code, 0)
    eq(
        out,
        "@lib/fixture.UPPER is function, not a value\n"
            .. "@lib/fixture.lower is number, not a function\n"
            .. "checked 1 modules\n"
    )
end)

test("the modules topic lists every function @dev/vcs exports", function()
    -- Collect the names the vcs entry lists
    local listed = {}
    for _, item in ipairs(entries()) do
        if item.module == "@dev/vcs" then
            for _, name in ipairs(item.functions) do
                listed[name] = true
            end
        end
    end

    -- Collect the functions the module exports
    local source = assert(fs.read("luau/dev/vcs.luau"))
    local exported = {}
    for name in source:gmatch("\nfunction M%.([%w_]+)%(") do
        exported[#exported + 1] = name
    end
    ok(#exported > 0, "no exported function was found")

    -- Name each export the entry lacks
    local missing = {}
    for _, name in ipairs(exported) do
        if not listed[name] then
            missing[#missing + 1] = name
        end
    end
    eq(table.concat(missing, ", "), "")
end)

test("the modules topic names every other module as internal", function()
    local text = section()
    ok(
        text:find(
            "Every other module under `dev` is internal and may change without notice.",
            1,
            true
        ),
        "the closing sentence is missing"
    )
end)

--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local fs = require("@dev/fs")
local support = require("./support")
local toml = require("@dev/toml")

local function tree(project, user)
    -- Make a project and a home
    local root = support.tempdir()
    local home = support.tempdir()

    -- Write the project config when given
    if project then
        assert(fs.mkdir(root .. "/.dev", { parents = true }))
        assert(fs.write(root .. "/.dev/config.toml", project))
    end

    -- Write the user config when given
    if user then
        assert(fs.mkdir(home .. "/.config/dev", { parents = true }))
        assert(fs.write(home .. "/.config/dev/config.toml", user))
    end
    return root, home
end

local function get(root, home, key)
    local script = string.format(
        "local v = require('@dev/config').get(%q, %q); require('@dev/os').stdout:write(type(v), ':', tostring(v))",
        root,
        key
    )
    local out, code = os.capture(support.eval(script), { stderr = "stdout", env = { HOME = home } })
    return out, code
end

test("get reads the user file", function()
    local root, home = tree(nil, table.concat({ "[remote]", 'runner = "ci"', "" }, "\n"))
    eq(get(root, home, "remote.runner"), "string:ci")
    eq(get(root, home, "remote.other"), "nil:nil")
    eq(get(root, home, "remote.runner.deeper"), "nil:nil")
end)

test("a project value beats the user value and the rest falls through", function()
    local root, home = tree(
        table.concat({ "[remote]", 'runner = "mine"', "" }, "\n"),
        table.concat({ "[remote]", 'runner = "ci"', "other = 2", "" }, "\n")
    )
    eq(get(root, home, "remote.runner"), "string:mine")
    eq(get(root, home, "remote.other"), "number:2")
end)

test("a project false still beats the user value", function()
    local root, home = tree("flag = false\n", "flag = true\n")
    eq(get(root, home, "flag"), "boolean:false")
end)

test("get reads a nested table across the two files", function()
    local root, home = tree(
        table.concat({ "[board]", 'backend = "pomb"', 'name = "dotfiles"', "" }, "\n"),
        table.concat({ "[board.pomb]", 'url = "https://x"', 'token = "pass:Agents/t"', "" }, "\n")
    )
    eq(get(root, home, "board.backend"), "string:pomb")
    eq(get(root, home, "board.pomb.url"), "string:https://x")
    eq(get(root, home, "board.pomb.token"), "string:pass:Agents/t")
end)

test("get is nil with no files", function()
    local root, home = tree()
    eq(get(root, home, "remote.runner"), "nil:nil")
end)

test("get ends with the path, line and exit 1 for a malformed project file", function()
    local root, home = tree(table.concat({ "a = 1", "b = ", "" }, "\n"), nil)
    local out, code = get(root, home, "a")
    eq(code, 1)
    ok(out:find(root .. "/.dev/config.toml:2:", 1, true), out)
end)

local function lines(list)
    return table.concat(list, "\n")
end

local REQUIRED_SET = lines({
    "[board.pomb]",
    'url = "u"',
    'token = "pass:a"',
    "[gerrit]",
    'host = "h"',
    "",
})

local HOST_ONLY = lines({ "[gerrit]", 'host = "h"', "" })

local function wizard(user, terminal, input, more)
    -- Make a project and a home, with the user config when given
    local root = support.sandbox({}, {})
    local home = support.tempdir()
    local path = home .. "/.config/dev/config.toml"
    if user then
        assert(fs.mkdir(home .. "/.config/dev", { parents = true }))
        assert(fs.write(path, user))
    end

    -- Run the wizard with the answers
    local env = {
        HOME = home,
        NO_COLOR = "1",
        FAKE_TTY = terminal and "1" or "0",
        FAKE_DEV = "1",
    }
    for name, value in pairs(more or {}) do
        env[name] = value
    end
    local out, code = support.dev(root, { "self", "config" }, { input = input, env = env })

    -- Hand back what it printed and what it wrote
    return out, code, fs.read(path), home
end

test("dev self config asks for each missing key on a terminal and appends the answers", function()
    -- Run the wizard on a config that has only the host
    local out, code, body = wizard(
        lines({ "# mine", "[gerrit]", 'host = "h"', "" }),
        true,
        lines({ "https://pomb.example", "pass:dev/pomb", "", "29418", "src/, lib/", "" })
    )
    eq(code, 0)

    -- Ask only for the keys that are missing
    ok(out:find("gerrit.host: set", 1, true), out)
    ok(out:find("Wrote board.pomb.url to ", 1, true), out)

    -- Append the answers and keep the comment
    ok(body:find("# mine\n", 1, true), body)
    eq(assert(toml.parse(body)), {
        gerrit = { host = "h", port = 29418 },
        board = {
            pomb = { url = "https://pomb.example", token = "pass:dev/pomb" },
            ship = { source_roots = { "src/", "lib/" } },
        },
    })
end)

test("dev self config asks a required key again after a blank answer", function()
    local input = lines({ "", "https://u", "pass:a/b", "host.example", "", "", "", "" })
    local _, code, body = wizard(nil, true, input)
    eq(code, 0)
    eq(assert(toml.parse(body)).gerrit, { host = "host.example" })
end)

test("dev self config exits 0 with no gerrit.host when the required keys are set", function()
    local out, code = wizard(lines({ "[board.pomb]", 'url = "u"', 'token = "pass:a"', "" }), false)
    eq(code, 0)
    ok(out:find("gerrit.host: unset\n", 1, true), out)
end)

test("dev self config lists each key without a terminal and exits 1 for a required one", function()
    -- Run the wizard without a terminal
    local out, code, body = wizard(HOST_ONLY, false)
    eq(code, 1)

    -- List each key and mark the required ones that are unset
    eq(
        out,
        table.concat({
            "board.pomb.url: unset, required",
            "board.pomb.token: unset, required",
            "gerrit.host: set",
            "board.pomb.field_prefix: unset",
            "gerrit.port: unset",
            "board.ship.source_roots: unset",
            "board.review.round_cap: unset, default 3",
            "",
        }, "\n")
    )

    -- Leave the file as it was
    eq(body, HOST_ONLY)
end)

test(
    "dev self config lists each key without a terminal and exits 0 when the required are set",
    function()
        local out, code = wizard(REQUIRED_SET, false)
        eq(code, 0)
        ok(out:find("board.pomb.token: set\n", 1, true), out)
    end
)

local function no_bus(dir)
    return { XDG_DATA_HOME = dir, DBUS_SESSION_BUS_ADDRESS = `unix:path={dir}/no-bus` }
end

if os.name() == "Linux" then
    test("dev self config stores a token in the age store and writes only its reference", function()
        -- Answer the token with a value on a host with no session bus
        local data = support.tempdir()
        local out, code, body = wizard(
            nil,
            true,
            lines({ "https://u", "raw-made-up-value", "h", "", "", "", "" }),
            no_bus(data)
        )
        eq(code, 0)

        -- Write the age reference and keep the value out of the output and the file
        eq(assert(toml.parse(body)).board.pomb.token, "age:dev/board.pomb.token")
        eq(out:find("raw-made-up-value", 1, true), nil)
        eq(body:find("raw-made-up-value", 1, true), nil)

        -- Read the token back through dev.secret
        local script = "local v = require('@dev/secret').get('age:dev/board.pomb.token'); "
            .. "require('@dev/os').stdout:write(tostring(v))"
        local back = os.capture(support.eval(script), { env = { XDG_DATA_HOME = data } })
        eq(back, "raw-made-up-value")
    end)

    test("dev self config asks again when no store takes the token", function()
        -- A data folder that is a file leaves the age store unusable, and no bus the keychain
        local data = support.tempdir() .. "/blocked"
        assert(fs.write(data, "x"))
        local out, code, body = wizard(
            nil,
            true,
            lines({ "https://u", "raw-made-up-value", "pass:ok/ref", "h", "", "", "", "" }),
            no_bus(data)
        )
        eq(code, 0)

        -- Say why without the value, and take the reference that came next
        ok(out:find("Cannot store the token. The keychain refused it: ", 1, true), out)
        ok(out:find(" The age store refused it: ", 1, true), out)
        eq(out:find("raw-made-up-value", 1, true), nil)
        eq(assert(toml.parse(body)).board.pomb.token, "pass:ok/ref")
    end)
end

test("storing a token tries the keychain first and falls back to age", function()
    -- Load the wizard's storing step
    local config = require("@dev/cmd/config")

    -- A keychain that takes the value is the only store asked
    local calls = {}
    local keychain = {
        set = function(reference: string, value: string)
            table.insert(calls, { reference, value })
            return true
        end,
    }
    eq(config.store_token("tok-en", keychain), "keychain:dev/board.pomb.token")
    eq(calls, { { "keychain:dev/board.pomb.token", "tok-en" } })

    -- A failing keychain sends the value to age
    calls = {}
    local broken = {
        set = function(reference: string, value: string)
            table.insert(calls, { reference, value })
            if reference:find("^keychain:") then
                return nil, "No Secret Service is reachable."
            end
            return true
        end,
    }
    eq(config.store_token("tok-en", broken), "age:dev/board.pomb.token")
    eq(#calls, 2)
    eq(calls[2], { "age:dev/board.pomb.token", "tok-en" })
end)

test("storing a token names both reasons without the token when both stores fail", function()
    local config = require("@dev/cmd/config")
    local failing = {
        set = function(reference: string)
            return nil, reference:find("^keychain:") and "no bus." or "no folder"
        end,
    }
    local reference, refusal = config.store_token("tok-en", failing)
    eq(reference, nil)
    eq(
        refusal,
        "Cannot store the token. The keychain refused it: No bus. The age store refused it: No folder."
    )
    eq(refusal:find("tok-en", 1, true), nil)
end)

test("storing a token withholds a store reason that holds the token", function()
    -- Fail both stores with a reason that echoes the value they were given
    local config = require("@dev/cmd/config")
    local echoing = {
        set = function(_: string, value: string)
            return nil, `cannot keep {value} here`
        end,
    }
    local reference, refusal = config.store_token("tok-en", echoing)

    -- Print neither reason, and say why
    eq(reference, nil)
    eq(
        refusal,
        "Cannot store the token. "
            .. "The keychain refused it, and its reason is withheld because it held the token. "
            .. "The age store refused it, and its reason is withheld because it held the token."
    )
    eq(refusal:find("tok-en", 1, true), nil)
end)

test("dev self config writes each reference prefix as typed and refuses a path out", function()
    local references = {
        "pass:a/b",
        "keychain:svc/acct",
        "age:a/b",
        "env:POMB_TOKEN",
        "file:/run/devbox/pomb-lead-token",
        "sops:~/secrets/tokens.yaml#pomb_lead_token",
    }
    for _, reference in ipairs(references) do
        local input = lines({ "https://u", reference, "h", "", "", "", "" })
        local _, code, body = wizard(nil, true, input)
        eq(code, 0)
        eq(assert(toml.parse(body)).board.pomb.token, reference)
    end

    -- Refuse a path out of the store, an absolute entry and an empty one
    local refusals = {
        ["pass:../x"] = "The pass: reference names an entry in the store, not a path out.",
        ["age:a/../x"] = "The age: reference names an entry in the store, not a path out.",
        ["pass:/etc/x"] = "The pass: reference names an entry in the store, not a path out.",
        ["age:/x"] = "The age: reference names an entry in the store, not a path out.",
        ["env:"] = "The token reference env: needs an entry after the colon.",
        ["file:"] = "The token reference file: needs an entry after the colon.",
        ["sops:"] = "The token reference sops: needs an entry after the colon.",
    }
    for bad, sentence in pairs(refusals) do
        local input = lines({ "https://u", bad, "" })
        local out, code, body = wizard(nil, true, input, no_bus(support.tempdir()))
        eq(code, 1)
        ok(out:find(sentence, 1, true), out)
        if bad ~= "env:" and bad ~= "file:" and bad ~= "sops:" then
            eq(out:find(bad, 1, true), nil)
        end
        eq(body:find("token", 1, true), nil)
        eq(out:find("Cannot store", 1, true), nil)
    end
end)

test("dev self config takes a pass reference after it refused another answer", function()
    -- Answer the token with two bad references and then a good one
    local input = lines({ "https://u", "pass:", "pass:../x", "pass:ok/ref", "h", "", "", "", "" })
    local out, code, body = wizard(nil, true, input)
    eq(code, 0)

    -- Keep the reference out of the output
    eq(out:find("pass:ok/ref", 1, true), nil)

    -- Write the good reference
    eq(assert(toml.parse(body)).board.pomb.token, "pass:ok/ref")
end)

test("dev self config takes a review round cap, refuses a bad one and lists a set one", function()
    -- Answer the cap with 0 and then 5, and skip the keys before it
    local out, code, body = wizard(REQUIRED_SET, true, lines({ "", "", "", "0", "5", "" }))
    eq(code, 0)
    ok(
        out:find("The key board.review.round_cap takes a whole number from 1 to 65535.", 1, true),
        out
    )
    eq(assert(toml.parse(body)).board.review, { round_cap = 5 })

    -- List a cap that is set with no default beside it
    out = wizard(lines({ REQUIRED_SET, "[board.review]", "round_cap = 2", "" }), false)
    ok(out:find("board.review.round_cap: set\n", 1, true), out)
end)

test("dev self config refuses a port that is not in range", function()
    local input = lines({ "", "abc", "1000000000000000000", "70000", "22", "", "" })
    local out, _, body = wizard(REQUIRED_SET, true, input)
    ok(out:find("gerrit.port takes a whole number from 1 to 65535.", 1, true), out)
    eq(assert(toml.parse(body)).gerrit, { host = "h", port = 22 })
end)

test("dev self config refusals for a bad port and a bad list open with a word", function()
    -- Answer a bad port and a bad list, then good answers
    local input = lines({ "", "abc", "70000", "22", ",", "src/", "" })
    local out, code, body = wizard(REQUIRED_SET, true, input)
    eq(code, 0)

    -- Open both refusals with a word, not the key name
    ok(out:find("The key gerrit.port takes a whole number from 1 to 65535.", 1, true), out)
    ok(out:find("The key board.ship.source_roots takes a comma separated list.", 1, true), out)

    -- Write the good answers
    eq(assert(toml.parse(body)).gerrit, { host = "h", port = 22 })
    eq(assert(toml.parse(body)).board.ship.source_roots, { "src/" })
end)

test("dev self config stops with a sentence when the key cannot be added to the file", function()
    local user = lines({ '[board."pomb"]', 'url = "u"', "" })
    local out, code = wizard(user, true, lines({ "pass:a", "h", "", "", "" }))
    eq(code, 1)
    ok(out:find("config.toml: board.pomb.token: The file would not parse", 1, true), out)
end)

local function board_without_url(opts)
    -- Make a Pomb project and a home with no config
    local root = support.sandbox({
        [".dev/config.toml"] = table.concat({
            "[board]",
            'backend = "pomb"',
            'name = "x"',
            "",
        }, "\n"),
    }, {})
    local home = support.tempdir()

    -- Run a board command and answer the url prompt
    local out, code = support.dev(root, { "board", "next" }, {
        input = "https://pomb.example\n",
        env = {
            HOME = home,
            NO_COLOR = "1",
            DEV_AGENT = opts.agent,
            FAKE_TTY = opts.terminal and "1" or "0",
            FAKE_DEV = "1",
        },
    })

    -- Hand back what it printed and what it wrote
    return out, code, fs.read(home .. "/.config/dev/config.toml")
end

test("a missing Pomb url starts the prompt on a terminal and the command carries on", function()
    -- Run a board command on a terminal with no url
    local out, _, body = board_without_url({ terminal = true, agent = "" })

    -- Prompt for the url and say where it went
    ok(out:find("Pomb URL: ", 1, true), out)
    ok(out:find("Wrote board.pomb.url to ", 1, true), out)

    -- Write the answer and accept it
    eq(assert(toml.parse(body)), { board = { pomb = { url = "https://pomb.example" } } })
    eq(out:find("must be an http or https address", 1, true), nil)
end)

test("a missing Pomb url refuses with the dev self config sentence without a prompt", function()
    local cases = {
        { terminal = false, agent = "" },
        { terminal = true, agent = "x/implementer/y" },
    }
    for _, case in ipairs(cases) do
        local out, code, body = board_without_url(case)
        eq(code, 1, out)
        ok(out:find("Run `dev self config` to set it.", 1, true), out)
        eq(out:find("Pomb URL: ", 1, true), nil)
        eq(body, nil)
    end
end)

test("dev self config refuses an argument", function()
    local root = support.sandbox({}, {})
    local _, code = support.dev(
        root,
        { "self", "config", "extra" },
        { env = { HOME = support.tempdir() } }
    )
    eq(code, 2)
end)

test("get validates the user file even when the project sets the key", function()
    local root, home = tree("x = 1\n", "x = \n")
    local out, code = get(root, home, "x")
    eq(code, 1)
    ok(out:find(home .. "/.config/dev/config.toml:1:", 1, true), out)
end)

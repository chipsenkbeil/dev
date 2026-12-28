--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local os = require("@dev/os")
local fs = require("@dev/fs")
local support = require("./support")
local board_support = require("./board_support")
local board_sandbox_support = require("./board_sandbox_support")
local TOKEN = board_support.TOKEN
local executable = board_support.executable
local requests = board_sandbox_support.requests
local pomb_script = board_sandbox_support.pomb_script
local sandbox = board_sandbox_support.sandbox
local dev = board_sandbox_support.dev
local read = board_sandbox_support.read

local KEY = "pomb_lead_token"
local FILE = "secrets/tokens.yaml"

local function sops_user()
    return table.concat({
        "[board.pomb]",
        'url = "https://pomb.example"',
        'field_prefix = "runner"',
        `token = "sops:~/{FILE}#{KEY}"`,
        "",
    }, "\n")
end

---Make a sandbox whose sops runs the shell lines of `body` and whose home holds the encrypted file.
local function with_sops(body)
    local root, home = sandbox({ user = sops_user() })
    assert(fs.mkdir(`{home}/secrets`, { parents = true }))
    assert(fs.write(`{home}/{FILE}`, "encrypted"))
    local lines = { "#!/bin/sh", 'echo "$*" >>"$ROOT/sops_calls"' }
    table.move(body, 1, #body, #lines + 1, lines)
    lines[#lines + 1] = ""
    executable(`{root}/bin/sops`, table.concat(lines, "\n"))
    return root, home
end

local PRINTS_TOKEN = { `echo "{TOKEN}"` }

test("a sops reference decrypts the key from the whole file and never reads the store", function()
    -- Point the token at a key of a file under the home folder
    local root, home = with_sops(PRINTS_TOKEN)
    local out, code = dev(root, home, { "board", "ls" })

    -- Expect one sops call on the whole file, the token sent and no gpg call
    eq(code, 0, out)
    eq(read(root, "sops_calls"), `decrypt --extract ["{KEY}"] {home}/{FILE}\n`)
    ok(requests(root):find(`Bearer {TOKEN}`, 1, true), requests(root))
    eq(read(root, "calls"), "")
end)

test("a process reads each sops reference once", function()
    -- Write a script that reads the same reference twice
    local root, home = with_sops(PRINTS_TOKEN)
    local reference = `sops:~/{FILE}#{KEY}`
    local script = "local pomb = require('@dev/board/pomb'); "
        .. `local a = pomb.token('{reference}'); `
        .. `local b = pomb.token('{reference}'); `
        .. "print(a == b and a ~= nil)"

    -- Run it against the sandbox's stubs
    local out, code = os.capture(support.eval(pomb_script(root, script)), {
        env = {
            PATH = `{root}/bin:{os.getenv("PATH")}`,
            HOME = home,
            ROOT = root,
            DEV_PASS_LOCK = `{root}/pass.lock`,
        },
        stderr = "stdout",
    })

    -- Expect one sops call
    eq(code, 0, out)
    eq(out, "true\n")
    eq(select(2, read(root, "sops_calls"):gsub("decrypt", "")), 1)
end)

test("the sops value is in no trace and in no refusal", function()
    -- Run ls with the most verbose output that traces native calls
    local root, home = with_sops(PRINTS_TOKEN)
    local out = dev(root, home, { "-vvv", "board", "ls" })

    -- Expect the token in the request header and nowhere else
    ok(requests(root):find(`Bearer {TOKEN}`, 1, true), requests(root))
    eq(out:find(TOKEN, 1, true), nil)

    -- Fail a decrypt that printed the value before it died
    root, home = with_sops({ PRINTS_TOKEN[1], 'echo "failed to get the data key" >&2', "exit 128" })
    local failed, code = dev(root, home, { "-vvv", "board", "ls" })

    -- Expect sops's words, the reference, no value and no request
    eq(code, 1, failed)
    ok(failed:find(`Cannot read the Pomb token from sops:~/{FILE}#{KEY}`, 1, true), failed)
    ok(failed:find("failed to get the data key", 1, true), failed)
    eq(failed:find(TOKEN, 1, true), nil)
    eq(requests(root), "")
end)

test("a sops file with no such key says the checkout may predate the paste", function()
    -- Fail the decrypt the way sops does for a key the file lacks
    local root, home = with_sops({ `echo "Key not found: {KEY}" >&2`, "exit 1" })
    local out, code = dev(root, home, { "board", "ls" })

    -- Expect the file named, the hint and no request
    eq(code, 1, out)
    ok(out:find("the checkout may predate the paste of the key", 1, true), out)
    ok(out:find(`{home}/{FILE}`, 1, true), out)
    eq(requests(root), "")
end)

test("a sops file that is not there is named and sops is never run", function()
    -- Remove the file the reference names
    local root, home = with_sops(PRINTS_TOKEN)
    assert(fs.remove(`{home}/{FILE}`))
    local out, code = dev(root, home, { "board", "ls" })

    -- Expect the sentence naming the file, no sops call and no request
    eq(code, 1, out)
    ok(out:find("does not exist", 1, true), out)
    ok(out:find(`{home}/{FILE}`, 1, true), out)
    eq(read(root, "sops_calls"), "")
    eq(requests(root), "")
end)

test("a sops reference with a relative path is refused with a sentence", function()
    -- Point the token at a path that is neither absolute nor under the home folder
    local user = sops_user():gsub("sops:~/", "sops:")
    local root, home = sandbox({ user = user })
    local out, code = dev(root, home, { "board", "ls" })

    -- Expect the form named and no request
    eq(code, 1, out)
    ok(out:find("sops:PATH#KEY", 1, true), out)
    eq(requests(root), "")
end)

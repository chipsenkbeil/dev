--!strict
local core = require("@dev/board/core")
local config = require("@dev/config")
local os = require("@dev/os")
local fs = require("@dev/fs")
local json = require("@dev/json")
local lintset = require("@dev/lintset")
local registry = require("@dev/registry")
local review = require("@dev/board/review")
local secretref = require("@dev/board/secretref")
local shape = require("@dev/shape")
local vcs = require("@dev/vcs")
local command = require("@dev/command")

local M = {}

---The seconds a checks row may take, from its start to its end, when `--timeout` is not given.
---A ci row counts the time its jobs run, and the wait in the ci queue does not.
M.DEFAULT_SECONDS = 7200

---The most seconds a ci run may sit with no job started before its row ends as a timeout.
M.QUEUE_SECONDS = 86400

---The most seconds `--timeout` accepts.
M.MAX_SECONDS = 86400

---The env name a row reads to learn the git tree id of the commit the check records.
M.TREE_ENV = "DEV_CHECK_TREE"

---The user config keys that hold a board token.
local TOKEN_KEYS = { "token", "lead_token", "reviewer_token", "verifier_token" }

---List the variables that hold a board token, to remove from a row's environment.
---
---Only the user file sets a token, so the project file is never read here.
---@return names `DEV_BOARD_TOKEN`, `DEV_AGENT_KEY` and each variable an `env:` token reference names
local function token_unset(): { string }
    local names = { "DEV_BOARD_TOKEN", "DEV_AGENT_KEY" }
    for _, key in ipairs(TOKEN_KEYS) do
        local ref = secretref.of(config.user("board.pomb." .. key) :: string?)
        local name = if ref then ref:match("^env:(.+)$") else nil
        if name then
            names[#names + 1] = name
        end
    end
    return names
end

---Read the seconds a checks row may take when `--timeout` is not given.
---
---A `[board.check]` table with a `seconds` key in the config sets it, and a value that is not
---a whole number from 1 to `MAX_SECONDS` ends the process with exit 1.
---@param root the project root
---@return seconds the configured wait, `DEFAULT_SECONDS` when none is set
function M.row_seconds(root: string): number
    local key = "board.check.seconds"
    local value: unknown = config.get(root, key)
    if value == nil then
        return M.DEFAULT_SECONDS
    end
    if
        type(value) ~= "number"
        or value ~= math.floor(value)
        or value < 1
        or value > M.MAX_SECONDS
    then
        command.die(
            "The `" .. key .. "` setting must be a whole number from 1 to " .. M.MAX_SECONDS .. "."
        )
    end

    -- die() never returns, which the analyzer does not follow through the or-chain
    return value :: number
end

local SHELL_CHARS = "[|&;<>()$`\\\"'*?!\n]"
local PATTERN_SHELL_CHARS = "[&;<>`\"'!\n]"
local NEGATED = "^%s*!%s+(.*)$"
local RG_COMMAND = "rg"
local RG_USAGE_EXIT = 2
local GLOB_HINT = " To filter files, pass `rg -t TYPE` or `rg -g GLOB`."
---The rg flags that take a value word
local RG_VALUE_FLAGS: { [string]: boolean } = {
    ["--color"] = true,
    ["--sort"] = true,
    ["--sortr"] = true,
    ["-E"] = true,
    ["--encoding"] = true,
    ["--max-filesize"] = true,
    ["--max-columns"] = true,
    ["--ignore-file"] = true,
    ["--type-add"] = true,
    ["--iglob"] = true,
    ["-e"] = true,
    ["-f"] = true,
    ["-g"] = true,
    ["-t"] = true,
    ["-T"] = true,
    ["-A"] = true,
    ["-B"] = true,
    ["-C"] = true,
    ["-m"] = true,
    ["-r"] = true,
    ["-j"] = true,
    ["-M"] = true,
    ["-d"] = true,
    ["--glob"] = true,
    ["--type"] = true,
    ["--type-not"] = true,
    ["--regexp"] = true,
    ["--file"] = true,
    ["--max-count"] = true,
    ["--replace"] = true,
    ["--max-depth"] = true,
    ["--threads"] = true,
    ["--after-context"] = true,
    ["--before-context"] = true,
    ["--context"] = true,
}
---The rg flags that supply the pattern
local RG_PATTERN_FLAGS: { [string]: boolean } =
    { ["-e"] = true, ["-f"] = true, ["--regexp"] = true, ["--file"] = true }
---The rg flags whose value word is a regex or a glob
local RG_PATTERN_WORD_FLAGS: { [string]: boolean } = {
    ["-e"] = true,
    ["--regexp"] = true,
    ["-g"] = true,
    ["--glob"] = true,
    ["--iglob"] = true,
}
local JJ_TEMPLATE = 'commit_id ++ " " ++ change_id ++ " " ++ if(conflict, "conflict", "clean")'
local JJ_EMPTY_TEMPLATE = 'if(empty, "empty", "full") ++ " " ++ parents.map(|parent| parent.change_id()'
    .. ' ++ if(parent.immutable(), ":immutable", "")).join(" ")'
local SHOWN_LINES = 12
local NO_RUN = "-"
local RUN_LINE = "^run (%x+)$"
local REASON_INDENT = "  "
local REASON_MAX_BYTES = 120
local COMMENT_BUDGET_BYTES = 4800
local NEWLINE_BYTE = 10
local FNV_OFFSET = 2166136261
local FNV_MODULUS = 4294967296
local FNV_HIGH = 16777216
local FNV_LOW = 403
local DRAIN_REFUSAL = "is draining"
local DRAIN_NOTHING_NEW = "nothing new starts"
local DRAIN_OFF = { "`ci fleet drain off", "`ci hub drain off" }
local ERROR_PREFIX = "^error: "
local TIMEOUT_EXIT = 124
local NEGATED_PASS_EXIT = 1
local DRAINING_EXIT = 12
local DRAIN_CAP = "The drain did not lift within"
local NOT_EXECUTABLE_EXIT = 126
local NOT_FOUND_EXIT = 127
local REMOTE_FLAG = "--remote"
local CI_COMMAND = "ci"
local DEV_COMMAND = "dev"
local DETACH_FLAG = "--detach"
local DOUBLE_DASH = "--"
local STATE_SECONDS = 20
local STANDARD_TEST = "test"
local STANDARD_JOBS: { [string]: boolean } = { lint = true, [STANDARD_TEST] = true }
---The checks row that runs the lint
M.LINT_ROW = "dev --remote lint"
local STANDARD_ROWS: { [string]: boolean } = { [M.LINT_ROW] = true, ["dev --remote test"] = true }
local LOGS_SECONDS = 60
local TREE_SHOWN = 12
local PASSED_STATE = "passed"
---The ci job states of a job that ended without passing
local ENDED_STATES: { [string]: boolean } = { failed = true, interrupted = true }

---How a checks row ended.
export type Result = "pass" | "fail" | "timeout" | "error" | "not-run"
M.Result = {
    PASS = "pass",
    FAIL = "fail",
    TIMEOUT = "timeout",
    ERROR = "error",
    NOT_RUN = "not-run",
}

---What a run was meant to show, as the record names it.
export type Mode = "run" | "expect-fail" | "partial"
M.Mode = { RUN = "run", EXPECT_FAIL = "expect-fail", PARTIAL = "partial" }

---Why a row cannot be recorded from a later ci run.
export type Refusal = "no-row" | "negated" | "not-job" | "no-record" | "other-rows" | "not-timeout"
M.Refusal = {
    NO_ROW = "no-row",
    NEGATED = "negated",
    NOT_JOB = "not-job",
    OTHER_ROWS = "other-rows",
    NOT_TIMEOUT = "not-timeout",
}

export type State = {
    ---the full commit id the result belongs to
    commit: string,
    ---the change id in a jj project, `-` in a git one
    change: string,
    ---the trunk proof an expect-fail run relied on, which `record` writes
    proof: string?,
    ---true when `land.resolved` read the change from the card's records, so git records match too
    resolved: boolean?,
}

export type Row = {
    ---the row's command as the card holds it
    run: string,
    ---the ci run id the row printed, `-` when it printed none
    run_id: string,
    ---one of `Result`, where a timeout also covers a row killed from outside, an error is a row
    ---that never started under `--expect-fail` and not-run is a row for a macOS-only test that was
    ---never started
    result: string,
    ---the exit status
    code: number,
    ---the last lines the run printed
    tail: string,
    ---the paths on the `FAIL PATH` lines the run printed, which the test runner prints
    failed: { string }?,
    ---the `not ok - NAME` names printed under each failing file, or the file's path when it
    ---printed none
    cases: { string }?,
    ---the last line a failed row printed when it printed no run id
    reason: string?,
    ---ci's refusal line when the hub refused the run, which no row records
    refused: string?,
    ---the suites narrowing added to a test row, which `record` writes as `ran=`
    ran: { string }?,
    ---the git tree id ci reported for the row's run, which `record` writes as `tree=`
    tree: string?,
    ---the run whose passed result the row's job took, which `record` writes as `reused=`
    reused: string?,
    ---whether `hold_trees` already read the row's run
    held: boolean?,
    ---whether an earlier record at this commit kept the row, so this check never ran it
    skipped: boolean?,
    ---whether a folded row's words named no line of the test log, so the row still needs its own
    ---run
    unread: boolean?,
    ---whether the test log already judged the row
    judged: boolean?,
}

---The test from `runs_own` that says whether a command starts a ci run of its own.
export type Own = (name: string) -> boolean

---Split a row into its words, as a POSIX shell reads single quotes.
---
---Outside quotes a word ends at whitespace. A single-quoted part is taken verbatim and joins the
---text beside it into one word, so `a'b c'd` is the one word `ab cd` and `''` is an empty word.
---@param row the row without its leading `! `
---@return words the row's words with the quotes removed
---@return bare the text of each word that sat outside single quotes
---@return closed false when the row ends inside a single quote
local function split_words(row: string): ({ string }, { string }, boolean)
    local words: { string } = {}
    local bare: { string } = {}
    local text: string? = nil
    local plain = ""
    local i = 1
    while i <= #row do
        local char = row:sub(i, i)
        if char:match("%s") then
            if text then
                words[#words + 1] = text
                bare[#bare + 1] = plain
                text, plain = nil, ""
            end
        elseif char == "'" then
            local close = row:find("'", i + 1, true)
            text = (text or "") .. row:sub(i + 1, (close or #row + 1) - 1)
            if not close then
                words[#words + 1] = text
                bare[#bare + 1] = plain
                return words, bare, false
            end
            i = close
        else
            text = (text or "") .. char
            plain ..= char
        end
        i += 1
    end
    if text then
        words[#words + 1] = text
        bare[#bare + 1] = plain
    end
    return words, bare, true
end

---Split a row into its words, as `argv` runs them.
---@param row the row without its leading `! `
---@return words the row's words with the quotes removed
function M.words(row: string): { string }
    return (split_words(row))
end

---Print a row or a word as written inside double quotes, with a line break kept on one line.
---@param text the row or word
---@return shown the text in double quotes
local function shown(text: string): string
    return '"' .. text:gsub("\n", "\\n") .. '"'
end

---Find the command of a dev row after dev's flags.
---@param words the row's words, dev first
---@return command_at the index of the command, nil when a double dash or the row's end comes first
---@return remote true when `--remote` came before the command
local function find_command(words: { string }): (number?, boolean)
    local remote = false
    local i = 2
    while words[i] and words[i] ~= DOUBLE_DASH do
        local word = words[i]
        if word == REMOTE_FLAG then
            remote = true
        elseif registry.VALUE_FLAGS[word] then
            i = i + 1
        elseif word:sub(1, 1) ~= "-" then
            return i, remote
        end
        i = i + 1
    end
    return nil, remote
end

---Find the command of a dev row after dev's flags.
M.find_command = find_command

---Say why a `dev --remote test` or `dev --remote lint` row passes a word before the double dash.
---@param row the row without its leading `! `
---@return message why the row is refused, nil when it is allowed
local function bare_name(row: string): string?
    local words = split_words(row)
    if words[1] ~= DEV_COMMAND then
        return nil
    end
    local command_at, remote = find_command(words)
    local name = command_at and words[command_at]
    if not command_at or not (name == "test" or name == "lint") then
        return nil
    end
    local extra: string?
    local k = command_at + 1
    while k <= #words and words[k] ~= "--" do
        local word = words[k]
        if word == "--remote" then
            remote = true
        elseif registry.VALUE_FLAGS[word] then
            k = k + 1
        elseif not registry.is_bare(word) then
            extra = extra or word
        end
        k = k + 1
    end
    if not remote then
        return nil
    end
    if not extra then
        return nil
    end
    return string.format(
        "The row %s gives %s before the double dash. Write `dev --remote %s -- %s` instead.",
        shown(row),
        shown(extra),
        name,
        extra
    )
end

---Walk an rg row's words and tell its pattern words from its paths.
---@param words the row's words, rg first
---@return paths the positional words that follow the pattern
---@return patterns the indices of the words rg reads as a regex or a glob
local function rg_words(words: { string }): ({ string }, { [number]: boolean })
    local paths: { string } = {}
    local patterns: { [number]: boolean } = {}
    local patterned, positional = false, false
    local i = 2
    while i <= #words do
        local word = words[i]
        if word == "--" and not positional then
            positional = true
        elseif not positional and RG_VALUE_FLAGS[word] then
            patterned = patterned or RG_PATTERN_FLAGS[word] == true
            if RG_PATTERN_WORD_FLAGS[word] then
                patterns[i + 1] = true
            end
            i += 1
        elseif positional or word:sub(1, 1) ~= "-" then
            if patterned then
                paths[#paths + 1] = word
            else
                patterned = true
                patterns[i] = true
            end
        end
        i += 1
    end
    return paths, patterns
end

---Find the first character in a row that only a shell reads.
---
---Only the text outside single quotes counts, and a line break counts anywhere. An rg row lets its
---pattern words and glob values hold the regex and glob characters, which rg reads itself, apart
---from a lone unquoted `|`.
---@param row the row without its leading `! `
---@return char the character, nil when the row holds none
local function shell_char(row: string): string?
    if row:find("\n", 1, true) then
        return "\n"
    end
    local words, bare = split_words(row)
    local patterns: { [number]: boolean } = {}
    if words[1] == RG_COMMAND then
        local _, found = rg_words(words)
        patterns = found
    end
    for i, word in ipairs(words) do
        local text = bare[i]
        local bad = if patterns[i]
            then (if word == "|" and text == "|" then text else text:match(PATTERN_SHELL_CHARS))
            else text:match(SHELL_CHARS)
        if bad then
            return bad
        end
    end
    return nil
end

---Say why a checks row is not a plain command.
---
---A row is a command and never shell text, so a character the shell would act on is refused, and
---so is a first word that is a dotted run such as `dev.--remote.lint`, which is a row written with
---dots for spaces. A single-quoted part of a word is taken as written, so it may hold any
---character but a line break, and a row that ends inside a single quote is refused. An rg row may
---hold regex and glob characters in its pattern and glob words, which reach rg as one word. A
---`dev --remote test` or `dev --remote lint` row with a word before the double dash is refused,
---so a test name must come after the dash. A leading `! ` marks a negated row and is allowed.
---@param row the row as the card holds it
---@return message why the row is refused, nil when it is a plain command
function M.refusal(row: string): string?
    row = row:match(NEGATED) or row
    local bad = shell_char(row)
    if bad then
        if bad == "\n" then
            return string.format(
                "The row %s holds a line break, which only a shell reads. "
                    .. "A row runs as a plain command.",
                shown(row)
            )
        end
        local hint = if bad == "*" or bad == "?" then GLOB_HINT else ""
        return string.format(
            "The row %s holds %s, which only a shell reads. A row runs as a plain command. "
                .. "A single-quoted word passes the character to the command as written.%s",
            shown(row),
            shown(bad),
            hint
        )
    end
    local words, _, closed = split_words(row)
    if not closed then
        return string.format(
            "The row %s ends inside a single quote. Close the quote with another `'`.",
            shown(row)
        )
    end
    local first = words[1]
    if first and not first:find("/", 1, true) and first:find("%.[^.]+%.") then
        return string.format(
            "The row %s starts with the dotted run %s. Write spaces between the words.",
            shown(row),
            shown(first)
        )
    end
    return bare_name(row)
end

---List the paths a `dev test` row gives after its double dash, the words with a slash.
---@param words the row's words, dev first
---@return paths the slashed words after the double dash, empty on a non-test row
local function test_paths(words: { string }): { string }
    local paths: { string } = {}
    if words[1] ~= DEV_COMMAND then
        return paths
    end
    local command_at = find_command(words)
    if not command_at or words[command_at] ~= STANDARD_TEST then
        return paths
    end
    local dashed = false
    for k = command_at + 1, #words do
        if dashed then
            if words[k]:find("/", 1, true) then
                paths[#paths + 1] = words[k]
            end
        elseif words[k] == DOUBLE_DASH then
            dashed = true
        end
    end
    return paths
end

---Say whether a program named `name` sits in a PATH directory, which a shell builtin does not.
---@param name the first word of a row
---@return found true when a PATH directory holds an executable of that name
local function on_path(name: string): boolean
    for dir in (os.getenv("PATH") or ""):gmatch("[^:]+") do
        if fs.is_exec(fs.join(dir, name)) then
            return true
        end
    end
    return false
end

---Say why a checks row can never run in the workspace at `root`.
---A `dev test` word with no slash is a test name and is not checked.
---@param row the row as the card holds it
---@param root the workspace the row runs in
---@return message why the row cannot run, nil when it can
function M.unrunnable(row: string, root: string): string?
    row = row:match(NEGATED) or row
    local words = split_words(row)
    local first = words[1]
    if not first then
        return nil
    end
    if not first:find("/", 1, true) and not on_path(first) then
        return string.format("The row %s runs %s, which is not on PATH.", shown(row), shown(first))
    end
    for _, path in ipairs(test_paths(words)) do
        local bare = path:gsub("^%./", ""):gsub("/+$", "")
        if not fs.exists(fs.join(root, bare)) then
            return string.format(
                "The row %s gives dev test the path %s, which names no suite in the workspace.",
                shown(row),
                shown(path)
            )
        end
    end
    if first ~= RG_COMMAND then
        return nil
    end
    local paths = rg_words(words)
    for _, path in ipairs(paths) do
        local full = path:sub(1, 1) == "/" and path or fs.join(root, path)
        if not fs.exists(full) then
            local hint = if path:find("[{%[]") then GLOB_HINT else ""
            return string.format(
                "The row %s gives rg the word %s, which is not a path in the workspace. "
                    .. "Wrap a pattern that holds a space in single quotes.%s",
                shown(row),
                shown(path),
                hint
            )
        end
    end
    return nil
end

---Split a checks row into the words of one command.
---
---A leading `! ` marks a negated row and is dropped. A single-quoted part of a word is taken as
---written and its quotes are removed.
---@param row the row as the card holds it
---@return argv the command and its arguments
---@return message why the row is not a plain command, from `refusal`
function M.argv(row: string): ({ string }?, string?)
    row = row:match(NEGATED) or row
    local message = M.refusal(row)
    if message then
        return nil, message
    end
    local argv = split_words(row)
    if #argv == 0 then
        return nil, "A checks row is blank."
    end
    return argv, nil
end

local function jj_state(root: string): (State?, string?)
    local base = vcs.base(root, vcs.JJ, { quiet = true })
    local out, code = os.capture(
        vcs.with(base, "log", "-r", "@", "--no-graph", "-T", JJ_TEMPLATE),
        { stderr = "null" }
    )
    local commit, change, conflict = out:match("^(%x+) (%a+) (%a+)\n?$")
    if code ~= 0 or not commit or not change then
        return nil, "The `jj` command could not name the working-copy commit of " .. root .. "."
    end
    if conflict == "conflict" then
        return nil,
            "The working-copy commit has conflicts. Its checks mean nothing. Resolve them, then run `dev board check` again."
    end
    return { commit = commit, change = change }, nil
end

local function git_state(root: string): (State?, string?)
    local base = vcs.base(root, vcs.GIT)
    local status, code = os.capture(vcs.with(base, "status", "--porcelain"), { stderr = "null" })
    if code ~= 0 then
        return nil, "The `git` command could not read the status of " .. root .. "."
    end
    local dirty = 0
    for _ in status:gmatch("[^\n]+") do
        dirty = dirty + 1
    end
    if dirty > 0 then
        return nil,
            string.format(
                "The working copy is dirty (%d changed paths). "
                    .. "Commit first, then check that commit.",
                dirty
            )
    end
    local head
    head, code = os.capture(vcs.with(base, "rev-parse", "HEAD"), { stderr = "null" })
    head = head:match("^(%x+)\n?$")
    if code ~= 0 or not head then
        return nil, "The `git` command has no commit at HEAD in " .. root .. "."
    end
    return { commit = head, change = review.NO_CHANGE }, nil
end

---Name the commit a result would belong to.
---
---Refuses a jj working copy that has conflicts and a git tree that is dirty.
---@param root the project root
---@return the commit and change, nil when no commit holds the working copy
---@return message a `vcs.Reason`, or why no commit holds the working copy
function M.state(root: string): (State?, string?)
    local backend, message = vcs.require(root)
    if not backend then
        return nil, message
    end
    if backend == vcs.JJ then
        return jj_state(root)
    end
    return git_state(root)
end

---Refuse a jj working-copy commit that holds no change.
---
---A result recorded on an empty commit cannot land. `land` refuses that commit.
---@param root the project root
---@param short the card's short id, named in the label command
---@return message why the check cannot run there, nil when it can
function M.empty_refusal(root: string, short: string): string?
    local backend = vcs.require(root)
    if backend ~= vcs.JJ then
        return nil
    end
    local out, code = os.capture(
        vcs.with(
            vcs.base(root, vcs.JJ, { quiet = true }),
            "log",
            "-r",
            "@",
            "--no-graph",
            "-T",
            JJ_EMPTY_TEMPLATE
        ),
        { stderr = "null" }
    )
    local kind, parent, immutable = out:match("^(%a+) ?(%a*)(:?%a*)\n?$")
    if code ~= 0 or kind ~= "empty" then
        return nil
    end
    local message = "The working-copy commit is empty, so a result recorded on it cannot land."
    if immutable ~= "" then
        message ..= ` Its parent is immutable, so a card with nothing to land carries the {core.NO_CHANGE} label: run \`dev board label {short} {core.NO_CHANGE}\`, and check records on the empty commit after that.`
    elseif parent and parent ~= "" then
        message = message .. " Run `jj edit " .. parent .. "` and check that change."
    end
    return message
end

local function last_line(output: string): string?
    local last
    for line in output:gmatch("[^\n]+") do
        if line:match("%S") then
            last = line
        end
    end
    return last and last:match("^%s*(.-)%s*$")
end

local function names_drain_off(line: string): boolean
    for _, name in ipairs(DRAIN_OFF) do
        if line:find(name, 1, true) then
            return true
        end
    end
    return false
end

local function drain_refusal(output: string): string?
    for line in output:gmatch("[^\n]+") do
        if
            line:find(DRAIN_REFUSAL, 1, true)
            and line:find(DRAIN_NOTHING_NEW, 1, true)
            and names_drain_off(line)
        then
            return (line:gsub("^%s+", ""):gsub(ERROR_PREFIX, ""))
        end
    end
    return nil
end

local function drain_cap_refusal(output: string): string?
    for line in output:gmatch("[^\n]+") do
        if line:find(DRAIN_CAP, 1, true) then
            return (line:gsub("^%s+", ""):gsub(ERROR_PREFIX, ""))
        end
    end
    return last_line(output)
end

local function hub_refusal(output: string, code: number): string?
    local refused = drain_refusal(output)
    if not refused and code == DRAINING_EXIT then
        refused = drain_cap_refusal(output)
    end
    return refused
end

local function tail_of(output: string): string
    local lines: { string } = {}
    for line in output:gmatch("[^\n]+") do
        lines[#lines + 1] = line
    end
    local first = math.max(1, #lines - SHOWN_LINES + 1)
    return table.concat(lines, "\n", first)
end

local function failed_files(output: string): { string }
    local seen: { [string]: boolean } = {}
    local files: { string } = {}
    for path in output:gmatch("%f[%w]FAIL ([%w_./%-]+%.%w+)") do
        if not seen[path] then
            seen[path] = true
            files[#files + 1] = path
        end
    end
    return files
end

local function failed_cases(output: string, files: { string }): { string }
    local under: { [string]: { string } } = {}
    local header: string? = nil
    for line in output:gmatch("[^\n]+") do
        local path = line:match("^> (.+)$")
        local name = line:match("^not ok %- (.+)$")
        if path then
            header = path
        elseif name and header then
            under[header] = under[header] or {}
            table.insert(under[header], name)
        end
    end
    local seen: { [string]: boolean } = {}
    local cases: { string } = {}
    for _, path in ipairs(files) do
        for _, key in ipairs(under[path] or { path }) do
            if not seen[key] then
                seen[key] = true
                cases[#cases + 1] = key
            end
        end
    end
    return cases
end

---Log words that mark a passed result
local PASSED_WORDS: { [string]: boolean } = { PASS = true, SKIP = true }
---Log words that mark a failed result
local FAILED_WORDS: { [string]: boolean } = { FAIL = true, TIMEOUT = true }
---The prefix of a log word that marks a result killed by a signal
local SIGNAL_PREFIX = "SIG"
---The first word of a TAP line that marks a passed result
local TAP_OK = "ok"
---The shape of a libtest result line, captured as its test name and verdict
local LIBTEST_LINE = "^%s*test%s+(.-)%s+%.%.%.%s+(%S+)%s*$"
---The verdicts a libtest result line ends with, mapped to whether they pass
local LIBTEST_VERDICTS: { [string]: boolean } = { ok = true, ignored = true, FAILED = false }

---Say whether a log word is a word the row names.
---@param line_word a word of a result line
---@param word a word of the row
---@return named true when it equals the word, sits under it as a directory, holds it as whole `::` segments or is a file whose stem it is
local function word_names(line_word: string, word: string): boolean
    local file_stem = line_word:match("([^/]+)%.[^./]+$")
    return line_word == word
        or line_word:sub(1, #word + 1) == word .. "/"
        or ("::" .. line_word .. "::"):find("::" .. word .. "::", 1, true) ~= nil
        or file_stem == word
end

---The shape of a nextest result line, captured as its last word, the test name
local NEXTEST_LINE = "^%s*%u+%s+%[[^%]]*%]%s+.-(%S+)%s*$"

---One result line of a test log.
export type ResultLine = {
    ---whether the line passed
    passed: boolean,
    ---the line as the log holds it
    line: string,
    ---the text whose words name the test
    names: string,
    ---the Rust test name of a libtest or nextest line
    test: string?,
}

---Say whether a result line names a word.
---@param line a result line
---@param word a word of the row
---@return named true when one of the line's words names it
local function line_names(line: string, word: string): boolean
    for line_word in line:gmatch("%S+") do
        if word_names(line_word, word) then
            return true
        end
    end
    return false
end

---Keep only the lines of a test log that carry a test result.
---@param log the test job's log
---@return results each result line with whether it passed, the text that names its test and its Rust test name
local function result_lines(log: string): { ResultLine }
    local results: { ResultLine } = {}
    for line in log:gmatch("[^\n]+") do
        local first = line:match("^%s*(%S+)") or ""
        local name, verdict = line:match(LIBTEST_LINE)
        local libtest = LIBTEST_VERDICTS[verdict]
        local passed = PASSED_WORDS[first] == true or first == TAP_OK or libtest == true
        if
            passed
            or libtest ~= nil
            or FAILED_WORDS[first]
            or line:match("^%s*not%s+ok%s")
            or (first and first:sub(1, #SIGNAL_PREFIX) == SIGNAL_PREFIX)
        then
            results[#results + 1] = {
                passed = passed,
                line = line,
                names = name or line,
                test = name or line:match(NEXTEST_LINE),
            }
        end
    end
    return results
end

---Read what a test log says of the tests a row names.
---@param log the test job's log
---@param words the test names, suite files or directories the row names
---@param expect_fail whether the run is meant to show failure, so every word needs a failed line
---@return result one of `Result`
---@return reason what the log lacked or the first line that failed
---@return unread true when no result line names a word and none failed
function M.named_result(
    log: string,
    words: { string },
    expect_fail: boolean?
): (string, string?, boolean?)
    -- Keep only the lines that carry a test result
    local results = result_lines(log)

    -- Find every result line that names each word
    local absent: string? = nil
    local failure: string? = nil
    local unproven: string? = nil
    local widened: { string } = {}
    for _, word in ipairs(words) do
        local found = false
        local word_failed = false
        local by_name = false
        local tests: { string } = {}
        local seen: { [string]: boolean } = {}
        for _, entry in ipairs(results) do
            local whole = line_names(entry.names, word)
            local part = not whole and entry.test ~= nil and entry.test:find(word, 1, true) ~= nil
            if whole or part then
                found = true
                by_name = by_name or part
                if entry.test and not seen[entry.test] then
                    seen[entry.test] = true
                    tests[#tests + 1] = entry.test
                end
                if not entry.passed then
                    word_failed = true
                    if not failure then
                        failure = entry.line:match("^%s*(.-)%s*$")
                    end
                end
            end
        end
        if by_name and not word_failed then
            widened[#widened + 1] = `{word} matched {#tests} tests: {table.concat(tests, ", ")}`
        end
        if not found and not absent then
            absent = word
        elseif found and not word_failed and not unproven then
            unproven = word
        end
    end

    -- Report a failed line before a word the log never names, except under expect-fail
    if absent and (expect_fail or not failure) then
        return M.Result.ERROR, "no result line names " .. absent, true
    end
    if expect_fail and unproven then
        return M.Result.PASS, "no failed result line names " .. unproven, nil
    end
    if failure then
        return M.Result.FAIL, failure, nil
    end
    if #widened > 0 then
        return M.Result.PASS, table.concat(widened, "; "), nil
    end
    return M.Result.PASS, nil, nil
end

export type RunOpts = {
    ---the project root the row runs in
    root: string,
    ---the row
    run: string,
    ---the row's words from `argv`, without a leading `! `
    argv: { string },
    ---how long the row may run
    seconds: number,
    ---variables set for the row
    env: { [string]: string | number }?,
    ---called with the row's ci run id once its line is complete
    on_run_id: ((run_id: string) -> ())?,
    ---whether the run is meant to show the row failing
    expect_fail: boolean?,
    ---called before each `ci ps --watch` window of the queue wait, with the seconds it may take
    on_wait: ((seconds: number) -> ())?,
}

---Say whether a row is sent to ci.
---@param argv the row's words
---@return remote true for a `ci` row and a `dev` row that holds `--remote` before the double dash
local function is_remote(argv: { string }): boolean
    if argv[1] == CI_COMMAND then
        return true
    end
    if argv[1] ~= DEV_COMMAND then
        return false
    end
    for i = 2, #argv do
        if argv[i] == DOUBLE_DASH then
            return false
        end
        if argv[i] == REMOTE_FLAG then
            return true
        end
    end
    return false
end

---Say whether a row's command never started.
---
---A shell exits 126 for a file it cannot run and 127 for a command it cannot find. A ci row prints
---`run <id>` once its run starts, so a row that exits non-zero without that line never started.
---@param argv the row's words
---@param code the exit status
---@param run_id the run id the row printed
---@return never true when the command never started
function M.never_started(argv: { string }, code: number, run_id: string?): boolean
    if run_id or code == 0 or code == TIMEOUT_EXIT then
        return false
    end
    if code == NOT_EXECUTABLE_EXIT or code == NOT_FOUND_EXIT then
        return true
    end
    return is_remote(argv)
end

---Read the state of a ci run.
---@param run_id the ci run id
---@return status the state ci reports, nil when ci cannot say
local function run_status(run_id: string): string?
    local out, code = os.capture_timed({ CI_COMMAND, "ps", run_id, "--json" }, STATE_SECONDS)
    local status = shape.field(code == 0 and json.decode(out) or nil, "status")
    return type(status) == "string" and status or nil
end

---Say what state the ci run of a row that hit its limit was in.
---@param run_id the ci run id the row printed
---@return reason one sentence for the record, short enough to keep
local function timeout_reason(run_id: string): string
    local status = run_status(run_id)
    if not status then
        return "The ci run state could not be read at the limit."
    end
    return "The ci run was " .. status .. " at the limit and may still finish."
end

---Read the document `ci ps RUN --json` prints.
---@param run_id the ci run id
---@return doc the document, nil when ci cannot say
local function run_document(run_id: string): unknown
    local out, code = os.capture_timed({ CI_COMMAND, "ps", run_id, "--json" }, STATE_SECONDS)
    local doc = code == 0 and json.decode(out) or nil
    if type(doc) == "table" then
        return doc
    end
    return nil
end

---Read how long the jobs of a run have run, from the start of the one that ran longest.
---@param doc the run's `ci ps --json` document
---@return seconds the longest run time, 0 while no job started, nil when the run lists no jobs
local function longest_job_run(doc: unknown): number?
    local jobs = shape.items(shape.field(doc, "jobs"))
    if #jobs == 0 then
        return nil
    end
    local longest = 0
    for _, item in ipairs(jobs) do
        if type(shape.field(item, "started_at")) == "number" then
            local elapsed = shape.field(item, "elapsed_secs")
            longest = math.max(longest, type(elapsed) == "number" and elapsed or 0)
        end
    end
    return longest
end

---Say why a run made no progress in the queue limit, from the jobs that never started.
---@param doc the run's `ci ps --json` document
---@param run_id the ci run id
---@return reason names the jobs with no start time, or says that no job progressed
local function stalled_reason(doc: unknown, run_id: string): string
    local names: { string } = {}
    for _, item in ipairs(shape.items(shape.field(doc, "jobs"))) do
        if type(item) == "table" and type(shape.field(item, "started_at")) ~= "number" then
            table.insert(names, tostring(shape.field(item, "name")))
        end
    end
    if #names == 0 then
        return string.format(
            "No job of ci run %s progressed in the queue limit of %d seconds.",
            run_id,
            M.QUEUE_SECONDS
        )
    end
    return string.format(
        "%s %s of ci run %s never started in the queue limit of %d seconds.",
        #names == 1 and "Job" or "Jobs",
        table.concat(names, ", "),
        run_id,
        M.QUEUE_SECONDS
    )
end

type Waited = {
    ---what the wait printed
    output: string,
    ---0 for a run that passed, 1 for any other end
    code: number,
}

---Keep waiting on a run that hit the row limit while its jobs had run for less than the limit.
---
---The limit counts a job's run time, so the time a job sat in the ci queue is not spent. The wait
---ends when the run ends, when its jobs have run for the limit, or after `QUEUE_SECONDS` in
---which no job advanced.
---@param root the project root
---@param run_id the ci run id the row printed
---@param seconds the row's limit on a job's run time
---@param on_wait called before each watch window with the seconds it may take, nil for none
---@return ended the output and exit 0 or 1 of a run that ended, nil when the row is a timeout
---@return reason why the row is a timeout, set when no job advanced in `QUEUE_SECONDS`
local function wait_out_queue(
    root: string,
    run_id: string,
    seconds: number,
    on_wait: ((seconds: number) -> ())?
): (Waited?, string?)
    local text, queued, settled, last = "", 0, false, 0
    while true do
        local doc = run_document(run_id)
        local ran = doc and longest_job_run(doc)
        if not doc or not ran then
            return nil, nil
        end
        local state = shape.field(doc, "status")
        if state == PASSED_STATE then
            return { output = text, code = 0 }, nil
        elseif type(state) == "string" and ENDED_STATES[state] then
            return { output = text, code = 1 }, nil
        elseif settled or ran >= seconds then
            return nil, nil
        end
        local left = seconds - ran
        if ran <= last then
            queued = queued + left
            if queued > M.QUEUE_SECONDS then
                return nil, stalled_reason(doc, run_id)
            end
        end
        if on_wait then
            on_wait(left)
        end
        local out, code = os.capture_timed(
            { CI_COMMAND, "-C", root, "ps", run_id, "--watch" },
            left,
            { merge = true }
        )
        text = text .. out
        settled = code ~= TIMEOUT_EXIT
        last = ran
    end
end

---Make the `on_text` callback that hands each different `run <id>` line to `on_run_id`.
---@param on_run_id called once for each different id, nil to watch nothing
---@return watch the callback, nil when nothing is watched
local function run_id_watcher(on_run_id: ((run_id: string) -> ())?): ((text: string) -> ())?
    if not on_run_id then
        return nil
    end
    local pending = ""
    local announced: { [string]: boolean } = {}
    return function(text: string)
        pending = pending .. text
        while true do
            local line, rest = pending:match("^([^\n]*)\n(.*)$")
            if not line or not rest then
                return
            end
            pending = rest
            local id = line:match(RUN_LINE)
            if id and not announced[id] then
                announced[id] = true
                on_run_id(id)
            end
        end
    end
end

---Run one checks row to its end or its time limit.
---@param opts the row and where it runs
---@return how it ended
function M.run(opts: RunOpts): Row
    local output, code = os.capture_timed(opts.argv, opts.seconds, {
        cwd = opts.root,
        merge = true,
        env = opts.env,
        unset = token_unset(),
        on_text = run_id_watcher(opts.on_run_id),
    })
    local negated = opts.run:match(NEGATED) ~= nil
    local ids = M.run_ids(output)
    local clash = #ids > 1
    local queue_reason: string?
    local started = code == TIMEOUT_EXIT and not negated and not clash and ids[1]
    if started then
        local ended: Waited?
        ended, queue_reason = wait_out_queue(opts.root, started, opts.seconds, opts.on_wait)
        if ended then
            output, code = output .. ended.output, ended.code
        end
    end
    local passed = code == 0
    local note: string?
    if negated then
        passed = code == NEGATED_PASS_EXIT
        if code == 0 then
            note = "A match was found."
        elseif code ~= NEGATED_PASS_EXIT and code ~= TIMEOUT_EXIT then
            note = string.format("The command failed with exit %d, which is an error.", code)
        end
    end
    local run_id = not clash and M.run_id(output) or nil
    local reason: string?
    local refused: string?
    if not run_id and code ~= 0 and not clash then
        refused = hub_refusal(output, code)
    end
    local result = passed and not refused and M.Result.PASS or M.Result.FAIL
    if code == TIMEOUT_EXIT then
        result = M.Result.TIMEOUT
    end
    if result == M.Result.FAIL and not run_id and not negated then
        reason = last_line(output)
    end
    if result == M.Result.TIMEOUT and run_id then
        if queue_reason then
            reason = queue_reason
        else
            reason = timeout_reason(run_id)
        end
        if not note then
            note = reason
        end
    end
    if result == M.Result.PASS and run_id and not negated then
        local status = run_status(run_id)
        if status ~= PASSED_STATE then
            result = M.Result.ERROR
            note = status and string.format("The ci run %s was %s, not passed.", run_id, status)
                or string.format("The state of ci run %s could not be read.", run_id)
        end
    end
    if opts.argv[1] == RG_COMMAND and code == RG_USAGE_EXIT then
        result = M.Result.ERROR
        note = "The row is an error, not a fail: rg exited 2, so it could not search."
        if not reason then
            reason = last_line(output)
        end
    end
    if opts.expect_fail and not refused and M.never_started(opts.argv, code, run_id) then
        result = M.Result.ERROR
        note = string.format("The row never started (exit %d). Its failure proves nothing.", code)
        if not reason then
            reason = last_line(output)
        end
    end
    if clash then
        result = M.Result.ERROR
        local seen = table.concat(ids, ", ")
        reason = `The row printed {#ids} different ci runs ({seen}).`
            .. " A row must print one run line."
        note = reason
    end
    local files = failed_files(output)
    return {
        run = opts.run,
        run_id = run_id or NO_RUN,
        reason = reason,
        refused = refused,
        result = result,
        code = code,
        tail = note and (note .. "\n" .. tail_of(output)) or tail_of(output),
        failed = files,
        cases = failed_cases(output, files),
    }
end

---Find every different ci run id a row printed, in the order first seen.
---@param output the row's output, with standard error in it
---@return ids the ids from the `run <id>` lines, each once
function M.run_ids(output: string): { string }
    local ids: { string } = {}
    local seen: { [string]: boolean } = {}
    for line in output:gmatch("[^\n]+") do
        local id = line:match(RUN_LINE)
        if id and not seen[id] then
            seen[id] = true
            ids[#ids + 1] = id
        end
    end
    return ids
end

---Find the ci run id a row printed, from the `run <id>` line of `ci run --follow`.
---@param output the row's output, with standard error in it
---@return run_id the first id, nil when no line names one
function M.run_id(output: string): string?
    return M.run_ids(output)[1]
end

---Say whether a row is a plain `dev --remote JOB` row that can start on its own.
---@param row_text the row as the card holds it
---@param argv the row's words, without a leading `! `
---@param own from `runs_own`, nil to take every name as a job
---@return detachable true for a row that is not negated and runs one job
function M.detachable(row_text: string, argv: { string }, own: Own?): boolean
    return not row_text:match(NEGATED) and M.job_row(argv, own) ~= nil
end

export type StartOpts = {
    ---the project root the row starts in
    root: string,
    ---the row as the card holds it
    run: string,
    ---the row's words, a plain `dev --remote JOB` row
    argv: { string },
    ---how long the start may take
    seconds: number,
    ---variables set for the start
    env: { [string]: string | number }?,
}

---Start a ci row with `--detach` and read the id of its ci run, without waiting for the run.
---
---`dev --remote --detach` prints the bare run id, where a followed run prints a `run <id>` line. On
---a ci box dev runs the row itself and prints none, so an exit 0 with no id is a passed row.
---@param opts the row and where it starts
---@return run_id the ci run id, nil when the run did not start
---@return how the row ended, set when the run did not start
function M.start(opts: StartOpts): (string?, Row?)
    local argv: { string } = {}
    for i, word in ipairs(opts.argv) do
        argv[#argv + 1] = word
        if i == 2 and word == REMOTE_FLAG then
            argv[#argv + 1] = DETACH_FLAG
        end
    end
    local output, code = os.capture_timed(argv, opts.seconds, {
        cwd = opts.root,
        merge = true,
        env = opts.env,
        unset = token_unset(),
    })
    local run_id: string?
    for line in output:gmatch("[^\n]+") do
        local found = line:match(RUN_LINE) or line:match("^(%x+)$")
        if found then
            run_id = found
        end
    end
    if run_id and code == 0 then
        return run_id, nil
    end
    if code == 0 then
        return nil, { run = opts.run, run_id = NO_RUN, result = M.Result.PASS, code = 0, tail = "" }
    end
    return nil,
        {
            run = opts.run,
            run_id = run_id or NO_RUN,
            refused = not run_id and code ~= 0 and hub_refusal(output, code) or nil,
            reason = last_line(output),
            result = code == TIMEOUT_EXIT and M.Result.TIMEOUT or M.Result.FAIL,
            code = code,
            tail = tail_of(output),
        }
end

export type GroupRow = {
    ---the row's place in the card's checks, counted from 1
    index: number,
    ---the ci job the row runs, nil when the whole run judges it
    job: string?,
    ---the row as the card holds it
    run: string,
}

export type Plan = {
    ---the rows that share one ci run, in the card's order
    rows: { GroupRow },
    ---the words after the double dash of the one row that has any
    args: { string },
    ---true when the rows are fewer than the pipeline's jobs, so the run names each row's job
    filtered: boolean?,
}

---Make the test that says whether a command starts a ci run of its own.
---
---A command whose spec sets `runs_local`, `fetch` or `patch` runs here, so a `dev --remote NAME`
---row of it is judged as a plain command and not by a ci job called NAME. A command that shares
---its name with a job of the default pipeline stays a job row, as `dev --remote test` does for
---a `runs_local` test command.
---@param root the project root
---@param list_jobs the default pipeline's job names, called once and only for a flagged command
---@return own true for a command that starts its own ci run
function M.runs_own(root: string, list_jobs: () -> { string }?): Own
    local reg = registry.load(root, { warn = function() end })
    local jobs: { [string]: boolean }? = nil
    return function(name: string): boolean
        local row = reg:find({ name })
        local spec = row and row.script and reg:spec(row)
        if not spec or not (spec.runs_local == true or spec.fetch ~= nil or spec.patch ~= nil) then
            return false
        end
        local listed: { [string]: boolean } = jobs or {}
        if jobs == nil then
            for _, job in ipairs(list_jobs() or {}) do
                listed[job] = true
            end
            jobs = listed
        end
        return not listed[name]
    end
end

---Read the name and the words after the double dash of a `dev --remote NAME [-- WORDS]` row.
local function remote_shape(argv: { string }): (string?, { string }?)
    local name = argv[3]
    if
        argv[1] ~= DEV_COMMAND
        or argv[2] ~= REMOTE_FLAG
        or not name
        or not name:match("^[%w_][%w_%-]*$")
    then
        return nil, nil
    end
    local words: { string } = {}
    if argv[4] ~= nil then
        if argv[4] ~= DOUBLE_DASH then
            return nil, nil
        end
        for i = 5, #argv do
            words[#words + 1] = argv[i]
        end
    end
    return name, words
end

---Read the job and the words after the double dash of a `dev --remote JOB [-- WORDS]` row.
---@param argv the row's words
---@param own from `runs_own`, nil to take every name as a job
---@return job the job name, nil when the row is any other command or runs its own ci run
---@return words the words after the double dash
function M.job_row(argv: { string }, own: Own?): (string?, { string }?)
    local job, words = remote_shape(argv)
    if not job or (own and own(job)) then
        return nil, nil
    end
    return job, words
end

export type Baseline = {
    ---the rows the baseline runs, as the card holds them
    commands: { string },
    ---the rows' words, without a leading `! `
    argvs: { { string } },
    ---how many standard rows the baseline leaves out
    skipped: number,
}

---Choose the rows an `--expect-fail` baseline runs.
---
---The standard rows are the plain `dev --remote lint` and `dev --remote test` rows. Only a row the
---card adds can fail on unchanged code, so the baseline drops the standard rows. It keeps the
---standard test row when a new row is a test, which is a `dev --remote test` row with words after
---the double dash. A card whose rows are all standard keeps every row.
---@param commands the card's checks rows as it holds them
---@param argvs the rows' words, without a leading `! `
---@param own from `runs_own`, nil to take every name as a job
---@return the rows to run
function M.baseline(commands: { string }, argvs: { { string } }, own: Own?): Baseline
    local standard: { [number]: string } = {}
    local new_test = false
    for i, argv in ipairs(argvs) do
        local job, words = nil, nil
        if not commands[i]:match(NEGATED) then
            job, words = M.job_row(argv, own)
        end
        if job and words and STANDARD_JOBS[job] and #words == 0 then
            standard[i] = job
        elseif job == STANDARD_TEST then
            new_test = true
        end
    end
    local baseline = { commands = {}, argvs = {}, skipped = 0 }
    for i, argv in ipairs(argvs) do
        if standard[i] and not (standard[i] == STANDARD_TEST and new_test) then
            baseline.skipped = baseline.skipped + 1
        else
            baseline.commands[#baseline.commands + 1] = commands[i]
            baseline.argvs[#baseline.argvs + 1] = argv
        end
    end
    if #baseline.commands == 0 then
        return { commands = commands, argvs = argvs, skipped = 0 }
    end
    return baseline
end

---Choose the rows of a card that run as one ci run.
---
---The rows qualify when two or more are plain `dev --remote JOB` rows of different jobs, none
---passes words, and every job is a job the default pipeline holds. A ci run hands its words to
---every job as `CI_ARGS`, and a bare `dev` line in a job such as lint takes them, so a row with
---words runs as its own ci run. A ci run without `--job` starts every job of the pipeline, and
---one `--job` per row starts only the rows' jobs, so the plan marks itself filtered when the
---pipeline holds more.
---@param commands the card's checks rows as it holds them
---@param argvs the rows' words, without a leading `! `
---@param list_jobs the default pipeline's job names, called for a candidate only
---@param own from `runs_own`, nil to take every name as a job
---@return nil when every row runs on its own
function M.plan(
    commands: { string },
    argvs: { { string } },
    list_jobs: () -> { string }?,
    own: Own?
): Plan?
    local rows: { GroupRow } = {}
    local seen: { [string]: boolean } = {}
    for i, argv in ipairs(argvs) do
        local job, words = nil, nil
        if not commands[i]:match(NEGATED) then
            job, words = M.job_row(argv, own)
        end
        if job and words then
            if seen[job] or #words > 0 then
                return nil
            end
            seen[job] = true
            rows[#rows + 1] = { index = i, job = job, run = commands[i] }
        end
    end
    if #rows < 2 then
        return nil
    end
    local names = list_jobs()
    if not names then
        return nil
    end
    local held: { [string]: boolean } = {}
    for _, name in ipairs(names) do
        held[name] = true
    end
    for _, row in ipairs(rows) do
        if not row.job or not held[row.job] then
            return nil
        end
    end
    return { rows = rows, args = {}, filtered = #names > #rows }
end

export type Fold = {
    ---the place of the plain `dev --remote test` row whose run holds every guest
    host: number,
    ---the places of the named test rows that start no run of their own
    guests: { number },
    ---the host's words with the guests' words joined in
    argv: { string },
}

---Choose the named test rows that ride on the plain test row's ci run.
---
---The host is the one row that is exactly `dev --remote test`. A guest is a row of the form
---`dev --remote test -- WORDS` whose words are all names, files or directories, with none starting
---with a dash. A host that carries words, after narrowing, gains each guest word it lacks.
---@param commands the card's checks rows as it holds them
---@param argvs the rows' words after narrowing, without a leading `! `
---@param apart the places that run another way and never join
---@param own from `runs_own`, nil to take every name as a job
---@return nil with no host, more than one, or no guest
function M.fold(
    commands: { string },
    argvs: { { string } },
    apart: { [number]: boolean }?,
    own: Own?
): Fold?
    local host: number? = nil
    local guests: { number } = {}
    for i, argv in ipairs(argvs) do
        local row_text = commands[i]
        if not row_text:match(NEGATED) and not (apart and apart[i]) then
            local job, words = M.job_row(argv, own)
            if job == STANDARD_TEST and STANDARD_ROWS[row_text:match("^%s*(.-)%s*$") or ""] then
                if host then
                    return nil
                end
                host = i
            elseif job == STANDARD_TEST and words and #words > 0 then
                local named = true
                for _, word in ipairs(words) do
                    named = named and word:sub(1, 1) ~= "-"
                end
                if named then
                    guests[#guests + 1] = i
                end
            end
        end
    end
    if not host or #guests == 0 then
        return nil
    end
    local merged: { string } = { table.unpack(argvs[host]) }
    local _, held = M.job_row(merged)
    if held and #held > 0 then
        local have: { [string]: boolean } = {}
        for _, word in ipairs(held) do
            have[word] = true
        end
        for _, place in ipairs(guests) do
            local _, words = M.job_row(argvs[place])
            for _, word in ipairs(words or {}) do
                if not have[word] then
                    have[word] = true
                    merged[#merged + 1] = word
                end
            end
        end
    end
    return { host = host, guests = guests, argv = merged }
end

export type JobResult = {
    ---whether every job of that name passed
    passed: boolean,
    ---the exit code of the first job that failed, 0 when none did
    code: number,
    ---the state of the first job that failed, nil when none did
    state: string?,
    ---the run whose passed result a job of that name took, nil when it ran itself
    reused: string?,
}

---Read how each job of a ci run ended, and the state ci reports for the whole run.
---
---The jobs come back by job name, or nil when ci cannot say. The state is nil when ci names none.
---When the jobs are nil, a third value says why: ci's exit code with the last line of its standard
---error, output that is not JSON, or a document with no jobs list.
local function job_results(run_id: string): ({ [string]: JobResult }?, string?, string?)
    local errfile = fs.mktemp({ prefix = "ci-ps-stderr" })
    local out, code = os.capture_timed(
        { CI_COMMAND, "ps", run_id, "--json" },
        STATE_SECONDS,
        { stderr = errfile }
    )
    local err = ""
    if errfile then
        err = fs.read(errfile) or ""
        fs.remove(errfile)
    end
    if code ~= 0 then
        local line = last_line(err)
        if not line then
            return nil, nil, `The ci ps call exited {code} and printed nothing on standard error.`
        end
        return nil,
            nil,
            `The ci ps call exited {code}: {line}{if line:sub(-1) == "." then "" else "."}`
    end
    local doc = json.decode(out)
    if doc == nil then
        return nil, nil, "The ci ps call printed output that is not JSON."
    end
    local listed = shape.field(doc, "jobs")
    if type(listed) ~= "table" then
        return nil, nil, "The ci ps call printed a document with no jobs list."
    end
    local results: { [string]: JobResult } = {}
    for _, entry in ipairs(shape.items(listed)) do
        local name = shape.field(entry, "name")
        if type(name) == "string" then
            local state = shape.field(entry, "state")
            local seen: JobResult = results[name] or { passed = true, code = 0 }
            local failed = state ~= PASSED_STATE
            local reused_from = shape.field(entry, "reused_from")
            if type(reused_from) == "string" then
                seen.reused = reused_from
            end
            seen.passed = seen.passed and not failed
            if failed and not seen.state then
                seen.state = tostring(state)
            end
            if failed and seen.code == 0 then
                local exit_code = shape.field(entry, "exit_code")
                seen.code = type(exit_code) == "number" and exit_code ~= 0 and exit_code or 1
            end
            results[name] = seen
        end
    end
    local status = shape.field(doc, "status")
    return results, if type(status) == "string" then status else nil, nil
end

---Name the jobs of a run that failed and that no row claims, sorted.
local function unclaimed_failures(
    results: { [string]: JobResult },
    claimed: { [string]: boolean }
): { string }
    local names: { string } = {}
    for name, found in pairs(results) do
        if not found.passed and not claimed[name] then
            names[#names + 1] = name
        end
    end
    table.sort(names)
    return names
end

---Read the test job's log of a run, from the run whose result the job reused.
---@param run_id the ci run id
---@param reused the run whose passed result the job took, nil when it ran itself
---@return log the log, empty when it cannot be read
local function test_log(run_id: string, reused: string?): string
    local argv = { CI_COMMAND, "logs", reused or run_id, "--job", STANDARD_TEST }
    return (os.capture_timed(argv, LOGS_SECONDS, { merge = true }))
end

---Strip the leading `./` and the trailing slashes of the words a test row names.
local function plain_words(words: { string }): { string }
    local plain: { string } = {}
    for i, word in ipairs(words) do
        local stripped = word:gsub("^%./+", ""):gsub("/+$", "")
        plain[i] = stripped ~= "" and stripped or word
    end
    return plain
end

---Read the words a `dev --remote test -- WORDS` row names.
---@param argv the row's words, without a leading `! `
---@return words the names, files or directories, nil for any other row
local function named_words(argv: { string }): { string }?
    local job, words = M.job_row(argv)
    if job ~= STANDARD_TEST or not words or #words == 0 then
        return nil
    end
    for _, word in ipairs(words) do
        if word:sub(1, 1) == "-" then
            return nil
        end
    end
    return words
end

---Judge a row that names tests by its own test log, whatever the run's exit code was.
---
---A test runner whose name filter matches nothing can exit 0 or 1, so a row that ran its own ci
---run is an error when no result line names a word it holds, in a run and under `--expect-fail`.
---In a run only a passed row is read. Under `--expect-fail` a passed or failed row is read, and it
---counts as the expected failure only when every word has a failed result line of its own. A word
---with only passing lines makes the row a pass, and a word with no line, or a log that cannot be
---read, makes it an error. A timed out row, a negated row and a row a log already judged keep their
---result.
---@param row the finished row
---@param expect_fail whether the run is meant to show the row failing
---@return the same row, with its result changed when the log does not bear it out
function M.judge_named(row: Row, expect_fail: boolean?): Row
    -- Skip a row the log cannot judge
    local argv = M.argv(row.run)
    local words = argv and named_words(argv)
    local readable = row.result == M.Result.PASS
        or (expect_fail == true and row.result == M.Result.FAIL)
    if
        not words
        or not readable
        or row.run_id == NO_RUN
        or row.judged
        or row.skipped
        or row.run:match(NEGATED)
    then
        return row
    end

    -- Read the log of the run that ran the tests
    local results = job_results(row.run_id)
    local test_job = results and results[STANDARD_TEST]
    local log = test_log(row.run_id, test_job and test_job.reused or nil)

    -- Judge the log against the words the row names
    local result, reason, unread = M.Result.ERROR, nil, true
    if log:match("%S") then
        result, reason, unread = M.named_result(log, plain_words(words), expect_fail)
    else
        reason = "the test log of ci run " .. row.run_id .. " is empty"
    end

    -- Record what the log says on the row
    row.judged = true
    if result ~= row.result or (result == M.Result.PASS and reason) then
        row.result, row.reason, row.unread = result, reason, unread
        row.code = result == M.Result.PASS and 0 or 1
        row.tail = reason or ""
    end
    return row
end

---Say whether ci reports a run as passed.
function M.run_passed(run_id: string): boolean
    return run_status(run_id) == PASSED_STATE
end

export type Guest = {
    ---the guest row as the card holds it
    run: string,
    ---the guest's test names, suite files or directories
    words: { string },
}

---Record the named test rows that rode on a plain test row's ci run, from that run's test log.
---@param host the plain test row, which holds the ci run id
---@param guests the rows to record, each with a non-empty word list
---@param expect_fail whether the run is meant to show the guests failing
---@param named the jobs the rows of the host's run name, which `test` joins, nil for `test` alone
---@return one row for each guest, in the order given, with `unread` set on a guest no log line names
---@return bare true when the log was read and holds no result line, so no guest is unread
function M.folded(
    host: Row,
    guests: { Guest },
    expect_fail: boolean?,
    named: { [string]: boolean }?
): ({ Row }, boolean)
    local timed_out = host.result == M.Result.TIMEOUT
    local log = ""
    local broken: string?
    local log_run = host.run_id
    if not timed_out and host.run_id ~= NO_RUN then
        local results, status = job_results(host.run_id)
        local test_job = results and results[STANDARD_TEST]
        if test_job and test_job.reused then
            log_run = test_job.reused
        end
        local claimed: { [string]: boolean } = { [STANDARD_TEST] = true }
        for job in pairs(named or {}) do
            claimed[job] = true
        end
        local stray = results and unclaimed_failures(results, claimed) or {}
        if #stray > 0 then
            broken = `The ci run {host.run_id} failed on job {table.concat(stray, ", ")}.`
        elseif status == PASSED_STATE and host.result == M.Result.ERROR then
            broken =
                `The ci run {host.run_id} passed, but its test job could not be read as passed.`
        elseif
            host.result == M.Result.ERROR
            or (results and status ~= PASSED_STATE and #unclaimed_failures(results, {}) == 0)
        then
            broken =
                string.format("The ci run %s was %s, not passed.", host.run_id, status or "unread")
        end
    end
    if not timed_out and not broken then
        log = test_log(log_run)
    end
    local bare = log:match("%S") ~= nil and #result_lines(log) == 0
    local rows: { Row } = {}
    for k, guest in ipairs(guests) do
        local result, reason, unread = M.Result.TIMEOUT, nil, nil
        if broken then
            result, reason = expect_fail and M.Result.ERROR or M.Result.FAIL, broken
        elseif not timed_out then
            if log:match("%S") then
                result, reason, unread = M.named_result(log, plain_words(guest.words), expect_fail)
                if bare then
                    unread = nil
                end
            else
                result, reason =
                    M.Result.ERROR, "the test log of ci run " .. host.run_id .. " is empty"
                unread = true
            end
        end
        local code = 1
        if result == M.Result.PASS then
            code = 0
        elseif timed_out then
            code = TIMEOUT_EXIT
        end
        rows[k] = {
            run = guest.run,
            run_id = host.run_id,
            result = result,
            code = code,
            tail = "",
            reason = reason,
            unread = unread,
            judged = true,
        }
    end
    return rows, bare
end

---Choose the one row of a one-row card as a plan, to record a run that already started.
---@param commands the card's checks rows as it holds them
---@param argvs the rows' words, without a leading `! `
---@param own from `runs_own`, nil to take every name as a job
---@return nil unless the card has one plain `dev --remote` row
function M.single_plan(commands: { string }, argvs: { { string } }, own: Own?): Plan?
    if #argvs ~= 1 then
        return nil
    end
    return (M.row_plan(commands, argvs, 1, own))
end

---Choose one row of a card as a plan, to record a run that already started.
---
---A `dev --remote NAME` row of a command that starts its own ci run is a plan row with no job,
---which the state of the whole run judges.
---@param commands the card's checks rows as it holds them
---@param argvs the rows' words, without a leading `! `
---@param row the place of the row, counted from 1
---@param own from `runs_own`, nil to take every name as a job
---@return plan nil unless the row is a `dev --remote NAME` row
---@return reason one of `Refusal` when the row cannot be recorded from a run
function M.row_plan(
    commands: { string },
    argvs: { { string } },
    row: number,
    own: Own?
): (Plan?, string?)
    if not argvs[row] then
        return nil, M.Refusal.NO_ROW
    end
    if commands[row]:match(NEGATED) then
        return nil, M.Refusal.NEGATED
    end
    local name, words = remote_shape(argvs[row])
    if not name then
        return nil, M.Refusal.NOT_JOB
    end
    local job = if own and own(name) then nil else name
    return { rows = { { index = row, job = job, run = commands[row] } }, args = words or {} }, nil
end

---Read the newest record at a commit and check that a later run can fill one of its rows.
---
---The record's rows must be a prefix of the card's checks as they are now, and its row, when it
---holds one, must have timed out or not run. A commit with no record gives no rows.
---@param comments the card's comments, oldest first
---@param commit the full commit id the rows ran on
---@param commands the card's checks rows in order
---@param row the place of the row a later run is to replace
---@return rows the record's rows by place, with the place `row` left empty, and none when no record exists
---@return reason one of `Refusal` when no row can be replaced
---@return partial true when the record is a partial one, whose `not-run` rows are gaps
function M.earlier_rows(
    comments: { core.Comment },
    commit: string,
    commands: { string },
    row: number
): ({ [number]: Row }?, string?, boolean?)
    for i = #comments, 1, -1 do
        local record = M.parse(comments[i].body)
        if
            record
            and record.commit == commit
            and (record.mode == M.Mode.RUN or record.mode == M.Mode.PARTIAL)
        then
            if
                #record.rows > #commands
                or record.sum ~= M.fingerprint({ table.unpack(commands, 1, #record.rows) })
            then
                return nil, M.Refusal.OTHER_ROWS, nil
            end
            local held = record.rows[row]
            if held and held.result ~= M.Result.TIMEOUT and held.result ~= M.Result.NOT_RUN then
                return nil, M.Refusal.NOT_TIMEOUT, nil
            end
            local rows: { [number]: Row } = {}
            for place, one in ipairs(record.rows) do
                if place ~= row then
                    rows[place] = {
                        run = commands[place],
                        run_id = one.run_id,
                        result = one.result,
                        code = if one.result == M.Result.PASS then 0 else 1,
                        tail = "",
                        reason = one.reason,
                        ran = one.ran,
                        tree = one.tree,
                        reused = one.reused,
                        held = true,
                    }
                end
            end
            return rows, nil, record.mode == M.Mode.PARTIAL
        end
    end
    return {}, nil, nil
end

---Read the last lines one job of a ci run printed.
---@param run_id the ci run id
---@param job the job name
---@return tail the lines, empty when ci cannot say
local function job_tail(run_id: string, job: string): string
    local argv = { CI_COMMAND, "logs", run_id, "--job", job }
    local out = os.capture_timed(argv, LOGS_SECONDS, { merge = true })
    return tail_of(out)
end

export type RunGroupOpts = {
    ---the project root the run starts in
    root: string,
    ---the rows that share the run
    plan: Plan,
    ---how long the run may take
    seconds: number,
    ---variables set for the run
    env: { [string]: string | number }?,
    ---called with the run's ci run id once its line is complete
    on_run_id: ((run_id: string) -> ())?,
    ---the id of a ci run that already started, which is waited on, not started
    attach: string?,
    ---called before each `ci ps --watch` window of the queue wait, with the seconds it may take
    on_wait: ((seconds: number) -> ())?,
}

---Find the commit a ci run holds.
---@param run_id the ci run id
---@return commit the commit id ci shows, nil when ci cannot say
function M.run_commit(run_id: string): string?
    local out, code = os.capture_timed({ CI_COMMAND, "ps", run_id, "--json" }, STATE_SECONDS)
    local source = shape.field(code == 0 and json.decode(out) or nil, "source")
    return type(source) == "string" and source:match("@(%x+)$") or nil
end

---Run the rows of a plan as one ci run and read each row's result from its job.
---
---With `attach` the run is the named one, and the wait is `ci ps RUN --watch`, which returns at
---once for a run that has ended.
---@param opts the plan and where it runs
---@return one per plan row, in the plan's order, all with the one run id
function M.run_group(opts: RunGroupOpts): { Row }
    local argv: { string }
    if opts.attach then
        argv = { CI_COMMAND, "-C", opts.root, "ps", opts.attach, "--watch" }
    else
        argv = { CI_COMMAND, "-C", opts.root, "run", "--local", "--follow" }
        if opts.plan.filtered then
            for _, entry in ipairs(opts.plan.rows) do
                if entry.job then
                    argv[#argv + 1] = "--job"
                    argv[#argv + 1] = entry.job
                end
            end
        end
        argv[#argv + 1] = DOUBLE_DASH
        for _, word in ipairs(opts.plan.args) do
            argv[#argv + 1] = word
        end
    end
    local output, code = os.capture_timed(argv, opts.seconds, {
        cwd = opts.root,
        merge = true,
        env = opts.env,
        unset = token_unset(),
        on_text = run_id_watcher(opts.on_run_id),
    })
    local run_id = opts.attach or M.run_id(output)
    local refused = not run_id and code ~= 0 and hub_refusal(output, code) or nil
    local timed_out = code == TIMEOUT_EXIT
    local reason: string?
    if timed_out and run_id then
        local ended: Waited?
        ended, reason = wait_out_queue(opts.root, run_id, opts.seconds, opts.on_wait)
        if ended then
            output, code, timed_out = output .. ended.output, ended.code, false
        else
            reason = reason or timeout_reason(run_id)
        end
    end
    local results: { [string]: JobResult }?
    local status: string?
    local unread: string?
    if run_id and not timed_out then
        results, status, unread = job_results(run_id)
    end
    local whole_state = "unread"
    if status then
        whole_state = status
    end
    local whole: JobResult? = nil
    if results then
        local made: JobResult = {
            passed = status == PASSED_STATE,
            state = whole_state,
            code = if code ~= 0 then code else 1,
        }
        whole = made
    end
    local function result_of(entry: GroupRow): JobResult?
        if entry.job then
            return results and results[entry.job]
        end
        return whole
    end
    local claimed: { [string]: boolean } = {}
    local own_failed = false
    for _, entry in ipairs(opts.plan.rows) do
        if entry.job then
            claimed[entry.job] = true
        end
        local own = result_of(entry)
        own_failed = own_failed or (own ~= nil and not own.passed)
    end
    local stray = results and unclaimed_failures(results, claimed) or {}
    local tainted = results ~= nil
        and not opts.plan.filtered
        and (#stray > 0 or (status ~= PASSED_STATE and not own_failed))
    local rows: { Row } = {}
    for k, entry in ipairs(opts.plan.rows) do
        local found = result_of(entry)
        local ended = found and found.state and ENDED_STATES[found.state]
        local row: Row = {
            run = entry.run,
            run_id = run_id or NO_RUN,
            refused = refused,
            result = M.Result.PASS,
            code = 0,
            tail = "",
        }
        if timed_out then
            row.result, row.code, row.reason = M.Result.TIMEOUT, code, reason
            row.tail = tail_of(output)
            if reason then
                row.tail = reason .. "\n" .. row.tail
            end
        elseif code == 0 and not (found and found.passed) and not ended then
            row.result, row.code = M.Result.ERROR, 1
            local what = "its jobs could not be read."
            if unread then
                what = what .. " " .. unread
                row.reason = `The ci run {run_id or NO_RUN}: {what}`
            end
            if found and not entry.job then
                what = `the run was {found.state}, not passed.`
            elseif found then
                what = string.format(
                    "job %s was %s, not passed.",
                    tostring(entry.job),
                    tostring(found.state)
                )
            elseif results then
                what = string.format("job %s is not among the jobs ci read.", tostring(entry.job))
            end
            row.tail =
                string.format("The ci run %s: %s\n%s", run_id or NO_RUN, what, tail_of(output))
        elseif tainted and found and found.passed then
            row.result, row.code = M.Result.FAIL, 1
            local what: string
            if #stray > 0 then
                what = `job {table.concat(stray, ", ")} failed and no row names it.`
            else
                what = `the run was {status or "in no known state"}, not passed.`
            end
            row.tail = string.format(
                "The ci run %s failed: %s\n%s",
                tostring(run_id),
                what,
                tail_of(output)
            )
        elseif not (found and found.passed) then
            row.result = M.Result.FAIL
            row.code = found and found.code or (code ~= 0 and code or 1)
            if not found then
                row.reason = run_id and "The ci run state could not be read." or last_line(output)
            end
            if run_id and found and entry.job then
                row.tail = job_tail(run_id, entry.job)
            else
                row.tail = tail_of(output)
            end
        end
        rows[k] = row
    end
    return rows
end

---Read the git tree id a `ci ps --json` document names.
---@param doc the run's document
---@param field the field to read, `tree` or `source_tree`
---@return tree the id in lower case, nil when ci names none
local function document_field(doc: unknown, field: string): string?
    local tree = shape.field(doc, field)
    if type(tree) == "string" and tree:match("^%x+$") then
        return tree:lower()
    end
    return nil
end

---Read the git tree id a run is held to, which is the source tree a staged run declares when its
---row may stage.
---@param doc the run's document
---@param staging whether the row is listed in `board.check.source_tree_rows`
---@return tree the declared source tree of a staging row, else the run's tree, nil for neither
---@return source whether the id is the declared source tree
local function document_tree(doc: unknown, staging: boolean): (string?, boolean)
    local source = document_field(doc, "source_tree")
    if source and staging then
        return source, true
    end
    return document_field(doc, "tree"), false
end

---Tell whether a row's words begin with the words of a listed staging row.
---
---The match is by whole words, so `dev oracle` lists `dev oracle check x` and not `dev oraclex`.
---@param argv the row's words
---@param listed the listed rows' words, from `M.argv`
---@return staging whether the row may stage
function M.staging_row(argv: { string }, listed: { { string } }): boolean
    for _, words in ipairs(listed) do
        local match = #words <= #argv
        for i = 1, #words do
            if not match or argv[i] ~= words[i] then
                match = false
                break
            end
        end
        if match then
            return true
        end
    end
    return false
end

---Find the run whose passed result a job of a run took.
---@param doc the run's document
---@param job the job's name, nil to take the first reused job
---@return run the run id, nil when the job ran itself
local function document_reused(doc: unknown, job: string?): string?
    for _, item in ipairs(shape.items(shape.field(doc, "jobs"))) do
        local from = shape.field(item, "reused_from")
        if
            type(from) == "string"
            and from:match("^%x+$")
            and (not job or shape.field(item, "name") == job)
        then
            return from
        end
    end
    return nil
end

export type HoldOpts = {
    ---the finished rows by their place, which may hold gaps
    rows: { [number]: Row },
    ---the rows' words, one per place
    argvs: { { string } },
    ---the test for a command that starts its own ci run, from `runs_own`
    own: Own,
    ---the git tree id of the checked commit, nil when it could not be read
    expected: string?,
    ---whether the rows are meant to fail, which only notes a mismatch
    expect_fail: boolean,
    ---the words of each row listed in `board.check.source_tree_rows`, whose run may declare a
    ---source tree
    staging: { { string } },
}

---Read the tree and reused run of each row ci run and hold a passed row to the checked tree.
---
---A row whose run, or whose reused job's run, tested another tree fails with both trees named.
---A run of a listed staging row that declares a source tree is held to that tree instead of its
---own, and a run of any other row that declares one fails. A run with no tree is kept with no
---comparison and a note says so. Each row is read once.
---@param opts the rows and the checked commit's tree
---@return notes the sentences to print after the rows, in place order
function M.hold_trees(opts: HoldOpts): { string }
    local notes: { string } = {}
    local docs: { [string]: unknown } = {}
    local function read(run_id: string): unknown
        if docs[run_id] == nil then
            docs[run_id] = run_document(run_id) or false
        end
        return docs[run_id] or nil
    end
    local function short(tree: string): string
        return tree:sub(1, TREE_SHOWN)
    end
    for place = 1, #opts.argvs do
        local row = opts.rows[place]
        if row and not row.held and row.run_id ~= NO_RUN and row.result ~= M.Result.NOT_RUN then
            row.held = true
            local doc = read(row.run_id)
            local staging = M.staging_row(opts.argvs[place], opts.staging)
            local declared = if doc then document_field(doc, "source_tree") else nil
            local tree, staged = nil, false
            if doc then
                tree, staged = document_tree(doc, staging)
            end
            local job = M.job_row(opts.argvs[place], opts.own)
            row.tree = tree
            row.reused = if doc then document_reused(doc, job) else nil
            local problem: string?
            if row.result == M.Result.PASS then
                if not doc then
                    notes[#notes + 1] = string.format(
                        "Row %d: ci run %s could not be read, so it was recorded with no tree comparison.",
                        place,
                        row.run_id
                    )
                elseif declared and not staging then
                    problem =
                        `The ci run {row.run_id} declares source tree {short(declared)}, but row {row.run} is not listed in board.check.source_tree_rows.`
                elseif not tree then
                    notes[#notes + 1] = string.format(
                        "Row %d: ci run %s names no tree, so it was recorded with no tree comparison.",
                        place,
                        row.run_id
                    )
                elseif not opts.expected then
                    notes[#notes + 1] = string.format(
                        "Row %d: the tree of the checked commit could not be read, so ci run %s was recorded with no tree comparison.",
                        place,
                        row.run_id
                    )
                elseif tree ~= opts.expected then
                    problem = string.format(
                        "The ci run %s tested %s%s, but the checked commit holds tree %s.",
                        row.run_id,
                        staged and "source tree " or "tree ",
                        short(tree),
                        short(opts.expected)
                    )
                end
                if row.reused and not problem and opts.expected then
                    local source = read(row.reused)
                    local reused_tree, reused_staged = nil, false
                    local reused_declared = if source
                        then document_field(source, "source_tree")
                        else nil
                    if source then
                        reused_tree, reused_staged = document_tree(source, staging)
                    end
                    if reused_declared and not staging then
                        problem =
                            `The ci run {row.run_id} took its result from run {row.reused}, which declares source tree {short(
                                reused_declared
                            )}, but row {row.run} is not listed in board.check.source_tree_rows.`
                    elseif not reused_tree then
                        notes[#notes + 1] = string.format(
                            "Row %d: the reused run %s names no tree, so it was recorded with no tree comparison.",
                            place,
                            row.reused
                        )
                    elseif reused_tree ~= opts.expected then
                        problem = string.format(
                            "The ci run %s took its result from run %s, which tested %s%s, but the checked commit holds tree %s.",
                            row.run_id,
                            row.reused,
                            reused_staged and "source tree " or "tree ",
                            short(reused_tree),
                            short(opts.expected)
                        )
                    end
                end
            end
            if problem and opts.expect_fail then
                notes[#notes + 1] = string.format("Row %d: %s", place, problem)
            elseif problem then
                row.result, row.code, row.reason, row.tail = M.Result.FAIL, 1, problem, problem
            end
        end
    end
    return notes
end

---Write one row's line of a run.
---@param index the row's place, counted from 1
---@param row the finished row
---@return line the line
function M.line(index: number, row: Row): string
    return string.format("%d %s %s %s", index, row.result, row.run_id, row.run)
end

export type Summary = {
    ---how many rows passed
    passed: number,
    ---how many rows were recorded as not run
    not_run: number,
    ---true when every row passed or was not run, or with `expect_fail` when no row but a plain
    ---lint or test row passed, none never started and one failed
    good: boolean,
    ---how many rows never started under `expect_fail`
    errors: number,
    ---how many passing rows other than the plain lint and test rows
    proves_nothing: number,
}

---Count the rows that passed and say whether the run showed what it was meant to.
---@param rows the finished rows
---@param expect_fail whether every row was meant to fail
---@return the counts and the verdict
function M.summarize(rows: { Row }, expect_fail: boolean): Summary
    local passed, errors, proves_nothing, not_run = 0, 0, 0, 0
    for _, row in ipairs(rows) do
        if row.result == M.Result.PASS then
            passed = passed + 1
            if not STANDARD_ROWS[row.run] then
                proves_nothing = proves_nothing + 1
            end
        elseif row.result == M.Result.ERROR then
            errors = errors + 1
        elseif row.result == M.Result.NOT_RUN then
            not_run = not_run + 1
        end
    end
    local good = passed + not_run == #rows
    if expect_fail then
        good = proves_nothing == 0 and errors == 0 and passed + not_run < #rows
    end
    return {
        passed = passed,
        not_run = not_run,
        good = good,
        errors = errors,
        proves_nothing = proves_nothing,
    }
end

---Say whether a row is a `dev --remote test` row that names only files the project lists as
---mac-only.
---@param argv the row's words
---@param listed the listed files as a set
---@param own from `runs_own`, nil to take every name as a job
---@return named true when the words after the double dash are all listed, bar `Cargo.toml`
function M.mac_only(argv: { string }, listed: { [string]: boolean }, own: Own?): boolean
    local job, words = M.job_row(argv, own)
    if job ~= STANDARD_TEST or not words then
        return false
    end
    local named = 0
    for _, word in ipairs(words) do
        if word ~= lintset.MANIFEST_WORD then
            if not listed[word] then
                return false
            end
            named += 1
        end
    end
    return named > 0
end

---Make the row for a command that was never started.
---@param row_text the row as the card holds it
---@return the row, with no run id
function M.not_run(row_text: string): Row
    return { run = row_text, run_id = NO_RUN, result = M.Result.NOT_RUN, code = 0, tail = "" }
end

---Sum a list of checks rows into a value that differs when a row changes.
---@param commands the card's checks rows in order
---@return sum eight lowercase hex digits
function M.fingerprint(commands: { string }): string
    local hash = FNV_OFFSET
    for _, row_text in ipairs(commands) do
        for i = 1, #row_text + 1 do
            local byte = i <= #row_text and row_text:byte(i) or NEWLINE_BYTE
            hash = bit32.bxor(hash, byte) % FNV_MODULUS
            hash = ((hash % 256) * FNV_HIGH + hash * FNV_LOW) % FNV_MODULUS
        end
    end
    return string.format("%08x", hash)
end

M.COMMENT_BUDGET_BYTES = COMMENT_BUDGET_BYTES

---Write the `ran=` field of a row line, cut short to fit `room` bytes.
---
---A list that does not fit keeps as many suites as it can and adds ` more=N`, the number it left
---out. A room too small for one suite leaves only the `more` field.
---@param ran the suites the row ran
---@param room the bytes the field may take
---@return the field with its leading space
local function ran_field(ran: { string }, room: number): string
    local full = " ran=" .. table.concat(ran, ",")
    if #full <= room then
        return full
    end
    local more = #(" more=" .. #ran)
    local size = #" ran="
    local kept: { string } = {}
    for _, suite in ipairs(ran) do
        local next_size = size + #suite + (#kept > 0 and 1 or 0)
        if next_size + more > room then
            break
        end
        kept[#kept + 1] = suite
        size = next_size
    end
    local left = " more=" .. (#ran - #kept)
    if #kept == 0 then
        return left
    end
    return " ran=" .. table.concat(kept, ",") .. left
end

---Write the comment that records a run.
---
---The comment stays within its 4800-byte budget. A `ran=` list that would pass it ends early, and
---a reason line is left out when it would push the comment past it.
---@param state the commit the rows ran on
---@param rows the finished rows
---@param mode one of `Mode`, or a boolean where true means `Mode.EXPECT_FAIL`, and nil or false means `Mode.RUN`
---@return text the comment body, which begins with the reserved prefix
function M.record(state: State, rows: { Row }, mode: (string | boolean)?): string
    -- Fold the boolean form into a named mode
    local named: string
    if type(mode) == "string" then
        named = mode
    else
        named = mode and M.Mode.EXPECT_FAIL or M.Mode.RUN
    end

    -- Build the head with the row count and the fingerprint of the commands
    local commands: { string } = {}
    for i, row in ipairs(rows) do
        commands[i] = row.run
    end
    local head = string.format(
        "%s commit=%s change=%s mode=%s rows=%d sum=%s",
        core.CHECK_PREFIX,
        state.commit,
        state.change,
        named,
        #rows,
        M.fingerprint(commands)
    )
    if state.proof then
        head = head .. " proof=" .. state.proof
    end

    -- Build each row line, sharing what the head and the plain fields leave among the ran lists
    local tails: { string } = {}
    local size = #head
    local with_ran = 0
    for i, row in ipairs(rows) do
        tails[i] = ""
        if row.tree then
            tails[i] = " tree=" .. row.tree
        end
        if row.reused then
            tails[i] ..= " reused=" .. row.reused
        end
        size += #string.format("%d %s %s", i, row.result, row.run_id) + #tails[i] + 1
        if row.ran and #row.ran > 0 then
            with_ran += 1
        end
    end
    local lines: { string } = {}
    for i, row in ipairs(rows) do
        local field = ""
        if row.ran and #row.ran > 0 then
            field = ran_field(row.ran, (COMMENT_BUDGET_BYTES - size) // with_ran)
            with_ran -= 1
            size += #field
        end
        lines[i] = string.format("%d %s %s", i, row.result, row.run_id) .. field .. tails[i]
    end

    -- Emit each row line, and its reason line while the budget holds
    local out = { head }
    for i, row in ipairs(rows) do
        out[#out + 1] = lines[i]
        local reason = row.reason and (REASON_INDENT .. row.reason:sub(1, REASON_MAX_BYTES))
        if reason and size + #reason + 1 <= COMMENT_BUDGET_BYTES then
            out[#out + 1] = reason
            size = size + #reason + 1
        end
    end
    return table.concat(out, "\n")
end

export type RecordRow = {
    ---how the row ended
    result: string,
    ---the ci run id, `-` when the row printed none
    run_id: string,
    ---the last line a failed row printed when it printed no run id
    reason: string?,
    ---the suites a narrowed test row ran
    ran: { string }?,
    ---the git tree id ci reported for the run, nil when the record holds none
    tree: string?,
    ---the run whose passed result the row's job took, nil when the job ran itself
    reused: string?,
}

export type Record = {
    ---the full commit id the rows ran on
    commit: string,
    ---the change id, `-` in a git project
    change: string,
    ---one of `Mode`
    mode: string,
    ---the fingerprint of the checks rows the run used
    sum: string,
    ---the trunk proof an expect-fail run relied on, as `CARD@COMMIT`
    proof: string?,
    ---the rows in the order they ran
    rows: { RecordRow },
}

---Read a comment that `record` wrote.
---@param body the comment body
---@return nil when the body is not a record
function M.parse(body: string): Record?
    -- Split the head from the row lines and read the head fields
    local head, rest = body:match("^([^\n]*)\n?(.*)$")
    if not head or not rest then
        return nil
    end
    local bare, proof = head:match("^(.*) proof=(%S+)$")
    head = bare or head
    local prefix, commit, change, mode, count, sum =
        head:match("^(%S+) commit=(%x+) change=(%S+) mode=(%S+) rows=(%d+) sum=(%x+)$")
    if prefix ~= core.CHECK_PREFIX or not (commit and change and mode and sum) then
        return nil
    end

    -- Read each row line, and attach each reason line to the row above it
    local rows: { RecordRow } = {}
    for line in rest:gmatch("[^\n]+") do
        local reason = line:match("^%s+(%S.*)$")
        if reason then
            if #rows == 0 or rows[#rows].reason then
                return nil
            end
            rows[#rows].reason = reason
        else
            local index, result, run_id, fields = line:match("^(%d+) ([%a-]+) (%S+)(.*)$")
            if not (index and result and run_id and fields) or tonumber(index) ~= #rows + 1 then
                return nil
            end
            if run_id ~= NO_RUN and not run_id:match("^%x+$") then
                return nil
            end
            local row: RecordRow = { result = result, run_id = run_id }
            local cut = false
            for key, value in fields:gmatch(" (%a+)=(%S+)") do
                if not value then
                    return nil
                end
                if key == "more" and not cut and value:match("^%d+$") then
                    cut = true
                elseif key == "ran" and not row.ran then
                    local ran: { string } = {}
                    for suite in value:gmatch("[^,]+") do
                        ran[#ran + 1] = suite
                    end
                    row.ran = ran
                elseif key == "tree" and not row.tree and value:match("^%x+$") then
                    row.tree = value
                elseif key == "reused" and not row.reused and value:match("^%x+$") then
                    row.reused = value
                else
                    return nil
                end
            end
            if fields:gsub(" %a+=%S+", "") ~= "" then
                return nil
            end
            if cut then
                row.ran = nil
            end
            rows[#rows + 1] = row
        end
    end

    -- Refuse a record whose row count differs from its head
    if #rows ~= tonumber(count) then
        return nil
    end
    return { commit = commit, change = change, mode = mode, sum = sum, rows = rows, proof = proof }
end

---Find the rows that already passed at a commit.
---
---The newest partial or run record at the commit whose rows are a prefix of the card's rows
---decides. Every row of it that passed is kept at its own place, except that the rows of one
---shared ci run are all kept or all dropped.
---
---With `passed`, a row of a run that did not end passed is redone even when its own job passed.
---Without it the record is trusted.
---@param comments the card's comments, oldest first
---@param commit the full commit id the rows would run on
---@param commands the card's checks rows in order
---@param shared the places of the rows that share one ci run, empty when none do
---@return the passed rows by place, empty when none are kept
function M.resume(
    comments: { core.Comment },
    commit: string,
    commands: { string },
    shared: { number },
    passed: ((run_id: string) -> boolean)?
): { [number]: RecordRow }
    for i = #comments, 1, -1 do
        local record = M.parse(comments[i].body)
        if
            record
            and record.commit == commit
            and (record.mode == M.Mode.RUN or record.mode == M.Mode.PARTIAL)
            and #record.rows <= #commands
            and record.sum == M.fingerprint({ table.unpack(commands, 1, #record.rows) })
        then
            local kept: { [number]: RecordRow } = {}
            local ended: { [string]: boolean } = {}
            for place, row in ipairs(record.rows) do
                if row.result == M.Result.PASS then
                    if passed and row.run_id ~= NO_RUN then
                        if ended[row.run_id] == nil then
                            ended[row.run_id] = passed(row.run_id)
                        end
                    end
                    if ended[row.run_id] ~= false then
                        kept[place] = row
                    end
                end
            end
            for _, place in ipairs(shared) do
                if not kept[place] then
                    for _, other in ipairs(shared) do
                        kept[other] = nil
                    end
                    break
                end
            end
            return kept
        end
    end
    return {}
end

---Read the commit of a comment that carries a record's head but does not parse.
---@param body the comment body
---@return commit the full commit id, nil when the body has no record head or parses as a record
---@return mode the mode the head names, nil when it names none
function M.unreadable(body: string): (string?, string?)
    local prefix, commit = body:match("^(%S+) commit=(%x+)")
    if prefix == core.CHECK_PREFIX and not M.parse(body) then
        return commit, body:match("^[^\n]* mode=(%S+)")
    end
    return nil, nil
end

return M

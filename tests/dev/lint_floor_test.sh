#!/usr/bin/env bash
# Pure-bash tests for the floor types step of .dev/project/lint.luau, run on scratch files copied into a temp tree where the floor dev is the dev under test.
set -o pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$DIR/../.." && pwd)"
export RIPGREP_CONFIG_PATH=/dev/null
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
DEV="${DEV_BIN:-$REPO/target/debug/dev}"

REAL_ANALYZE="$(command -v luau-analyze)"
if [ -z "$REAL_ANALYZE" ]; then
    printf 'skip - the floor types step (needs luau-analyze)\n'
    exit 0
fi

mkdir -p "$TMP/.dev/lib/devrepo" "$TMP/.dev/commands" "$TMP/.dev/helpers" "$TMP/.dev/project" "$TMP/.ci"
cp "$REPO/tests/dev/fixtures/project-harness/lint.luau" "$TMP/.dev/commands/"
cp "$REPO/.dev/project/lint.luau" "$TMP/.dev/project/"
cp "$REPO/stylua.toml" "$REPO/selene.toml" "$REPO/sgconfig.yml" "$REPO/ci.yml" "$REPO/.luaurc" "$TMP/"
cp "$REPO/.ci/selene.toml" "$TMP/.ci/"
cp "$REPO/.dev/lib/devrepo/checks.luau" "$REPO/.dev/lib/devrepo/floor.luau" "$TMP/.dev/lib/devrepo/"
cp -R "$REPO/.dev/ast-grep" "$TMP/.dev/"

# Each shim directory holds a dev that stands in for the floor, and one holds a luau-analyze
SHIMS="$(mktemp -d)"
trap 'rm -rf "$TMP" "$SHIMS"' EXIT
FLOOR_BIN="$SHIMS/floor"
BROKEN_BIN="$SHIMS/broken"
SILENT_BIN="$SHIMS/silent"
OLD_ONLY_BIN="$SHIMS/old-solver"
NO_DEV_BIN="$SHIMS/no-dev"
mkdir -p "$FLOOR_BIN" "$BROKEN_BIN" "$SILENT_BIN" "$OLD_ONLY_BIN" "$NO_DEV_BIN"
printf '#!/bin/sh\nexec "%s" "$@"\n' "$DEV" >"$FLOOR_BIN/dev"

# shellcheck disable=SC2016
printf '#!/bin/sh\nif [ "$1" = luautypes ]; then\n    echo "disk full" >&2\n    exit 3\nfi\nexec "%s" "$@"\n' "$DEV" >"$BROKEN_BIN/dev"

# shellcheck disable=SC2016
printf '#!/bin/sh\nif [ "$1" = luautypes ]; then\n    exit 0\nfi\nexec "%s" "$@"\n' "$DEV" >"$SILENT_BIN/dev"
printf '#!/bin/sh\ncase "$*" in\n*--solver=old*)\n    echo "Unrecognized option --solver=old"\n    exit 1\n    ;;\nesac\nexec "%s" "$@"\n' "$REAL_ANALYZE" >"$OLD_ONLY_BIN/luau-analyze"
ln -s "$REAL_ANALYZE" "$NO_DEV_BIN/luau-analyze"
chmod +x "$FLOOR_BIN/dev" "$BROKEN_BIN/dev" "$SILENT_BIN/dev" "$OLD_ONLY_BIN/luau-analyze"

fails=0

assert_eq() {
    local desc="$1" got="$2" want="$3" output="${4-}"
    if [ "$got" = "$want" ]; then
        printf 'ok   - %s\n' "$desc"
    else
        printf 'FAIL - %s\n       got:  %q\n       want: %q\n' "$desc" "$got" "$want"
        [ -z "$output" ] || printf '       output: %q\n' "$output"
        fails=$((fails + 1))
    fi
}

assert_contains() {
    local desc="$1" haystack="$2" needle="$3"
    case "$haystack" in
    *"$needle"*) printf 'ok   - %s\n' "$desc" ;;
    *)
        printf 'FAIL - %s\n       missing: %q\n       in:      %q\n' "$desc" "$needle" "$haystack"
        fails=$((fails + 1))
        ;;
    esac
}

assert_not_contains() {
    local desc="$1" haystack="$2" needle="$3"
    case "$haystack" in
    *"$needle"*)
        printf 'FAIL - %s\n       unexpected: %q\n' "$desc" "$needle"
        fails=$((fails + 1))
        ;;
    *) printf 'ok   - %s\n' "$desc" ;;
    esac
}

# lint_on: run dev lint on the scratch tree with a PATH, capturing stdout and stderr together.
lint_on() {
    (cd "$TMP" && PATH="$1" "$DEV" lint 2>&1)
}

# lint: run dev lint with the dev under test first on PATH, so the floor is the build itself.
lint() {
    lint_on "$FLOOR_BIN:$PATH"
}

# write_command: a command file whose run holds one body line, with an optional remote line.
write_command() {
    local file="$1" remote="$2" body="$3"
    printf -- '--!nonstrict\nlocal command = require("@dev/command")\nlocal os = require("@dev/os")\nreturn command({\n    summary = "Fixture",\n%s    run = function()\n        %s\n        return 0\n    end,\n})\n' "$remote" "$body" >"$TMP/.dev/commands/$file.luau"
}

# write_helper: a helper file with a mode line and one body line at line 5.
write_helper() {
    local file="$1" mode="$2" body="$3"
    printf -- '%s\nlocal os = require("@dev/os")\nlocal M = {}\nfunction M.go()\n    %s\nend\nreturn M\n' "$mode" "$body" >"$TMP/.dev/helpers/$file.luau"
}

LOCAL=$'    remote = false,\n'

# A clean command and helper pass, and the log names the dev the step checked against
write_command clean_cmd "$LOCAL" 'os.which("tool")'
write_helper clean_helper --!nonstrict 'os.which("tool")'
out="$(lint)"
rc=$?
assert_eq "a clean remote = false command and helper exit 0" "$rc" "0" "$out"
assert_contains "the floor step prints its name" "$out" "> floor types"
assert_contains "the floor step prints the dev it checked against" "$out" "against dev "
rm "$TMP/.dev/commands/clean_cmd.luau" "$TMP/.dev/helpers/clean_helper.luau"

# A baseline report run leaves the floor step out
out="$(cd "$TMP" && DEV_BASELINE_COUNTS="$TMP/counts" PATH="$FLOOR_BIN:$PATH" "$DEV" lint 2>&1)"
assert_not_contains "a baseline report run skips the floor step" "$out" "> floor types"

# A call no dev has fails in a remote = false command and in a helper
write_command call_cmd "$LOCAL" 'os.no_such_function()'
write_helper call_helper --!nonstrict 'os.no_such_function()'
out="$(lint)"
rc=$?
assert_eq "a call no dev has exits non-zero" "$((rc != 0))" "1" "$out"
assert_contains "a call no dev has in a command is named by file and line" "$out" ".dev/commands/call_cmd.luau:8: TypeError: Key 'no_such_function' not found"
assert_contains "a call no dev has in a helper is named by file and line" "$out" ".dev/helpers/call_helper.luau:5: TypeError: Key 'no_such_function' not found"
assert_contains "a finding names the floor version" "$out" "(floor dev "
rm "$TMP/.dev/commands/call_cmd.luau" "$TMP/.dev/helpers/call_helper.luau"

# An extra argument to a @dev function fails in the same two places
write_command args_cmd "$LOCAL" 'os.which("tool", "extra")'
write_helper args_helper --!nonstrict 'os.which("tool", "extra")'
out="$(lint)"
rc=$?
assert_eq "an extra argument exits non-zero" "$((rc != 0))" "1" "$out"
assert_contains "an extra argument in a command is named by file and line" "$out" ".dev/commands/args_cmd.luau:8: TypeError: Argument count mismatch"
assert_contains "an extra argument in a helper is named by file and line" "$out" ".dev/helpers/args_helper.luau:5: TypeError: Argument count mismatch"
rm "$TMP/.dev/commands/args_cmd.luau" "$TMP/.dev/helpers/args_helper.luau"

# A call no dev has passes in the run of a command without remote = false, which the fresh build runs
write_command trunk_cmd "" 'os.no_such_function()'
out="$(lint)"
rc=$?
assert_eq "a call no dev has in a remote-by-default command exits 0" "$rc" "0" "$out"
assert_not_contains "a call no dev has in a remote-by-default command is not named" "$out" ".dev/commands/trunk_cmd.luau"
rm "$TMP/.dev/commands/trunk_cmd.luau"

# A require of a module no dev has fails in a remote-by-default command, a remote = false command and a helper
printf -- '--!nonstrict\nlocal gone = require("@dev/no_such_module")\nreturn gone\n' >"$TMP/.dev/commands/gone_cmd.luau"
printf -- '--!nonstrict\nlocal os = require("@dev/os")\nlocal gone = require("@dev/no_such_module")\nreturn { os, gone }\n' >"$TMP/.dev/helpers/gone_helper.luau"
out="$(lint)"
rc=$?
assert_eq "a require of a module no dev has exits non-zero" "$((rc != 0))" "1" "$out"
assert_contains "a missing module in a remote-by-default command is named by file and line" "$out" '.dev/commands/gone_cmd.luau:2: require("@dev/no_such_module") names a module that dev '
assert_contains "a missing module in a helper is named by file and line" "$out" '.dev/helpers/gone_helper.luau:3: require("@dev/no_such_module") names a module that dev '
rm "$TMP/.dev/commands/gone_cmd.luau" "$TMP/.dev/helpers/gone_helper.luau"

# A module in a folder of its own and one beside a folder are both found in the floor
printf -- '--!nonstrict\nlocal rust = require("@dev/lintset/rust")\nlocal set = require("@dev/lintset")\nreturn { rust, set }\n' >"$TMP/.dev/commands/nested_cmd.luau"
out="$(lint)"
rc=$?
assert_eq "a nested module and a module beside its folder exit 0" "$rc" "0" "$out"
rm "$TMP/.dev/commands/nested_cmd.luau"

# A lib module a helper reaches is checked, and one nothing reaches is left alone
printf -- '--!nonstrict\nlocal gone = require("@dev/no_such_module")\nreturn gone\n' >"$TMP/.dev/lib/devrepo/reached.luau"
printf -- '--!nonstrict\nlocal gone = require("@dev/no_such_module")\nreturn gone\n' >"$TMP/.dev/lib/devrepo/idle.luau"
write_helper via_lib --!nonstrict 'local _ = require("@lib/devrepo/reached")'
out="$(lint)"
rc=$?
assert_eq "a missing module in a reached lib exits non-zero" "$((rc != 0))" "1" "$out"
assert_contains "a missing module in a reached lib is named by file and line" "$out" '.dev/lib/devrepo/reached.luau:2: require("@dev/no_such_module") names a module that dev '
assert_not_contains "a lib no helper reaches is not checked" "$out" ".dev/lib/devrepo/idle.luau"
rm "$TMP/.dev/helpers/via_lib.luau" "$TMP/.dev/lib/devrepo/reached.luau" "$TMP/.dev/lib/devrepo/idle.luau"

# Strict code the default solver accepts and the old solver rejects passes, and a call no dev has still fails
printf -- '--!strict\nlocal function pick(kind: "a" | "b"): string\n    return kind\nend\nlocal chosen = "a"\nreturn pick(chosen)\n' >"$TMP/.dev/helpers/singleton.luau"
out="$(lint)"
rc=$?
assert_eq "strict code the default solver accepts exits 0" "$rc" "0" "$out"
assert_not_contains "strict code the default solver accepts is not named" "$out" ".dev/helpers/singleton.luau"
rm "$TMP/.dev/helpers/singleton.luau"
write_helper strict_call --!strict 'os.no_such_function()'
out="$(lint)"
rc=$?
assert_eq "a call no dev has in a strict helper exits non-zero" "$((rc != 0))" "1" "$out"
assert_contains "a call no dev has in a strict helper is named by file and line" "$out" ".dev/helpers/strict_call.luau:5: TypeError: Key 'no_such_function' not found"
rm "$TMP/.dev/helpers/strict_call.luau"

# With no dev on PATH the step fails with a sentence and never passes
write_helper clean_helper --!nonstrict 'os.which("tool")'
out="$(lint_on "$NO_DEV_BIN")"
rc=$?
assert_eq "no dev on PATH exits non-zero" "$((rc != 0))" "1" "$out"
assert_contains "no dev on PATH is named" "$out" "No dev is on PATH, so the floor of the .dev files cannot be read."

# A floor whose declarations cannot be written fails with the reason
out="$(lint_on "$BROKEN_BIN:$PATH")"
rc=$?
assert_eq "declarations that cannot be written exit non-zero" "$((rc != 0))" "1" "$out"
assert_contains "declarations that cannot be written are named" "$out" "were not written, dev luautypes failed: disk full"

# A floor that writes nothing leaves the alias with no module to reach
out="$(lint_on "$SILENT_BIN:$PATH")"
rc=$?
assert_eq "an alias that reaches no declaration exits non-zero" "$((rc != 0))" "1" "$out"
assert_contains "an alias that reaches no declaration is named" "$out" "The dev alias does not reach the declarations of dev "

# A luau-analyze that rejects the old solver fails with its words
out="$(lint_on "$FLOOR_BIN:$OLD_ONLY_BIN:$PATH")"
rc=$?
assert_eq "a luau-analyze that rejects --solver=old exits non-zero" "$((rc != 0))" "1" "$out"
assert_contains "a luau-analyze that rejects --solver=old is named" "$out" "The luau-analyze tool rejects --solver=old: Unrecognized option --solver=old"
rm "$TMP/.dev/helpers/clean_helper.luau"

if [ "$fails" -gt 0 ]; then
    printf '\n%d failure(s)\n' "$fails"
    exit 1
fi
printf '\nall lint floor tests passed\n'

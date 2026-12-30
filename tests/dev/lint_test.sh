#!/usr/bin/env bash
# Pure-bash tests for .dev/project/lint.luau, run on scratch files copied into a temp tree so the repo is never linted.
set -o pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$DIR/../.." && pwd)"
export RIPGREP_CONFIG_PATH=/dev/null
TMP="$(mktemp -d)"
SHIM="$(mktemp -d)"
trap 'rm -rf "$TMP" "$SHIM"' EXIT
DEV="${DEV_BIN:-$REPO/target/debug/dev}"
printf '#!/bin/sh\nexec "%s" "$@"\n' "$DEV" >"$SHIM/dev"
chmod +x "$SHIM/dev"
mkdir -p "$TMP/.dev/lib/devrepo" "$TMP/.dev/commands" "$TMP/.dev/project" "$TMP/scripts" "$TMP/tests" "$TMP/dotfiles/bin" "$TMP/dotfiles/jj/.config/jj/scripts" "$TMP/.ci"
cp "$REPO/tests/dev/fixtures/project-harness/lint.luau" "$TMP/.dev/commands/"
cp "$REPO/.dev/project/lint.luau" "$TMP/.dev/project/"
cp "$REPO/stylua.toml" "$REPO/selene.toml" "$REPO/sgconfig.yml" "$REPO/ci.yml" "$REPO/.luaurc" "$TMP/"
cp "$REPO/.ci/selene.toml" "$TMP/.ci/"
cp "$REPO/.dev/lib/devrepo/checks.luau" "$REPO/.dev/lib/devrepo/floor.luau" "$TMP/.dev/lib/devrepo/"
cp -R "$REPO/.dev/ast-grep" "$TMP/.dev/"
printf '#!/usr/bin/env bash\nset -euo pipefail\n\nif true; then\n    echo ok\nfi\n' >"$TMP/scripts/clean.sh"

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

# lint: run dev lint on the scratch tree, capturing stdout and stderr together.
lint() {
    (cd "$TMP" && PATH="$SHIM:$PATH" "$DEV" lint 2>&1)
}

out="$(lint)"
rc=$?
assert_eq "a clean tree exits 0" "$rc" "0" "$out"

printf '#!/usr/bin/env bash\nset -euo pipefail\n\nif true; then\n  echo drifted\nfi\n' >"$TMP/scripts/drift.sh"
out="$(lint)"
rc=$?
assert_eq "shfmt drift exits non-zero" "$((rc != 0))" "1"
assert_contains "shfmt drift names the file" "$out" "scripts/drift.sh"
rm "$TMP/scripts/drift.sh"

printf '#!/usr/bin/env bash\nset -euo pipefail\n\nvalue=1\n# explains the next line\necho done\n' >"$TMP/scripts/spacing"
out="$(lint)"
rc=$?
assert_eq "a comment under code exits non-zero" "$((rc != 0))" "1"
assert_contains "a comment under code names file and line" "$out" "scripts/spacing:5: full-line comment directly after code"
rm "$TMP/scripts/spacing"

printf '#!/usr/bin/env bash\nset -euo pipefail\n\nvalue=1\n# explains the next line\necho done\n' >"$TMP/scripts/spacing.sh"
out="$(lint)"
assert_not_contains "a .sh comment under code is left to the template" "$out" "scripts/spacing.sh:"
rm "$TMP/scripts/spacing.sh"

mkdir -p "$TMP/docs" "$TMP/.dev/sync-base/docs"
wide="a doc line that runs well past the eighty column limit because it carries far too many words in a row"
printf '# wide\n\n%s\n' "$wide" >"$TMP/docs/wide.md"
out="$(lint)"
rc=$?
assert_eq "a doc line past 80 columns exits non-zero" "$((rc != 0))" "1"
assert_contains "a doc line past 80 columns names file and line" "$out" "docs/wide.md:3: line wider than 80 columns"
printf '# wide\n' >"$TMP/.dev/sync-base/docs/wide.md.base"
out="$(lint)"
assert_not_contains "a doc the lint sync manages is never width-checked" "$out" "docs/wide.md:"
rm -r "$TMP/docs" "$TMP/.dev/sync-base"

printf '#!/usr/bin/env bash\nset -euo pipefail\n\necho a \\\n    b\n# explains the next line\necho done\n' >"$TMP/scripts/deeper"
printf '#!/usr/bin/env bash\nset -euo pipefail\n\ncase b in\na)\n    echo a\n    ;;\n# The b arm\nb)\n    echo b\n    ;;\nesac\n' >"$TMP/scripts/arms"
out="$(lint)"
assert_contains "a comment under deeper code fails" "$out" "scripts/deeper:6: full-line comment directly after code"
assert_not_contains "a comment heading the next case arm passes" "$out" "scripts/arms:"
rm "$TMP/scripts/deeper" "$TMP/scripts/arms"

printf '@test "bare" {\n    true\n    [[ hi == *hi* ]]\n    true\n}\n' >"$TMP/tests/bare.bats"
out="$(lint)"
rc=$?
assert_eq "a bare [[ ]] assertion in a bats file exits non-zero" "$((rc != 0))" "1"
assert_contains "a bare [[ ]] assertion names file and line" "$out" "tests/bare.bats:3: a bare [[ ]] assertion never fails a test under bash 3.2"
printf '@test "guarded" {\n    [[ hi == *hi* ]] || false\n    run zsh -c "[[ -n x ]] && print ok"\n}\n' >"$TMP/tests/bare.bats"
out="$(lint)"
rc=$?
assert_eq "a [[ ]] assertion ending in || false passes" "$rc" "0" "$out"
assert_not_contains "a [[ ]] inside a command string passes" "$out" "tests/bare.bats"
rm "$TMP/tests/bare.bats"

mkdir -p "$TMP/luau/dev/cmd"
printf 'return {}\n' >"$TMP/luau/dev/cmd/deep.luau"
printf -- '--!nonstrict\n-- loose\nreturn {}\n' >"$TMP/luau/dev/loose.luau"
printf 'return {}\n' >"$TMP/luau/dev/bare.luau"
printf -- '--!strict\nreturn {}\n' >"$TMP/luau/dev/tight.luau"
out="$(lint)"
rc=$?
assert_eq "a dev module without --!strict exits non-zero" "$((rc != 0))" "1"
assert_contains "a --!nonstrict dev module is named" "$out" "luau/dev/loose.luau:1: a dev module opens with --!strict"
assert_contains "a dev module with no mode line is named" "$out" "luau/dev/bare.luau:1: a dev module opens with --!strict"
assert_contains "a dev module in a subfolder is named" "$out" "luau/dev/cmd/deep.luau:1: a dev module opens with --!strict"
assert_not_contains "a --!strict dev module passes" "$out" "luau/dev/tight.luau:1: a dev module opens"
rm "$TMP/luau/dev/loose.luau" "$TMP/luau/dev/bare.luau" "$TMP/luau/dev/cmd/deep.luau"
out="$(lint)"
rc=$?
assert_eq "a tree of strict dev modules exits 0" "$rc" "0" "$out"
rm -r "$TMP/luau"

# A dev module past 4000 lines fails the size step, while 4000 lines and a test file of any size pass
mkdir -p "$TMP/luau/dev" "$TMP/tests/lua"
awk 'BEGIN { print "--!strict"; for (i = 2; i <= 4001; i++) print "" }' >"$TMP/luau/dev/over.luau"
awk 'BEGIN { print "--!strict"; for (i = 2; i <= 4000; i++) print "" }' >"$TMP/luau/dev/edge.luau"
awk 'BEGIN { print "--!strict"; for (i = 2; i <= 4001; i++) print "" }' >"$TMP/tests/lua/big.luau"
out="$(lint)"
rc=$?
assert_eq "a dev module of 4001 lines exits non-zero" "$((rc != 0))" "1" "$out"
assert_contains "a dev module of 4001 lines is named with its count and the fix" "$out" "luau/dev/over.luau: 4001 lines, past the 4000 a dev module may hold, move a cohesive part to a sibling module"
assert_not_contains "a dev module of 4000 lines passes" "$out" "luau/dev/edge.luau: "
assert_not_contains "a test file of 4001 lines passes" "$out" "tests/lua/big.luau: "
rm -r "$TMP/luau" "$TMP/tests/lua"

if command -v stylua >/dev/null 2>&1; then
    mkdir -p "$TMP/luau/dev"
    printf -- '--!strict\nlocal x:number=1\nreturn x\n' >"$TMP/luau/dev/x.luau"
    out="$(lint)"
    rc=$?
    assert_eq "a misformatted luau file exits non-zero" "$((rc != 0))" "1" "$out"
    assert_contains "a misformatted luau file names stylua among the failed checks" "$(printf '%s\n' "$out" | grep 'These checks failed:')" "stylua"
    printf -- '--!strict\nlocal x: number = 1\nreturn x\n' >"$TMP/luau/dev/x.luau"
    out="$(lint)"
    rc=$?
    assert_eq "a luau file with a type annotation in the stylua form passes" "$rc" "0" "$out"
    rm -r "$TMP/luau"
else
    printf 'skip - the luau format check (needs stylua)\n'
fi

if command -v luau-analyze >/dev/null 2>&1; then
    mkdir -p "$TMP/tests/lua"
    printf 'return arg\n' >"$TMP/tests/lua/ok.luau"
    out="$(lint)"
    rc=$?
    assert_eq "a luau file with a global from the definitions file passes" "$rc" "0" "$out"
    assert_contains "a luau file is type-checked" "$out" "> luau-analyze"
    assert_not_contains "a luau file never reaches selene" "$out" "> selene"
    assert_not_contains "a luau file never reaches ast-grep" "$out" "> ast-grep lua"
    rm "$TMP/tests/lua/ok.luau"

    printf 'return no_such_global\n' >"$TMP/tests/lua/bad.luau"
    out="$(lint)"
    rc=$?
    assert_eq "a luau type error exits non-zero" "$((rc != 0))" "1"
    assert_contains "a luau type error is named by luau-analyze" "$out" "tests/lua/bad.luau(1,"
    assert_contains "a luau type error carries luau-analyze's message" "$out" "Unknown global 'no_such_global'"
    rm "$TMP/tests/lua/bad.luau"
else
    printf 'skip - the luau type check (needs luau-analyze)\n'
fi

if command -v selene >/dev/null 2>&1; then
    printf 'local unused = 1\n' >"$TMP/.ci/x.lua"
    out="$(lint)"
    rc=$?
    assert_eq "a lua violation under .ci exits non-zero" "$((rc != 0))" "1"
    assert_contains "a lua violation under .ci is named by selene" "$out" ".ci/x.lua"
    assert_contains "a lua file under .ci gets selene" "$out" "> selene"
    assert_not_contains "a lua file under .ci is never type-checked" "$out" "x.lua(1,"
    rm "$TMP/.ci/x.lua"
    out="$(lint)"
    rc=$?
    assert_eq "the tree passes again once the .ci violation is gone" "$rc" "0" "$out"

    printf 'local value: number = 1\nreturn value\n' >"$TMP/.ci/x.lua"
    out="$(lint)"
    rc=$?
    assert_eq "a luau-only construct under ci fails selene" "$((rc != 0))" "1" "$out"
    assert_contains "a luau-only construct under .ci is named by selene" "$out" ".ci/x.lua"
    rm "$TMP/.ci/x.lua"
else
    printf 'skip - the .dev lua violation (needs selene)\n'
fi

if [ "$fails" -gt 0 ]; then
    printf '\n%d failure(s)\n' "$fails"
    exit 1
fi
printf '\nall lint tests passed\n'

#!/usr/bin/env bash
# Pure-bash tests for .dev/project/fmt.luau, run on scratch files copied into a temp tree so the repo is never formatted.
set -o pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$DIR/../.." && pwd)"
export RIPGREP_CONFIG_PATH=/dev/null
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
DEV="${DEV_BIN:-$REPO/target/debug/dev}"
mkdir -p "$TMP/.dev/lib/devrepo" "$TMP/.dev/commands" "$TMP/.dev/project" "$TMP/.ci"
cp "$REPO/tests/dev/fixtures/project-harness/fmt.luau" "$TMP/.dev/commands/"
cp "$REPO/.dev/project/fmt.luau" "$TMP/.dev/project/"
cp "$REPO/stylua.toml" "$REPO/.luaurc" "$TMP/"
cp "$REPO/.dev/lib/devrepo/checks.luau" "$TMP/.dev/lib/devrepo/"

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

# fmt: run dev fmt on the scratch tree, capturing stdout and stderr together.
fmt() {
    (cd "$TMP" && "$DEV" fmt 2>&1)
}

out="$(fmt)"
rc=$?
assert_eq "a tree with no luau outside .dev and .ci exits 0" "$rc" "0" "$out"

if command -v stylua >/dev/null 2>&1; then
    mkdir -p "$TMP/luau/dev" "$TMP/tests/lua"
    loose='--!strict\nlocal x:number=1\nreturn x\n'
    tight='--!strict\nlocal x: number = 1\nreturn x\n'
    printf '%b' "$loose" >"$TMP/luau/dev/x.luau"
    printf '%b' "$loose" >"$TMP/tests/lua/y.luau"
    printf '%b' "$loose" >"$TMP/.dev/z.luau"
    printf '%b' "$loose" >"$TMP/.ci/w.luau"
    out="$(fmt)"
    rc=$?
    assert_eq "a misformatted tree exits 0" "$rc" "0" "$out"
    assert_eq "a misformatted file under luau/dev is rewritten" "$(cat "$TMP/luau/dev/x.luau")" "$(printf '%b' "$tight")"
    assert_eq "a misformatted file under tests/lua is rewritten" "$(cat "$TMP/tests/lua/y.luau")" "$(printf '%b' "$tight")"
    assert_eq "a misformatted file under .dev is left unchanged" "$(cat "$TMP/.dev/z.luau")" "$(printf '%b' "$loose")"
    assert_eq "a misformatted file under .ci is left unchanged" "$(cat "$TMP/.ci/w.luau")" "$(printf '%b' "$loose")"

    printf -- '--!strict\nlocal = = 1\n' >"$TMP/luau/dev/bad.luau"
    out="$(fmt)"
    rc=$?
    assert_eq "a luau file stylua cannot parse exits non-zero" "$((rc != 0))" "1" "$out"
    case "$out" in
    *luau/dev/bad.luau*) named=1 ;;
    *) named=0 ;;
    esac
    assert_eq "a luau file stylua cannot parse is named in the output" "$named" "1" "$out"
    rm "$TMP/luau/dev/bad.luau"
else
    printf 'skip - the luau format cases (need stylua)\n'
fi

if [ "$fails" -gt 0 ]; then
    printf '\n%d failure(s)\n' "$fails"
    exit 1
fi
printf '\nall fmt tests passed\n'

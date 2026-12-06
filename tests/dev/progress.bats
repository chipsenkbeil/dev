#!/usr/bin/env bats

load pty

FIXTURE="${BATS_TEST_DIRNAME}/../native/fixtures/progress.luau"

setup() {
    require_pty
    OUT="$BATS_TEST_TMPDIR/out"
}

in_pty() {
    local inner="$BATS_TEST_TMPDIR/inner.sh"
    {
        printf 'dev %s -l %q %q\n' "${2:-}" "$FIXTURE" "$1"
        printf 'echo $? >"%s"\n' "$OUT.status"
    } >"$inner"
    pty_run "" 1 1 "$inner" "" "$OUT.status" >"$OUT.pty"
}

marked() {
    tr -d '\r' <"$OUT.pty" | sed 's/\x1b\[2K/<E>/g'
}

@test "a step on a terminal draws one erased line and ends with one final line" {
    in_pty steps
    [ "$(cat "$OUT.status")" = 0 ]
    marked | grep -qE '^<E>copy  \[#*\.*\]  [0-9]+%'
    [ "$(marked | grep -c '<E>copy: 3 in ')" = 1 ]
}

@test "a line printed during a step clears the live line first and the line comes back after" {
    in_pty say
    [ "$(cat "$OUT.status")" = 0 ]
    marked | sed -n 1p | grep -qE '^<E>copy  \[.*<E>hello$'
    marked | sed -n 2p | grep -qE '^<E>copy  \['
    marked | grep -qF '<E>copy: 3 B in '
}

@test "-q draws no live line and still ends with the final line" {
    in_pty steps -q
    [ "$(cat "$OUT.status")" = 0 ]
    [ "$(marked | grep -c 'copy  \[')" = 0 ]
    [ "$(marked | grep -c 'copy: 3 in ')" = 1 ]
}

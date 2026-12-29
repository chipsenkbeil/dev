#!/usr/bin/env bash
# Tests for the accounting of .dev/project/test.luau, run through dev on a scratch tree of fake suites.
set -o pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$DIR/../.." && pwd)"
DEV="${DEV_BIN:-$REPO/target/debug/dev}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

if ! command -v bats >/dev/null 2>&1; then
    printf 'skip - the test command needs bats\n'
    exit 3
fi

fails=0

assert_eq() {
    if [ "$2" = "$3" ]; then
        printf 'ok   - %s\n' "$1"
    else
        printf 'FAIL - %s\n       got:  %q\n       want: %q\n' "$1" "$2" "$3"
        fails=$((fails + 1))
    fi
}

assert_line() {
    case $'\n'"$2"$'\n' in
    *$'\n'"$3"$'\n'*) printf 'ok   - %s\n' "$1" ;;
    *)
        printf 'FAIL - %s\n       missing line: %q\n       in:           %q\n' "$1" "$3" "$2"
        fails=$((fails + 1))
        ;;
    esac
}

assert_timed() {
    local line secs found=0
    while IFS= read -r line; do
        case "$line" in
        "$3 in "*s)
            secs="${line#"$3 in "}"
            secs="${secs%s}"
            case "$secs" in
            '' | *[!0-9]*) ;;
            *) found=1 ;;
            esac
            ;;
        esac
    done <<<"$2"
    if [ "$found" = 1 ]; then
        printf 'ok   - %s\n' "$1"
    else
        printf 'FAIL - %s\n       missing line: %q in Ns\n       in:           %q\n' "$1" "$3" "$2"
        fails=$((fails + 1))
    fi
}

assert_not_contains() {
    case "$2" in
    *"$3"*)
        printf 'FAIL - %s\n       unexpected: %q\n' "$1" "$3"
        fails=$((fails + 1))
        ;;
    *) printf 'ok   - %s\n' "$1" ;;
    esac
}

mkdir -p "$TMP/.dev/lib/devrepo" "$TMP/.dev/commands" "$TMP/.dev/project" "$TMP/tests/a"
cp "$REPO/tests/dev/fixtures/project-harness/test.luau" "$TMP/.dev/commands/test.luau"
cp "$REPO/.dev/project/test.luau" "$TMP/.dev/project/test.luau"
cp "$REPO/.dev/lib/devrepo/checks.luau" "$REPO/.dev/lib/devrepo/supervise.luau" "$REPO/.dev/lib/devrepo/suitepath.luau" "$TMP/.dev/lib/devrepo/"
cp "$REPO/.luaurc" "$TMP/"
printf 'exit 0\n' >"$TMP/tests/a/pass_test.sh"
printf 'exit 1\n' >"$TMP/tests/a/fail_test.sh"
printf 'exit 3\n' >"$TMP/tests/a/skip_test.sh"
printf 'exit 4\n' >"$TMP/tests/a/four_test.sh"
printf 'kill -9 $$\n' >"$TMP/tests/a/killed_test.sh"
printf '#!/usr/bin/env bats\n@test "only" { skip "x"; }\n' >"$TMP/tests/a/skips.bats"
printf '#!/usr/bin/env bats\n@test "ok" { true; }\n' >"$TMP/tests/a/runs.bats"

out="$(cd "$TMP" && "$DEV" test 2>&1)"
rc=$?
assert_eq "a failing suite makes dev test exit 1" "$rc" "1"
assert_timed "a passing suite line ends with its seconds" "$out" "PASS tests/a/pass_test.sh"
assert_timed "an exit 1 script is FAIL" "$out" "FAIL tests/a/fail_test.sh"
assert_timed "an exit 3 script is SKIP with its seconds after the reason" "$out" "SKIP tests/a/skip_test.sh (every case skipped)"
assert_timed "an exit 4 script is FAIL" "$out" "FAIL tests/a/four_test.sh"
assert_timed "a script that kills itself is FAIL" "$out" "FAIL tests/a/killed_test.sh"
assert_timed "a bats file whose only case skips is SKIP" "$out" "SKIP tests/a/skips.bats (every case skipped)"
assert_timed "a bats file with a passing case is PASS" "$out" "PASS tests/a/runs.bats"
assert_not_contains "a run of ten suites or fewer prints no slowest list" "$out" "slowest suites"
assert_line "the summary counts every suite" "$out" "2 passed, 3 failed, 2 skipped"
assert_line "a failed run names how to rerun the failed suites" "$out" "Rerun only the failed suites with \`dev --remote test -- PATHS\`:"
assert_line "the failed block lists every failed suite on one line" "$out" "tests/a/fail_test.sh tests/a/four_test.sh tests/a/killed_test.sh"
assert_eq "the failed block is the end of the output" "${out##*$'\n'}" "tests/a/fail_test.sh tests/a/four_test.sh tests/a/killed_test.sh"

rm "$TMP/tests/a/fail_test.sh" "$TMP/tests/a/four_test.sh" "$TMP/tests/a/killed_test.sh"
out="$(cd "$TMP" && "$DEV" test 2>&1)"
rc=$?
assert_eq "no failing suite makes dev test exit 0" "$rc" "0"
assert_line "the summary has no failure" "$out" "2 passed, 0 failed, 2 skipped"
assert_not_contains "a run with no failure prints no failed block" "$out" "Rerun only"

mkdir -p "$TMP/tests/sp"
printf 'exit 1\n' >"$TMP/tests/sp/sp ace_test.sh"
out="$(cd "$TMP" && "$DEV" test tests/sp 2>&1)"
assert_eq "a failed suite path with a space is quoted in the failed block" "${out##*$'\n'}" "'tests/sp/sp ace_test.sh'"
rm -r "$TMP/tests/sp"

out="$(cd "$TMP" && "$DEV" test tests/a/pass_test.sh 2>&1)"
rc=$?
assert_eq "a named suite exits 0" "$rc" "0"
assert_timed "a named suite runs only that suite" "$out" "PASS tests/a/pass_test.sh"
assert_line "a named suite is the only one counted" "$out" "1 passed, 0 failed, 0 skipped"

mkdir -p "$TMP/tests/env"
printf '%s\n' "[ \"\$DEV_FROM\" = checkout ]" >"$TMP/tests/env/from_test.sh"
out="$(cd "$TMP" && DEV_FROM='' "$DEV" test tests/env/from_test.sh 2>&1)"
assert_timed "a suite runs with DEV_FROM=checkout" "$out" "PASS tests/env/from_test.sh"

out="$(cd "$TMP" && "$DEV" test tests/a/pass_test.sh tests/a/runs.bats 2>&1)"
assert_line "two named suites are both counted" "$out" "2 passed, 0 failed, 0 skipped"

out="$(cd "$TMP" && "$DEV" test tests/a 2>&1)"
assert_line "a directory runs every suite under it" "$out" "2 passed, 0 failed, 2 skipped"

out="$(cd "$TMP" && "$DEV" test tests/a/missing_test.sh 2>&1)"
rc=$?
assert_eq "a path that names no suite exits 2" "$rc" "2"
assert_line "a path that names no suite is refused" "$out" "dev test: There is no suite at tests/a/missing_test.sh."

out="$(cd "$TMP" && "$DEV" test ./tests/a/pass_test.sh 2>&1)"
assert_timed "a dot slash path names the same suite as the plain path" "$out" "PASS tests/a/pass_test.sh"

out="$(cd "$TMP" && "$DEV" test tests/a/ 2>&1)"
assert_line "a trailing slash path names the same suite as the plain path" "$out" "2 passed, 0 failed, 2 skipped"

out="$(cd "$TMP" && "$DEV" test -x 2>&1)"
rc=$?
assert_eq "a dash flag is refused with exit 2" "$rc" "2"
assert_line "a dash flag is refused with the unknown flag message" "$out" "dev test: Unknown flag -x."

out="$(cd "$TMP" && "$DEV" test -- -x 2>&1)"
rc=$?
assert_eq "a dash word after the double dash is left to nextest with exit 0" "$rc" "0"
assert_not_contains "a dash word after the double dash runs no suite" "$out" "passed"

out="$(cd "$TMP" && "$DEV" test nomatch 2>&1)"
rc=$?
assert_eq "a bare filter word is left to nextest with exit 0" "$rc" "0"
assert_not_contains "a bare filter word runs no suite" "$out" "passed"

printf 'exit 0\n' >"$TMP/tests/a/sp ace_test.sh"
out="$(cd "$TMP" && "$DEV" test "tests/a/sp ace_test.sh" 2>&1)"
assert_timed "a path with a space is one word" "$out" "PASS tests/a/sp ace_test.sh"
rm "$TMP/tests/a/sp ace_test.sh"

mkdir -p "$TMP/tests/slow"
printf "echo started\nsleep 300 &\necho \$! >\"\$(dirname \"\$0\")/child.pid\"\nwait\n" >"$TMP/tests/slow/hang_test.sh"
printf '# dev-test-timeout: 20\nsleep 3\n' >"$TMP/tests/slow/long_test.sh"
printf 'exit 0\n' >"$TMP/tests/slow/quick_test.sh"
out="$(cd "$TMP" && DEV_TEST_TIMEOUT=2 "$DEV" test tests/slow 2>&1)"
rc=$?
assert_eq "a suite past its limit makes dev test exit 1" "$rc" "1"
assert_line "a suite past its limit is FAIL with the limit" "$out" "FAIL tests/slow/hang_test.sh (timed out after 2s)"
assert_line "a suite past its limit shows what it printed" "$out" "started"
assert_timed "a suite with a longer directive outlives the default" "$out" "PASS tests/slow/long_test.sh"
assert_timed "the other suites still finish" "$out" "PASS tests/slow/quick_test.sh"
assert_not_contains "a timed out line and the rerun line carry no suite time" "$out" "timed out after 2s) in"
assert_not_contains "a timed out suite has no in Ns tail on its FAIL line" "$out" "FAIL tests/slow/hang_test.sh in"
assert_line "the summary counts the timed out suite as failed" "$out" "2 passed, 1 failed, 0 skipped"
assert_line "the failed block lists the timed out suite" "$out" "tests/slow/hang_test.sh"
child="$(cat "$TMP/tests/slow/child.pid" 2>/dev/null)"
case "$child" in
'' | *[!0-9]*) assert_eq "the hanging suite recorded its child pid" "$child" "a pid" ;;
*) printf 'ok   - the hanging suite recorded its child pid\n' ;;
esac
if [ -n "$child" ] && [ "$(ps -o stat= -p "$child" 2>/dev/null | cut -c1)" != Z ] && kill -0 "$child" 2>/dev/null; then
    printf 'FAIL - a timed out suite leaves its child running\n'
    kill -KILL "$child" 2>/dev/null
    fails=$((fails + 1))
else
    printf 'ok   - a timed out suite takes its children with it\n'
fi

out="$(cd "$TMP" && DEV_TEST_TIMEOUT=0 "$DEV" test tests/slow/quick_test.sh 2>&1)"
rc=$?
assert_eq "a zero limit exits 1" "$rc" "1"
assert_line "a zero limit is refused" "$out" "DEV_TEST_TIMEOUT must be a whole number of 1 or more, got 0."

out="$(cd "$TMP" && DEV_TEST_TIMEOUT=abc "$DEV" test tests/slow/quick_test.sh 2>&1)"
assert_line "a word for a limit is refused" "$out" "DEV_TEST_TIMEOUT must be a whole number of 1 or more, got abc."

mkdir -p "$TMP/tests/dir"
printf '# dev-test-timeout: 0\nexit 0\n' >"$TMP/tests/dir/zero_test.sh"
out="$(cd "$TMP" && "$DEV" test tests/dir/zero_test.sh 2>&1)"
rc=$?
assert_eq "a zero directive exits 1" "$rc" "1"
assert_line "a zero directive is refused with the suite name" "$out" "The dev-test-timeout of tests/dir/zero_test.sh must be a whole number of 1 or more, got 0."

rm "$TMP/tests/dir/zero_test.sh"
printf '%s\n' '#' '#' '#' '#' '#' '#' '#' '#' '#' '#' '#' '#' '#' '#' '#' '#' '#' '#' '#' '#' '# dev-test-timeout: 20' 'sleep 4' >"$TMP/tests/dir/late_test.sh"
out="$(cd "$TMP" && DEV_TEST_TIMEOUT=2 "$DEV" test tests/dir/late_test.sh 2>&1)"
assert_line "a directive past line 20 is ignored" "$out" "FAIL tests/dir/late_test.sh (timed out after 2s)"

printf '%s\n' '#' '#' '#' '#' '#' '#' '#' '#' '#' '#' '#' '#' '#' '#' '#' '#' '#' '#' '#' '# dev-test-timeout: 20' 'sleep 4' >"$TMP/tests/dir/edge_test.sh"
out="$(cd "$TMP" && DEV_TEST_TIMEOUT=2 "$DEV" test tests/dir/edge_test.sh 2>&1)"
assert_timed "a directive on line 20 is honoured" "$out" "PASS tests/dir/edge_test.sh"

printf '%s\n' '' '' '' '' '' '' '' '' '' '' '' '' '' '' '' '' '' '' '' '' '# dev-test-timeout: 20' 'sleep 4' >"$TMP/tests/dir/blank_test.sh"
out="$(cd "$TMP" && DEV_TEST_TIMEOUT=2 "$DEV" test tests/dir/blank_test.sh 2>&1)"
assert_line "blank lines count toward the 20 line window" "$out" "FAIL tests/dir/blank_test.sh (timed out after 2s)"

printf -- '-- dev-test-timeout: 20\nsleep 4\n' >"$TMP/tests/dir/dash_test.sh"
out="$(cd "$TMP" && DEV_TEST_TIMEOUT=2 "$DEV" test tests/dir/dash_test.sh 2>&1)"
assert_timed "a dash directive is honoured" "$out" "PASS tests/dir/dash_test.sh"

out="$(cd "$TMP" && DEV_TEST_TIMEOUT='' "$DEV" test tests/slow/quick_test.sh 2>&1)"
assert_timed "an empty limit means the default" "$out" "PASS tests/slow/quick_test.sh"
for bad in -1 1.5; do
    out="$(cd "$TMP" && DEV_TEST_TIMEOUT=$bad "$DEV" test tests/slow/quick_test.sh 2>&1)"
    assert_line "the limit $bad is refused" "$out" "DEV_TEST_TIMEOUT must be a whole number of 1 or more, got $bad."
done

mkdir -p "$TMP/pool" "$TMP/tests/pool"
for n in 1 2 3 4 5 6; do
    printf "P=%q\ntouch \"\$P/run.\$\$\"\nsleep 1\nls \"\$P\" | grep -c '^run\\\\.' >>\"\$P/counts\"\nrm \"\$P/run.\$\$\"\n" "$TMP/pool" >"$TMP/tests/pool/s${n}_test.sh"
done

pool_width() {
    rm -f "$TMP/pool/counts"
    (cd "$TMP" && env "$@" "$DEV" test tests/pool >/dev/null 2>&1)
    sort -n "$TMP/pool/counts" | tail -n 1
}

assert_eq "ci cpus sizes the pool at one and a half suites per cpu" "$(pool_width -u DEV_TEST_JOBS CI_CPUS=4)" "6"
assert_eq "dev test jobs overrides the pool ratio" "$(pool_width DEV_TEST_JOBS=1 CI_CPUS=4)" "1"
mkdir -p "$TMP/stub"
printf '#!/bin/sh\necho 2\n' >"$TMP/stub/nproc"
printf '#!/bin/sh\necho 2\n' >"$TMP/stub/sysctl"
chmod 755 "$TMP/stub/nproc" "$TMP/stub/sysctl"
assert_eq "with no CI_CPUS the pool is the core count" "$(pool_width -u DEV_TEST_JOBS -u CI_CPUS "PATH=$TMP/stub:$PATH")" "2"
for bad in 0 x 1.5 -2 ''; do
    assert_eq "CI_CPUS of '$bad' falls back to the core count" "$(pool_width -u DEV_TEST_JOBS "CI_CPUS=$bad" "PATH=$TMP/stub:$PATH")" "2"
done

pool_line() {
    (cd "$TMP" && env "$@" "$DEV" test tests/a/pass_test.sh tests/a/runs.bats 2>&1)
}

assert_line "the run says how many suites run at a time under DEV_TEST_JOBS" "$(pool_line DEV_TEST_JOBS=3 CI_CPUS=5)" "Running 2 suites, 3 at a time, set by DEV_TEST_JOBS."
assert_line "the run says how many suites run at a time under CI_CPUS" "$(pool_line -u DEV_TEST_JOBS CI_CPUS=4)" "Running 2 suites, 6 at a time, set by CI_CPUS."
assert_line "an odd CI_CPUS rounds the pool down" "$(pool_line -u DEV_TEST_JOBS CI_CPUS=3)" "Running 2 suites, 4 at a time, set by CI_CPUS."
assert_line "the run says how many suites run at a time under the core count" "$(pool_line -u DEV_TEST_JOBS -u CI_CPUS "PATH=$TMP/stub:$PATH")" "Running 2 suites, 2 at a time, set by the core count."
out="$(cd "$TMP" && DEV_TEST_JOBS=1 "$DEV" test tests/a/pass_test.sh 2>&1)"
assert_line "the run says how many suites run at a time for one suite" "$out" "Running 1 suite, 1 at a time, set by DEV_TEST_JOBS."
assert_eq "the pool line comes before the first suite" "${out%%$'\n'*}" "Running 1 suite, 1 at a time, set by DEV_TEST_JOBS."

mkdir -p "$TMP/tests/many"
for n in 1 2 3 4 5 6 7 8; do
    printf 'exit 0\n' >"$TMP/tests/many/q${n}_test.sh"
done
printf 'sleep 1\n' >"$TMP/tests/many/mid_test.sh"
printf 'sleep 3\n' >"$TMP/tests/many/slow_test.sh"
out="$(cd "$TMP" && DEV_TEST_JOBS=11 "$DEV" test tests/many 2>&1)"
assert_not_contains "a run of exactly ten suites prints no slowest list" "$out" "slowest suites"
printf 'exit 0\n' >"$TMP/tests/many/q9_test.sh"
out="$(cd "$TMP" && DEV_TEST_JOBS=11 "$DEV" test tests/many 2>&1)"
slowest="$(printf '%s\n' "$out" | grep -A10 '^The 10 slowest suites:$' | tail -n +2)"
names="$(printf '%s\n' "$slowest" | sed 's/ in [0-9]*s$//' | tr '\n' ' ')"
assert_eq "a full run ends with its ten slowest suites, slowest first" "$names" "tests/many/slow_test.sh tests/many/mid_test.sh tests/many/q1_test.sh tests/many/q2_test.sh tests/many/q3_test.sh tests/many/q4_test.sh tests/many/q5_test.sh tests/many/q6_test.sh tests/many/q7_test.sh tests/many/q8_test.sh "
case "$(printf '%s\n' "$slowest" | sed -n 1p)" in
'tests/many/slow_test.sh in '[3-9]s | 'tests/many/slow_test.sh in '[1-9][0-9]s) printf 'ok   - the slowest suite shows at least its sleep in seconds\n' ;;
*)
    printf 'FAIL - the slowest suite shows at least its sleep in seconds\n       got: %q\n' "$slowest"
    fails=$((fails + 1))
    ;;
esac
assert_line "the tally of a long run still counts every suite" "$out" "11 passed, 0 failed, 0 skipped"
rm -r "$TMP/tests/many"

mkdir -p "$TMP/tests/stubborn"
printf "trap '' TERM\nsleep 300 &\necho \$! >\"\$(dirname \"\$0\")/child.pid\"\nwait\n" >"$TMP/tests/stubborn/trap_test.sh"
out="$(cd "$TMP" && DEV_TEST_TIMEOUT=2 "$DEV" test tests/stubborn 2>&1)"
assert_line "a suite that ignores TERM is still stopped" "$out" "FAIL tests/stubborn/trap_test.sh (timed out after 2s)"
child="$(cat "$TMP/tests/stubborn/child.pid" 2>/dev/null)"
case "$child" in
'' | *[!0-9]*) assert_eq "the stubborn suite recorded its child pid" "$child" "a pid" ;;
*)
    printf 'ok   - the stubborn suite recorded its child pid\n'
    if [ "$(ps -o stat= -p "$child" 2>/dev/null | cut -c1)" != Z ] && kill -0 "$child" 2>/dev/null; then
        printf 'FAIL - a suite that ignores TERM leaves its child running\n'
        kill -KILL "$child" 2>/dev/null
        fails=$((fails + 1))
    else
        printf 'ok   - a suite that ignores TERM is killed with its children\n'
    fi
    ;;
esac

REAL="$TMP/real"
mkdir -p "$REAL/.dev/lib/devrepo" "$REAL/.dev/commands" "$REAL/.dev/project" "$REAL/tests/a" "$REAL/stub"
cp "$REPO/.dev/commands/test.luau" "$REAL/.dev/commands/test.luau"
cp "$REPO/.dev/project/test.luau" "$REAL/.dev/project/test.luau"
cp "$REPO/.dev/lib/devrepo/checks.luau" "$REPO/.dev/lib/devrepo/supervise.luau" "$REPO/.dev/lib/devrepo/suitepath.luau" "$REAL/.dev/lib/devrepo/"
cp "$REPO/.luaurc" "$REAL/"
printf 'exit 0\n' >"$REAL/tests/a/pass_test.sh"
cat >"$REAL/stub/cargo" <<'EOF'
#!/bin/sh
for arg in "$@"; do
    [ "$arg" = "--no-tests=pass" ] && exit 0
done
[ -n "$FAKE_CARGO_LOG" ] && echo "$*" >>"$FAKE_CARGO_LOG"
case "$*" in
*every_native_suite_should_pass*) exit "${FAKE_NATIVE_EXIT:-0}" ;;
esac
[ "$1 $2" = "nextest run" ] && exit "${FAKE_NEXTEST_EXIT:-0}"
[ "$1 $2" = "test --doc" ] && exit "${FAKE_DOC_EXIT:-0}"
exit 0
EOF
chmod 755 "$REAL/stub/cargo"

BARE="$TMP/bare"
mkdir -p "$BARE/.dev/lib/devrepo" "$BARE/.dev/commands" "$BARE/stub"
cp "$REAL/.dev/commands/test.luau" "$BARE/.dev/commands/test.luau"
cp "$REAL/.dev/lib/devrepo/checks.luau" "$REAL/.dev/lib/devrepo/supervise.luau" "$BARE/.dev/lib/devrepo/"
cp "$REAL/.luaurc" "$BARE/"
cp "$REAL/stub/cargo" "$BARE/stub/cargo"

real_dev() {
    (cd "${ROOT:-$REAL}" && env "PATH=${ROOT:-$REAL}/stub:$PATH" "$@" "$DEV" test "${WORDS[@]}" 2>&1)
}

WORDS=(nomatch)
out="$(real_dev FAKE_NEXTEST_EXIT=4)"
rc=$?
assert_eq "a filter that selects no nextest test and no suite exits 1" "$rc" "1"
assert_eq "an empty filter ends on the line that says nothing matched" "${out##*$'\n'}" "The filter matched nothing. Nextest filters by test name, so name a test or give a suite path."

WORDS=(tests/a/pass_test.sh)
out="$(real_dev FAKE_NEXTEST_EXIT=4)"
rc=$?
assert_eq "a filter that selects only a suite passes" "$rc" "0"
assert_timed "a filter that selects only a suite runs it" "$out" "PASS tests/a/pass_test.sh"

WORDS=(tests/a/pas_test.sh)
out="$(real_dev FAKE_NEXTEST_EXIT=0)"
rc=$?
assert_eq "a missing suite path is refused with exit 2" "$rc" "2"
assert_line "a near-miss suite path is refused by name with no suggestion" "$out" "There is no suite at tests/a/pas_test.sh."

WORDS=(-- -j 1 nomatch tests/a/gone_test.sh)
out="$(real_dev FAKE_NEXTEST_EXIT=0)"
rc=$?
assert_eq "a missing path among filters and flags still exits 2" "$rc" "2"
assert_line "a far path gets no suggestion" "$out" "There is no suite at tests/a/gone_test.sh."

WORDS=(./tests/gone/)
out="$(real_dev FAKE_NEXTEST_EXIT=0)"
rc=$?
assert_eq "a missing folder written with dot slash and a trailing slash exits 2" "$rc" "2"
assert_line "a missing folder is named as written" "$out" "There is no suite at ./tests/gone/."

WORDS=(somename)
out="$(real_dev FAKE_NEXTEST_EXIT=0)"
rc=$?
assert_eq "a filter that selects only nextest tests passes" "$rc" "0"
assert_not_contains "a filter that selects only nextest tests prints no failure" "$out" "matched nothing"

WORDS=(somename)
out="$(real_dev FAKE_NEXTEST_EXIT=100)"
rc=$?
assert_eq "a failing nextest filter keeps its exit code" "$rc" "100"

WORDS=(somename)
out="$(real_dev FAKE_NEXTEST_EXIT=0 FAKE_DOC_EXIT=7 "FAKE_CARGO_LOG=$TMP/cargo.log")"
rc=$?
assert_eq "a failing doctest step keeps its exit code" "$rc" "7"
assert_line "a filter word reaches the doctest step after nextest" "$(cat "$TMP/cargo.log")" "test --doc --all-features -- somename"

printf 'exit 0\n' >"$REAL/tests/a/other_test.sh"
WORDS=(tests/a/pass_test.sh tests/a/other_test.sh)
out="$(real_dev FAKE_NEXTEST_EXIT=4 FAKE_DOC_EXIT=7 "FAKE_CARGO_LOG=$TMP/paths.log")"
rc=$?
assert_eq "a filtered run naming only suite paths passes" "$rc" "0"
cargo_ran=ran
[[ -e "$TMP/paths.log" ]] || cargo_ran=skipped
assert_eq "a filtered run naming only suite paths skips nextest and the doctest step" "$cargo_ran" "skipped"

WORDS=()
out="$(real_dev FAKE_NEXTEST_EXIT=4)"
rc=$?
assert_eq "an unfiltered run with no nextest test keeps its exit code" "$rc" "4"

WORDS=(nomatch)
out="$(ROOT="$BARE" real_dev FAKE_NEXTEST_EXIT=4)"
rc=$?
assert_eq "a filter that matches no nextest test keeps its exit code without a project module" "$rc" "4"

NATIVE="$TMP/native"
cp -R "$REAL" "$NATIVE"
printf '[package]\nname = "scratch"\n' >"$NATIVE/Cargo.toml"

WORDS=()
out="$(ROOT="$NATIVE" real_dev "FAKE_CARGO_LOG=$TMP/native.log")"
rc=$?
assert_eq "an unfiltered run with a Cargo.toml passes when the native suites pass" "$rc" "0"
assert_line "an unfiltered run with a Cargo.toml runs the native suites on the default features" "$(cat "$TMP/native.log")" "nextest run --locked every_native_suite_should_pass"
assert_timed "an unfiltered run with a Cargo.toml still runs the suites" "$out" "PASS tests/a/pass_test.sh"

WORDS=()
out="$(ROOT="$NATIVE" real_dev FAKE_NATIVE_EXIT=5)"
rc=$?
assert_eq "a failing native suite run ends the run with its exit code" "$rc" "5"
assert_not_contains "a failing native suite run starts no suite" "$out" "PASS"

WORDS=(tests/a/pass_test.sh)
out="$(ROOT="$NATIVE" real_dev FAKE_NATIVE_EXIT=5 "FAKE_CARGO_LOG=$TMP/named.log")"
rc=$?
assert_eq "a run naming a suite path skips the native suites" "$rc" "0"
assert_not_contains "a run naming a suite path never calls the native suites" "$(cat "$TMP/named.log")" "every_native_suite_should_pass"

WORDS=(-- Cargo.toml tests/a/pass_test.sh -j 1)
out="$(ROOT="$NATIVE" real_dev "FAKE_CARGO_LOG=$TMP/manifest.log")"
rc=$?
assert_eq "a run naming the manifest beside a suite path passes" "$rc" "0"
steps="$(cat "$TMP/manifest.log")"
assert_line "a run naming the manifest starts the cargo steps of an unfiltered run: nextest keeps its flags and no filter word" "$steps" "nextest run --all-features -j 1"
assert_line "a run naming the manifest starts the cargo steps of an unfiltered run: every doctest" "$steps" "test --doc --all-features"
assert_line "a run naming the manifest starts the cargo steps of an unfiltered run: the native suites on the default features" "$steps" "nextest run --locked every_native_suite_should_pass"
assert_timed "a run naming the manifest starts only the suites its paths name: the named suite runs" "$out" "PASS tests/a/pass_test.sh"
assert_not_contains "a run naming the manifest starts only the suites its paths name: no other suite runs" "$out" "PASS tests/a/other_test.sh"

WORDS=(Cargo.toml)
out="$(ROOT="$NATIVE" real_dev "FAKE_CARGO_LOG=$TMP/alone.log")"
rc=$?
assert_eq "a run naming only the manifest passes" "$rc" "0"
assert_line "a run naming only the manifest still runs the native suites" "$(cat "$TMP/alone.log")" "nextest run --locked every_native_suite_should_pass"
assert_not_contains "a run naming only the manifest starts no suite" "$out" "PASS"

WORDS=(Cargo.toml)
out="$(ROOT="$NATIVE" real_dev FAKE_NEXTEST_EXIT=4)"
rc=$?
assert_eq "a run naming the manifest fails when nextest finds no test" "$rc" "4"

mkdir -p "$NATIVE/tests/native" "$NATIVE/docs"
printf 'return nil\n' >"$NATIVE/tests/native/probe_test.luau"
printf '# A page\n' >"$NATIVE/docs/page.md"
cat >"$TMP/narrow_words.luau" <<'EOF'
local select = require("@dev/board/select")
local argv = select.narrow(".", { "dev", "--remote", "test" }, function(): { string }
    return { "docs/page.md" }
end)
print(table.concat(argv, " ", 5))
EOF
narrowed="$(cd "$NATIVE" && "$DEV" -l "$TMP/narrow_words.luau" 2>&1)"
assert_eq "narrowing a touched docs page in a project with a native suite names the manifest first" "${narrowed%% *}" "Cargo.toml"
read -r -a WORDS <<<"$narrowed"
out="$(ROOT="$NATIVE" real_dev FAKE_NEXTEST_EXIT=101)"
rc=$?
assert_eq "a failing Rust test fails the row narrowing gives a touched docs page" "$rc" "101"
assert_not_contains "a failing Rust test fails the row narrowing gives a touched docs page before any suite runs" "$out" "PASS"

out="$(ROOT="$NATIVE" real_dev FAKE_NATIVE_EXIT=5)"
rc=$?
assert_eq "a failing native suite fails the row narrowing gives a touched docs page" "$rc" "5"
assert_not_contains "a failing native suite fails the row narrowing gives a touched docs page before any suite runs" "$out" "PASS"

WORDS=(-- -j 1 Cargo.toml)
out="$(ROOT="$NATIVE" real_dev "FAKE_CARGO_LOG=$TMP/flagfirst.log")"
rc=$?
assert_eq "a run with a flag before the manifest passes" "$rc" "0"
assert_line "a flag with its value before the manifest stays on the nextest call" "$(cat "$TMP/flagfirst.log")" "nextest run --all-features -j 1"

if [ "$fails" -gt 0 ]; then
    printf '\n%d failure(s)\n' "$fails"
    exit 1
fi
printf '\nall test command tests passed\n'

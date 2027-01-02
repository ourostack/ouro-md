#!/usr/bin/env bash
#
# Runs `swift test`, records per-test timings, annotates the slowest tests on
# GitHub Actions, and fails when any individual XCTest exceeds the configured
# budget. This catches "one test quietly ate a minute" regressions before they
# become normal.
#
# GitHub's free macOS runners sometimes stall one WebKit test for a minute while
# every other test runs at normal speed. A test over budget in the suite run is
# therefore timed once more on its own, from the already-built bundle, with its
# coverage profile written to a throwaway path. It fails the budget only if it
# is still over (or fails) on its own: a real slowdown repeats, a runner stall
# does not. A test that skips itself on its own, as some do when the runner keeps
# their window hidden, counts by its time too, and the warning says it skipped.
# The stall seen is one test per run, so when more than
# OURO_TEST_STALL_RETRY_MAX (default 2) tests are over budget nothing is retried:
# that is a slowdown, not a stall. OURO_TEST_STALL_RETRY=0 turns the retry off.
#
# CI splits the suite over two jobs. OURO_TEST_SHARE=typing runs the classes that open the editor's page, which mostly
# wait for it: each class in a process of its own, OURO_TEST_JOBS (default 3) at a time. A class with more than
# OURO_TEST_PART (default 12) tests runs in parts, so one long class can't hold up the job. OURO_TEST_SHARE=rest runs every
# other test. typing_classes below picks the classes by what their files say, so a new one needs no list. Without a share
# the whole suite runs, one test after another.
set -euo pipefail

self="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/$(basename "${BASH_SOURCE[0]}")"
cd "$(dirname "$self")/.."

tests_dir="${OURO_TEST_SOURCES:-Tests/OuroMDTests}"

# Test classes that open the editor's page, the longest file first because it tends to take the longest. Left out is any
# that would disturb a test running beside it: one that comes to the front, puts a window on the screen, or saves a theme or text size.
typing_classes() {
  local file
  grep -lE 'EditorWebView\(model' "$tests_dir"/*.swift | while IFS= read -r file; do
    grep -qE 'NSApp\.activate|NSScreen\.main|\.setTheme\(id|\.setTextScale\(' "$file" || wc -c "$file"
  done | sort -rn | awk '{ print $2 }' | while IFS= read -r file; do
    sed -nE 's/^(@MainActor )?(final )?class ([A-Za-z0-9_]+) *: *XCTestCase.*/\3/p' "$file"
  done
}

# What to run side by side, one line each: a name, a tab, and what xctest should run. Reads the names of all tests, as
# `swift test list` writes them. Classes that use the clipboard share a line, so they run one after another. That line goes
# first, because it can't be split; the others fill in beside it. A long class is dealt out over several lines, like cards, so
# that slow tests that sit together in the file don't end up in the same part.
typing_queue() {
  local class tests clipboard="" others=""
  tests="$(cat)"
  while IFS= read -r class; do
    if grep -lE "class ${class} *:" "$tests_dir"/*.swift | xargs grep -q 'NSPasteboard\.general'; then
      clipboard="${clipboard:+$clipboard,}OuroMDTests.${class}"
    else
      others="${others}$(awk -v class="OuroMDTests.${class}" -v most="${OURO_TEST_PART:-12}" '
        index($0, class "/") == 1 { test[n++] = $0 }
        END {
          if (n <= most) { print class "\t" class; exit }
          parts = int((n + most - 1) / most)
          for (i = 0; i < n; i++) part[i % parts] = part[i % parts] (i < parts ? "" : ",") test[i]
          for (i = 0; i < parts; i++) print class " part " i + 1 " of " parts "\t" part[i]
        }' <<< "$tests")"$'\n'
    fi
  done < <(typing_classes)
  [[ -z "$clipboard" ]] || printf '%s\t%s\n' "$clipboard" "$clipboard"
  printf '%s' "$others"
}

# Xcode 27 builds one bundle per test target; Xcode 26 builds one combined bundle.
# Newest first, so a stale bundle from another toolchain is not picked.
test_bundle() {
  find .build -type d \( -name "$1.xctest" -o -name '*PackageTests.xctest' \) ! -path '*dSYM*' -exec ls -dt {} + 2>/dev/null | head -1
}

if [[ "${1:-}" == "--run-line" ]]; then
  # One line of the queue: run_typing_share calls this.
  number="$2" bundle="$3" logs="$4" started="$SECONDS" status=0
  IFS=$'\t' read -r name selected < <(sed -n "${number}p" "$logs/queue.tsv")
  out="$logs/${name//[, ]/-}.log"
  xcrun xctest -XCTest "$selected" "$bundle" > "$out" 2>&1 || status=$?
  # A class or test that is gone would otherwise pass without running.
  IFS=, read -r -a each <<< "$selected"
  for item in "${each[@]}"; do
    case "$item" in
      */*) case_line="Test Case '-[${item%%/*} ${item#*/}]'" ;;
      *) case_line="Test Case '-[${item} " ;;
    esac
    if ! grep -qF -- "$case_line" "$out"; then
      echo "error: ${item} ran no tests" >> "$out"
      status=1
    fi
  done
  echo "==> ${name}: $([[ "$status" -eq 0 ]] && echo passed || echo "FAILED (exit $status)") in $((SECONDS - started)) s"
  [[ "$status" -eq 0 ]] || exit 1
  exit 0
fi

if [[ "${1:-}" == "--selftest" ]]; then
  # Drives this script against stub `swift` and `xcrun` commands, so the
  # budget and stall-retry rules are checked without building anything.
  work="$(mktemp -d "${TMPDIR:-/tmp}/ouro-test-budget-selftest.XXXXXX")"
  mkdir -p "$work/bin" "$work/OuroMDTests.xctest"
  cat > "$work/bin/swift" <<'STUB'
#!/usr/bin/env bash
if [[ "$1 $2" == "test list" ]]; then
  echo "OuroMDTests.TypingTests/testTyping"
  for number in $(seq "${STUB_LONG_TESTS:-1}"); do echo "OuroMDTests.LongTypingTests/test$number"; done
  exit "${STUB_LIST_STATUS:-0}"
fi
echo "swift arguments: $*"
[[ -z "${STUB_NO_TESTS:-}" ]] || exit 0
echo "Test Case '-[OuroMDTests.FastTests testQuick]' passed (0.100 seconds)."
echo "Test Case '-[OuroMDTests.PrintTests testStalls]' passed (${STUB_FIRST_SECONDS:-66.000} seconds)."
for extra in ${STUB_ALSO_SLOW:-}; do
  echo "Test Case '-[OuroMDTests.PrintTests ${extra}]' passed (30.000 seconds)."
done
exit "${STUB_SWIFT_STATUS:-0}"
STUB
  cat > "$work/bin/xcrun" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$STUB_XCRUN_CALLS"
[[ "$1" == "xctest" && "$2" == "-XCTest" ]] || exit 64
if [[ "$3" != OuroMDTests.PrintTests/* ]]; then
  for item in ${3//,/ }; do
    [[ "$item" != "${STUB_EMPTY_CLASS:-}" ]] || continue
    [[ "$item" == */* ]] || item="$item/testTyping"
    echo "Test Case '-[${item%%/*} ${item#*/}]' passed (1.000 seconds)."
  done
  [[ "$3" != "${STUB_FAILING_CLASS:-}" ]] || exit 1
  exit 0
fi
[[ "$3" == OuroMDTests.PrintTests/test* ]] || exit 64
[[ "$LLVM_PROFILE_FILE" == *ouro-test-budget-retry* ]] || exit 65
test="${3#*/}"
[[ "${STUB_RETRY_RESULT:-passed}" != crash ]] || exit 134
seconds="${STUB_RETRY_SECONDS:-2.000}"
# testSlowAlone is genuinely slow: it is over budget on its own too.
[[ "$test" != testSlowAlone ]] || seconds=30.000
echo "Test Case '-[OuroMDTests.PrintTests ${test}]' ${STUB_RETRY_RESULT:-passed} (${seconds} seconds)."
[[ "${STUB_RETRY_RESULT:-passed}" != failed ]] || exit 1
exit "${STUB_RETRY_STATUS:-0}"
STUB
  chmod +x "$work/bin/swift" "$work/bin/xcrun"
  failures=0
  expect() {
    local name="$1" want="$2" want_calls="$3" needle="$4" absent="$5"; shift 5
    local calls="$work/$name.calls" out="$work/$name.out" got
    : > "$calls"
    set +e
    env PATH="$work/bin:$PATH" STUB_XCRUN_CALLS="$calls" OURO_TEST_BUNDLE="$work/OuroMDTests.xctest" \
      OURO_TEST_LOG="$work/$name.log" OURO_TEST_TIMINGS="$work/$name.tsv" "$@" \
      "$self" > "$out" 2>&1
    got=$?
    set -e
    local got_calls; got_calls="$(wc -l < "$calls" | tr -d ' ')"
    if [[ "$got" != "$want" || "$got_calls" != "$want_calls" ]] || ! grep -q -- "$needle" "$out" \
      || { [[ -n "$absent" ]] && grep -q -- "$absent" "$out"; }; then
      echo "selftest FAIL $name: exit $got (want $want), retries $got_calls (want $want_calls), needle '$needle', absent '$absent'" >&2
      sed 's/^/    /' "$out" >&2
      failures=$((failures + 1))
    else
      echo "selftest ok   $name"
    fi
  }
  expect within-budget 0 0 "slowest XCTest cases" "budget exceeded" STUB_FIRST_SECONDS=3.000
  expect stall-then-fast-retry 0 1 "isolated retry took 2.000s" "budget exceeded" STUB_RETRY_SECONDS=2.000
  expect slow-again-on-retry 3 1 "budget exceeded" "" STUB_RETRY_SECONDS=25.000
  expect retry-skips-itself-quickly 0 1 "isolated retry took 2.000s (skipped)" "budget exceeded" STUB_RETRY_RESULT=skipped
  expect retry-skips-itself-slowly 3 1 "budget exceeded" "" STUB_RETRY_RESULT=skipped STUB_RETRY_SECONDS=25.000
  expect retry-fails 3 1 "budget exceeded" "" STUB_RETRY_RESULT=failed
  expect retry-crashes-without-a-result 3 1 "on its own: did not pass" "" STUB_RETRY_RESULT=crash
  expect retry-skips-then-crashes 3 1 "on its own: did not pass" "" STUB_RETRY_RESULT=skipped STUB_RETRY_STATUS=134
  expect stall-and-real-slowdown 3 2 "testSlowAlone] (on its own: 30.000)" "testStalls] (on its own" STUB_ALSO_SLOW=testSlowAlone
  expect too-many-over-budget-is-not-a-stall 3 0 "budget exceeded" "isolated retry" STUB_ALSO_SLOW="testB testC"
  expect retry-disabled 3 0 "budget exceeded" "" OURO_TEST_STALL_RETRY=0
  expect swift-failure-keeps-status 1 0 "budget exceeded" "" STUB_SWIFT_STATUS=1
  expect parser-error-fails 1 0 "Traceback" "" OURO_TEST_MAX_SECONDS=abc
  # Made-up test files: two that open the editor's page, two that also use the clipboard, and four that stay in `rest`.
  mkdir "$work/tests"
  write_class() { printf 'final class %s: XCTestCase {\n%s\n}\n' "$1" "$2" > "$work/tests/$1.swift"; }
  page='let host = EditorWebView(model: model)'
  write_class TypingTests "$page"
  write_class LongTypingTests "$page // $(printf 'x%.0s' {1..200})"
  write_class PasteTests "$page; NSPasteboard.general.clearContents()"
  write_class CopyTests "$page; NSPasteboard.general.clearContents() // xxx"
  write_class FrontTests "$page; NSApp.activate()"
  write_class ThemeTests "$page; model.setTheme(id: theme)"
  write_class TextSizeTests "$page; model.setTextScale(2)"
  write_class PlainTests "let x = 1"
  listed="LongTypingTests|CopyTests|PasteTests|TypingTests"
  made_up=(OURO_TEST_SOURCES="$work/tests" STUB_FIRST_SECONDS=3.000)
  expect typing-share-builds-once 0 3 "arguments: build --build-tests$" "arguments: test" "${made_up[@]}" OURO_TEST_SHARE=typing
  expect clipboard-classes-run-in-turn 0 3 "OuroMDTests.CopyTests,OuroMDTests.PasteTests: passed" "" "${made_up[@]}" OURO_TEST_SHARE=typing
  expect failing-class-fails-the-share 1 3 "OuroMDTests.TypingTests: FAILED" "" "${made_up[@]}" OURO_TEST_SHARE=typing STUB_FAILING_CLASS=OuroMDTests.TypingTests
  expect class-without-tests-fails 1 3 "OuroMDTests.PasteTests ran no tests" "" "${made_up[@]}" OURO_TEST_SHARE=typing STUB_EMPTY_CLASS=OuroMDTests.PasteTests
  long=("${made_up[@]}" OURO_TEST_SHARE=typing STUB_LONG_TESTS=5 OURO_TEST_PART=2)
  expect long-class-runs-in-parts 0 5 "OuroMDTests.LongTypingTests part 3 of 3: passed" "LongTypingTests: " "${long[@]}"
  if ! grep -q "LongTypingTests/test1,OuroMDTests.LongTypingTests/test4 " "$work/long-class-runs-in-parts.calls" \
    || [[ "$(grep -o 'LongTypingTests/test[0-9]' "$work/long-class-runs-in-parts.calls" | sort -u | wc -l | tr -d ' ')" != 5 ]]; then
    echo "selftest FAIL long-class-runs-in-parts: not every test was dealt out" >&2
    failures=$((failures + 1))
  fi
  expect test-missing-from-a-part-fails 1 5 "LongTypingTests/test4 ran no tests" "" "${long[@]}" STUB_EMPTY_CLASS=OuroMDTests.LongTypingTests/test4
  expect failed-list-runs-no-class 1 0 "could not list the tests" "passed in" "${made_up[@]}" OURO_TEST_SHARE=typing STUB_LIST_STATUS=1
  expect failed-build-runs-no-class 1 0 "arguments: build" "passed in" "${made_up[@]}" OURO_TEST_SHARE=typing STUB_SWIFT_STATUS=1
  expect rest-share-skips-the-same-classes 0 0 "arguments: test --skip ^OuroMDTests\\\\.(${listed})/" "--filter" "${made_up[@]}" OURO_TEST_SHARE=rest
  expect no-share-runs-everything 0 0 "arguments: test$" "" STUB_FIRST_SECONDS=3.000
  expect unknown-share-fails 2 0 "unknown OURO_TEST_SHARE" "" OURO_TEST_SHARE=half
  expect share-that-runs-nothing-fails 1 0 "ran no tests" "" STUB_NO_TESTS=1 OURO_TEST_SHARE=rest
  [[ "$failures" -eq 0 ]] || { echo "swift-test-budget selftest: $failures failure(s); work dir $work" >&2; exit 1; }
  echo "swift-test-budget selftest passed"
  exit 0
fi

max_seconds="${OURO_TEST_MAX_SECONDS:-20}"
slow_count="${OURO_TEST_SLOW_COUNT:-15}"
log="${OURO_TEST_LOG:-.build/ouro-swift-test.log}"
timings="${OURO_TEST_TIMINGS:-.build/ouro-test-timings.tsv}"

mkdir -p "$(dirname "$log")" "$(dirname "$timings")"

run_typing_share() {
  local logs bundle tests status=0
  logs="$(dirname "$log")/ouro-typing-share"
  swift build --build-tests "$@" || return
  bundle="${OURO_TEST_BUNDLE:-$(test_bundle OuroMDTests)}"
  tests="$(swift test list --skip-build "$@")" || { echo "error: could not list the tests" >&2; return 1; }
  rm -rf "$logs"
  mkdir -p "$logs"
  typing_queue <<< "$tests" > "$logs/queue.tsv"
  [[ -s "$logs/queue.tsv" ]] || { echo "error: found no test class that opens the editor's page" >&2; return 1; }
  seq "$(wc -l < "$logs/queue.tsv")" \
    | xargs -P "${OURO_TEST_JOBS:-3}" -I{} "$self" --run-line {} "$bundle" "$logs" || status=1
  cat "$logs"/*.log
  return "$status"
}

share="^OuroMDTests\\.($(typing_classes | paste -sd '|' -))/"
set +e
case "${OURO_TEST_SHARE:-}" in
  typing)
    echo "==> the classes that open the editor's page, ${OURO_TEST_JOBS:-3} at a time"
    run_typing_share "$@" 2>&1 | tee "$log"
    ;;
  rest | "")
    [[ -z "${OURO_TEST_SHARE:-}" ]] || set -- "$@" --skip "$share"
    echo "==> swift test $*"
    swift test "$@" 2>&1 | tee "$log"
    ;;
  *) echo "error: unknown OURO_TEST_SHARE '${OURO_TEST_SHARE}' (typing or rest)" >&2; exit 2 ;;
esac
swift_status=${PIPESTATUS[0]}
set -e

set +e
python3 - "$log" "$timings" "$max_seconds" "$slow_count" <<'PY'
import re
import sys

log_path, timings_path, max_raw, slow_raw = sys.argv[1:5]
max_seconds = float(max_raw)
slow_count = int(slow_raw)
case_re = re.compile(r"Test Case '([^']+)' (passed|failed) \(([0-9.]+) seconds\)\.")

cases = []
with open(log_path, encoding="utf-8", errors="replace") as fh:
    for line in fh:
        match = case_re.search(line)
        if match:
            cases.append((float(match.group(3)), match.group(1), match.group(2)))

cases.sort(reverse=True)
with open(timings_path, "w", encoding="utf-8") as out:
    out.write("seconds\tstatus\ttest\n")
    for seconds, name, status in cases:
        out.write(f"{seconds:.3f}\t{status}\t{name}\n")

if not cases:
    print("warning: no XCTest case timing lines found in swift test output", file=sys.stderr)
else:
    print()
    print(f"==> slowest XCTest cases (top {min(slow_count, len(cases))})")
    for seconds, name, status in cases[:slow_count]:
        print(f"{seconds:7.3f}s  {status:<6}  {name}")
        if "GITHUB_ACTIONS" in __import__("os").environ:
            print(f"::notice title=Slow XCTest::{seconds:.3f}s {name}")

over = []
for seconds, name, status in cases:
    if seconds > max_seconds and name not in [n for _, n, _ in over]:
        over.append((seconds, name, status))
with open(timings_path + ".over", "w", encoding="utf-8") as out:
    for seconds, name, _ in over:
        out.write(f"{seconds:.3f}\t{name}\n")
if over:
    sys.exit(3)
PY
budget_status=$?
set -e

if [[ "$budget_status" -ne 0 && "$budget_status" -ne 3 ]]; then
  echo "error: could not read XCTest timings (exit $budget_status)" >&2
  [[ "$swift_status" -eq 0 ]] || exit "$swift_status"
  exit "$budget_status"
fi

if [[ -n "${OURO_TEST_SHARE:-}" && "$swift_status" -eq 0 && "$(wc -l < "$timings")" -le 1 ]]; then
  echo "error: the '${OURO_TEST_SHARE}' share ran no tests" >&2
  exit 1
fi

budget_failures=()
if [[ "$budget_status" -eq 3 ]]; then
  retry="${OURO_TEST_STALL_RETRY:-1}"
  # A failing suite is reported as-is; retries are only for timing.
  [[ "$swift_status" -eq 0 ]] || retry=0
  over_count="$(wc -l < "${timings}.over" | tr -d ' ')"
  if [[ "$retry" != 0 && "$over_count" -gt "${OURO_TEST_STALL_RETRY_MAX:-2}" ]]; then
    echo "==> ${over_count} tests are over budget; that is a slowdown, not a runner stall, so none is retried"
    retry=0
  fi
  retry_dir="$(dirname "$timings")/ouro-test-budget-retry"
  while IFS=$'\t' read -r seconds name; do
    [[ -n "$name" ]] || continue
    if [[ "$retry" == 0 ]]; then
      budget_failures+=("${seconds}s > ${max_seconds}s ${name}")
      continue
    fi
    # "-[Module.Class testName]" becomes "Module.Class/testName".
    inner="${name#-[}"; inner="${inner%]}"
    filter="${inner%% *}/${inner#* }"
    module="${filter%%.*}"
    bundle="${OURO_TEST_BUNDLE:-}"
    [[ -n "$bundle" ]] || bundle="$(test_bundle "$module")"
    mkdir -p "$retry_dir"
    retry_log="$retry_dir/$(echo "$filter" | tr '/.' '__').log"
    echo "==> ${name} took ${seconds}s in the suite run; timing it once on its own"
    set +e
    LLVM_PROFILE_FILE="$retry_dir/ouro-test-budget-retry-%p.profraw" \
      xcrun xctest -XCTest "$filter" "$bundle" > "$retry_log" 2>&1
    retry_status=$?
    set -e
    retry_line="$(grep -F "Test Case '${name}'" "$retry_log" | grep -E '(passed|failed|skipped) \([0-9.]+ seconds\)' | tail -1 || true)"
    retry_seconds="$(echo "$retry_line" | sed -nE 's/.*(passed|skipped) \(([0-9.]+) seconds\).*/\2/p')"
    # It can report a result and then crash.
    [[ "$retry_status" -eq 0 ]] || retry_seconds=""
    skipped=""
    [[ "$retry_line" != *"' skipped ("* ]] || skipped=" (skipped)"
    if [[ -n "$retry_seconds" ]] && python3 -c 'import sys; sys.exit(0 if float(sys.argv[1]) <= float(sys.argv[2]) else 1)' "$retry_seconds" "$max_seconds"; then
      echo "isolated retry took ${retry_seconds}s${skipped}; counting the ${seconds}s suite run as a runner stall"
      if [[ -n "${GITHUB_ACTIONS:-}" ]]; then
        echo "::warning title=XCTest runner stall::${name} took ${seconds}s in the suite run and ${retry_seconds}s on its own${skipped}"
      fi
    else
      tail -20 "$retry_log" | sed 's/^/    /' >&2
      budget_failures+=("${seconds}s > ${max_seconds}s ${name} (on its own: ${retry_seconds:-did not pass})")
    fi
  done < "${timings}.over"
fi

if [[ "${#budget_failures[@]}" -gt 0 ]]; then
  echo
  echo "FAIL: XCTest case budget exceeded (${max_seconds}s max)" >&2
  for failure in "${budget_failures[@]}"; do
    echo "::error title=XCTest budget exceeded::${failure}"
    echo "  ${failure}" >&2
  done
fi

if [[ "$swift_status" -ne 0 ]]; then
  exit "$swift_status"
fi
[[ "${#budget_failures[@]}" -eq 0 ]] || exit 3
exit 0

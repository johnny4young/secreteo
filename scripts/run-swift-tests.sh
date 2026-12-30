#!/usr/bin/env bash
# Build once and run XCTest classes in a bounded xctest pool plus Swift Testing in parallel.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
umask 077

test_pid=""
scratch_root=""

# Reached through the EXIT/signal cleanup trap.
# shellcheck disable=SC2329
stop_test() {
  [[ -n "$test_pid" ]] || return 0
  # The test runner leads its own process group, so parallel workers stop with it.
  if kill -0 -- "-$test_pid" 2>/dev/null; then
    kill -TERM -- "-$test_pid" 2>/dev/null || true
    for _attempt in {1..250}; do
      kill -0 -- "-$test_pid" 2>/dev/null || break
      (( _attempt % 25 )) || kill -TERM -- "-$test_pid" 2>/dev/null || true
      sleep 0.02
    done
    if kill -0 -- "-$test_pid" 2>/dev/null; then
      kill -KILL -- "-$test_pid" 2>/dev/null || true
    fi
  fi
  wait "$test_pid" 2>/dev/null || true
  test_pid=""
}

# Registered as the process cleanup trap below.
# shellcheck disable=SC2329
cleanup() {
  stop_test
  if [[ -n "$scratch_root" && -s "$scratch_root/swift-testing.log" ]]; then
    echo "Swift Testing output before the stop:"
    tail -n 200 "$scratch_root/swift-testing.log"
  fi
  if [[ -n "$scratch_root" && -d "$scratch_root" ]]; then
    rm -rf -- "$scratch_root"
  fi
}

interrupted=""

defer_signals() {
  trap 'interrupted=129' HUP
  trap 'interrupted=130' INT
  trap 'interrupted=143' TERM
}

honor_signals() {
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM
  [[ -z "$interrupted" ]] || exit "$interrupted"
}

trap cleanup EXIT
honor_signals

default_workers() {
  # Hosted CI runners expose 3 vCPUs; local Apple Silicon Macs scale wider.
  case "${CI:-}" in
    ""|0|false|FALSE|no|NO) ;;
    *)
      echo 3
      return
      ;;
  esac
  local cpus
  cpus="$(sysctl -n hw.ncpu 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 3)"
  if [[ ! "$cpus" =~ ^[0-9]+$ ]] || (( 10#$cpus < 1 )); then
    echo 3
  elif (( 10#$cpus <= 3 )); then
    echo "$((10#$cpus))"
  elif (( 10#$cpus <= 5 )); then
    echo 3
  elif (( 10#$cpus - 2 > 8 )); then
    echo 8
  else
    echo "$((10#$cpus - 2))"
  fi
}

workers="${SECRETEO_SWIFT_TEST_WORKERS:-$(default_workers)}"
case "$workers" in
  ''|*[!0-9]*)
    echo "SECRETEO_SWIFT_TEST_WORKERS must be an integer." >&2
    exit 64
    ;;
esac
if (( workers < 1 || workers > 32 )); then
  echo "SECRETEO_SWIFT_TEST_WORKERS must be within 1...32." >&2
  exit 64
fi

scratch_root="$(mktemp -d "${TMPDIR:-/tmp}/secreteo-swift-tests.XXXXXX")"

run_tests() {
  # Targeted runs keep plain swift test semantics.
  local argument
  for argument in "$@"; do
    case "$argument" in
      --filter|--filter=*|--skip|--skip=*|--specifier|-s|--parallel|--no-parallel|list)
        swift test "$@"
        return
        ;;
    esac
  done
  local build=()
  for argument in "$@"; do
    [[ "$argument" == --skip-build ]] || build+=("$argument")
  done
  if [[ " $* " != *" --skip-build "* ]]; then
    swift build --build-tests ${build[@]+"${build[@]}"} || return
  fi
  local listing="$scratch_root/tests.txt" bin
  swift test list --skip-build ${build[@]+"${build[@]}"} >"$listing" || return
  bin="$(swift build --show-bin-path ${build[@]+"${build[@]}"})" || return

  local xctest_status=0 testing_status=0
  node scripts/run_xctest_pool.mjs --products "$bin" \
    --listing "$listing" --workers "$workers" \
    ${SECRETEO_XCTEST_BATCH_SEED:+--batch-seed "$SECRETEO_XCTEST_BATCH_SEED"} || xctest_status=$?

  if grep -q '(' "$listing"; then
    local testing_log="$scratch_root/swift-testing.log"
    # Unbounded by default: every test starts at once, and its deadlines run while it waits for a core.
    SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH="${SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH:-$((10#$workers * 2))}" \
      swift test --skip-build ${build[@]+"${build[@]}"} --disable-xctest \
      >"$testing_log" 2>&1 || testing_status=$?
    cat "$testing_log"
    if (( testing_status == 0 )) \
        && ! grep -Eq "Test run with [1-9][0-9]* tests? " "$testing_log"; then
      echo "Swift Testing ran no tests for the listed suites." >&2
      testing_status=2
    fi
    rm -f "$testing_log"
  fi

  (( xctest_status == 0 )) || return "$xctest_status"
  return "$testing_status"
}

set +e
defer_signals
set -m
run_tests "$@" &
test_pid=$!
set +m
honor_signals
wait "$test_pid"
test_status=$?
test_pid=""
set -e
exit "$test_status"

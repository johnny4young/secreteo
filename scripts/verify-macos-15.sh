#!/usr/bin/env bash
# Verifies a packaged Release Secreteo DMG on a hosted macOS 15 runner.
# Usage: verify-macos-15.sh <dmg> [sha256-file]
set -euo pipefail

if [[ $# -lt 1 || $# -gt 2 ]]; then
  echo "Usage: $0 <dmg> [sha256-file]" >&2
  exit 64
fi

dmg="$1"
sha256_file="${2:-}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [[ "${RUNNER_ENVIRONMENT:-}" != "github-hosted" ]]; then
  echo "error: verify-macos-15.sh installs into /Applications and runs on hosted runners only" >&2
  exit 1
fi

if [[ ! -f "$dmg" || ! -s "$dmg" ]]; then
  echo "error: missing or empty DMG: $dmg" >&2
  exit 1
fi

if [[ -n "$sha256_file" ]]; then
  if [[ ! -f "$sha256_file" || ! -s "$sha256_file" ]]; then
    echo "error: missing or empty sha256 file: $sha256_file" >&2
    exit 1
  fi
  expected_line="$(head -n 1 "$sha256_file")"
  if [[ ! "$expected_line" =~ ^([0-9a-f]{64})[[:space:]]+(.+)$ ]]; then
    echo "error: malformed sha256 file: $sha256_file" >&2
    exit 1
  fi
  expected_hash="${BASH_REMATCH[1]}"
  expected_name="${BASH_REMATCH[2]}"
  actual_name="$(basename "$dmg")"
  if [[ "$expected_name" != "$actual_name" ]]; then
    echo "error: sha256 filename mismatch: expected $expected_name, got $actual_name" >&2
    exit 1
  fi
  if command -v shasum >/dev/null 2>&1; then
    actual_hash="$(shasum -a 256 "$dmg" | awk '{print $1}')"
  else
    actual_hash="$(sha256sum "$dmg" | awk '{print $1}')"
  fi
  if [[ "$actual_hash" != "$expected_hash" ]]; then
    echo "error: sha256 mismatch for $dmg: expected $expected_hash, got $actual_hash" >&2
    exit 1
  fi
fi

os_version="$(sw_vers -productVersion)"
if [[ ! "$os_version" =~ ^15\. ]]; then
  echo "error: expected macOS 15.x, found $os_version" >&2
  exit 2
fi

sw_vers
xcodebuild -version

project_dir="$ROOT/build/macos15-smoke/project"
results="$ROOT/build/macos15-smoke/results.xcresult"
rm -rf "$ROOT/build/macos15-smoke"
mkdir -p "$project_dir"

work="$(mktemp -d)"
mount="$work/mount"
scratch="$work/scratch"
mkdir -p "$mount" "$scratch"

cleanup() {
  local status=$?
  set +e
  if [[ -n "${mount:-}" && -d "$mount" ]]; then
    hdiutil detach -quiet -force "$mount" 2>/dev/null
  fi
  if [[ "$status" -ne 0 ]]; then
    if [[ -d "$results" ]]; then
      echo "--- macOS 15 smoke xcresult summary" >&2
      xcrun xcresulttool get test-results summary --path "$results" --compact >&2
    fi
    echo "--- Secreteo unified log (last 10m)" >&2
    log show --last 10m --style compact --predicate 'process == "Secreteo"' 2>/dev/null | tail -n 80 >&2
  fi
  pkill -x Secreteo 2>/dev/null
  rm -rf "$work" "$project_dir"
  exit "$status"
}
trap cleanup EXIT

hdiutil attach -quiet -nobrowse -readonly -mountpoint "$mount" "$dmg"
if [[ ! -x "$mount/Secreteo.app/Contents/MacOS/Secreteo" ]]; then
  echo "error: mounted DMG lacks executable Secreteo binary" >&2
  exit 1
fi
if [[ ! -x "$mount/Secreteo.app/Contents/Helpers/secreteo-mcp" ]]; then
  echo "error: mounted DMG lacks executable secreteo-mcp helper" >&2
  exit 1
fi

rm -rf /Applications/Secreteo.app
ditto "$mount/Secreteo.app" /Applications/Secreteo.app
hdiutil detach -quiet "$mount"
mount=""

codesign --verify --deep --strict /Applications/Secreteo.app

mcp_request='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"macos15-smoke","version":"1.0"}}}'
mcp_response="$(printf '%s\n' "$mcp_request" | /Applications/Secreteo.app/Contents/Helpers/secreteo-mcp --db "$scratch/dictations.sqlite")"
python3 - "$mcp_response" <<'PY'
import json
import sys

lines = [line for line in sys.argv[1].splitlines() if line.strip()]
assert len(lines) == 1, f"expected one JSON-RPC response line, got {len(lines)}: {lines!r}"
doc = json.loads(lines[0])
assert doc.get("jsonrpc") == "2.0", doc
assert doc.get("id") == 1, doc
assert "error" not in doc, doc
assert doc.get("result", {}).get("serverInfo", {}).get("name") == "secreteo", doc
PY

ditto "$ROOT/Tests/MacOS15Smoke" "$project_dir"
xcodegen generate --quiet --spec "$project_dir/project.yml" --project "$project_dir"
TEST_RUNNER_SECRETEO_HOSTED_SMOKE=1 xcodebuild \
  -project "$project_dir/MacOS15Smoke.xcodeproj" \
  -scheme MacOS15Smoke \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$work/derived" \
  -parallel-testing-enabled NO \
  -test-timeouts-enabled YES \
  -default-test-execution-time-allowance 120 \
  -resultBundlePath "$results" \
  test

summary_json="$(xcrun xcresulttool get test-results summary --path "$results" --compact)"
python3 - "$summary_json" <<'PY'
import json
import sys

summary = json.loads(sys.argv[1])
expected = {
    "result": "Passed",
    "totalTestCount": 2,
    "passedTests": 2,
    "failedTests": 0,
    "skippedTests": 0,
    "expectedFailures": 0,
}
for key, value in expected.items():
    actual = summary.get(key)
    assert actual == value, f"xcresult summary {key}={actual!r}, expected {value!r}: {summary}"
PY

echo "Verified $(basename "$dmg") on macOS $os_version (2/2 UI smoke tests + secreteo-mcp)."

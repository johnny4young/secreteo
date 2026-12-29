#!/usr/bin/env bash
# Usage: verify-macos-15.sh <dmg>, with its .sha256 beside it.
# Runs the packaged app on the oldest macOS it supports. Hosted runners only, because it replaces
# /Applications/Secreteo.app and writes its real preferences.
set -euo pipefail

[[ $# -eq 1 ]] || { echo "Usage: $0 <dmg>" >&2; exit 64; }
dmg="$1"
[[ "${RUNNER_ENVIRONMENT:-}" == "github-hosted" ]] || { echo "error: hosted runners only" >&2; exit 1; }
[[ -s "$dmg" ]] || { echo "error: no such DMG: $dmg" >&2; exit 1; }
[[ "$(sw_vers -productVersion)" == 15.* ]] || { echo "error: this needs macOS 15" >&2; exit 1; }
(cd "$(dirname "$dmg")" && shasum -a 256 -c "$(basename "$dmg").sha256")

cd "$(dirname "${BASH_SOURCE[0]}")/.."
results="build/macos15-smoke/results.xcresult"
rm -rf build/macos15-smoke
mkdir -p build/macos15-smoke
trap 'log show --last 10m --style compact --predicate "process == \"Secreteo\"" | tail -n 80 >&2' ERR

scripts/smoke-launch.sh "$dmg"

request='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"smoke","version":"1"}}}'
/Applications/Secreteo.app/Contents/Helpers/secreteo-mcp --db "$(mktemp -d)/dictations.sqlite" <<< "$request" |
  python3 -c 'import json, sys; assert json.load(sys.stdin)["result"]["serverInfo"]["name"] == "secreteo"'

# Dictation on shows every tab, and a saved Apple Speech choice has to fall back.
defaults write com.johnny4young.secreteo SUEnableAutomaticChecks -bool false
defaults write com.johnny4young.secreteo globalDictationEnabled -bool true
defaults write com.johnny4young.secreteo dictationLiveSpeechEngine -string appleSpeech

xcodegen generate --quiet --spec Tests/MacOS15Smoke/project.yml
TEST_RUNNER_SECRETEO_HOSTED_SMOKE=1 xcodebuild test -project Tests/MacOS15Smoke/MacOS15Smoke.xcodeproj \
  -scheme MacOS15Smoke -destination 'platform=macOS,arch=arm64' -derivedDataPath build/macos15-smoke/derived \
  -resultBundlePath "$results" -test-timeouts-enabled YES -default-test-execution-time-allowance 300

# xcodebuild also succeeds when it ran nothing or skipped everything.
xcrun xcresulttool get test-results summary --path "$results" --compact |
  python3 -c 'import json, sys; run = json.load(sys.stdin); assert run["passedTests"] == run["totalTestCount"] > 0, run'
echo "Verified $(basename "$dmg") on macOS $(sw_vers -productVersion)"

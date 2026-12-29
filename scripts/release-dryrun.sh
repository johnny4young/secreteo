#!/usr/bin/env bash
# Usage: release-dryrun.sh [package|instrumented|update], all three in order by default.
# package and instrumented are safe on any Mac. update lets the real updater replace an installed copy,
# which writes to /Applications and the real bundle's defaults, so it runs on hosted runners only.
set -euo pipefail

stage="${1:-all}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

old_version="9.0.0"
new_version="9.0.1"
port=8765
prefix="http://127.0.0.1:$port/"
work="build/dryrun"
bundle_id="com.johnny4young.secreteo"
installed="/Applications/Secreteo.app"
instrumented_dmg="dist/Secreteo-$old_version-instrumented.dmg"
hold_seconds=20
served_from=0
log_from=""

package() {
  # The instrumented app embeds this run's public key, so one from an earlier run could never update.
  rm -rf "$work" "$instrumented_dmg" "$instrumented_dmg.sha256"
  mkdir -p "$work/feed"
  local keys private public
  keys="$(swift scripts/throwaway-sparkle-key.swift)"
  private="${keys% *}"
  public="${keys#* }"
  printf '%s\n' "$public" > "$work/public-key"

  for version in "$old_version" "$new_version"; do
    DRYRUN_SPARKLE_PUBLIC_KEY="$public" scripts/package-release.sh "$version" dryrun
    printf -- '- Dry run of %s.\n' "$version" > "$work/notes-$version.md"
    SPARKLE_EDDSA_PRIVATE_KEY="$private" scripts/generate-appcast.sh "$version" "dist/Secreteo-$version.dmg" \
      "$work/notes-$version.md" "$prefix" "$work/feed/appcast.xml"
    cp "dist/Secreteo-$version.dmg" "$work/feed/"
  done
  reject_bad_artifacts "$public"
}

# A verifier that only ever sees good input proves nothing. These must fail, so their output is noise.
reject_bad_artifacts() {
  local public="$1" signature other new_dmg="dist/Secreteo-$new_version.dmg"
  signature="$(sed -nE "s/.*Secreteo-$new_version\.dmg.*edSignature=\"([^\"]+)\".*/\1/p" "$work/feed/appcast.xml")"
  other="$(swift scripts/throwaway-sparkle-key.swift)"
  swift scripts/verify-ed-signature.swift "$public" "$signature" "$new_dmg"
  if swift scripts/verify-ed-signature.swift "${other#* }" "$signature" "$new_dmg" >/dev/null; then
    echo "error: a signature passed under another key" >&2
    exit 1
  fi
  if swift scripts/verify-ed-signature.swift "$public" "$signature" "dist/Secreteo-$old_version.dmg" >/dev/null; then
    echo "error: a signature passed over other bytes" >&2
    exit 1
  fi
  if python3 scripts/verify_release.py "dist/Secreteo-$old_version.dmg" "$new_version" dryrun >/dev/null; then
    echo "error: a DMG passed with the wrong version inside" >&2
    exit 1
  fi
  if python3 scripts/verify_release.py "$new_dmg" "$new_version" production >/dev/null; then
    echo "error: an ad-hoc DMG passed as production" >&2
    exit 1
  fi
  local bad_link="$work/bad-link"
  rm -rf "$bad_link"
  mkdir -p "$bad_link"
  ditto "build/release-stage/$new_version/Secreteo.app" "$bad_link/Secreteo.app"
  printf 'int main(void) { return 0; }\n' > "$bad_link/stub.c"
  clang -arch arm64 -mmacosx-version-min=15.0 -Wl,-needed_framework,FoundationModels \
    "$bad_link/stub.c" -o "$bad_link/Secreteo.app/Contents/MacOS/Secreteo"
  python3 - "$bad_link/Secreteo.app" <<'PY'
import sys
from pathlib import Path

sys.path.insert(0, "scripts")
import verify_release

app = Path(sys.argv[1])
otool = verify_release.run("otool", "-arch", "arm64", "-l", str(app / "Contents/MacOS/Secreteo"))
parsed = verify_release.parse_macho_load_commands(otool.stdout)
assert any(cmd == "LC_LOAD_DYLIB" and "FoundationModels" in path for cmd, path in parsed["dylibs"]), (
    f"expected clang stub to strongly link FoundationModels, got {parsed['dylibs']}"
)
problems = verify_release.bundle_linkage_problems(app)
assert any("strongly links macOS 26-only" in p and "FoundationModels" in p for p in problems), (
    f"expected verify_release to reject strong FoundationModels linkage, got {problems}"
)
PY
  rm -rf "$bad_link"

  # The note keeps its length, so only the signature can tell the altered feed apart.
  local feed="$work/feed/appcast" bad
  perl -0pe 's/<!-- sparkle-signatures:\n.*//s' "$feed.xml" > "$feed-unsigned.xml"
  perl -pe 's/Dry run of/Altered of/' "$feed.xml" > "$feed-tampered.xml"
  for bad in unsigned tampered; do
    if python3 scripts/verify_appcast.py "$feed-$bad.xml" "$new_version" "$prefix" "$new_dmg" >/dev/null; then
      echo "error: the $bad feed passed" >&2
      exit 1
    fi
  done
}

# The exact pair keeps proving what a tag runs. This old build adds only the seam that holds a lease.
instrumented() {
  DRYRUN_SPARKLE_PUBLIC_KEY="$(cat "$work/public-key")" scripts/package-release.sh "$old_version" instrumented
  if python3 scripts/verify_release.py "$instrumented_dmg" "$old_version" dryrun >/dev/null; then
    echo "error: an instrumented DMG passed as an exact dry run" >&2
    exit 1
  fi
}

wait_for() {
  local what="$1" seconds="$2"
  shift 2
  for _ in $(seq "$seconds"); do
    if "$@"; then
      echo "Saw: $what"
      return 0
    fi
    sleep 1
  done
  echo "error: timed out waiting for $what" >&2
  return 1
}

served() {
  grep -q "\"GET /$1 HTTP" < <(tail -c "+$((served_from + 1))" "$work/server.log")
}

logged() {
  grep -qF "$1" < <(log show --start "$log_from" --style compact --predicate \
    "(subsystem == \"$bundle_id\" AND category == \"updates\") OR subsystem == \"org.sparkle-project.Sparkle\"" 2>/dev/null)
}

# Each scenario starts as a first launch, and reads only its own requests and log lines.
reset_updater() {
  defaults delete "$bundle_id" 2>/dev/null || true
  rm -rf "$HOME/Library/Caches/$bundle_id"
  defaults write "$bundle_id" SUFeedURL "http://127.0.0.1:$port/$1"
  defaults write "$bundle_id" SUEnableAutomaticChecks -bool true
  defaults write "$bundle_id" SUAutomaticallyUpdate -bool true
  defaults write "$bundle_id" SUHasLaunchedBefore -bool true
  served_from="$(stat -f %z "$work/server.log")"
  log_from="$(date '+%Y-%m-%d %H:%M:%S')"
}

relaunched_from() {
  local pid
  pid="$(pgrep -x Secreteo)" && [[ "$pid" != "$1" ]] && ! kill -0 "$1" 2>/dev/null
}

install_app() {
  hdiutil attach -quiet -nobrowse -mountpoint "$work/mount" "$1"
  rm -rf "$installed"
  ditto "$work/mount/Secreteo.app" "$installed"
  hdiutil detach -quiet "$work/mount"
}

installed_version_is() {
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$installed/Contents/Info.plist" 2>/dev/null)" == "$1" ]]
}

diagnose() {
  echo "--- server log"
  cat "$work/server.log"
  echo "--- updater log"
  log show --last 10m --style compact \
    --predicate 'process == "Secreteo" OR process == "Autoupdate" OR process == "Updater"' | tail -60
}

finish() {
  local status=$?
  set +e
  [[ "$status" -eq 0 ]] || diagnose
  kill "$server" 2>/dev/null
  pkill -x Secreteo
  exit "$status"
}

update() {
  if [[ "${RUNNER_ENVIRONMENT:-}" != "github-hosted" ]]; then
    echo "error: the update stage changes /Applications and runs on hosted runners only" >&2
    exit 1
  fi

  python3 -u -m http.server "$port" --bind 127.0.0.1 --directory "$work/feed" > "$work/server.log" 2>&1 &
  server=$!
  trap finish EXIT
  # Sparkle would not retry a failed check for hours.
  wait_for "the feed server" 30 curl -fsS -o /dev/null "http://127.0.0.1:$port/"

  install_app "dist/Secreteo-$old_version.dmg"
  update_on_quit
  reject_feed appcast-unsigned.xml "there is no EdDSA signature in the appcast"
  reject_feed appcast-tampered.xml "EdDSA signature does not match. Data of the appcast"
  update_without_feed_keys
  update_during_dictation
  pkill -x Secreteo
  wait_for "the relaunched app gone" 30 not_running
  scripts/smoke-launch.sh "dist/Secreteo-$new_version.dmg"

  scripts/enable-gatekeeper.sh
  if spctl -a -t exec "$installed" 2>/dev/null; then
    echo "error: Gatekeeper accepted an ad-hoc app" >&2
    exit 1
  fi
}

not_running() {
  ! pgrep -x Secreteo >/dev/null
}

update_on_quit() {
  reset_updater appcast.xml
  open "$installed"
  wait_for "the app running" 30 pgrep -x Secreteo
  wait_for "the feed request" 120 served appcast.xml
  wait_for "the update download" 120 served "Secreteo-$new_version.dmg"
  wait_for "the installer" 120 pgrep -x Autoupdate
  # It appears before it finishes preparing, and quitting then would abort the install.
  sleep 10

  pkill -TERM -x Secreteo
  wait_for "version $new_version installed" 180 installed_version_is "$new_version"
  codesign --verify --deep --strict "$installed"

  pkill -x Secreteo || [[ $? -eq 1 ]]
  open "$installed"
  wait_for "the updated app running" 30 pgrep -x Secreteo
  sleep 5
  pgrep -x Secreteo >/dev/null || { echo "error: the updated app did not stay up" >&2; exit 1; }
  echo "Sparkle updated $old_version to $new_version from a signed feed."

  pkill -x Secreteo
  wait_for "the updated app gone" 30 not_running
}

reject_feed() {
  install_app "dist/Secreteo-$old_version.dmg"
  reset_updater "$1"
  open "$installed"
  wait_for "the app running" 30 pgrep -x Secreteo
  wait_for "Sparkle refusing $1" 120 logged "$2"
  sleep 5
  if served "Secreteo-$new_version.dmg"; then
    echo "error: Sparkle downloaded the update from $1" >&2
    exit 1
  fi
  pkill -x Secreteo
  wait_for "the app gone" 30 not_running
}

# Copies released before the feed was signed do not ask for a signature.
update_without_feed_keys() {
  local key
  install_app "dist/Secreteo-$old_version.dmg"
  for key in SURequireSignedFeed SUVerifyUpdateBeforeExtraction SURequireFeedBundleIdentifier; do
    /usr/libexec/PlistBuddy -c "Delete :$key" "$installed/Contents/Info.plist"
  done
  scripts/sign-app.sh "$installed" "-"
  update_on_quit
}

# Sparkle asks the relaunch hook only on its relaunch path, which the instrumented build forces.
update_during_dictation() {
  local hold="$ROOT/$work/hold" old_pid
  install_app "$instrumented_dmg"
  reset_updater appcast.xml
  touch "$hold"

  open "$installed" --args -secreteo-update-dryrun-hold "$hold"
  wait_for "the instrumented app running" 30 pgrep -x Secreteo
  old_pid="$(pgrep -x Secreteo)"
  wait_for "the held lease" 60 logged "The update dry run holds a lease"
  wait_for "the feed request" 120 served appcast.xml
  wait_for "the update download" 120 served "Secreteo-$new_version.dmg"
  wait_for "the postponed relaunch" 180 logged "Postponed the update relaunch until dictation finishes"
  for _ in $(seq "$hold_seconds"); do
    kill -0 "$old_pid" 2>/dev/null || { echo "error: the old app quit while the lease was held" >&2; exit 1; }
    installed_version_is "$old_version" \
      || { echo "error: the bundle was replaced while the lease was held" >&2; exit 1; }
    sleep 1
  done
  echo "Held: $old_version (pid $old_pid) stayed up and installed for $hold_seconds seconds under the lease."

  rm "$hold"
  wait_for "the lease released" 30 logged "The update dry run releases its lease"
  wait_for "the resumed relaunch" 30 logged "Resuming the postponed update relaunch"
  wait_for "version $new_version installed" 180 installed_version_is "$new_version"
  wait_for "Sparkle's relaunch" 60 relaunched_from "$old_pid"
  codesign --verify --deep --strict "$installed"
  echo "Sparkle relaunched $new_version (pid $(pgrep -x Secreteo)) after the lease ended, with no manual open."
}

case "$stage" in
  package) package ;;
  instrumented) instrumented ;;
  update) update ;;
  all) package; instrumented; update ;;
  *) echo "Unknown stage: $stage" >&2; exit 64 ;;
esac

#!/usr/bin/env bash
set -euo pipefail
unset CDPATH

if [[ $# -ne 2 ]]; then
  echo "Usage: $0 <macOS-major> <Xcode-version>" >&2
  exit 64
fi

expected_os_major="$1"
expected_xcode="$2"

case "$expected_os_major" in
  15) required_xcode_major="16" ;;
  26) required_xcode_major="26" ;;
  27) required_xcode_major="27" ;;
  *) echo "Unsupported CI macOS major: $expected_os_major" >&2; exit 64 ;;
esac
if [[ ! "$expected_xcode" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
  echo "Invalid expected Xcode version: $expected_xcode" >&2
  exit 64
fi
if [[ "${expected_xcode%%.*}" != "$required_xcode_major" ]]; then
  echo "Unsupported macOS/Xcode contract: macOS $expected_os_major requires Xcode $required_xcode_major.x, got $expected_xcode." >&2
  exit 64
fi

canonicalize_file() {
  local target="$1"
  local dir base link
  local depth=0
  while [[ -L "$target" ]]; do
    depth=$((depth + 1))
    if (( depth > 40 )); then
      return 1
    fi
    dir="$(CDPATH="" cd -- "$(dirname -- "$target")" && pwd -P)"
    link="$(readlink "$target")"
    if [[ "$link" == /* ]]; then
      target="$link"
    else
      target="$dir/$link"
    fi
  done
  [[ -f "$target" && -x "$target" ]] || return 1
  dir="$(CDPATH="" cd -- "$(dirname -- "$target")" && pwd -P)"
  base="$(basename -- "$target")"
  printf '%s/%s\n' "${dir%/}" "$base"
}

actual_os="$(sw_vers -productVersion)"
actual_xcode="$(xcodebuild -version | sed -n '1s/^Xcode //p')"
if [[ -z "${DEVELOPER_DIR:-}" || ! -d "$DEVELOPER_DIR" ]]; then
  echo "DEVELOPER_DIR does not identify an installed Xcode toolchain." >&2
  exit 2
fi
developer_dir="$(CDPATH="" cd -- "$DEVELOPER_DIR" && pwd -P)"
raw_swift_path="$(xcrun --find swift)"
if ! swift_path="$(canonicalize_file "$raw_swift_path")"; then
  echo "xcrun did not resolve an executable Swift binary: ${raw_swift_path:-empty}" >&2
  exit 2
fi

if [[ "$actual_os" != "$expected_os_major".* ]]; then
  echo "Expected macOS $expected_os_major.x, found $actual_os." >&2
  exit 2
fi
if [[ "$actual_xcode" != "$expected_xcode" ]]; then
  echo "Expected Xcode $expected_xcode, found ${actual_xcode:-unknown}." >&2
  exit 2
fi
if [[ "$swift_path" != "${developer_dir%/}"/* ]]; then
  echo "xcrun resolved Swift outside the deterministic toolchain." >&2
  echo "DEVELOPER_DIR=$developer_dir" >&2
  echo "swift=$swift_path" >&2
  exit 2
fi

echo "Toolchain contract: macOS $actual_os, Xcode $actual_xcode, $developer_dir"
"$swift_path" --version
xcrun --show-sdk-version

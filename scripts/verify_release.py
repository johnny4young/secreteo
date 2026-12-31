#!/usr/bin/env python3
"""Refuses a release artifact that would not ship correctly.

Usage: verify_release.py <dmg> <version> <production|dryrun|instrumented>
It mounts the DMG, because the copy inside is the one that ships.
"""
import base64
import contextlib
import plistlib
import re
import subprocess
import sys
import tempfile
from collections.abc import Iterator
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BUNDLE_ID = "com.johnny4young.secreteo"
FEED = "https://github.com/johnny4young/secreteo/releases/latest/download/appcast.xml"
TEAM_ID = "JGWX5ZT2N2"
MINIMUM_MACOS = "15.0"
FRAMEWORKS_RPATH = "@executable_path/../Frameworks"
# macOS 15 has none of these families, overlays included, so only a weak link lets the app open there.
WEAK_ONLY = re.compile(r"/[^/]*(?:FoundationModels|CoreAI)[^/]*\.(?:framework/|dylib$)")
FORBIDDEN_PAYLOAD = (".dSYM", ".debug.dylib", "__preview.dylib", ".xctest", ".swiftmodule", "generate_appcast",
                     "sign_update", "generate_keys")
BUNDLED_FONTS = ("Contents/Resources/Fonts/InstrumentSerif-Regular.ttf",
                 "Contents/Resources/Fonts/InstrumentSerif-Italic.ttf", "Contents/Resources/Fonts/OFL.txt")
# The launch argument behind SECRETEO_UPDATE_DRYRUN, which only the instrumented dry-run build compiles.
DRYRUN_SEAM = b"-secreteo-update-dryrun-hold"


def info_problems(info: dict, version: str) -> list[str]:
    expected = {
        "CFBundleIdentifier": BUNDLE_ID,
        "CFBundleShortVersionString": version,
        "CFBundleVersion": version,
        "LSMinimumSystemVersion": MINIMUM_MACOS,
        "LSUIElement": True,
        "SUFeedURL": FEED,
        "SUEnableAutomaticChecks": True,
        "SUAllowsPackageUpdates": False,
        "SUVerifyUpdateBeforeExtraction": True,
        "SURequireSignedFeed": True,
        "SURequireFeedBundleIdentifier": True,
        "CFBundleIconName": "AppIcon",
        # The bundled serif registers from Resources/Fonts; without it titles fall back to New York.
        "ATSApplicationFontsPath": "Fonts",
        # D28: the shipped binary dictates and declares the ownership protocol peers look for.
        "SecreteoGlobalDictation": "YES",
        "DictationOwnershipProtocol": 1,
    }
    problems = [f"{key} is {info.get(key)!r}, expected {value!r}"
                for key, value in expected.items() if info.get(key) != value]
    try:
        key_length = len(base64.b64decode(info.get("SUPublicEDKey", ""), validate=True))
    except ValueError:
        key_length = 0
    if key_length != 32:
        problems.append("SUPublicEDKey is not a 32-byte EdDSA key")
    return problems


def payload_problems(relative_paths: list[str], sparkle_version: str, pinned_sparkle: str) -> list[str]:
    problems = [f"{path} must not ship" for path in relative_paths
                if any(marker in path for marker in FORBIDDEN_PAYLOAD)]
    frameworks = {path.split("/")[2] for path in relative_paths
                  if path.startswith("Contents/Frameworks/") and path.count("/") >= 2}
    if frameworks != {"Sparkle.framework"}:
        problems.append(f"unexpected frameworks: {sorted(frameworks)}")
    if "Contents/Resources/THIRD-PARTY-NOTICES.md" not in relative_paths:
        problems.append("THIRD-PARTY-NOTICES.md is missing")
    for icon in ("Contents/Resources/AppIcon.icns", "Contents/Resources/Assets.car"):
        if icon not in relative_paths:
            problems.append(f"{icon} is missing, so Finder and the DMG show a blank icon")
    for font in BUNDLED_FONTS:
        if font not in relative_paths:
            problems.append(f"{font} is missing, so the serif falls back to New York")
    if sparkle_version != pinned_sparkle:
        problems.append(f"Sparkle is {sparkle_version}, pinned {pinned_sparkle}")
    return problems


def seam_problems(app: Path, mode: str) -> list[str]:
    carriers = [path for path in sorted(app.rglob("*"))
                if path.is_file() and not path.is_symlink() and DRYRUN_SEAM in path.read_bytes()]
    if mode == "instrumented":
        return [] if carriers else ["the instrumented build lacks the update dry run's seam"]
    return [f"{path.relative_to(app)} carries the update dry run's seam" for path in carriers]


def load_commands(output: str) -> Iterator[tuple[str, str]]:
    """Each load command in `otool -l` that names a library, an rpath or a deployment target, with that value."""
    for block in output.split("\nLoad command ")[1:]:
        pairs = (line.split(None, 1) for line in block.splitlines()[1:])
        fields = {pair[0]: pair[1] for pair in pairs if len(pair) == 2}
        value = fields.get("name") or fields.get("path") or fields.get("minos")
        if value:
            yield fields["cmd"], value.split(" (offset")[0]


def version_exceeds(version: str, limit: str) -> bool:
    if not re.fullmatch(r"[0-9]+(?:\.[0-9]+)*", limit):
        raise ValueError(f"Invalid version limit: {limit!r}")
    if not re.fullmatch(r"[0-9]+(?:\.[0-9]+)*", version):
        return True
    left = [int(part) for part in version.split(".")]
    right = [int(part) for part in limit.split(".")]
    width = max(len(left), len(right))
    return left + [0] * (width - len(left)) > right + [0] * (width - len(right))


def linkage_problems(app: Path, name: str, output: str) -> list[str]:
    """What stops a binary from loading on the oldest macOS, which the build Mac's own libraries hide."""
    commands = list(load_commands(output))
    problems = []
    targets = [value for command, value in commands if command == "LC_BUILD_VERSION"]
    if not targets or any(version_exceeds(target, MINIMUM_MACOS) for target in targets):
        problems.append(f"{name} targets macOS {targets}, expected at most {MINIMUM_MACOS}")
    for command, value in commands:
        if command == "LC_RPATH" and value.startswith("/") and value != "/usr/lib/swift":
            problems.append(f"{name} searches {value}")
        if not re.fullmatch(r"LC_(?:LOAD|REEXPORT|LAZY_LOAD)(?:_\w+)?_DYLIB", command):
            continue
        if value.startswith("@"):
            library = app / "Contents/Frameworks" / value.removeprefix("@rpath/")
            if not library.is_file() or ("LC_RPATH", FRAMEWORKS_RPATH) not in commands:
                problems.append(f"{name} cannot load {value} from the app")
        elif not value.startswith(("/System/Library/", "/usr/lib/")):
            problems.append(f"{name} loads {value} from outside the app")
        elif command != "LC_LOAD_WEAK_DYLIB" and WEAK_ONLY.search(value):
            problems.append(f"{name} links {value} strongly, which macOS {MINIMUM_MACOS} lacks")
    return problems


def is_macho(path: Path) -> bool:
    if path.is_symlink() or not path.is_file():
        return False
    with path.open("rb") as file:
        return file.read(4) in (b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe")


def signature_problems(name: str, details: str, entitlements: str, mode: str) -> list[str]:
    problems = []
    if "get-task-allow" in entitlements:
        problems.append(f"{name} carries get-task-allow, which notarization rejects")
    if mode == "production":
        if not re.search(r"^CodeDirectory .*flags=.*runtime", details, re.MULTILINE):
            problems.append(f"{name} has no hardened runtime")
        if "Authority=Developer ID Application:" not in details:
            problems.append(f"{name} is not signed with Developer ID")
        if f"TeamIdentifier={TEAM_ID}" not in details:
            problems.append(f"{name} is not signed by team {TEAM_ID}")
        if not re.search(r"^Timestamp=", details, re.MULTILINE):
            problems.append(f"{name} has no secure timestamp")
    elif "Signature=adhoc" not in details:
        problems.append(f"{name} is not ad-hoc signed")
    return problems


def assessment_problem(command: str, returncode: int, output: str) -> str:
    if returncode != 0:
        return f"{command}: {output.strip()}"
    # With Gatekeeper off, spctl accepts anything and says so only here.
    if "override=security disabled" in output:
        return f"{command}: Gatekeeper is off, so this proves nothing"
    return ""


def run(*command: str) -> subprocess.CompletedProcess:
    return subprocess.run(command, capture_output=True, text=True, check=False)


def bundle_linkage_problems(app: Path) -> list[str]:
    names = [str(path.relative_to(app)) for path in sorted(app.rglob("*")) if is_macho(path)]
    problems = [f"{name} is not a Mach-O binary"
                for name in ("Contents/MacOS/Secreteo", "Contents/Helpers/secreteo-mcp") if name not in names]
    for name in names:
        problems += linkage_problems(app, name, run("otool", "-arch", "arm64", "-l", str(app / name)).stdout)
    return problems


@contextlib.contextmanager
def mounted_app(dmg: Path) -> Iterator[Path]:
    """Yields Secreteo.app from a read-only mount of the DMG."""
    with tempfile.TemporaryDirectory() as scratch:
        mount = Path(scratch) / "mount"
        subprocess.run(["hdiutil", "attach", "-quiet", "-nobrowse", "-readonly", "-mountpoint", str(mount), str(dmg)],
                       check=True)
        try:
            yield mount / "Secreteo.app"
        finally:
            # Read-only, so forcing loses nothing, and Spotlight can hold it busy for a moment.
            subprocess.run(["hdiutil", "detach", "-quiet", "-force", str(mount)], check=True)


def artifact_problems(app: Path, dmg: Path, version: str, mode: str) -> list[str]:
    contents = app / "Contents"
    sparkle = contents / "Frameworks/Sparkle.framework"
    current = sparkle / "Versions/Current"
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    sparkle_info = plistlib.loads((current / "Resources/Info.plist").read_bytes())
    pinned = re.search(r'SPARKLE_VERSION:-([0-9.]+)', (ROOT / "scripts/fetch-sparkle.sh").read_text()).group(1)
    paths = [str(path.relative_to(app)) for path in app.rglob("*")]

    problems = info_problems(info, version)
    problems += payload_problems(paths, sparkle_info.get("CFBundleShortVersionString", ""), pinned)
    problems += seam_problems(app, mode)

    archs = run("lipo", "-archs", str(contents / "MacOS/Secreteo")).stdout.split()
    if archs != ["arm64"]:
        problems.append(f"architectures are {archs}, expected arm64")
    problems += bundle_linkage_problems(app)

    verified = run("codesign", "--verify", "--deep", "--strict", str(app))
    if verified.returncode != 0:
        problems.append(f"codesign rejected the app: {verified.stderr.strip()}")

    nested = [current / "XPCServices/Installer.xpc", current / "XPCServices/Downloader.xpc",
              current / "Autoupdate", current / "Updater.app", sparkle, contents / "Helpers/secreteo-mcp", app]
    for item in nested:
        details = run("codesign", "-dvv", str(item)).stderr
        entitlements = run("codesign", "-d", "--entitlements", ":-", str(item)).stdout
        problems += signature_problems(item.name, details, entitlements, mode)

    if mode == "production":
        checks = [("xcrun", "stapler", "validate", str(app)), ("xcrun", "stapler", "validate", str(dmg)),
                  ("spctl", "-a", "-t", "exec", "-vv", str(app)),
                  ("spctl", "-a", "-t", "open", "--context", "context:primary-signature", "-vv", str(dmg))]
        for check in checks:
            result = run(*check)
            problem = assessment_problem(" ".join(check), result.returncode, result.stderr + result.stdout)
            if problem:
                problems.append(problem)

    return problems


def main() -> None:
    dmg, version, mode = Path(sys.argv[1]), sys.argv[2], sys.argv[3]
    if mode not in ("production", "dryrun", "instrumented"):
        sys.exit(f"Unknown mode: {mode}")
    with mounted_app(dmg) as app:
        problems = artifact_problems(app, dmg, version, mode)
    for problem in problems:
        print(f"::error::{problem}")
    if problems:
        sys.exit(1)
    print(f"Verified {dmg.name} {version} ({mode})")


if __name__ == "__main__":
    main()

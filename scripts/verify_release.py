#!/usr/bin/env python3
"""Refuses a release artifact that would not ship correctly.

Usage: verify_release.py <dmg> <version> <production|dryrun|instrumented>
It mounts the DMG, because the copy inside is the one that ships.
"""
from __future__ import annotations

import base64
import contextlib
import plistlib
import posixpath
import re
import subprocess
import sys
import tempfile
from collections.abc import Callable, Iterator
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BUNDLE_ID = "com.johnny4young.secreteo"
FEED = "https://github.com/johnny4young/secreteo/releases/latest/download/appcast.xml"
TEAM_ID = "JGWX5ZT2N2"
MINIMUM_MACOS = (15, 0, 0)
MINIMUM_MACOS_TEXT = f"{MINIMUM_MACOS[0]}.{MINIMUM_MACOS[1]}"
MACOS_26_ONLY_FRAMEWORKS = ("FoundationModels", "CoreAI", "CoreAIDelegates")
STRONG_DYLIB_COMMANDS = ("LC_LOAD_DYLIB", "LC_REEXPORT_DYLIB", "LC_LOAD_UPWARD_DYLIB", "LC_LAZY_LOAD_DYLIB")
ALL_DYLIB_COMMANDS = STRONG_DYLIB_COMMANDS + ("LC_LOAD_WEAK_DYLIB",)
MACOS_26_ONLY_PATTERN = re.compile(
    rf"^/System/Library/(?:(?:Private|Sub)?Frameworks)/({'|'.join(MACOS_26_ONLY_FRAMEWORKS)})\.framework/"
    rf"|^/usr/lib/swift/libswift({'|'.join(MACOS_26_ONLY_FRAMEWORKS)})\.dylib$"
)
MACHO_MAGICS = (b"\xcf\xfa\xed\xfe", b"\xfe\xed\xfa\xcf", b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca",
                b"\xca\xfe\xba\xbf", b"\xbf\xba\xfe\xca")
REQUIRED_BINARIES = (
    "Contents/MacOS/Secreteo",
    "Contents/Helpers/secreteo-mcp",
    "Contents/Frameworks/Sparkle.framework/Versions/Current/Sparkle",
    "Contents/Frameworks/Sparkle.framework/Versions/Current/Autoupdate",
    "Contents/Frameworks/Sparkle.framework/Versions/Current/Updater.app/Contents/MacOS/Updater",
    "Contents/Frameworks/Sparkle.framework/Versions/Current/XPCServices/Installer.xpc/Contents/MacOS/Installer",
    "Contents/Frameworks/Sparkle.framework/Versions/Current/XPCServices/Downloader.xpc/Contents/MacOS/Downloader",
)
STANDALONE_FRAMEWORK_EXECUTABLES = frozenset({"Autoupdate", "Updater", "Installer", "Downloader"})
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
        "LSMinimumSystemVersion": MINIMUM_MACOS_TEXT,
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


def normalize_version(version: str) -> tuple[int, int, int]:
    parts = version.strip().split(".")
    if not parts or len(parts) > 3 or any(not part.isdigit() for part in parts):
        raise ValueError(f"invalid version {version!r}")
    numbers = [int(part) for part in parts]
    while len(numbers) < 3:
        numbers.append(0)
    return (numbers[0], numbers[1], numbers[2])


def parse_macho_load_commands(output: str) -> dict[str, list]:
    minos: list[str] = []
    rpaths: list[str] = []
    dylibs: list[tuple[str, str]] = []
    blocks: list[list[str]] = []
    current: list[str] | None = None
    for line in output.splitlines():
        if re.match(r"^Load command \d+\b", line):
            current = []
            blocks.append(current)
        elif current is not None:
            current.append(line)

    for block in blocks:
        cmd = ""
        platform = ""
        block_minos = ""
        path_value = ""
        name_value = ""
        for line in block:
            stripped = line.strip()
            if stripped.startswith("cmd "):
                cmd = stripped.split(None, 1)[1].strip()
            elif stripped.startswith("platform "):
                platform = stripped.split(None, 1)[1].strip()
            elif stripped.startswith("minos "):
                block_minos = stripped.split(None, 1)[1].strip()
            elif stripped.startswith("path "):
                match = re.match(r"^path\s+(.+?)\s+\(offset\s+\d+\)$", stripped)
                if match:
                    path_value = match.group(1)
            elif stripped.startswith("name "):
                match = re.match(r"^name\s+(.+?)\s+\(offset\s+\d+\)$", stripped)
                if match:
                    name_value = match.group(1)
        if cmd == "LC_BUILD_VERSION" and platform.lower() in ("1", "macos") and block_minos:
            minos.append(block_minos)
        elif cmd == "LC_RPATH" and path_value:
            rpaths.append(path_value)
        elif cmd in ALL_DYLIB_COMMANDS and name_value:
            dylibs.append((cmd, name_value))
    return {"minos": minos, "rpaths": rpaths, "dylibs": dylibs}


def is_macos_26_only_library(path: str) -> bool:
    return bool(MACOS_26_ONLY_PATTERN.match(path))


def resolve_bundle_relative(base_dir: str, relative: str) -> str | None:
    joined = posixpath.normpath(posixpath.join(base_dir, relative))
    if joined == ".." or joined.startswith("../") or joined.startswith("/"):
        return None
    return joined


def _resolve_rpath_entry(rpath: str, suffix: str, exec_dir: str, loader_dir: str) -> str | None:
    if rpath.startswith("@executable_path/"):
        base = resolve_bundle_relative(exec_dir, rpath[len("@executable_path/"):])
        return None if base is None else resolve_bundle_relative(base, suffix)
    if rpath.startswith("@loader_path/"):
        base = resolve_bundle_relative(loader_dir, rpath[len("@loader_path/"):])
        return None if base is None else resolve_bundle_relative(base, suffix)
    return None


def linkage_problems(
    binary_rel: str,
    otool_returncode: int,
    otool_output: str,
    file_exists: Callable[[str], bool],
    executable_rel: str | None = None,
    extra_rpaths: tuple[str, ...] = (),
    max_minos: tuple[int, int, int] = MINIMUM_MACOS,
) -> list[str]:
    if otool_returncode != 0 or not otool_output.strip():
        return [f"{binary_rel}: otool -arch arm64 -l failed (exit {otool_returncode})"]

    parsed = parse_macho_load_commands(otool_output)
    problems: list[str] = []

    if not parsed["minos"]:
        problems.append(f"{binary_rel}: missing macOS LC_BUILD_VERSION minos")
    else:
        for raw_minos in parsed["minos"]:
            try:
                version = normalize_version(raw_minos)
            except ValueError:
                problems.append(f"{binary_rel}: unreadable LC_BUILD_VERSION minos {raw_minos!r}")
                continue
            if version > max_minos:
                limit = ".".join(str(part) for part in max_minos)
                problems.append(f"{binary_rel}: LC_BUILD_VERSION minos {raw_minos} exceeds {limit}")

    for rpath in parsed["rpaths"]:
        if rpath != "/usr/lib/swift" and not rpath.startswith(("@executable_path/", "@loader_path/")):
            problems.append(f"{binary_rel}: unexpected LC_RPATH {rpath}")

    exec_dir = posixpath.dirname(executable_rel or binary_rel)
    loader_dir = posixpath.dirname(binary_rel)
    effective_rpaths = list(parsed["rpaths"]) + list(extra_rpaths)

    for cmd, dylib_path in parsed["dylibs"]:
        if is_macos_26_only_library(dylib_path) and cmd != "LC_LOAD_WEAK_DYLIB":
            problems.append(f"{binary_rel}: strongly links macOS 26-only {dylib_path} via {cmd}")
            continue
        if dylib_path.startswith("@executable_path/"):
            resolved = resolve_bundle_relative(exec_dir, dylib_path[len("@executable_path/"):])
            if resolved is None or not file_exists(resolved):
                problems.append(f"{binary_rel}: unresolved {dylib_path}")
        elif dylib_path.startswith("@loader_path/"):
            resolved = resolve_bundle_relative(loader_dir, dylib_path[len("@loader_path/"):])
            if resolved is None or not file_exists(resolved):
                problems.append(f"{binary_rel}: unresolved {dylib_path}")
        elif dylib_path.startswith("@rpath/"):
            suffix = dylib_path[len("@rpath/"):]
            candidates = [_resolve_rpath_entry(rpath, suffix, exec_dir, loader_dir) for rpath in effective_rpaths]
            if not any(candidate is not None and file_exists(candidate) for candidate in candidates):
                problems.append(f"{binary_rel}: unresolved {dylib_path}")
        elif not dylib_path.startswith(("/System/Library/", "/usr/lib/")):
            problems.append(f"{binary_rel}: links external library {dylib_path} via {cmd}")

    return problems


def _is_macho_file(path: Path) -> bool:
    if not path.is_file() or path.is_symlink():
        return False
    try:
        with path.open("rb") as handle:
            return handle.read(4) in MACHO_MAGICS
    except OSError:
        return False


def bundle_linkage_problems(app: Path, runner: Callable[..., subprocess.CompletedProcess] = run) -> list[str]:
    app_root = app.resolve()

    def file_exists(rel: str) -> bool:
        candidate = app / rel
        try:
            resolved = candidate.resolve(strict=True)
        except OSError:
            return False
        return resolved.is_relative_to(app_root) and resolved.is_file()

    problems: list[str] = []
    ordered: list[tuple[Path, str]] = []
    seen: set[Path] = set()

    for rel in REQUIRED_BINARIES:
        if not file_exists(rel):
            problems.append(f"required binary {rel} is missing")
            continue
        resolved = (app / rel).resolve()
        if resolved not in seen:
            seen.add(resolved)
            ordered.append((resolved, resolved.relative_to(app_root).as_posix()))

    for folder in ("Contents/MacOS", "Contents/Helpers", "Contents/Frameworks"):
        root_dir = app / folder
        if not root_dir.exists():
            continue
        for candidate in sorted(root_dir.rglob("*")):
            if not _is_macho_file(candidate):
                continue
            resolved = candidate.resolve()
            if resolved.is_relative_to(app_root) and resolved not in seen:
                seen.add(resolved)
                ordered.append((resolved, resolved.relative_to(app_root).as_posix()))

    host_rpaths: tuple[str, ...] = ()
    for resolved, rel in ordered:
        result = runner("otool", "-arch", "arm64", "-l", str(resolved))
        if rel == "Contents/MacOS/Secreteo":
            if result.returncode == 0 and result.stdout.strip():
                host_rpaths = tuple(parse_macho_load_commands(result.stdout)["rpaths"])
            problems += linkage_problems(rel, result.returncode, result.stdout, file_exists)
            continue
        is_framework_dylib = (
            rel.startswith("Contents/Frameworks/")
            and resolved.name not in STANDALONE_FRAMEWORK_EXECUTABLES
        )
        executable_rel = "Contents/MacOS/Secreteo" if is_framework_dylib else rel
        extra_rpaths = host_rpaths if is_framework_dylib else ()
        problems += linkage_problems(
            rel, result.returncode, result.stdout, file_exists,
            executable_rel=executable_rel, extra_rpaths=extra_rpaths,
        )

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

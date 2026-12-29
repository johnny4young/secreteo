from __future__ import annotations

import hashlib
import importlib.util
import os
import plistlib
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))


def load(name: str):
    spec = importlib.util.spec_from_file_location(name, ROOT / "scripts" / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


verify_release = load("verify_release")
verify_appcast = load("verify_appcast")
check_release = load("check_release")

VERSION = "1.2.3"
KEY = "A" * 43 + "="
GOOD_INFO = {
    "CFBundleIdentifier": verify_release.BUNDLE_ID,
    "CFBundleShortVersionString": VERSION,
    "CFBundleVersion": VERSION,
    "LSMinimumSystemVersion": "15.0",
    "LSUIElement": True,
    "SUFeedURL": verify_release.FEED,
    "SUEnableAutomaticChecks": True,
    "SUAllowsPackageUpdates": False,
    "SUVerifyUpdateBeforeExtraction": True,
    "SURequireSignedFeed": True,
    "SURequireFeedBundleIdentifier": True,
    "SUPublicEDKey": KEY,
    "ATSApplicationFontsPath": "Fonts",
    "CFBundleIconName": "AppIcon",
    "SecreteoGlobalDictation": "YES",
    "DictationOwnershipProtocol": 1,
}
GOOD_PATHS = ["Contents/Frameworks/Sparkle.framework", "Contents/Frameworks/Sparkle.framework/Sparkle",
              "Contents/MacOS/Secreteo", "Contents/Resources/THIRD-PARTY-NOTICES.md",
              "Contents/Resources/AppIcon.icns", "Contents/Resources/Assets.car",
              *verify_release.BUNDLED_FONTS]
GOOD_SIGNATURE = (f"Authority=Developer ID Application: Someone\nTeamIdentifier={verify_release.TEAM_ID}\n"
                  "Timestamp=Nov 2, 2026\nCodeDirectory v=20500 size=1 flags=0x10000(runtime) hashes=1\n")
PREFIX = "https://example.test/download/v1.2.3/"
DMG = "Secreteo-1.2.3.dmg"


def feed(short=VERSION, build=VERSION, minimum="15.0", hardware="arm64", notes="<p>Notes</p>",
         url=PREFIX + DMG, length="42", signature="c2ln", bundle_id=verify_release.BUNDLE_ID):
    enclosure = f'<enclosure url="{url}" length="{length}" sparkle:edSignature="{signature}"/>' if url else ""
    return f"""<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>
    <sparkle:bundleIdentifier>{bundle_id}</sparkle:bundleIdentifier><item>
      <sparkle:version>{build}</sparkle:version>
      <sparkle:shortVersionString>{short}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>{minimum}</sparkle:minimumSystemVersion>
      <sparkle:hardwareRequirements>{hardware}</sparkle:hardwareRequirements>
      <description><![CDATA[{notes}]]></description>{enclosure}
    </item></channel></rss>"""


def signed(xml: str) -> bytes:
    content = xml.encode()
    return content + b"<!-- sparkle-signatures:\nedSignature: c2ln\nlength: %d\n-->\n" % len(content)


def feed_problems(xml: str) -> list[str]:
    return verify_appcast.feed_problems(signed(xml), VERSION, PREFIX, DMG, 42)


class InfoTests(unittest.TestCase):
    def test_a_correct_bundle_passes(self):
        self.assertEqual(verify_release.info_problems(GOOD_INFO, VERSION), [])

    def test_each_wrong_value_fails(self):
        wrong = {"CFBundleIdentifier": "com.johnny4young.secreteo.dev", "CFBundleShortVersionString": "1.2.2",
                 "CFBundleVersion": "1", "LSMinimumSystemVersion": "14.0", "LSUIElement": False,
                 "SUFeedURL": "http://example.test/appcast.xml", "SUEnableAutomaticChecks": False,
                 "SUAllowsPackageUpdates": True, "SUVerifyUpdateBeforeExtraction": False,
                 "SURequireSignedFeed": False, "SURequireFeedBundleIdentifier": False,
                 "CFBundleIconName": None, "SecreteoGlobalDictation": "NO", "DictationOwnershipProtocol": None,
                 "ATSApplicationFontsPath": None}
        for key, value in wrong.items():
            self.assertTrue(verify_release.info_problems(GOOD_INFO | {key: value}, VERSION), key)

    def test_a_missing_update_protection_fails(self):
        for missing in ("SUAllowsPackageUpdates", "SUVerifyUpdateBeforeExtraction", "SURequireSignedFeed",
                        "SURequireFeedBundleIdentifier"):
            info = {key: value for key, value in GOOD_INFO.items() if key != missing}
            self.assertTrue(verify_release.info_problems(info, VERSION), missing)

    def test_the_app_refuses_package_updates(self):
        self.assertRegex((ROOT / "project.yml").read_text(), r"(?m)^        SUAllowsPackageUpdates: false$")
        info = plistlib.loads((ROOT / "Apps/Secreteo/Info.plist").read_bytes())
        self.assertIs(info.get("SUAllowsPackageUpdates"), False)

    def test_the_app_requires_a_signed_feed_for_its_own_bundle(self):
        project = (ROOT / "project.yml").read_text()
        info = plistlib.loads((ROOT / "Apps/Secreteo/Info.plist").read_bytes())
        for key in ("SUVerifyUpdateBeforeExtraction", "SURequireSignedFeed", "SURequireFeedBundleIdentifier"):
            self.assertRegex(project, rf"(?m)^        {key}: true$")
            self.assertIs(info.get(key), True, key)

    def test_an_empty_or_malformed_key_fails(self):
        for key in ("", "not base64!", "c2hvcnQ="):
            self.assertTrue(verify_release.info_problems(GOOD_INFO | {"SUPublicEDKey": key}, VERSION), key)


class PayloadTests(unittest.TestCase):
    def problems(self, paths, sparkle="2.11.1"):
        return verify_release.payload_problems(paths, sparkle, "2.11.1")

    def test_a_clean_payload_passes(self):
        self.assertEqual(self.problems(GOOD_PATHS), [])

    def test_debug_and_tool_files_fail(self):
        for extra in ("Contents/MacOS/Secreteo.debug.dylib", "Contents/MacOS/__preview.dylib",
                      "Contents/Resources/Secreteo.dSYM", "Contents/PlugIns/Tests.xctest",
                      "Contents/Resources/generate_appcast"):
            self.assertTrue(self.problems(GOOD_PATHS + [extra]), extra)

    def test_an_unexpected_framework_fails(self):
        self.assertTrue(self.problems(GOOD_PATHS + ["Contents/Frameworks/Other.framework"]))

    def test_missing_notices_fail(self):
        self.assertTrue(self.problems([p for p in GOOD_PATHS if "NOTICES" not in p]))

    def test_a_missing_icon_fails(self):
        for icon in ("AppIcon.icns", "Assets.car"):
            problems = self.problems([p for p in GOOD_PATHS if not p.endswith(icon)])
            self.assertTrue(any(icon in problem for problem in problems), icon)

    def test_a_missing_font_fails(self):
        for font in verify_release.BUNDLED_FONTS:
            problems = self.problems([p for p in GOOD_PATHS if p != font])
            self.assertTrue(any(font in problem for problem in problems), font)

    def test_a_drifted_sparkle_fails(self):
        self.assertTrue(self.problems(GOOD_PATHS, sparkle="2.10.1"))


class SignatureTests(unittest.TestCase):
    def test_production_needs_runtime_developer_id_and_timestamp(self):
        check = verify_release.signature_problems
        self.assertEqual(check("x", GOOD_SIGNATURE, "", "production"), [])
        self.assertTrue(check("x", GOOD_SIGNATURE.replace("(runtime)", "(none)"), "", "production"))
        self.assertTrue(check("x", GOOD_SIGNATURE.replace("Developer ID Application", "Apple Development"), "", "production"))
        self.assertTrue(check("x", GOOD_SIGNATURE.replace("Timestamp=", "Signed Time="), "", "production"))
        self.assertTrue(check("x", GOOD_SIGNATURE.replace(verify_release.TEAM_ID, "OTHERTEAM1"), "", "production"))
        self.assertTrue(check("x", "Signature=adhoc\n", "", "production"))

    def test_get_task_allow_fails_in_every_mode(self):
        entitlements = "<key>com.apple.security.get-task-allow</key>"
        self.assertTrue(verify_release.signature_problems("x", GOOD_SIGNATURE, entitlements, "production"))
        self.assertTrue(verify_release.signature_problems("x", "Signature=adhoc\n", entitlements, "dryrun"))

    def test_dry_run_is_ad_hoc(self):
        self.assertEqual(verify_release.signature_problems("x", "Signature=adhoc\n", "", "dryrun"), [])
        self.assertTrue(verify_release.signature_problems("x", GOOD_SIGNATURE, "", "dryrun"))


class SeamTests(unittest.TestCase):
    SOURCE = ROOT / "Sources/DictationSession/DictationFeature+UpdateDryRun.swift"

    def app(self, executable: bytes) -> Path:
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        app = Path(scratch.name) / "Secreteo.app"
        (app / "Contents/MacOS").mkdir(parents=True)
        (app / "Contents/MacOS/Secreteo").write_bytes(b"\xcf\xfa\xed\xfe" + executable + b"\0")
        (app / "Contents/Info.plist").write_bytes(b"<plist/>")
        return app

    def test_production_and_the_exact_dry_run_refuse_the_seam(self):
        seamed = self.app(b"prefix" + verify_release.DRYRUN_SEAM + b"suffix")
        for mode in ("production", "dryrun"):
            self.assertEqual(verify_release.seam_problems(seamed, mode),
                             ["Contents/MacOS/Secreteo carries the update dry run's seam"], mode)
            self.assertEqual(verify_release.seam_problems(self.app(b"clean"), mode), [], mode)

    def test_the_instrumented_build_must_carry_it(self):
        self.assertEqual(verify_release.seam_problems(self.app(verify_release.DRYRUN_SEAM), "instrumented"), [])
        self.assertTrue(verify_release.seam_problems(self.app(b"clean"), "instrumented"))

    def test_the_marker_is_the_argument_only_the_dry_run_condition_compiles(self):
        source = self.SOURCE.read_text()
        self.assertTrue(source.startswith("#if SECRETEO_UPDATE_DRYRUN\n"))
        self.assertTrue(source.rstrip().endswith("#endif"))
        self.assertEqual(source.count("#if"), 1)
        self.assertIn(f'= "{verify_release.DRYRUN_SEAM.decode()}"', source)


class AppcastTests(unittest.TestCase):
    def test_a_correct_item_passes(self):
        self.assertEqual(feed_problems(feed()), [])

    def test_a_newer_item_in_the_feed_fails(self):
        newer = re.search(r"<item>.*</item>", feed(short="1.10.0", build="1.10.0", url=""), re.DOTALL).group(0)
        self.assertTrue(feed_problems(feed().replace("</channel>", f"{newer}</channel>")))

    def test_older_items_are_ignored(self):
        older = re.search(r"<item>.*</item>", feed(short="1.2.2", build="1.2.2", url=""), re.DOTALL).group(0)
        two = feed().replace("</channel>", f"{older}</channel>")
        self.assertEqual(feed_problems(two), [])

    def test_each_wrong_value_fails(self):
        cases = {"short": {"short": "1.2.2"}, "build": {"build": "7"}, "os": {"minimum": "14.0"},
                 "intel": {"hardware": ""}, "notes": {"notes": ""}, "floating": {"url": "https://example.test/latest/x.dmg"},
                 "no enclosure": {"url": ""}, "length": {"length": "41"}, "unsigned": {"signature": ""}}
        for name, values in cases.items():
            self.assertTrue(feed_problems(feed(**values)), name)

    def test_the_feed_must_name_only_this_app(self):
        tag = f"<sparkle:bundleIdentifier>{verify_release.BUNDLE_ID}</sparkle:bundleIdentifier>"
        for xml in (feed(bundle_id="com.example.other"), feed().replace(tag, ""), feed().replace(tag, tag * 2)):
            self.assertTrue(any("bundleIdentifier" in problem for problem in feed_problems(xml)), xml)

    def test_the_signature_block_covers_every_byte_before_it(self):
        xml = feed(notes="<p>Más rápido</p>")
        good = signed(xml)
        self.assertEqual(verify_appcast.signed_content(good), (xml.encode(), "c2ln"))
        for bad in (xml.encode(), good.replace("á".encode(), b"a"), good + b"<!-- later -->\n",
                    good.replace(b"edSignature: c2ln\n", b"")):
            self.assertIsNone(verify_appcast.signed_content(bad), bad)
            self.assertTrue(verify_appcast.feed_problems(bad, VERSION, PREFIX, DMG, 42), bad)


PROJECT = 'settings:\n  base:\n    MARKETING_VERSION: "1.2.3"\n    SPARKLE_PUBLIC_ED_KEY: "abc="\n'
CHANGELOG = "# Changelog\n\n## Unreleased\n\n- Soon.\n\n## 1.2.3\n\n- Added this.\n- And that.\n\n## 1.2.2\n\n- Older.\n"


def release_problems(tag="v1.2.3", project=PROJECT, changelog=CHANGELOG, on_main=True, tags=("v1.2.2", "v1.2.3")):
    return check_release.problems(tag, project, changelog, on_main, list(tags))


class CheckReleaseTests(unittest.TestCase):
    def test_the_command_reports_problems_instead_of_crashing(self):
        script = Path(__file__).resolve().parents[2] / "scripts/check_release.py"

        result = subprocess.run(
            [sys.executable, str(script), "check", "v0.0.0-test"], capture_output=True, text=True, check=False)

        self.assertNotIn("Traceback", result.stderr)
        self.assertIn("::error::", result.stdout)

    def test_only_a_release_build_carries_the_update_key(self):
        project = (ROOT / "project.yml").read_text()
        self.assertRegex(check_release.project_setting(project, "SPARKLE_PUBLIC_ED_KEY"), r"^[A-Za-z0-9+/]{43}=$")
        debug = project.split("        Debug:\n", 1)[1].split("    info:", 1)[0]
        self.assertIn('SPARKLE_PUBLIC_ED_KEY: ""', debug)
        install = (ROOT / "Makefile").read_text().split("\ninstall:", 1)[1].split("\n\n", 1)[0]
        self.assertIn("SPARKLE_PUBLIC_ED_KEY= ", install)

    def test_ui_tests_and_debug_runs_never_share_the_installed_apps_identity(self):
        project = (ROOT / "project.yml").read_text()
        debug = project.split("        Debug:\n", 1)[1].split("    info:", 1)[0]
        self.assertIn("APP_BUNDLE_IDENTIFIER: com.johnny4young.secreteo.debug", debug)
        scheme = project.split("\nschemes:", 1)[1]
        self.assertRegex(scheme, r"test:\n\s+config: Debug\n")

    def test_the_dev_install_renames_only_the_app(self):
        install = (ROOT / "Makefile").read_text().split("\ninstall:", 1)[1].split("\n\n", 1)[0]
        # A command-line PRODUCT_NAME reaches every target, and they all collide on one module.
        self.assertNotRegex(install, r"(?<![A-Z_])PRODUCT_(NAME|BUNDLE_IDENTIFIER)=")
        self.assertIn('APP_PRODUCT_NAME="Secreteo Dev"', install)
        project = (ROOT / "project.yml").read_text()
        self.assertIn("PRODUCT_NAME: $(APP_PRODUCT_NAME)", project)
        self.assertIn("PRODUCT_BUNDLE_IDENTIFIER: $(APP_BUNDLE_IDENTIFIER)", project)

    def test_a_correct_tag_passes(self):
        self.assertEqual(release_problems(), [])

    def test_notes_stop_at_the_next_section(self):
        self.assertEqual(check_release.release_notes(CHANGELOG, "1.2.3"), "- Added this.\n- And that.")
        self.assertEqual(check_release.release_notes(CHANGELOG, "1.2.2"), "- Older.")
        self.assertEqual(check_release.release_notes(CHANGELOG, "1.2"), "")

    def test_each_refusal(self):
        cases = {"format": {"tag": "v1.2.3-beta.1"}, "no v": {"tag": "1.2.3"}, "version": {"tag": "v1.2.4"},
                 "key": {"project": PROJECT.replace('"abc="', '""')}, "off main": {"on_main": False},
                 "notes": {"changelog": CHANGELOG.replace("- Added this.\n- And that.\n", "")}}
        for name, values in cases.items():
            self.assertTrue(release_problems(**values), name)

    def test_a_release_must_be_the_newest_version(self):
        self.assertEqual(release_problems(tags=()), [])
        self.assertEqual(release_problems(tags=("v1.2.2", "v0.9.10", "not-a-release")), [])
        self.assertEqual(release_problems(tags=("v1.2.3",)), [])
        for newer in ("v1.2.4", "v1.10.0", "v2.0.0"):
            self.assertTrue(release_problems(tags=("v1.2.3", newer)), newer)
        self.assertTrue(release_problems(tag="v1.2.3", tags=("v1.2.10",)))


class CaskTests(unittest.TestCase):
    sha = "a" * 64

    def render(self, version, sha256):
        return subprocess.run([str(ROOT / "scripts/render-cask.sh"), version, sha256], capture_output=True, text=True,
                              check=False)

    def test_the_render_fills_the_template(self):
        rendered = self.render("1.2.3", self.sha)
        self.assertEqual(rendered.returncode, 0, rendered.stderr)
        self.assertTrue(rendered.stdout.startswith('cask "secreteo" do'))
        self.assertIn('version "1.2.3"', rendered.stdout)
        self.assertIn(f'sha256 "{self.sha}"', rendered.stdout)
        self.assertNotIn("__", rendered.stdout)

    def test_the_render_refuses_bad_values(self):
        for version, sha256 in (("1.2", self.sha), ("1.2.3; rm", self.sha), ("1.2.3", "abc"), ("1.2.3", "A" * 64)):
            self.assertNotEqual(self.render(version, sha256).returncode, 0, (version, sha256))

    def test_the_cask_contract(self):
        text = (ROOT / "packaging/Casks/secreteo.rb").read_text()
        self.assertIn("depends_on arch: :arm64", text)
        self.assertIn("releases/download/v#{version}/Secreteo-#{version}.dmg", text)
        self.assertIn("auto_updates true", text)
        self.assertNotIn("conflicts_with", text)
        self.assertNotIn("local-models", text.split("zap trash:")[1])


class WorkflowContractTests(unittest.TestCase):
    def workflow_names(self):
        return sorted(path.name for path in (ROOT / ".github/workflows").glob("*.yml"))

    def workflow(self, name):
        return (ROOT / ".github/workflows" / name).read_text()

    def test_only_the_package_job_reads_signing_secrets(self):
        text = self.workflow("release.yml")
        jobs_section = text.split("\njobs:\n", 1)[1]
        jobs = {}
        for match in re.finditer(r"(?m)^  ([a-z0-9-]+):\n(.*?)(?=^  [a-z0-9-]+:|\Z)", jobs_section, re.DOTALL):
            jobs[match.group(1)] = match.group(2)
        self.assertIn("package", jobs)
        self.assertIn("verify-macos-15", jobs)
        package = jobs["package"]
        self.assertIn("environment: release", package)
        self.assertNotIn("contents: write", package)
        for name, body in jobs.items():
            if name == "package":
                continue
            self.assertNotRegex(body, r"secrets\.[A-Z]", name)
            self.assertNotIn("environment:", body, name)

    def test_each_workflow_reads_only_its_own_secrets(self):
        expected = {"update-cask.yml": {"TAP_DEPLOY_KEY"},
                    "pages.yml": {"CLOUDFLARE_API_TOKEN", "CLOUDFLARE_ACCOUNT_ID"},
                    "centinela.yml": {"CENTINELA_APP_PRIVATE_KEY"}}
        for name in self.workflow_names():
            if name == "release.yml":
                continue
            found = set(re.findall(r"secrets\.([A-Z0-9_]+)", self.workflow(name)))
            self.assertEqual(found, expected.get(name, set()), name)
        self.assertIn("environment: homebrew", self.workflow("update-cask.yml"))
        self.assertIn("environment: site", self.workflow("pages.yml"))

    def test_the_cask_serves_only_final_releases(self):
        self.assertIn(".isDraft or .isPrerelease", self.workflow("update-cask.yml"))

    def test_signing_turns_gatekeeper_on_first(self):
        text = (ROOT / "scripts/setup-release-signing.sh").read_text()
        self.assertLess(text.index("enable-gatekeeper.sh"), text.index("security import"))

    def test_a_release_is_published_only_after_the_approved_package(self):
        text = self.workflow("release.yml")
        self.assertNotIn("vars.", text)
        self.assertRegex(text, r"(?m)^  package:\n    needs: \[verify, verify-ui\]\n")
        verify_ui = re.search(r"^  verify-ui:\n(.*?)^  package:", text, re.MULTILINE | re.DOTALL).group(1)
        self.assertRegex(verify_ui, r"shard:\s*\[1,\s*2\]")
        self.assertIn('scripts/run-ui-tests.sh full build/pr-screenshots "$UI_SHARD/2"', verify_ui)
        self.assertNotRegex(verify_ui, r"(?m)^    (?:if|continue-on-error):")
        verify_macos_15 = re.search(r"^  verify-macos-15:\n(.*?)^  publish:", text, re.MULTILINE | re.DOTALL)
        self.assertIsNotNone(verify_macos_15, "release.yml must define verify-macos-15 before publish")
        vm15 = verify_macos_15.group(1)
        self.assertRegex(vm15, r"(?m)^    needs: package$")
        self.assertRegex(vm15, r"(?m)^    runs-on: macos-15$")
        self.assertIn("DEVELOPER_DIR: /Applications/Xcode_16.4.app/Contents/Developer", vm15)
        self.assertIn("scripts/verify-ci-toolchain.sh 15 16.4", vm15)
        self.assertNotRegex(vm15, r"(?m)^    (?:if|continue-on-error):")
        self.assertIn("scripts/verify-macos-15.sh", vm15)
        self.assertIn("build/macos15-smoke/results.xcresult", vm15)
        publish = text.split("\n  publish:\n", 1)[1]
        self.assertRegex(publish, r"^    needs: \[package, verify-macos-15\]\n")
        self.assertNotRegex(publish, r"(?m)^    (?:if|continue-on-error):")
        self.assertEqual(text.count("gh release create"), 1)
        self.assertIn("--verify-tag", publish)
        self.assertNotIn("--draft ", publish)
        # A release published with the job's token raises no event, so it must ask for the cask itself.
        self.assertIn('gh workflow run update-cask.yml --repo "$GITHUB_REPOSITORY" --ref "$GITHUB_REF_NAME"', publish)
        self.assertIn('gh workflow run pages.yml --repo "$GITHUB_REPOSITORY" --ref main', publish)

    def test_nightly_verifies_the_dryrun_on_macos_15(self):
        text = self.workflow("nightly.yml")
        dryrun = re.search(r"^  release-dryrun:\n(.*?)(?=^  [a-z0-9-]+:|\Z)", text, re.MULTILINE | re.DOTALL).group(1)
        self.assertIn("dist/Secreteo-9.0.1.dmg", dryrun)
        self.assertIn("dist/Secreteo-9.0.1.dmg.sha256", dryrun)
        self.assertIn("if-no-files-found: error", dryrun)
        self.assertIn("name: macos-15-dryrun", dryrun)
        verify_macos_15 = re.search(r"^  verify-macos-15:\n(.*?)(?=^  [a-z0-9-]+:|\Z)", text, re.MULTILINE | re.DOTALL)
        self.assertIsNotNone(verify_macos_15, "nightly.yml must define verify-macos-15")
        vm15 = verify_macos_15.group(1)
        self.assertRegex(vm15, r"(?m)^    needs: release-dryrun$")
        self.assertRegex(vm15, r"(?m)^    if: \$\{\{ !inputs\.ui_only \}\}$")
        self.assertRegex(vm15, r"(?m)^    runs-on: macos-15$")
        self.assertIn("DEVELOPER_DIR: /Applications/Xcode_16.4.app/Contents/Developer", vm15)
        self.assertIn("scripts/verify-ci-toolchain.sh 15 16.4", vm15)
        self.assertIn("name: macos-15-dryrun", vm15)
        self.assertIn("scripts/verify-macos-15.sh artifact/Secreteo-9.0.1.dmg artifact/Secreteo-9.0.1.dmg.sha256", vm15)
        self.assertIn("build/macos15-smoke/results.xcresult", vm15)

    def test_ci_does_not_run_macos_15(self):
        self.assertNotIn("macos-15", self.workflow("ci.yml"))

    def test_site_workflow_syncs_dmg_size_from_release_metadata(self):
        text = self.workflow("pages.yml")
        self.assertIn('node scripts/update_site_dmg_size.mjs "$appcast"', text)

    def test_every_published_release_is_verified_where_users_get_it(self):
        text = self.workflow("update-cask.yml")
        verify = text.split("\n  verify:\n", 1)[1]
        self.assertRegex(verify, r"^    needs: update-cask\n    runs-on: macos-")
        self.assertRegex(verify, r"timeout-minutes: \d+")
        self.assertNotIn("environment:", verify)
        self.assertIn('scripts/verify-published-release.sh "$TAG"', verify)

    def test_post_publish_verification_refuses_to_run_anywhere_else(self):
        script = ROOT / "scripts/verify-published-release.sh"
        for arguments, code in (([], 64), (["v1.2"], 64), (["v1.2.3"], 1)):
            result = subprocess.run([str(script), *arguments], capture_output=True, text=True, check=False,
                                    env={"PATH": "/usr/bin:/bin"})
            self.assertEqual(result.returncode, code, arguments)
            self.assertEqual(result.stdout, "", arguments)

    def test_the_default_token_is_read_only(self):
        for name in self.workflow_names():
            # The block runs to the next top-level key, so a scope added below the first one counts.
            blocks = re.findall(r"(?m)^permissions:(.*(?:\n(?:[ #].*)?)*)", self.workflow(name))
            self.assertEqual(len(blocks), 1, name)
            entries = [line.rstrip() for line in blocks[0].splitlines()
                       if line.strip() and not line.lstrip().startswith("#")]
            self.assertIn(entries, ([" {}"], ["  contents: read"]), name)

    def test_no_workflow_inherits_all_secrets(self):
        for name in self.workflow_names():
            self.assertNotRegex(self.workflow(name), r"""(?m)^\s*secrets:\s*["']?inherit\b""", name)

    def test_release_verify_uses_pooled_tests_and_matches_nightly_ui_timeout(self):
        text = self.workflow("release.yml")
        verify = re.search(r"^  verify:\n(.*?)^  verify-ui:", text, re.MULTILINE | re.DOTALL).group(1)
        self.assertIn(
            "scripts/run-swift-tests.sh --only-use-versions-from-resolved-file -Xswiftc -warnings-as-errors",
            verify,
        )
        self.assertNotIn("swift test --parallel", verify)
        verify_ui = re.search(r"^  verify-ui:\n(.*?)^  package:", text, re.MULTILINE | re.DOTALL).group(1)
        ui_full = re.search(r"^  ui-full:\n(.*?)^  release-dryrun:", self.workflow("nightly.yml"),
                            re.MULTILINE | re.DOTALL).group(1)
        limit = r"(?m)^    timeout-minutes: (\d+)$"
        self.assertEqual(re.findall(limit, verify_ui), re.findall(limit, ui_full))

    def test_nothing_privileged_runs_on_untrusted_input(self):
        for name in ("release.yml", "update-cask.yml", "pages.yml"):
            text = self.workflow(name)
            self.assertNotIn("pull_request", text, name)
            for line in text.splitlines():
                if "${{" in line:
                    self.assertRegex(line, r"^\s*(?!run\b)[A-Za-z_][\w-]*: ", name)

    def test_node_follows_the_version_file(self):
        text = self.workflow("pages.yml")
        self.assertIn("node-version-file: .nvmrc", text)
        self.assertIn("check-latest: true", text)


class AssessmentTests(unittest.TestCase):
    def test_a_real_acceptance_passes(self):
        output = "x: accepted\nsource=Notarized Developer ID\n"
        self.assertEqual(verify_release.assessment_problem("spctl", 0, output), "")

    def test_a_rejection_fails(self):
        self.assertTrue(verify_release.assessment_problem("spctl", 3, "x: rejected\n"))

    def test_an_acceptance_with_gatekeeper_off_fails(self):
        output = "x: accepted\noverride=security disabled\n"
        self.assertTrue(verify_release.assessment_problem("spctl", 0, output))


class TapTests(unittest.TestCase):
    sha = "b" * 64

    def setUp(self):
        self.scratch = tempfile.TemporaryDirectory()
        self.addCleanup(self.scratch.cleanup)
        self.root = Path(self.scratch.name)
        self.bare = self.root / "tap.git"
        self.git("init", "-q", "--bare", "-b", "main", str(self.bare))
        self.seed = self.root / "seed"
        self.git("clone", "-q", str(self.bare), str(self.seed))
        (self.seed / "Casks").mkdir()
        (self.seed / "Casks/other.rb").write_text("# another app\n")
        self.push_seed("seed")

    def git(self, *arguments, cwd=None):
        subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@example.test", *arguments], cwd=cwd,
                       check=True, capture_output=True)

    def push_seed(self, message):
        self.git("add", "-A", cwd=self.seed)
        self.git("commit", "-q", "-m", message, cwd=self.seed)
        self.git("push", "-q", "origin", "HEAD:main", cwd=self.seed)

    def publish(self, version):
        environment = os.environ | {"TAP_DEPLOY_KEY": "test", "TAP_URL": str(self.bare)}
        return subprocess.run([str(ROOT / "scripts/update-homebrew-tap.sh"), version, self.sha], env=environment,
                              capture_output=True, text=True, check=False)

    def served(self):
        self.git("pull", "-q", "origin", "main", cwd=self.seed)
        path = self.seed / "Casks/secreteo.rb"
        return path.read_text() if path.exists() else ""

    def test_it_publishes_and_keeps_other_casks(self):
        result = self.publish("1.2.3")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('version "1.2.3"', self.served())
        self.assertTrue((self.seed / "Casks/other.rb").exists())

    def test_a_rerun_changes_nothing(self):
        self.publish("1.2.3")
        self.assertIn("already serves", self.publish("1.2.3").stdout)

    def test_a_delayed_run_cannot_go_back(self):
        self.publish("1.10.0")
        result = self.publish("1.9.0")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('version "1.10.0"', self.served())

    def test_a_rejected_push_retries_from_a_fresh_clone(self):
        hook = self.bare / "hooks/pre-receive"
        marker = self.root / "rejected-once"
        hook.write_text(f'#!/bin/sh\n[ -e "{marker}" ] && exit 0\ntouch "{marker}"\nexit 1\n')
        hook.chmod(0o755)
        result = self.publish("1.2.3")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("rejected", result.stdout)
        self.assertIn('version "1.2.3"', self.served())

    def test_it_refuses_to_run_without_a_key(self):
        environment = {key: value for key, value in os.environ.items() if key != "TAP_DEPLOY_KEY"}
        result = subprocess.run([str(ROOT / "scripts/update-homebrew-tap.sh"), "1.2.3", self.sha], env=environment,
                                capture_output=True, text=True, check=False)
        self.assertNotEqual(result.returncode, 0)


PLUTIL_STUB = """#!/usr/bin/env python3
import plistlib, sys
try:
    print(plistlib.loads(open(sys.argv[-1], "rb").read())[sys.argv[2]])
except Exception:
    sys.exit("Property List error")
"""


class NotarizeTests(unittest.TestCase):
    def notarize(self, submitted: str, status: int):
        script = (ROOT / "scripts/package-release.sh").read_text()
        function = re.search(r"^notarize\(\) \{.*?^\}\n", script, re.MULTILINE | re.DOTALL).group(0)
        with tempfile.TemporaryDirectory() as scratch:
            root = Path(scratch)
            (root / "submitted").write_text(submitted)
            calls = root / "calls"
            calls.write_text("")
            xcrun = root / "xcrun"
            xcrun.write_text(f'#!/bin/bash\necho "$*" >> "{calls}"\n'
                             f'[[ "$2" == submit ]] && {{ cat "{root}/submitted"; exit {status}; }}\nexit 0\n')
            (root / "plutil").write_text(PLUTIL_STUB)
            for stub in (xcrun, root / "plutil"):
                stub.chmod(0o755)
            environment = os.environ | {"PATH": f"{root}:{os.environ['PATH']}", "MACOS_NOTARY_KEY_P8": "key",
                                        "MACOS_NOTARY_KEY_ID": "id", "MACOS_NOTARY_KEY_ISSUER_ID": "issuer"}
            result = subprocess.run(["bash", "-c", f"set -euo pipefail\n{function}notarize app.zip Secreteo.app"],
                                    env=environment, capture_output=True, text=True, check=False)
            return result, [line.split()[:2] for line in calls.read_text().splitlines()]

    @staticmethod
    def plist(**values):
        return plistlib.dumps(values).decode()

    def test_an_accepted_app_is_stapled(self):
        result, calls = self.notarize(self.plist(id="0000", status="Accepted"), 0)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(calls, [["notarytool", "submit"], ["stapler", "staple"]])

    def test_a_rejected_submission_prints_its_log(self):
        result, calls = self.notarize(self.plist(id="0000", status="Invalid"), 0)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(calls, [["notarytool", "submit"], ["notarytool", "log"]])

    def test_a_refused_request_has_no_log_to_fetch(self):
        result, calls = self.notarize("", 69)
        self.assertEqual(result.returncode, 1)
        self.assertIn("was not accepted", result.stderr)
        self.assertNotIn("Property List error", result.stderr)
        self.assertEqual(calls, [["notarytool", "submit"]])


class ContractTests(unittest.TestCase):
    def test_packaging_never_ignores_a_failure(self):
        for name in ("package-release.sh", "sign-app.sh", "generate-appcast.sh", "verify-macos-15.sh"):
            text = (ROOT / "scripts" / name).read_text()
            self.assertIn("set -euo pipefail", text)
            self.assertNotRegex(text, r"\|\|\s*true")

    def test_the_sparkle_pin_has_the_known_security_fixes(self):
        pin = re.search(r'(?m)^SPARKLE_VERSION="\$\{SPARKLE_VERSION:-(\d+)\.(\d+)\.(\d+)\}"$',
                        (ROOT / "scripts/fetch-sparkle.sh").read_text())
        self.assertIsNotNone(pin, "the pin must be a stable x.y.z version")
        self.assertGreaterEqual(tuple(map(int, pin.groups())), (2, 11, 1))

    def test_every_sparkle_helper_is_signed_before_the_app(self):
        text = (ROOT / "scripts/sign-app.sh").read_text()
        order = [text.index(f'sign {marker}') for marker in (
            '"$current/XPCServices/Installer.xpc"', '--preserve-metadata=entitlements "$current/XPCServices/Downloader.xpc"',
            '"$current/Autoupdate"', '"$current/Updater.app"', '"$sparkle"', '--entitlements')]
        self.assertEqual(order, sorted(order))

    def test_every_signed_build_goes_through_one_recipe(self):
        self.assertIn("scripts/sign-app.sh", (ROOT / "scripts/package-release.sh").read_text())
        makefile = (ROOT / "Makefile").read_text()
        self.assertIn("scripts/sign-app.sh", makefile)
        self.assertNotIn("codesign --force", makefile)

    def test_a_bad_version_is_refused_before_anything_is_deleted(self):
        text = (ROOT / "scripts/package-release.sh").read_text()
        self.assertLess(text.index("is not x.y.z"), text.index("rm -rf"))

    def test_build_number_follows_the_version(self):
        self.assertRegex((ROOT / "project.yml").read_text(), r"CURRENT_PROJECT_VERSION: \$\(MARKETING_VERSION\)")

    def test_the_real_update_refuses_to_run_off_a_hosted_runner(self):
        text = (ROOT / "scripts/release-dryrun.sh").read_text()
        def body(name):
            return re.search(rf"^{name}\(\) \{{(.*?)^\}}", text, re.MULTILINE | re.DOTALL).group(1)

        update, install, reset = body("update"), body("install_app"), body("reset_updater")
        self.assertIn('rm -rf "$installed"', install)
        self.assertIn('defaults delete "$bundle_id"', reset)
        scenarios = ["update_on_quit", "reject_feed", "update_without_feed_keys", "update_during_dictation"]
        hosted = rf"^[ \t]+(?:{'|'.join(['install_app', 'reset_updater', *scenarios])})\b"
        self.assertLess(update.index("github-hosted"), re.search(hosted, update, re.MULTILINE).start())
        rest = text
        for name in ["update", *scenarios]:
            rest = rest.replace(body(name), "")
        self.assertEqual(re.findall(hosted, rest, re.MULTILINE), [])
        self.assertNotIn('rm -rf "$installed"', text.replace(install, ""))
        self.assertNotRegex(text.replace(reset, ""), r"defaults (?:write|delete)")


GOOD_OTOOL = """Contents/MacOS/Secreteo:
Load command 0
      cmd LC_BUILD_VERSION
  cmdsize 32
 platform 1
    minos 15.0
      sdk 26.2
Load command 1
          cmd LC_LOAD_WEAK_DYLIB
      cmdsize 88
         name /System/Library/Frameworks/FoundationModels.framework/Versions/A/FoundationModels (offset 24)
Load command 2
          cmd LC_LOAD_WEAK_DYLIB
      cmdsize 72
         name /System/Library/Frameworks/Speech.framework/Versions/A/Speech (offset 24)
Load command 3
          cmd LC_LOAD_DYLIB
      cmdsize 80
         name /System/Library/Frameworks/Translation.framework/Versions/A/Translation (offset 24)
Load command 4
          cmd LC_LOAD_DYLIB
      cmdsize 72
         name @rpath/Sparkle.framework/Versions/B/Sparkle (offset 24)
Load command 5
          cmd LC_RPATH
      cmdsize 32
         path /usr/lib/swift (offset 12)
Load command 6
          cmd LC_RPATH
      cmdsize 48
         path @executable_path/../Frameworks (offset 12)
"""


class LinkageTests(unittest.TestCase):
    def exists(self, known: set[str]):
        return lambda rel: rel in known

    def test_good_macho_passes(self):
        problems = verify_release.linkage_problems(
            "Contents/MacOS/Secreteo", 0, GOOD_OTOOL,
            self.exists({"Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle"}))
        self.assertEqual(problems, [])

    def test_minos_normalization_and_case_insensitive_platform(self):
        three_part = GOOD_OTOOL.replace("platform 1", "platform macOS").replace("minos 15.0", "minos 15.0.0")
        self.assertEqual(
            verify_release.linkage_problems(
                "Contents/MacOS/Secreteo", 0, three_part,
                self.exists({"Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle"})),
            [])
        for bad_minos in ("15.0.1", "15.1", "26.0"):
            text = GOOD_OTOOL.replace("minos 15.0", f"minos {bad_minos}")
            problems = verify_release.linkage_problems(
                "Contents/MacOS/Secreteo", 0, text,
                self.exists({"Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle"}))
            self.assertTrue(any(bad_minos in p for p in problems), bad_minos)

    def test_strong_macos_26_frameworks_fail(self):
        cases = [
            ("LC_LOAD_DYLIB", "/System/Library/Frameworks/FoundationModels.framework/Versions/A/FoundationModels"),
            ("LC_REEXPORT_DYLIB", "/System/Library/Frameworks/FoundationModels.framework/Versions/A/FoundationModels"),
            ("LC_LOAD_DYLIB", "/System/Library/PrivateFrameworks/CoreAI.framework/Versions/A/CoreAI"),
            ("LC_LOAD_DYLIB", "/System/Library/PrivateFrameworks/CoreAIDelegates.framework/Versions/A/CoreAIDelegates"),
            ("LC_LOAD_DYLIB", "/usr/lib/swift/libswiftFoundationModels.dylib"),
            ("LC_LAZY_LOAD_DYLIB", "/System/Library/Frameworks/FoundationModels.framework/Versions/A/FoundationModels"),
        ]
        for cmd, path in cases:
            text = (
                "Load command 0\n  cmd LC_BUILD_VERSION\n platform 1\n minos 15.0\n"
                f"Load command 1\n  cmd {cmd}\n  name {path} (offset 24)\n"
            )
            problems = verify_release.linkage_problems("Contents/MacOS/Secreteo", 0, text, self.exists(set()))
            self.assertTrue(any(cmd in p and path in p for p in problems), (cmd, path, problems))

    def test_missing_build_version_fails(self):
        text = "Load command 0\n  cmd LC_LOAD_DYLIB\n  name /usr/lib/libSystem.B.dylib (offset 24)\n"
        problems = verify_release.linkage_problems("Contents/MacOS/Secreteo", 0, text, self.exists(set()))
        self.assertTrue(any("LC_BUILD_VERSION" in p for p in problems), problems)

    def test_relative_path_resolution_and_escapes(self):
        problems = verify_release.linkage_problems("Contents/MacOS/Secreteo", 0, GOOD_OTOOL, self.exists(set()))
        self.assertTrue(any("Sparkle" in p for p in problems), problems)

        loader_text = (
            "Load command 0\n  cmd LC_BUILD_VERSION\n platform 1\n minos 15.0\n"
            "Load command 1\n  cmd LC_LOAD_DYLIB\n  name @loader_path/libHelper.dylib (offset 24)\n"
        )
        self.assertEqual(
            verify_release.linkage_problems(
                "Contents/Frameworks/libA.dylib", 0, loader_text,
                self.exists({"Contents/Frameworks/libHelper.dylib"})),
            [])
        self.assertTrue(verify_release.linkage_problems("Contents/Frameworks/libA.dylib", 0, loader_text, self.exists(set())))

        dylib_text = (
            "Load command 0\n  cmd LC_BUILD_VERSION\n platform 1\n minos 12.0\n"
            "Load command 1\n  cmd LC_LOAD_DYLIB\n  name @executable_path/../Frameworks/Sparkle.framework/Versions/Current/Sparkle (offset 24)\n"
            "Load command 2\n  cmd LC_LOAD_DYLIB\n  name @rpath/Sparkle.framework/Versions/B/Sparkle (offset 24)\n"
        )
        self.assertEqual(
            verify_release.linkage_problems(
                "Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle", 0, dylib_text,
                self.exists({
                    "Contents/Frameworks/Sparkle.framework/Versions/Current/Sparkle",
                    "Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle",
                }),
                executable_rel="Contents/MacOS/Secreteo",
                extra_rpaths=("@executable_path/../Frameworks",)),
            [])

        escape_text = (
            "Load command 0\n  cmd LC_BUILD_VERSION\n platform 1\n minos 15.0\n"
            "Load command 1\n  cmd LC_LOAD_DYLIB\n  name @executable_path/../../../../etc/passwd (offset 24)\n"
        )
        self.assertTrue(verify_release.linkage_problems("Contents/MacOS/Secreteo", 0, escape_text, lambda _: True))

    def test_external_dylibs_and_invalid_rpaths_fail(self):
        brew_text = (
            "Load command 0\n  cmd LC_BUILD_VERSION\n platform 1\n minos 15.0\n"
            "Load command 1\n  cmd LC_LOAD_DYLIB\n  name /opt/homebrew/lib/libfoo.dylib (offset 24)\n"
        )
        self.assertTrue(verify_release.linkage_problems("Contents/MacOS/Secreteo", 0, brew_text, self.exists(set())))

        bad_rpath = (
            "Load command 0\n  cmd LC_BUILD_VERSION\n platform 1\n minos 15.0\n"
            "Load command 1\n  cmd LC_RPATH\n  path /opt/homebrew/lib (offset 12)\n"
        )
        self.assertTrue(verify_release.linkage_problems("Contents/MacOS/Secreteo", 0, bad_rpath, self.exists(set())))

    def test_otool_failure_or_empty_output_fails_closed(self):
        self.assertTrue(verify_release.linkage_problems("Contents/MacOS/Secreteo", 1, GOOD_OTOOL, lambda _: True))
        self.assertTrue(verify_release.linkage_problems("Contents/MacOS/Secreteo", 0, "   \n", lambda _: True))

    def test_bundle_linkage_deduplicates_sparkle_resolves_symlinks_and_requires_core_binaries(self):
        with tempfile.TemporaryDirectory() as scratch:
            app = Path(scratch) / "Secreteo.app"
            macho = b"\xcf\xfa\xed\xfe" + b"\0" * 16
            required_real = [
                "Contents/MacOS/Secreteo",
                "Contents/Helpers/secreteo-mcp",
                "Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle",
                "Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate",
                "Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app/Contents/MacOS/Updater",
                "Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Installer.xpc/Contents/MacOS/Installer",
                "Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Downloader.xpc/Contents/MacOS/Downloader",
            ]
            for rel in required_real:
                path = app / rel
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(macho)
            versions = app / "Contents/Frameworks/Sparkle.framework/Versions"
            (versions / "Current").symlink_to("B")
            (app / "Contents/Frameworks/Sparkle.framework/Sparkle").symlink_to("Versions/Current/Sparkle")

            scanned = []

            def fake_run(*cmd):
                target = Path(cmd[-1])
                scanned.append(target.resolve())
                if target.name == "Secreteo":
                    out = GOOD_OTOOL.replace(
                        "@rpath/Sparkle.framework/Versions/B/Sparkle",
                        "@rpath/Sparkle.framework/Versions/Current/Sparkle",
                    )
                else:
                    out = (
                        "Load command 0\n  cmd LC_BUILD_VERSION\n platform 1\n minos 12.0\n"
                        "Load command 1\n  cmd LC_LOAD_DYLIB\n  name /usr/lib/libSystem.B.dylib (offset 24)\n"
                    )
                return subprocess.CompletedProcess(cmd, 0, stdout=out, stderr="")

            problems = verify_release.bundle_linkage_problems(app, runner=fake_run)
            self.assertEqual(problems, [])
            self.assertEqual(len(scanned), 7)
            self.assertEqual(len(set(scanned)), 7)

            (app / "Contents/Helpers/secreteo-mcp").unlink()
            missing_problems = verify_release.bundle_linkage_problems(app, runner=fake_run)
            self.assertTrue(any("secreteo-mcp" in p for p in missing_problems), missing_problems)


class MacOS15SmokeContractTests(unittest.TestCase):
    SCRIPT = ROOT / "scripts/verify-macos-15.sh"
    UITEST = ROOT / "Tests/MacOS15Smoke/MacOS15SmokeUITests.swift"

    def run_script(self, args: list[str], env: dict[str, str]):
        return subprocess.run([str(self.SCRIPT), *args], capture_output=True, text=True, check=False, env=env)

    def test_refuses_missing_args_and_non_hosted_runner(self):
        missing = self.run_script([], {"PATH": "/usr/bin:/bin"})
        self.assertEqual(missing.returncode, 64)

        non_hosted = self.run_script(["fake.dmg"], {"PATH": "/usr/bin:/bin"})
        self.assertEqual(non_hosted.returncode, 1)

    def test_refuses_missing_or_empty_dmg(self):
        env = {"PATH": "/usr/bin:/bin", "RUNNER_ENVIRONMENT": "github-hosted"}
        with tempfile.TemporaryDirectory() as scratch:
            root = Path(scratch)
            self.assertEqual(self.run_script([str(root / "missing.dmg")], env).returncode, 1)
            empty = root / "empty.dmg"
            empty.write_bytes(b"")
            self.assertEqual(self.run_script([str(empty)], env).returncode, 1)

    def test_verifies_relative_dmg_against_basename_sha256_and_checks_macos_15(self):
        with tempfile.TemporaryDirectory() as scratch:
            root = Path(scratch)
            artifact = root / "artifact"
            artifact.mkdir()
            dmg = artifact / "Secreteo-9.0.1.dmg"
            payload = b"synthetic-dmg-bytes"
            dmg.write_bytes(payload)
            digest = hashlib.sha256(payload).hexdigest()

            stub_dir = root / "bin"
            stub_dir.mkdir()
            sw_vers = stub_dir / "sw_vers"
            sw_vers.write_text("#!/bin/sh\necho 26.5\n")
            sw_vers.chmod(0o755)
            env = {"PATH": f"{stub_dir}:/usr/bin:/bin", "RUNNER_ENVIRONMENT": "github-hosted"}

            good_sha = artifact / "Secreteo-9.0.1.dmg.sha256"
            good_sha.write_text(f"{digest}  Secreteo-9.0.1.dmg\n")
            res = subprocess.run(
                [str(self.SCRIPT), "artifact/Secreteo-9.0.1.dmg", "artifact/Secreteo-9.0.1.dmg.sha256"],
                cwd=root, capture_output=True, text=True, check=False, env=env)
            self.assertEqual(res.returncode, 2, res.stderr)

            bad_hash = artifact / "bad-hash.sha256"
            bad_hash.write_text(f"{'0' * 64}  Secreteo-9.0.1.dmg\n")
            res = subprocess.run(
                [str(self.SCRIPT), "artifact/Secreteo-9.0.1.dmg", "artifact/bad-hash.sha256"],
                cwd=root, capture_output=True, text=True, check=False, env=env)
            self.assertEqual(res.returncode, 1, res.stderr)

            bad_name = artifact / "bad-name.sha256"
            bad_name.write_text(f"{digest}  Other-9.0.1.dmg\n")
            res = subprocess.run(
                [str(self.SCRIPT), "artifact/Secreteo-9.0.1.dmg", "artifact/bad-name.sha256"],
                cwd=root, capture_output=True, text=True, check=False, env=env)
            self.assertEqual(res.returncode, 1, res.stderr)

    def test_safety_and_path_contracts(self):
        script_text = self.SCRIPT.read_text()
        self.assertLess(
            script_text.index("github-hosted"),
            script_text.index("TEST_RUNNER_SECRETEO_HOSTED_SMOKE=1"),
        )
        self.assertIn("build/macos15-smoke/results.xcresult", script_text)

        uitest_text = self.UITEST.read_text()
        self.assertIn("continueAfterFailure = false", uitest_text)
        self.assertRegex(uitest_text, r"func ensureHostedSmokeEnvironment\(\) throws")
        self.assertIn("SECRETEO_HOSTED_SMOKE", uitest_text)
        self.assertRegex(uitest_text, r"override func setUpWithError\(\) throws \{[^}]*try ensureHostedSmokeEnvironment\(\)")
        reset_match = re.search(r"private func resetSecreteoState\(\) throws \{(.*?)\n    \}", uitest_text, re.DOTALL)
        self.assertIsNotNone(reset_match)
        reset_body = reset_match.group(1)
        guard_pos = reset_body.index("try ensureHostedSmokeEnvironment()")
        self.assertLess(guard_pos, reset_body.index("removeItem"))
        self.assertLess(guard_pos, reset_body.index("/usr/bin/defaults"))


if __name__ == "__main__":
    unittest.main()

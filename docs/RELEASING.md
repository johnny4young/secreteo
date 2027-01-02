# Releasing

A `v*` tag runs `release.yml`. The owner approves the `release` Environment, and that is the only step that waits for a person ([D30](DECISIONS.md#d30-one-owner-decision-per-release)). Nothing reaches users before it. The release then publishes itself, and `update-cask.yml` checks what users get.

## Routine release, step by step

Every release from 1.0.0 to 1.4.0 followed this path. An agent can run it top to bottom; the sections below hold the detail. Nothing is built, signed or notarized on a local Mac: a tag does all of it on a hosted runner.

1. **Pick the version.** Compare the `## Unreleased` entries in `CHANGELOG.md` with the last tag, `git tag --list 'v*' | sort -V | tail -1`. Use a minor version when they add features and a patch version when they only fix. Say why in the preparation PR. If `## Unreleased` is empty, there is nothing to release.
2. **Open the preparation PR** from a worktree on `origin/main`, on branch `chore/prepare-<version>`, titled `chore: prepare <version>`. It changes two files, plus the copy below when the minimum macOS changed:
   - `project.yml`: `MARKETING_VERSION: "<version>"`. `CURRENT_PROJECT_VERSION` follows it.
   - `CHANGELOG.md`: a `## <version>` line under `## Unreleased`, so the entries move under it and `## Unreleased` stays, empty, on top. The heading carries no date. That section becomes the release notes and the appcast's embedded notes.

   README and both landing pages describe the latest release, because that is what their links download. `Tests/Tooling/test_site_dmg_size.mjs` holds their minimum macOS to the one in `project.yml` at that release's tag. So a PR that changes the minimum mid-cycle leaves them alone, and copy for an unreleased feature waits for this PR.
   - If the minimum changed since the last release, update `README.md`, `site/index.html` and `site/es/index.html` here.
   - `scripts/verify_release.py`, `scripts/verify_appcast.py` and `packaging/Casks/secreteo.rb` must already hold the new minimum. A stale `verify_release.py` fails only after the owner's approval, and a stale `verify_appcast.py` only after the release is published.
   - The macOS 15 run must move to the new minimum too, or it blocks `publish` after the approval: the version check in `scripts/verify-macos-15.sh`, `runs-on` and `verify-ci-toolchain.sh` in the `verify-macos-15` job of `release.yml` and `nightly.yml`, and `Tests/MacOS15Smoke/project.yml`.
   - GitHub deprecates the `macos-15` runner image on **2027-08-02** and retires it on **2027-11-29** (`actions/runner-images#15456`; brownouts proposed for **2027-11-01 to 2027-11-24**). Before **2027-08-02**, choose one of: run Sequoia in a self-hosted Tart VM, raise minimum macOS to 26, or retire the hosted `verify-macos-15` lane.
   - Merging this PR deploys the site, so that copy is early until the release is out.

   No README or site string names the app version. Check it before pushing:

   ```sh
   python3 scripts/check_release.py notes <version>   # prints the section; fails if it is empty
   scripts/check-repository-hygiene.sh
   swiftlint lint --strict --no-cache
   make release-dryrun                                 # optional; packages into build/dryrun with a throwaway key
   ```

   Merge it by squash once `gate` is green. **Its merge commit is the release commit.**
3. **Prove the release commit.**
   - The `CI` push run on it is green (Linux hygiene, tooling, and lint; macOS `unit` already passed on the merged PR): `gh run list --workflow ci.yml --commit <release-sha>`.
   - The full UI plan passed on it. Pull requests run only `unit` on macOS, `nightly.yml` has no cron schedule, and the tag's `verify` job runs the full plan; 1.4.0's first tag failed there. Run `make test-ui-full` locally or dispatch `nightly.yml` manually: `gh workflow run nightly.yml --ref main -f ui_only=true` (its only input), then `gh run list --workflow nightly.yml --commit <release-sha>`. The dispatch runs the head of `main`: if `main` moved past `<release-sha>`, that run proves a different commit, so merge nothing until the tag is pushed.
   - macOS 15 opens the package, if packaging, linkage, dependencies or the deployment target changed since the last release. `release.yml` checks it anyway, but only after the owner's approval. The same dispatch with `-f ui_only=false` adds `release-dryrun`, `verify-macos-15` and `signed-handoff`.
4. **Check the prerequisites.** They live in GitHub, not on a Mac, and only the owner can change them:
   - `gh api repos/johnny4young/secreteo/environments/release/secrets --jq '.secrets[].name'` lists the seven `release` secrets in [Secrets](#secrets); `homebrew` holds `TAP_DEPLOY_KEY`. Names only: values are never readable.
   - The `release` Environment requires the owner as reviewer and accepts only `v*` tags.
   - The `Release tags` ruleset lets only the owner create, move or delete `v*` tags, so the tag is pushed with the owner's `gh` account.
   - `SPARKLE_PUBLIC_ED_KEY` in `project.yml` is not empty. Where the backup of the private half is kept: ask the author.
5. **Tag the release commit** from a clean worktree, so the author's checkout is never touched. `check_release.py` needs `origin/main` and the tags fetched. Tags are lightweight.

   ```sh
   git fetch origin --tags
   git worktree add --detach .claude/worktrees/release-<version> <release-sha>
   cd .claude/worktrees/release-<version>
   python3 scripts/check_release.py check v<version>   # "v<version> may be released"
   git tag v<version> <release-sha>
   git push origin v<version>
   ```

   Tag the SHA explicitly: `main` may have moved. No environment block is needed; `release.yml` pins `macos-26`, Xcode 26.6 and the secrets.
6. **Watch `verify` and `verify-ui`.** `gh run list --workflow release.yml --limit 1`, then `gh run watch <run-id>`. `verify` repeats the release checks, hygiene, the tooling tests, build and unit tests, while `verify-ui` runs the full UI plan in two parallel halves, finishing in about 15 minutes. If either fails, see [When a run fails](#when-a-run-fails).
7. **Stop and ask.** Once `verify` and `verify-ui` pass, `package` waits on the `release` Environment. Tell the author the run URL, the version, the title `Secreteo <version>` and the notes from `python3 scripts/check_release.py notes <version>`. The owner approves it in the Actions UI. Never approve it yourself, even though the owner's `gh` token could call the `pending_deployments` API: that approval is the owner's one decision ([D30](DECISIONS.md#d30-one-owner-decision-per-release)).
8. **Publishing runs itself** after approval. `package` signs, notarizes and staples the app and the DMG, runs `scripts/verify_release.py` and a launch, and signs the feed. `verify-macos-15` runs that DMG on macOS 15, and only then `publish` creates the release with `--latest`:
   - Title `Secreteo <version>`, as in `Secreteo 1.4.0`, `Secreteo 1.3.0` and `Secreteo 1.2.1`.
   - Notes are the CHANGELOG section verbatim: the emoji bullets, with no heading or closing line.
   - Assets `Secreteo-<version>.dmg`, `Secreteo-<version>.dmg.sha256` and `appcast.xml`.
   - It then starts `update-cask.yml` with `-f tag=v<version>`, and dispatches `pages.yml` on `main` so the live site refreshes its `.dmg` download size from the latest `appcast.xml` and its `rss.xml` from `CHANGELOG.md`.
9. **Verify it is live.**
   - `gh run list --workflow update-cask.yml --limit 1` is green in both jobs: `update-cask` moved the tap, and `verify` passed `scripts/verify-published-release.sh` (live feed, tap version and sha256, Homebrew install under Gatekeeper, Sparkle update from the previous release).
   - `gh release view v<version> --json name,assets` shows the title and the three assets, and `gh release list --limit 1 --json tagName,isLatest` shows the tag with `isLatest: true`.
   - `curl -fsSL https://github.com/johnny4young/secreteo/releases/latest/download/appcast.xml | grep '<version>'` finds the new item.

   Report the release URL.
10. **Symbols.** The release keeps no dSYM ([G20](GAPS.md#g20-shipped-builds-keep-no-symbols)). Nothing to copy until that changes.
11. **Clean up.** `git worktree remove .claude/worktrees/release-<version>` and delete the preparation worktree. Whether to add the release to [release-announcements.md](release-announcements.md): ask the author.

### When a run fails

Rerunning a failed job finishes the same release, and `publish` never touches a release that is already out.

- Before `publish`, nothing reached users. If the commit needs a fix, merge it on `main`, then move the tag to the fix's merge commit with the owner's account. 1.4.0 did this after its full UI plan failed in `verify`:

  ```sh
  git push --delete origin v<version>
  git tag -f v<version> <fix-sha>
  git push origin v<version>
  ```

  If the fix changes the minimum macOS, delete the tag first, on GitHub and locally (`git tag -d v<version>`), before CI runs on the fix PR: the copy check reads the minimum at that tag.

- After `publish`, a fix needs the next patch version. Sparkle and the cask only move forward. If the release itself is wrong, see [Rollback](#rollback).

## Flow

1. `scripts/check_release.py` refuses a tag that differs from `MARKETING_VERSION`, has no `## <version>` section in `CHANGELOG.md`, is not on `main`, is not newer than every earlier `v*` tag, or has no Sparkle key.
2. Hygiene, the tooling tests, build, unit tests and the full UI plan. Pull requests run only `unit` on macOS.
3. Release build with the pinned toolchain: `macos-26`, Xcode 26.6.
4. Sign nested helpers and the app with no ignored failures.
5. Notarize and staple the app.
6. Build the DMG, then notarize and staple it.
7. Verify distribution, the app payload, and each binary's linkage: a deployment target of at most macOS 15.0, embedded libraries inside the app, and only weak links to the FoundationModels and CoreAI families.
8. Launch the packaged app, since only a launch proves hardened runtime can load Sparkle.
9. Download the previous release's `appcast.xml`, so older items stay, then `generate_appcast --ed-key-file - --download-url-prefix .../releases/download/v<version>/ --embed-release-notes` adds this one, writes `<sparkle:bundleIdentifier>com.johnny4young.secreteo</sparkle:bundleIdentifier>`, and appends the EdDSA feed signature block because the packaged app sets `SURequireSignedFeed`. A missing previous feed is fine only on a 404.
10. Verify the appcast, including `<sparkle:bundleIdentifier>`, the DMG enclosure signature, and the feed's own EdDSA signature against the shipped key.
11. After the owner approves the `release` Environment for steps 3 to 10, run the DMG on macOS 15 with `scripts/verify-macos-15.sh`, then publish the release as `Secreteo <version>` with the CHANGELOG section as notes, and start `update-cask.yml` and `pages.yml`. A release published with the job's token raises no event of its own.
12. `update-cask.yml` updates the tap. Then `scripts/verify-published-release.sh` runs on a hosted Mac and checks four things: the live feed against the shipped key, the tap's version and sha256, a Homebrew install that Gatekeeper accepts, and a Sparkle update from the previous release through the live feed.

The feed stays at `releases/latest/download/appcast.xml`. Enclosures are versioned.

## Dry run

`scripts/release-dryrun.sh` packages versions 9.0.0 and 9.0.1 through `scripts/package-release.sh` with ad-hoc signing and a throwaway key, and builds a feed that holds both. These two are exactly what a tag builds. It then packages a third, instrumented 9.0.0 (`package-release.sh 9.0.0 instrumented`), which compiles `SECRETEO_UPDATE_DRYRUN` in its own derived data. That condition adds two things only: a launch argument that holds a practice lease until a file is deleted, and an immediate install, so Sparkle takes its relaunch path. `scripts/verify_release.py` refuses the argument in production and exact dry-run artifacts and requires it in the instrumented one.

On a hosted runner the update stage runs five scenarios against the same local feed directory:

1. It installs the exact 9.0.0 and waits for the real updater to replace it with 9.0.1 from the signed `appcast.xml` when the app quits.
2. It points 9.0.0 at an unsigned copy of the feed (`appcast-unsigned.xml`) and verifies that Sparkle logs the rejection and never downloads the DMG.
3. It points 9.0.0 at a same-length tampered copy of the feed (`appcast-tampered.xml`) and verifies the same refusal.
4. It strips `SURequireSignedFeed`, `SUVerifyUpdateBeforeExtraction`, and `SURequireFeedBundleIdentifier` from 9.0.0, re-signs it ad-hoc, and verifies that it still updates from the signed feed to 9.0.1. Copies released before the feed was signed behave this way.
5. It installs the instrumented 9.0.0 with the lease held. Sparkle must log a postponed relaunch, and the old process must stay up with 9.0.0 installed for 20 seconds. Once the file is deleted, Sparkle must install 9.0.1 and relaunch it with no `open` from the script.

`nightly.yml` runs it on manual `workflow_dispatch` (no daily cron). The instrumented build compiles cold and reuses the packages the exact pair already cloned. The `unit` job compiles the update seam on every Swift PR. `make release-dryrun` runs the exact packaging on any Mac, and `scripts/release-dryrun.sh instrumented` adds the third DMG after it.

It cannot prove what needs the secrets: hardened runtime, notarization, stapling and Gatekeeper. Those stay in the real release.

## Secrets

Each set lives in its own Environment, so a job can read only what it needs.

| Environment | Secret | Use |
|---|---|---|
| `release` | `MACOS_CERTIFICATE_P12`, `MACOS_CERTIFICATE_PASSWORD` | Developer ID certificate, base64 |
| `release` | `MACOS_CODE_SIGN_IDENTITY` | Signing identity. `scripts/verify_release.py` pins the team |
| `release` | `MACOS_NOTARY_KEY_ID`, `MACOS_NOTARY_KEY_ISSUER_ID`, `MACOS_NOTARY_KEY_P8` | App Store Connect API key, base64 |
| `release` | `SPARKLE_EDDSA_PRIVATE_KEY` | Appcast signature |
| `homebrew` | `TAP_DEPLOY_KEY` | Homebrew tap |
| `site` | `CLOUDFLARE_API_TOKEN`, `CLOUDFLARE_ACCOUNT_ID` | Site, in `pages.yml` |
| repository variable | `PUBLIC_TURNSTILE_SITE_KEY` | Public Turnstile key; while it is unset the site hides the release-updates form |

`release` requires the owner's approval and accepts only `v*` tags. `homebrew` accepts `v*` tags and `main`, and `site` accepts only `main`. A ruleset limits creating `v*` tags to the owner.

No provisioning profile is needed: the app uses neither iCloud nor Push.

## First-time setup

Run these once, in this order.

1. Create the key under its own account, or `generate_keys` returns another app's key from the Keychain, then back it up:

   ```sh
   make project
   Vendor/bin/generate_keys --account com.johnny4young.secreteo
   Vendor/bin/generate_keys --account com.johnny4young.secreteo -x ~/secreteo-sparkle.key
   ```

2. Open a PR that sets the printed public key in `SPARKLE_PUBLIC_ED_KEY` in `project.yml`. Done for 0.1.0.
3. Set the secrets. The P12 and the App Store Connect key go in as base64:

   ```sh
   gh secret set SPARKLE_EDDSA_PRIVATE_KEY --env release < ~/secreteo-sparkle.key
   base64 -i developer-id.p12 | gh secret set MACOS_CERTIFICATE_P12 --env release
   gh secret set MACOS_CERTIFICATE_PASSWORD --env release
   gh secret set MACOS_CODE_SIGN_IDENTITY --env release --body "Developer ID Application: Johnny IV Young (JGWX5ZT2N2)"
   gh secret set MACOS_NOTARY_KEY_ID --env release
   gh secret set MACOS_NOTARY_KEY_ISSUER_ID --env release
   base64 -i AuthKey.p8 | gh secret set MACOS_NOTARY_KEY_P8 --env release
   ```

4. Create a deploy key with write access on `johnny4young/homebrew-tap`, and set its private half:

   ```sh
   gh secret set TAP_DEPLOY_KEY --env homebrew < tap-deploy-key
   ```

5. For the site, create the project once, then set its two secrets with `--env site`:

   ```sh
   npx wrangler@4.151.0 pages project create secreteo --production-branch=main
   ```

Delete the local copies of the private keys once they are stored safely.

## Sparkle

- The EdDSA key belongs to this app. Back it up with `generate_keys -x` before the first public build. Losing it does not brick installed copies permanently (see recovery below), but each install waits 20 days and then needs its user to accept the update, unless they update manually or through Homebrew.
- Framework and tools come from one checksum-pinned fetch at one version.
- Shipped builds enable `SUVerifyUpdateBeforeExtraction = true`, `SURequireSignedFeed = true`, `SURequireFeedBundleIdentifier = true`, and `SUAllowsPackageUpdates = false`. Sparkle verifies the feed signature and `<sparkle:bundleIdentifier>` before trusting feed metadata, verifies the DMG signature before extraction, and refuses `.pkg` installers (moving to `.pkg` needs an earlier release that drops `SUAllowsPackageUpdates`).
- `SUAllowsKeyRotationBeforeExtraction` and `SUSignedFeedFailureExpirationInterval` stay at Sparkle's defaults (`true` and 20 days). Secreteo ships only notarized, stapled Developer ID DMGs and stores the Apple signing, notarization, and EdDSA secrets in the same `release` Environment, so keeping the defaults preserves Sparkle's documented key-loss failsafe while still rejecting unsigned or tampered feeds immediately.
- Never edit `appcast.xml` after `scripts/generate-appcast.sh` writes it: any byte change invalidates the feed signature. Once a release with `SURequireSignedFeed` ships, every later feed must stay signed.
- The public key is `SPARKLE_PUBLIC_ED_KEY` in `project.yml`. Debug builds and `make install` blank it, so only a release build checks the real feed. With it empty, the updater stays off.

### Recovery if the EdDSA private key is lost

Use this flow only when the old private key is gone. If the old key still exists, back it up and do not use this flow: a planned rotation signed with the old key avoids the 20-day wait and requires a separate `scripts/verify_appcast.py` change.

1. Generate a new key pair using a fresh `--account` name (or on a clean machine, because `generate_keys --account com.johnny4young.secreteo` returns an existing Keychain key if present) and back it up immediately with `generate_keys -x`.
2. Update `SPARKLE_PUBLIC_ED_KEY` in `project.yml` and `SPARKLE_EDDSA_PRIVATE_KEY` in the `release` Environment, then ship a notarized, stapled Developer ID DMG signed with the new key without changing the Apple Developer ID team in the same release.
3. Each installed copy offers the update again 20 days after its first failed feed check (`SUSignedFeedFailureExpirationInterval`). Sparkle never downloads it on its own, even with automatic updates on: the copy shows the update row in the menu, without release notes in the alert, and stays on the old version until the user accepts. Sparkle then checks the DMG's Developer ID signature (matching Team ID) before extraction, while macOS Gatekeeper enforces notarization. Users who do not want to wait can update immediately by downloading the DMG from GitHub Releases or running `brew upgrade --cask secreteo`.
4. On that recovery release, the `verify` job in `update-cask.yml` is expected to time out while updating from the previous release because the previous copy rejects the new key's feed until its 20-day clock expires. `update-cask` runs first, so Homebrew still updates.

## Homebrew

Same tap as the other apps, with its own deploy key. `packaging/Casks/secreteo.rb` is the template. The cask has `depends_on arch: :arm64` and no `conflicts_with`. The shared model folder is never in `zap`.

## Manual gates on the release Mac

None of these blocks a tag yet ([D29](DECISIONS.md#d29-manual-gates-do-not-block-a-release-yet)). The exact steps and what each should show are in the [runbook](RUNBOOK.md). `update-cask.yml` already runs a Sparkle update and a Homebrew install on a hosted Mac after every release.

| Gate | When |
|---|---|
| `make test-model-gated` | Each release |
| Real voice in native, Electron and browser targets | Each release |
| Microphone and Fn across processes | Each release |
| Permissions on a clean account | Onboarding or permission changes, and always for 0.1.0 |
| VoiceOver checklist | Each minor release |
| Controller matrix and field corpus | Model or FluidAudio changes |

## Model gate

`make test-model-gated` builds the test bundle in Release and runs four lanes against a scratch store you name: Parakeet v3 and Ultra on four public cells, Silero's speech gate on every cell, and the controller on the same four cells, whose resting footprint must stay within the [memory budget](DECISIONS.md#d26-total-memory-has-a-budget-written-before-it-was-measured). It exits nonzero unless each lane leaves a valid observation, and refuses any path inside an installed app's store or cache. It never downloads. Fill the store once with direct runs that set `SECRETEO_DICTATION_BASELINE_INSTALL=1`, `SECRETEO_ASR_COMPARE_INSTALL=1` and `SECRETEO_SPEECH_GATE_INSTALL=1`, as in [the corpus README](../Fixtures/DictationValidation/README.md#observe-the-installed-parakeet-adapter).

```sh
SECRETEO_MODEL_GATED_AUDIO=/absolute/scratch/dictation-audio \
SECRETEO_MODEL_GATED_MODELS=/absolute/scratch/models \
SECRETEO_MODEL_GATED_OUTPUT=/absolute/scratch/new-model-gate \
make test-model-gated
```

`summary.json` in the output says which lane failed. `observed` means a lane completed, not that a quality threshold passed.

## Compare two builds

Before switching an engine, a library or a text rule, run the [controller matrix](../Fixtures/DictationValidation/README.md#observe-the-complete-controller-matrix-in-bounded-cohorts) on the same audio with each build, then `python3 -I scripts/compare_dictation_controller_matrix.py BEFORE_DIR AFTER_DIR`. It prints WER/CER and empty speech per cohort, latency p50/p95 and every case whose text changed; mismatched or empty runs exit 2.

## Rollback

The owner decides on a rollback. Delete the release and its tag, then revert the tap commit `chore(secreteo): publish cask v<version>` in `johnny4young/homebrew-tap`. With a `latest` feed, deleting the release restores the previous feed.

```sh
gh release delete v<version> --yes --cleanup-tag
```

Then revert the preparation commit in a PR. That restores `MARKETING_VERSION`, the CHANGELOG and any copy it changed, and its merge redeploys the site. Until then the copy check takes the withdrawn version for one in preparation: if that release changed the minimum, it accepts the false copy and rejects a PR that corrects only the copy. If `CHANGELOG.md` conflicts because newer entries sit under `## Unreleased`, remove only the version heading and keep every entry.

The next release needs a version higher than the withdrawn one. With its tag gone, `check_release.py` would accept the same number, but Sparkle would not offer it to anyone who already installed it. If the first signed-feed release is withdrawn, restoring the previous unsigned `1.6.0` feed leaves copies already on the withdrawn release rejecting that unsigned feed until a newer signed release ships, so ship the next signed patch promptly.

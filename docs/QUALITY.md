# Quality

## A finished PR

Hosted CI is green on the final head, no mechanical review threads are open, and the description matches that head. Tests, budgets and thresholds are never loosened to reach green.

## CI

### The required check

- `gate` is the only required check, and `scripts/ci_gate.mjs` decides it.
- A job may be skipped only when the validated scope from `scripts/ci_changes.mjs` says so, never because of who authored a change. The scope pipeline fails if classification fails, even when writing GitHub outputs through `tee`.
- The proof, scope classifier and required gate use Node; the remaining legacy tooling stays mandatory in CI.

| Change | Jobs |
|---|---|
| Any | `hygiene`, `legacy-tooling`, `lint`, `changes` and `gate`, on Linux |
| Same-repository PR | Linux gates only; Swift tests and macOS checks run locally (`make check-pr-fast` / `make check-pr`) or via manual `gh workflow run ci.yml --ref <branch>` |
| External fork PR or manual `ci.yml` dispatch (Swift sources, tests, fixtures, app resources, notices or Swift CI scripts) | `unit` on macOS (`scripts/run-swift-tests.sh`: single `--build-tests` pass, pooled `xcrun xctest`, Swift Testing) |
| `DictationSession`, `DictationOwnership`, `Package.swift`, `Package.resolved`, `SparkleUpdater.swift`, release or Swift CI scripts (when `unit` runs) | `UpdateDryRun` trait compile at the end of `unit` |
| Manual dispatch (`nightly.yml`) | `ui-full` (in two parallel halves), `release-dryrun`, `verify-macos-15`, `signed-handoff` and `unit-xcode-27` (`xcode-27`, Xcode 27.1) |

For PR evidence from UI tests, dispatch only the UI lanes, because the macOS runners are shared across repositories: `gh workflow run nightly.yml --ref <branch> -f ui_only=true`.

GitHub's `macos-15` runner image enters deprecation on **2027-08-02**, with brownouts proposed for **2027-11-01 to 2027-11-24** and retirement on **2027-11-29** (`actions/runner-images#15456`). Decide how to replace `verify-macos-15` before **2027-08-02**. `unit-xcode-27` uses the GA `xcode-27` label (there is no `macos-27` label; `actions/runner-images#15397`) to prove Xcode 27.1 / Swift 6.4 compatibility before migrating PR or release lanes.

### Build caches

- On a hosted runner, `unit` restores the `.build` that `build-cache.yml` saves on `main` when `Package.swift` or `Package.resolved` changes, on a 5-day off-peak schedule (`08:00 UTC`), or on manual dispatch. `scripts/ci_swift_cache_key.mjs` pins the key to the macOS build, Xcode/Swift/SDK identity, workspace path, compiler flags, `Package.swift` and `Package.resolved`.
- `build-cache.yml` builds products and test bundles with one `swift build --build-tests --only-use-versions-from-resolved-file -Xswiftc -warnings-as-errors` pass and records nanosecond source fingerprints with `scripts/ci_swift_source_stamps.py snapshot`.
- After restoring, `unit` runs `scripts/ci_swift_source_stamps.py restore` and `swift package --only-use-versions-from-resolved-file resolve` so unchanged files keep their cached timestamps while modified files recompile; any failure discards `.build` and builds cold.
- Pull requests only restore; their caches would evict `main`'s. Self-hosted runners skip the hosted cache restore.
- `restore-keys` falls back from `graph_prefix` to `manifest_prefix` only: a changed `Package.swift` always builds cold so products of a removed target cannot satisfy imports.
- `UpdateDryRun` compiles as the final step of `unit` only when `update_seam` is true (it rewrites trait-scoped build artifacts across `DictationSession` and its local dependencies).
- `release.yml` always builds cold.
- `Tests/Tooling/test_build_cache.mjs` checks that `unit` and `build-cache.yml` agree on key, source stamps, toolchain and compiler flags, and rejects missing test products, weaker diagnostics or cross-manifest restores.

### Local macOS runner

- With the repository variable `USE_LOCAL_MACOS_RUNNER` set to `true`, a manual `ci.yml` dispatch runs `unit` on the self-hosted `tart-macos-26` VM: it builds cold, with a 20-minute limit instead of 10. The unmodified workflow routes external fork pull requests to hosted `macos-26`. A fork can change that routing, so do not approve its run before checking its `.github/workflows` changes.
- If the Mac is asleep, offline or busy, the run stays queued. Dispatch it again on hosted: `gh workflow run ci.yml --ref <branch> -f runner=macos-26`. The new run cancels the queued one on the same ref.
- To turn the local runner off: `gh variable set USE_LOCAL_MACOS_RUNNER --body false`.
- `ci.yml` does not check whether the Mac is online, because that API needs the `administration` permission.

### A push to `main`

Pushes to `main` already passed PR CI before merge, so `changes` skips macOS jobs on `push` events while Linux `hygiene`, `legacy-tooling` and `lint` still run. (`scripts/ci_reuse_gate.mjs` remains tested in `Tests/Tooling/test_ci_reuse.mjs`.)

### UI lanes

- `scripts/ui_test_shards.mjs` splits the UI test classes by test count, so a new class needs no list; keep one test class per file. The shard CLI accepts safe ASCII decimal integers for the internal `index/count` arguments.
- Smoke selection preserves its final line without a newline and rejects an empty plan instead of running the full suite.
- The UI launcher uses Node from `.nvmrc` to select shards and process xcresult summaries and screenshot attachments. CI, nightly and release verification provision that runtime explicitly. Other tooling still uses Python.
- Their tests run in hygiene, with every other `.mjs` suite in `Tests/Tooling`.

Each UI lane leaves three receipts next to its screenshots:

| Artifact | Written | Records |
|---|---|---|
| `test-inventory.json` | Before the build | The selected plan, from the same source discovery the shards use. Smoke must name one to ten distinct methods in their actual classes; full plans must select the computed shard or the whole catalog. An invalid plan fails before the native build |
| `test-results.json` | After every execution, passed or failed | The checkout SHA at capture time, Actions run and attempt, exact selection arguments and test exit code, plus the xcresult summary and test tree in schema 0.1.0. Failed exports, invalid counts and malformed test trees stay explicit partial captures |
| `test-validation.json` | After capture | Whether there is exactly one Passed case for every expected method, without skips, expected failures, missing or extra cases, and with matching summary counts. Nested `Test Case Run` records are not counted twice |

A failed capture or qualification fails an otherwise successful lane, and both preserve a nonzero UI test exit. Raw receipts stay intact for diagnosis. Capturing results alone does not declare tests passed, and these artifacts do not certify a clean build tree or physical acceptance; reviewers still verify run, head and artifact provenance.

Two helpers trade repeated queries for one, without changing the selected tests or their assertions:

- The settings activation smoke checks its required controls from one accessibility snapshot. Each identifier absent from that snapshot still gets its original five-second existence wait, and a failed snapshot falls back to those individual waits.
- The Settings scroll helper ends each directional search when its control is hittable, rather than querying it for the rest of that loop's iterations. It keeps the foreground guard, directional scroll limits and final existence and hittability wait.

### Time budget

The PR budget is 8 minutes of execution at p95: the path from `changes` through the slowest macOS job to `gate`, with runner waits counted as queue. `node scripts/ci_time_report.mjs [count]` reports p50 and p95 by cohort (docs, code, packaging) from GitHub's job records.

### Packaging

- Packaging logs `PackageTiming` records for preparation, build, copy, signing, disk-image creation and verification, plus a successful total. A record holds elapsed whole seconds from Bash and the exit status, without command arguments.
- An exit trap reports nonzero exits from an active stage while preserving the status. An unsuccessful package has no success total, and an interrupted run can lack stage completion records.
- Dry-run builds use Xcode's full build log with its command timing summary; production keeps quiet build output. Compiler task times can overlap and must not be summed as elapsed time.
- Production notarization is part of the total, outside the individual stages. Timings alone do not establish a speedup or certify the CI budget.
- Packaging passes `ARCHS=arm64` to `xcodebuild`, in production and in the dry run, so the Apple silicon product policy also covers package targets; project-level settings alone still let those targets compile Intel slices. Release verification still requires the main executable to contain only arm64. This does not thin or change vendored prebuilt frameworks.

## Local gates

Run in series.

"Legacy tooling" is the Python part of `Tests/Tooling`, which is being migrated to Node. "Update seam" is the build of `DictationSession` with the `UpdateDryRun` trait, the only variant that compiles the hooks the release dry run uses.

- Hygiene runs with Bash and Node: its checks, its own negative tests in scratch repositories, and the `.mjs` suites. It does not run the Python suites, so a local hygiene pass says nothing about them.
- `legacy-tooling` runs the Python suites in CI, next to `hygiene` on its own Linux runner, and the release `verify` job runs them again right after hygiene. `gate` requires both jobs, on docs-only changes too. Count both when judging the hygiene time budget.
- The Python runner, controller and comparison tests share one synthetic 576-cell audio template per process and copy it, without hardlinks, into a new directory for each fixture, so tests that mutate or delete files stay isolated. The producer's own tests still build fresh corpora. Reusing the template is not audio quality evidence.

| Gate | Command | When |
|---|---|---|
| Strict build | `swift build -Xswiftc -warnings-as-errors` | Any Swift change |
| Strict tests | `make test` (`scripts/run-swift-tests.sh --only-use-versions-from-resolved-file -Xswiftc -warnings-as-errors`) | Any Swift change |
| Fast PR loop | `make check-pr-fast` | Daily iteration (lint + pooled tests, keeps `.build` clean) |
| Update seam | `swift build --target DictationSession --traits UpdateDryRun --only-use-versions-from-resolved-file -Xswiftc -warnings-as-errors` | `DictationSession`, `DictationOwnership`, manifest or updater change |
| Lint | `swiftlint lint --strict --no-cache` | Any Swift change |
| Hygiene | `scripts/check-repository-hygiene.sh` | Always |
| Legacy tooling | `python3 -I -m unittest discover -s Tests/Tooling -p 'test_*.py'` | Swift, script or tooling changes |
| UI | Smoke plan | UI or its owners change |
| Install | `make install`, to the Dev identity | UI changes |
| Release | `make release-dryrun` | Packaging or the updater change |
| Models | `make test-model-gated` | Engines, catalog or FluidAudio change |
| Regression | The test fails without the fix: revert, run, restore | Every bug fix |
| Negative | Combinations that must fail, in `Tests/Tooling` | CI, `gate`, or hygiene changes |

## What hygiene enforces

- The required top-level files exist, and `CLAUDE.md` is a symlink to `AGENTS.md`.
- No local, generated or ignored files are tracked, and the usual local artifacts stay ignored. No conflict markers.
- No private ticket references and no private local paths.
- No identifiers from the source app outside `docs/PROVENANCE.md` and the notices.
- No GPL license markers outside the notices.
- No AI attribution in commit messages.
- Actions pinned to full commit SHAs.
- No left accent bars in web styles.
- Test files stay under 2,400 lines.
- `.nvmrc` and `engines.node` agree.
- `THIRD-PARTY-NOTICES.md` matches the pinned dependencies.
- Tests that build session dependencies by hand choose their stop tail; fixture dependencies skip the real one. Tests take a `UserDefaults` suite only from `ScratchDefaults`, which names it by a scratch path: a named suite leaves a plist in the real `~/Library/Preferences`, and unlinking it loses to a later rewrite by the preferences daemon. These checks and the log checks run in Node during local hygiene and CI. Their shared Git discovery reads NUL-delimited tracked/untracked paths, including spaces, Unicode and embedded newlines, and rejects malformed UTF-8 source.
- App code creates no `URLSession` except `LoopbackURLSession`, because a default session follows the system proxy. This Node text check guards against accidents: it does not see a type alias or other network APIs.
- Logs carry no dictated text: no value is logged as public, crash messages are plain literals, and only the MCP command prints, to stdout.

## Ported code

A port PR holds the copy and the renames, with no mixed refactor. A diff normalized against the export of the frozen commit shows only renames and the seams declared in the description.

## Screenshots

Synthetic data only, from seed fixtures. Each image is opened and checked before it is published.

## Release contract

A release needs every row that blocks one, even if smoke is green. The rows marked No are the manual gates: they stay listed, and [D29](DECISIONS.md#d29-manual-gates-do-not-block-a-release-yet) keeps them from blocking a release until Secreteo has customers.

| Requirement | Where it is checked | Blocks a release |
|---|---|---|
| Strict unit tests in full | `unit` on every PR that touches Swift | Yes |
| Full UI plan in English with targeted Spanish UI tests, Spanish catalogs complete | `verify` in `release.yml`, the two `ui-full` halves of `nightly.yml`, and `Tests/Tooling/test_ui_contract.py` in `legacy-tooling` | Yes |
| Signed delivery handoff | `scripts/run-signed-handoff.sh` in `signed-handoff` on every PR that touches delivery | Yes |
| Physical delivery and TCC | The [manual gates](RELEASING.md#manual-gates-on-the-release-mac) | No |
| Total memory within budget | [D26](DECISIONS.md#d26-total-memory-has-a-budget-written-before-it-was-measured), in the `memory` lane of `make test-model-gated` on the release Mac | No |
| No audio or dictated text in logs | `Tests/Tooling/test_log_privacy.mjs` in hygiene | Yes |
| Database upgrade and rollback in scratch | `Tests/DictationStoreTests/DictationStoreSchemaTests.swift` in `unit` | Yes |
| A real Sparkle update | `scripts/release-dryrun.sh` with a throwaway key, on packaging changes and nightly | Yes |
| The packaged app opens on macOS 15 | Linkage in `scripts/verify_release.py`, and `verify-macos-15` in `release.yml` and `nightly.yml` | Yes |
| The published release | `verify` in `update-cask.yml`, which updates the previous release through the live feed | Runs after publishing |
| Signature and notarization | `release.yml` with the owner's secrets | Yes |
| Permissions on a clean account | The [runbook](RUNBOOK.md) | No |
| VoiceOver | The [runbook](RUNBOOK.md) | No |

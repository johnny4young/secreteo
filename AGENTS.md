# AGENTS.md

Secreteo: a menu bar app for global, local, private dictation on macOS, built with Swift 6 and SwiftUI. This is the operating guide; project knowledge lives in `docs/`.

## Where things live

| Topic | File |
|---|---|
| What the product is and is not | [docs/PRODUCT.md](docs/PRODUCT.md) |
| Implemented structure and dependency rules | [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) |
| Binding decisions | [docs/DECISIONS.md](docs/DECISIONS.md) |
| Known limits and unresolved work | [docs/GAPS.md](docs/GAPS.md) |
| Gates and the definition of a finished PR | [docs/QUALITY.md](docs/QUALITY.md) |
| Release recipe | [docs/RELEASING.md](docs/RELEASING.md) |
| Manual release gates, step by step | [docs/RUNBOOK.md](docs/RUNBOOK.md) |
| Runtime contracts | [docs/specs/](docs/specs/README.md) |
| Origin of copied code | [docs/PROVENANCE.md](docs/PROVENANCE.md) |
| What has arrived from Portavoz | [docs/PARITY.md](docs/PARITY.md) |

Update the document whose truth changed in the same commit. Tracked docs are written in English.

## Commands

```sh
make check-pr-fast   # fast local loop (strict lint + pooled unit tests, keeps .build clean)
make check-pr        # full local pre-PR gate (hygiene, strict lint, unit tests, update-seam build)
swift build -Xswiftc -warnings-as-errors
make test            # single build-tests pass + pooled XCTest + Swift Testing
swiftlint lint --strict --no-cache
scripts/check-repository-hygiene.sh
make project         # generate Secreteo.xcodeproj from project.yml; never edit it by hand
make test-ui-smoke   # local UI smoke pass (same-repo PR CI runs Linux gates only; dispatch ci.yml for hosted macOS unit)
make test-ui-full    # local full UI plan (or dispatch nightly.yml manually)
make release-dryrun  # local packaging dry run with a throwaway key (or dispatch nightly.yml manually)
make install         # installs the Dev identity to /Applications/Secreteo Dev.app
```

## Rules for every change

- **Privacy:** audio and text stay on the device unless the user explicitly opts in. No audio or dictated text in logs.
- **Swift 6 strict concurrency**, warnings as errors. No `@unchecked Sendable` without a comment saying why it is safe.
- **License:** MIT. Never copy code from GPL or AGPL projects, FluidVoice and TypeWhisper (GPL-3.0) included. Mechanisms are fine, code is not. Check the license before bringing in any third-party code or dependency; MIT and Apache sources need attribution in `THIRD-PARTY-NOTICES.md`. If a Rust UI ever uses GPUI (Apache-2.0), never depend on or copy Zed's GPL-3.0 crates `ui`, `theme`, `editor`, `component`, `terminal` or `terminal_view`.
- **Probes share five macOS runners with every repository on the account.** A temporary or diagnostic workflow, or a dispatch used as one, always sets `timeout-minutes`; one that fans out (a matrix, repeated runs) also sets `strategy.max-parallel: 2`. Run it between 07:00 and 11:00 UTC when it can wait. Nightly, release and full-suite runs are not probes.
- **Ported code:** copy from an export of the frozen source commit, rename, and record every file in `docs/PROVENANCE.md`. Refactors go in a separate PR so the diff stays comparable.
- **Commits:** Conventional Commits in English. Never add AI co-authorship or generated-by lines to commits, PRs, tags or releases.
- **Comments:** short, and only for the why. No ticket keys, PR numbers or incident stories in source.
- **UI:** every control gets an `accessibilityIdentifier` and an XCUITest assertion in the same change. No left accent bars on any surface. No taglines or helper copy; fix the layout instead.
- **Verify UI with XCUITest first.** Use computer-use only when XCUITest cannot reach the surface, and say why.
- **Tests use scratch roots** and synthetic data, and never a real library or a production install of another app.
- **Changelog:** every user-visible change adds one short English entry to `CHANGELOG.md`. Internal work gets none.
- **Node:** the current LTS line in `.nvmrc`, with `engines.node` at its newest patch.
- **Never loosen a test, budget or threshold** to reach green.
- **Keep local work local:** plans, tickets, result bundles and ad-hoc screenshots are ignored. `scripts/check-repository-hygiene.sh` enforces this.

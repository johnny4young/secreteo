# Contributing to Secreteo

By participating, you agree to the [Code of Conduct](CODE_OF_CONDUCT.md). Report security problems through the process in [SECURITY.md](SECURITY.md), never in a public issue.

## Ground rules

- **Privacy is non-negotiable.** No feature may send audio or dictated text off the device without explicit, visible opt-in.
- **Swift 6 strict concurrency.** No `@unchecked Sendable` without a comment justifying it.
- **License hygiene.** The project is MIT. Do not copy code from GPL projects: ideas are fine, code is not. MIT and Apache sources are fine with attribution.
- **Controls are testable.** Every interactive control gets an `accessibilityIdentifier` and an XCUITest assertion.
- **Explain the code, not the ticket.** No private tracker keys, sprint names or agent-session names in identifiers, comments or docs.
- **Keep local work local.** Scratch plans, result bundles and ad-hoc screenshots are ignored. Durable behavior and decisions belong in `docs/`.

## Build from source

You need Apple silicon, Xcode 26.6 (targeting macOS 15 or later), and [XcodeGen](https://github.com/yonaskolb/XcodeGen), [SwiftLint](https://github.com/realm/SwiftLint), Node (the line in `.nvmrc`) and Python 3 on your `PATH`.

```sh
swift build         # the package, enough for the unit tests
make project        # generates Secreteo.xcodeproj from project.yml; never edit it by hand
make install SIGN_IDENTITY=-   # builds the app and installs it as /Applications/Secreteo Dev.app
```

`SIGN_IDENTITY=-` signs ad hoc; without it `make install` expects the maintainer's Developer ID. The Dev app has its own identity, so it never replaces a released Secreteo, and macOS asks it for Microphone and Accessibility separately.

## Workflow

1. Open an issue before a large PR.
2. Branch from `main` and use [Conventional Commits](https://www.conventionalcommits.org).
3. Run the gates before pushing:

   ```sh
   make check-pr-fast   # fast daily loop: strict lint + pooled unit tests
   make check-pr        # full pre-PR gate: hygiene, strict lint, pooled unit tests, UpdateDryRun seam
   python3 -I -m unittest discover -s Tests/Tooling -p 'test_*.py'
   ```

4. Fill in the PR template, including how to test the change.

The full definition of a finished PR is in [docs/QUALITY.md](docs/QUALITY.md).

## Website

The site in `site/` is static and has no build step or dependency: a landing page and a privacy page per language, `site.css` and `site.js`. Keep the pages in `site/es/` in step with the English ones. The `.dmg` size is written at deploy from the latest `appcast.xml` by `scripts/update_site_dmg_size.mjs`. The code in `site/` makes no third-party request until the first character entered in the updates form's email field, which loads Cloudflare Turnstile; its font and icons are served from `site/`. A change to the form or its payload updates both notices and both privacy pages.

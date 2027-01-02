# Decisions

Binding decisions, numbered from D1. `Portavoz Dxxx` points to the [decision log of the app this code came from](https://github.com/johnny4young/portavoz/blob/main/docs/DECISIONS.md). A new decision supersedes an old one explicitly; history is not rewritten.

## D1. Name and identity

Secreteo. Bundle ID `com.johnny4young.secreteo`, Dev `com.johnny4young.secreteo.dev`, Debug builds and UI tests `com.johnny4young.secreteo.debug`, repository `johnny4young/secreteo`, cask `secreteo`. The update feed URL is effectively permanent once shipped.

## D2. Scope and approved losses

Secreteo inherits global dictation from Portavoz, which keeps meetings. Three capabilities are deliberately not carried over:

| Loss | Portavoz reference | What replaces it |
|---|---|---|
| Ask over dictations | D580 | Agents read history through MCP |
| Dictation into meeting notes | D579 | Copy and paste |
| Polish with embedded MLX | | Apple Foundation Models and local loopback OpenAI-compatible servers (Ollama, LM Studio, `llama-server`, `mlx_lm.server`, or custom loopback URL). A Mac with neither has no Polish or Rewrite |

The single resident model (Portavoz D565) and capture admission (Portavoz D552) do not cross processes. Dictating during a meeting costs RAM and a cold start, and Portavoz no longer pauses background work while you dictate. This is measured before distribution ([G1](GAPS.md#g1-two-apps-at-once)).

## D3. History, stats and search are included

They use GRDB and their own database. The schema starts at v1 from the final shape of history, full-text search and stats, not from a copy of the Portavoz migrations. Consents start off, retention is explicit, and there are no meeting-note links.

## D4. A read-only MCP server of its own

`secreteo-mcp` is a stdio executable (Portavoz D578). Reading does not take the dictation lock.

## D5. Code is copied, not shared

Dictation code is copied from an export of one frozen Portavoz commit and recorded in [PROVENANCE.md](PROVENANCE.md). The two apps then diverge. The model store is the only shared package.

## D6. Build with SwiftPM libraries and a thin XcodeGen target

Logic and views live in libraries so `swift test` covers them. The app target holds `@main`, plist, catalogs and assets, which removes the scripts Portavoz needs because SwiftPM cannot build an app. This departs from Portavoz D20.

## D7. Releases are signed by a tag workflow

A `v*` tag runs `release.yml` in an Environment that requires the owner's approval, with the toolchain CI tested. A local fallback uses the same scripts. Both the app and the DMG are notarized and stapled because Homebrew extracts the app (Portavoz D74).

## D8. VM-granted TCC proves delivery mechanics only

A permission grant on a disposable VM qualifies AX inspection, event dispatch, clipboard handling and receipts. The permission experience, the microphone and the cross-process Fn tap stay in the manual gate. This replaces Portavoz D540 here and keeps the bar from Portavoz D515: a synthetic inserter cannot qualify delivery.

## D9. Shared model folder

`~/Library/Application Support/com.johnny4young.local-models/`. This is permanent, and it is never part of a cask `zap`. App Groups would tie contributors to a signing team, `~/Library/Caches` can be purged by the system, and `Portavoz/Models` is deleted by `brew zap portavoz`.

## D10. Fresh git history

A path filter would mix dictation with shared files, produce commits that never compiled, and carry trailers and PR numbers that would mislink here.

## D11. MIT and free

No GPL code. Mechanisms from GPL projects may inform the design, but no code is copied from them.

## D12. Menu bar through `NSStatusItem`, never without an icon

`NSStatusItem` with `.terminationOnRemoval`, no autosave, and a watchdog, because a `MenuBarExtra` scene can stay registered without painting on macOS 26. An agent with microphone and Accessibility access never runs without a visible icon. The watchdog reacts to the events that can remove the icon, so an announced loss quits within 2.25 s and one no event announces within about 7 s. An external helper is added only if the hidden-icon test reproduces the problem.

## D13. FluidAudio from upstream with no traits

Portavoz's fork is no longer needed for this graph. The pin is 0.18.8, with [paired evidence](spikes/fluidaudio-upstream.md). The pin moves only through explicit review with paired evidence (Portavoz D516), and Dependabot excludes it.

## D14. No URL scheme

A web page must not be able to reach the microphone path.

## D15. One dictation owner per Mac

Two apps on the same Fn hold would start two sessions and paste twice. Ownership goes through a cooperative per-user protocol, specified in [the ownership protocol](specs/ownership-protocol.md). Secreteo does not arm global triggers while a Portavoz version without the protocol has dictation active, and no binary that arms them is published until a Portavoz release with the protocol is out. This is cooperative and not a security boundary. Portavoz takes the `DictationOwnership` product at a pinned revision, so dependencies added to this package reach it when it bumps.

## D16. Security reports through GitHub only

GitHub's private reporting is the only channel. No email address is published until one is known to receive mail.

## D17. Preference import by allowlist, no history import

Import is typed and versioned, with a preview and an idempotent apply. Activation, login, ownership, active shortcuts, agent access, history saving, model consent and egress are never imported.

## D18. The delivery lane signs ad-hoc

The hosted delivery lane signs ad-hoc and grants TCC through `cdhash` rows, written after the final build, on the disposable VM only. It needs no secret. Developer ID signing happens only in `release.yml` ([evidence](spikes/tcc-adhoc-signing.md)).

## D19. The default shortcut is ⌃⌥⌘D

The [ownership protocol](specs/ownership-protocol.md) requires a shortcut other than Portavoz's ⌥⌘D. That one is also the system's Dock shortcut. ⌃⌥⌘D keeps the D and adds a third modifier to make a clash less likely. It has not been checked on a real Mac, and a conflict shows as an unavailable shortcut in Settings.

## D20. Release builds do not run global dictation yet

Superseded by [D28](#d28-release-builds-run-global-dictation-from-010).

`SECRETEO_GLOBAL_DICTATION` is off in Release and on in Debug and `make install`. With it off the app does not create `DictationFeature`, so no trigger, event tap or lease can exist. A binary must not arm global dictation before Portavoz's cooperating version ships, and this makes that true of any tag. Turning it on is one line in `project.yml`, after that release.

## D21. A remembered model shows as ready while its hash runs

Secreteo keeps, between launches, what a model's files looked like after their last clean hash: inode, size and both timestamps of each file and directory. While it matches, the model reads as ready during the first hash of a launch, so the shortcut works at once and Settings does not offer a download for an installed model. The hash still runs and takes this back if the bytes are bad, and a load still needs `verifiedInstallation`, so the record can never put unverified files in front of a loader. `LocalModelStore` asks callers not to infer readiness from their own file checks. This is the one exception, and it applies only until that first hash ends.

## D22. The voice detector is part of the model download

Settings offers the download until the chosen engine's parts are verified: Parakeet and Silero, or Silero alone with Apple Speech, which never loads Parakeet. A failure shows and can be retried. Only Parakeet holds dictation back, and only while a Parakeet engine is chosen: without Silero the speech gate fails open, so dictation keeps working and can paste silence until the download succeeds.

## D23. The dictation database moves forward only, and an older build leaves a newer one alone

`DictationStore` keeps history, search and statistics in `Dictations.sqlite`, in the app's own Application Support folder, which the cask's `zap` removes ([D3](#d3-history-stats-and-search-are-included)). Migrations are forward-only and each runs in its own transaction, so a failed upgrade leaves the previous version whole. A build that finds migrations it does not know refuses the file without migrating or writing it: going back to an older Secreteo keeps the data for when the newer one returns, and history reads as unavailable in the meantime. Other processes, such as the MCP server, open it read-only and never migrate. The disk writer asks for persistent WAL (`SQLITE_FCNTL_PERSIST_WAL`) with `PRAGMA journal_size_limit = 0`, without relying on the system SQLite's defaults: closing the store keeps `-wal` and `-shm` for read-only processes, and empties the log if no reader is attached. Quitting the app does not close the store, so what a checkpoint blocked by a reader left in the log can outlive the quit. At launch, once the history load has ended, the app runs one truncating checkpoint without awaiting it, with the history on or off; saves and erases queued behind it wait up to the busy timeout. Opening the store runs none, so the launch load never queues behind it. A reader that outlasts the busy timeout, or a failed checkpoint, leaves the text on disk: the store logs a content-free warning and retries in the same run, after 5, 15 and 60 s, and again after the next history save or statistics write. A later blocked erase or write starts those delays over. Retries do not wait for readers, so a save never queues behind one that is waiting. What is still pending at quit waits for the next launch. If a WAL file ever lacks sidecars on disk, schema probing falls back to SQLite's read-only immutable URI so newer schemas stay untouched and older ones recover cleanly on open. The file is owner-only, deleted rows are overwritten, and deleted words leave the search index at once. Version 2 adds one sentence vector per dictation, for search by meaning; it is deleted with its dictation on every path, overwritten like the text, and never read by agents.

## D24. Polish sends text only to a loopback address and keeps no journal

Polish and Rewrite use Apple Foundation Models or a local loopback OpenAI-compatible server (Ollama, LM Studio, `llama-server`, `mlx_lm.server`, or a validated custom loopback URL). Apple's model and Ollama's local models run on this Mac, so with them dictated text never leaves it. Any other server decides where its model runs: LM Studio can hand a `localhost` request to a linked machine, a proxy can forward it to a cloud, and no documented route says which. So Secreteo asks once, before the first server other than Ollama is used, and keeps the answer (`dictationPolishOtherServersAccepted`). Until then the router refuses such a server on every send and Settings does not contact it, even if it is the stored choice. Declining keeps the current server. The gateway refuses any other destination, URLs with credentials/query/fragment components, a redirect and a forged provider or model before the request exists. Requests to local servers ignore the system proxy and keep no cookies, cache or credentials, because a proxy would receive the text even for a loopback address. Because Ollama can run cloud models on its default port (`11434`) or on a custom loopback port, `URLSessionDataEgressGateway` checks the model right before transmitting the POST body: it rejects `:cloud` and `-cloud` tags, even with a `:local` suffix, immediately without a network call, queries `/api/tags` fail-closed on port `11434`, and on other loopback ports requires the server to list the model at `/v1/models` and probes `/api/tags` (preserving any non-root path prefix), so Ollama instances there are checked identically. A proxy can mount only `/v1` under its prefix, so for a prefixed server the gateway also probes `/api/tags` at each parent path up to the root, and uses those answers when the prefixed one is not Ollama's. A parent path can belong to another server, so its list only marks models of the prefixed list as remote, and it fails closed like any other list. All of them are read at the same time under one 3 s limit, and nothing is cached, so a model that becomes remote is seen on the next send. A model is remote if any entry in any of those lists says so, under any name Ollama accepts for it: another case, a registry or `library/` prefix, no `:latest`, or a `:local` suffix. To accept a model those spellings count only for a server that answers as Ollama; any other must list the exact name, or that name with `:latest`. Settings reads the same lists, so it offers no model the gateway would refuse for its port. A server that does not answer as Ollama (`404`/`405`/`501`, or a JSON object without a model list) proceeds unless its own list marks the model remote. Settings does not list cloud models. Outside the gateway, Secreteo sends Ollama only a model name, never dictated text: `/api/show`, to learn whether a local model thinks, and `/api/pull`, when the user presses Install in Settings. That pull makes Ollama itself download the model from its registry, and cloud tags are refused there too. The user's consent is choosing Polish, its engine, its server and a model, plus that one acceptance for a server other than Ollama. Portavoz writes a content-free receipt to a journal for every request because its other operations can reach the internet. Secreteo itself sends dictated text to no such operation, so it keeps no journal, and its database has no egress table.

A local model competes with the recognizer for memory, so Polish waits for capture to end. The exception is a Mac with at least 32 GB of memory, a memory profile other than Lightweight, no memory pressure and no Low Power Mode: there a dictation past 2,000 characters is polished while it is still being spoken. The 32 GB limit was chosen, not measured. Only Apple's model and the Ollama preset get text that early. Any other server may pass it to another machine, and the dictation can still be cancelled or switched to Literal, so those servers get text only after capture has ended.

## D25. History search adds meaning to words, on this Mac, and never downloads for it

Typing in Dictation History lists the dictations that hold the words first, in their usual order and pages, then the dictations close in meaning that hold none of them: Apple's Latin-script contextual embedding (`NaturalLanguage`), mean-pooled, plain cosine with a 0.9 floor, best first. On the public search corpus this keeps every exact match first and finds English and Spanish paraphrases the word search misses, measuring the same as rank fusion without ever placing a paraphrase above a word match, within 10 ms at 10,000 dictations in Release (`Fixtures/DictationSearch/README.md`). Centering on the library's mean measured slightly better, but it is unstable while a library is small, so it is not used. Each saved dictation gets a vector right after it is saved, and older ones get theirs in the background; a search on screen adds what new vectors find, and a vector goes with its dictation ([D23](#d23-the-dictation-database-moves-forward-only-and-an-older-build-leaves-a-newer-one-alone)). Secreteo never requests the model's assets: without them search matches words, as before. Search Dictations in Shortcuts and `search_dictations` in the MCP server rank the same way, behind the same consent and in the same read as the rows. They compare only the vectors the app has saved and never compute or save one for a dictation, and the query reaches the model only while the history is shared. They read the vectors on every search instead of keeping them, which measured 86 ms median and 165 ms p95 at 10,000 dictations of 768 dimensions in Release; a search with no model pages in SQL as before.

## D26. Total memory has a budget, written before it was measured

With Parakeet v3 loaded and no dictation running, the process stays at or under 450 MiB (471,859,200 bytes) of physical footprint. The controller lane measures it as the footprint after each attempt has released its runtime, with the model still resident, and the highest of those readings across a run is what counts. Footprint excludes the Core ML weights the system maps from disk, so this covers what Secreteo itself holds. The number was chosen from Portavoz's earlier whole-process peak of 515 MiB in the same lane, before any Secreteo measurement, confirmed by the owner on 2026-11-12, and only the owner may change it.

## D27. Swift on the Mac; Windows and Linux wait for demand

Secreteo stays Swift and SwiftUI on the Mac (the maintainer's decision of 2026-11-05). Windows and Linux are considered only when users ask for them, and that question is reopened once Secreteo is a strong product with satisfied users, not before. The review behind it measured six desktop stacks on Apple Silicon and built the shared Swift core on Linux; its report is in the maintainer's private research notes, not in this repository. Portavoz records the same choice as Portavoz D639.

## D28. Release builds run global dictation from 0.1.0

Portavoz 1.4.0 shipped the cooperating side of the [ownership protocol](specs/ownership-protocol.md), and later versions keep it, so `SECRETEO_GLOBAL_DICTATION` is on in every configuration. Through 0.1.2, every release also needed the repository variable `GLOBAL_DICTATION_CLEARED` set to that exact version. From 1.0.0, the owner's approval of each release run clears it instead ([D30](#d30-one-owner-decision-per-release)). The first signed release is 0.1.0 with dictation, and 0.1.1 is the real Sparkle update from it, instead of two releases without dictation first. It ships before [Spike 1](spikes/two-apps-at-once.md) is measured ([D29](#d29-manual-gates-do-not-block-a-release-yet)), so [G1](GAPS.md#g1-two-apps-at-once) stays open. A Portavoz older than 1.4 does not declare the protocol; with its dictation on, Secreteo refuses to dictate.

## D29. Manual gates do not block a release yet

While Secreteo is being built, getting a working product to users comes first (the owner's decision of 2026-11-13). Only the automated gates block a tag: CI, `scripts/check_release.py`, `scripts/verify_release.py` and the release workflow's own checks. The [manual gates](RELEASING.md#manual-gates-on-the-release-mac), the [runbook](RUNBOOK.md) and the spikes are optional until Secreteo has customers, when they come back as release gates. The Spike 1 harness stays for that phase, and the gaps it would close stay open in [GAPS](GAPS.md).

## D30. One owner decision per release

Each release used to wait for the owner six times: the version PR, a dictation clearance, the tag, the Environment approval, publishing the draft and a manual Sparkle update. On 2026-11-14 the owner reduced that to one step: approving the `release` Environment, which is also the global dictation clearance from [D28](#d28-release-builds-run-global-dictation-from-010). An approval covers a single run, so it cannot carry over to the next release.

An agent opens and merges the version PR, then tags the merge commit with the owner's account. A personal repository cannot let Actions bypass the tag ruleset. After packaging and verification, the release publishes without a draft. `update-cask.yml` then checks the live feed, the tap, a Homebrew install and a Sparkle update from the previous release. Portavoz still builds locally and waits for an explicit OK before it publishes. Secreteo took only its checks after publishing.

## D31. The Brasa identity replaces the first icon

[D37](#d37-ink-and-paper-carry-the-product-and-amber-is-only-your-voice) replaces the colours below; the mark, the serif and the amber stand.

The indigo bubble with a keyhole was a placeholder. Secreteo's mark is two parentheses keeping one amber bar, on copper, and its colours are the Brasa palette in `SecreteoPalette`: copper for buttons, links and selection (`#9A4A1F` on light, `#E8936A` on dark), amber for your voice and caret, ember for the voice light only, sage for verified and coral for not sent or failed. Amber is `#E9A318` on light and `#F4B63C` on dark, the same values as Portavoz, so the two apps read as siblings without sharing a package ([D5](#d5-code-is-copied-not-shared)). Each colour keeps one meaning, and every text pair passes 4.5:1, which a unit test checks.

Instrument Serif (OFL-1.1) is bundled unmodified in `Contents/Resources/Fonts` and registered by `ATSApplicationFontsPath`, for titles, large numerals and words the engine has not confirmed. The interface stays in SF Pro and SF Mono. When the font does not register, the serif falls back to New York. The app's accent colour is copper through the asset catalog, and each window sets the same tint so a system accent choice does not repaint the product.

## D32. Holding Fn dictates by default

Holding Fn is the push-to-talk key out of the box, and ⌃⌥⌘D ([D19](#d19-the-default-shortcut-is-d)) stays as the shortcut. A saved choice, Off included, is kept; turning the key off hides **Double-Tap for Hands-Free Dictation** without clearing its saved preference, and when double-tap is enabled two clean taps within 300 ms latch a hands-free session (`ownsSession == false`, so auto-stop on pause still applies) that the next isolated tap ends while holds and modifier chords during the latched session are ignored. Portavoz no longer offers dictation, so the two apps do not compete for the key, and ownership still decides if they ever do. macOS's own “Press 🌐 key to” action fires too unless it is set to Do Nothing, so the menu and Settings say so, with a way to open Keyboard settings, only while it is set to something else. The same applies to macOS Dictation's own double-press shortcut when it uses the configured key; Settings says so while double-tap is on.

## D33. Dictation stays in Spanish and English, Auto included

Dictation tells every speech engine the languages it may write, `TranscriptionHints.allowedLanguages`, set to Spanish and English even when the language is Auto. An engine that can narrow its output must: Parakeet applies FluidAudio's Latin-script filter, which keeps Spanish and English code-switched and stops Auto from writing Cyrillic, and Apple Speech runs one installed locale. A new engine has to say how it keeps this before `DictationLanguageContractTests` compiles. Meetings send no list, so captions keep every script that was spoken.

## D34. Dictation previews live and settles bounded turns with an in-memory batch pass

While a dictation runs, Parakeet streams partial and confirmed words to the capsule through `SlidingWindowAsrManager` (`ParakeetEngine.liveWindowConfig`), keeping live word latency within budget. Short chunks cost word accuracy at window edges, so `DictationFinalAudioBuffer` also retains up to 45 seconds of 16 kHz mono samples in memory and `DictationController` settles the turn on Stop with one `AsrManager` pass sharing the already-loaded `AsrModels` — never writing audio to disk, applying FluidAudio's decode-time TDT custom vocabulary biasing (`weight: 3.0`) under the [D33](#d33-dictation-stays-in-spanish-and-english-auto-included) script filter when Personal Vocabulary (plus any eligible active-window terms from [D35](#d35-words-from-the-active-window-are-opt-in-and-live-for-one-session)) is non-empty, skipping the pass when Silero reports no speech, when no live word arrived and Silero could not confirm speech, or when the 45 s cap is exceeded, wiping the buffer as soon as it is read, cancelled or interrupted by sleep, and keeping the sliding-window transcript on any batch error. Macs with 8 GiB of memory or less default to `Parakeet` (`v3`); Macs above 8 GiB default to `Parakeet Ultra` (falling back to `v3` until Ultra is downloaded), while **Keep Model in Memory** defaults to **Always Ready** on every Mac (keeping weights resident across idle periods and warning pressure, releasing only under critical memory pressure or ownership loss, and reloading on wake or once pressure clears), and explicit choices in Settings always win.

## D35. Words from the active window are opt-in and live for one session

**Use Words From Active Window** is off by default. With it on, a session whose mode is Clean or Polish reads, through Accessibility and off the main thread, the labels of the focused window of the app that receives the text: window and tab titles, headings, buttons, links and static text up to 160 characters. `DictationScreenVocabularyReader` never reads secure fields, editable text, web page content or Secreteo's own windows, and stops at 100 nodes or 35 ms. At most 24 terms that look like identifiers, acronyms or proper names survive `DictationScreenVocabulary`'s filters, which drop tokens shaped like secrets. Terms with a run of four or more Latin letters or digits inside one segment, and vetted `.js` framework names, also join that session's Parakeet final batch decode hints ([D34](#d34-dictation-previews-live-and-settles-bounded-turns-with-an-in-memory-batch-pass), up to 24 slots reserved so a full Personal Vocabulary cannot crowd them out, and short UI acronyms kept out of acoustic logit biasing), and all extracted terms guide that one session's text rules and its on-device Polish prompt ([D24](#d24-polish-sends-text-only-to-a-loopback-address-and-keeps-no-journal)) from memory before being dropped when the session ends, never written to disk, the dictionary or a log. No new permission is involved, so the Accessibility copy names this read.

## D36. Website rules read only the page's host

An application profile may carry a browser domain. Settings offers website rules for any installed application that handles HTTP or HTTPS addresses as a primary handler (filtering out secondary handlers, background helpers and apps outside standard application folders) as well as any application that already has a saved website rule, ordered by a curated browser list first. When the app that receives the text has at least one such rule, `DictationBrowserURLReader` reads the active page's host from the `AXURL` of its `AXWebArea` through Accessibility, within 200 ancestors of the focused field, then 400 nodes and 40 levels of the window, all in 300 ms off the main thread. The host must belong to the page that holds the field that receives the text. The field's own ancestors prove it; when they cannot be read, or when the focus is on a part of the browser's own interface that is not a text field, the window does, but only if it was read to the end, all its pages share one host, none belongs to an extension or to the browser's own interface, and the focus has not moved. Otherwise, and for a text field outside every page such as the address bar, no website rule applies. One exception: when the focused field cannot be read as the dictation starts, the lookup takes the first field the browser reports, or the window if it reports none, so a tab switched before that answer can lend its host. Apple Events and the Automation permission are never used. Only the normalized host of an http or https address leaves the reader; user info, port, path and query are discarded. The host picks that one session's rule, the most specific domain first and the browser's own profile otherwise, and is never written to disk, history or a log. A rule stores the host the user typed and nothing else. Website rules are saved under their own preference key, `dictationWebsiteTextProfiles`, so the application profile list keeps the shape an earlier Secreteo reads: after a downgrade the application profiles still apply and the website rules are ignored. No new permission is involved, so the Accessibility copy names this read.

## D37. Ink and paper carry the product, and amber is only your voice

This replaces the colours of [D31](#d31-the-brasa-identity-replaces-the-first-icon); its mark, its serif and its amber stay. Copper, amber and coral sat in one hue family, so a link, the voice and a refusal read alike (coral on copper was 1.06:1 on dark), and cream paper under an italic serif is another dictation app's look. To secretear is to speak quietly, so the interface is quiet too: buttons, links, switches and selection are ink on paper (`#1A1714` on `#F4F2EE`) and paper on ink in dark (`#F7F1E8` on `#121110`), which is also what secreteo.app already shows. Amber means your voice and nothing else. Sage still means verified, and not sent or delete is rose (`#B4233F` on light, `#FF8FA3` on dark), far from amber in hue. Ember survives only at the foot of the voice light.

A text action is underlined, because ink alone would read as a label. The capsule's rim is the mark's parentheses: while you speak only the leading end is lit, and the outcome lights both in its colour. The icon keeps its copper body. System controls draw white on their tint, so a switch or a default button takes ink on light and graphite (`#7A7168`) on dark through `SecreteoPalette.tint` and the asset catalog's accent, never paper. The same unit test checks every text pair at 4.5:1.

## D38. Apple Speech hears Personal Vocabulary only when asked to

Apple's `SpeechTranscriber` ignores `AnalysisContext.contextualStrings`: with and without terms it returned identical text. `DictationTranscriber` honours them, but it is a second download per locale, and on the same audio it dropped most commas, periods and capitals and misheard some plain English ("Kubernetes cluster" became "Cuban needs cluster"). No preset or option brought the punctuation back.

So the choice belongs to the person: "Prioritize Vocabulary Over Punctuation" is off by default and shown only with Apple Speech. Turning it on makes the existing Prepare row offer the missing model, for people who already had Apple Speech too, and a failed download shows there. Nothing downloads without that click. Only the same region as the speech model counts as installed. Until the model is there, and whenever the vocabulary is empty, dictation uses `SpeechTranscriber` and corrects terms after recognition, as before.

Both models use one region: the Mac's when Apple has it, otherwise `en_US` or `es_MX`. Asking the system for the closest match is not an option, because it answered `en_CO` with `en_NZ`. If only another region of the language is installed, dictation uses it and the Prepare row offers the right one.

## D39. Holding Space mutes a hands-free dictation, only when asked

**Hold Space to Mute** (`dictationHoldSpaceToMute`) is off by default in **Settings › Dictation › Triggers**, with a missing-Accessibility notice when turned on without Accessibility permission. When enabled, `SpaceMuteMonitor` installs a session event tap on its own background run loop only while a hands-free dictation is actively listening after the speech model has loaded (`isHandsFreeListening`, shared with **Stop After a Pause** and respecting trigger-arming ownership from [D15](#d15-dictation-coordinates-ownership-with-portavoz)). It never arms while `isLoadingModel` is true or during any held shortcut, modifier or mouse push-to-talk, and it tears down on capture end after draining any still-held `Space` release.

Pressing `Space` without Command, Control, Option, Shift or `Fn` defers `Space` and mutes microphone audio on the next buffer, zeroing samples and setting `AudioChunk.isMuted` from the same flag so `DictationPauseDetector` never counts muted time as a pause and `DictationFinalAudioBuffer` retains at most a 250 ms (`4,000`-sample) zero bridge per contiguous muted span inside the 45 s batch cap ([D34](#d34-dictation-previews-live-and-settles-bounded-turns-with-an-in-memory-batch-pass)). Releasing `Space` before 250 ms replays the tap and unmutes immediately; any other key press, blocking modifier or mouse click during that pending window flushes `[Space↓, Space↑, incomingEvent]` in deterministic FIFO order before swallowing the trailing `Space↑`, so fast typing (`"the World"`, `"foo ⌘S"`) never drops a space. Holding `Space` for 250 ms (or until an earlier `Space` autorepeat) enters the visual `Muted` state (`SecreteoGlyphFace.muted`: two equal vertical pause bars in ink inside whole parentheses, a quiet rim and a paused, dimmed level with no amber under [D37](#d37-ink-and-paper-carry-the-product-and-amber-is-only-your-voice)); releasing `Space` leaves visual `Muted` at once while acoustic unmute waits 50 ms past the physical key-release click, and a 250 ms `CGEventSource.keyState` check while active recovers cleanly if Secure Event Input hides `keyUp`.

## D40. Positioning and trigger-conflict choices for the Dec 2026 market delta

Following the Dec 28, 2026 market check ([issue #352](https://github.com/johnny4young/secreteo/issues/352), building on [#322](https://github.com/johnny4young/secreteo/issues/322) and paired with [#170](https://github.com/johnny4young/secreteo/issues/170), [#347](https://github.com/johnny4young/secreteo/issues/347), and [#355](https://github.com/johnny4young/secreteo/issues/355)), Secreteo keeps three boundaries:

1. **Positioning focuses on Secreteo's own guarantees.** Public copy (`README.md` and `site/`) highlights working in terminal apps, zero cloud text retention, zero telemetry, MIT licensing, no account or team plan restrictions, and read-only `secreteo-mcp`, rather than tracking competitor pricing or plan matrices that drift.
2. **Document the Quick Write key overlap without probing third-party apps.** Claude Desktop Quick Write claims `Right Command` and `Right Option` by default ([Claude help](https://support.claude.com/en/articles/18981055-use-quick-write-in-claude-desktop)), while Secreteo already defaults to `Fn` ([D32](#d32-holding-fn-dictates-by-default)). Secreteo will not inspect third-party app preferences or running processes, nor add a permanent Settings warning when either key is selected; the overlap and the `Fn` alternative belong in `README.md` Troubleshooting.
3. **Reject disk audio retention on `.noSpeech` and defer zero-LLM paragraph splitting.** Unlike TypeWhisper 1.9.1-rc1 retaining 5 s+ recordings on `"No speech detected"`, Secreteo keeps only the in-memory `recoveryText` in `DictationNoSpeechView` without writing audio to disk. Heuristic zero-LLM paragraph splitting stays deferred because explicit spoken commands (`"new paragraph"`, `"nuevo párrafo"`, `"punto y aparte"`) already exist in `DictationTextRules` and silent blank-line heuristics conflict with chat, code, and terminal dictations ([#170](https://github.com/johnny4young/secreteo/issues/170)); any future heuristic would require an opt-in issue of its own.

## D41. Shared personal vocabulary and replacements with Portavoz, with consent

Secreteo defines the opt-in local sync contract in [docs/specs/shared-dictionary-protocol.md](specs/shared-dictionary-protocol.md) so Personal Vocabulary, Text Replacements, and deletions can sync bidirectionally with Portavoz through an owner-only file (`~/Library/Application Support/com.johnny4young.shared-dictionary/dictionary.json`, `0700`/`0600`, `flock`, `O_NOFOLLOW`, atomic `F_FULLFSYNC` + `rename`). Sharing is off by default (`sharedDictionaryPortavozEnabled`), performs zero disk I/O while off, and opens a consent sheet each time it is turned on. Turning sharing off stops all shared-file I/O and pauses the local sync baseline instead of clearing it, so a copy of the synced terms and replacements stays in Secreteo's preferences, together with the keys and dates of recent deletions. Turning it on again lets newer Portavoz edits and deletions win over unchanged entries, and deletions made in Secreteo while it was off are not published. The first time, with no baseline, shared live text wins a conflict and local terms survive old tombstones. A deletion keeps the term or trigger in the shared file for at least 90 days, without the replacement text, and the consent sheet says so. Portavoz's typed glossary metadata survives round trips untouched, entries beyond Secreteo's 100/500 local caps are never tombstoned, a slot freed by deleting an entry in Secreteo is kept for what the user adds next instead of an entry that was left out, unreadable local replacements freeze only the replacement channel, and unknown newer schema versions fail closed without overwriting data. Manual **Import Dictionary…** also accepts `portavoz-settings` v1 files. Portavoz implements its side in a separate repository change.

## D42. Positioning and speech-gate choices for the Dec 31, 2026 market delta

Following the Dec 29–31, 2026 market delta ([issue #388](https://github.com/johnny4young/secreteo/issues/388), extending [#355](https://github.com/johnny4young/secreteo/issues/355) and [D40](#d40-positioning-and-trigger-conflict-choices-for-the-dec-2026-market-delta) alongside [#183](https://github.com/johnny4young/secreteo/issues/183) / [PR #376](https://github.com/johnny4young/secreteo/pull/376)), Secreteo records four choices:

1. **Public positioning adds two shipped facts.** `README.md` and `site/` say that dictation audio is never written to disk (`DictationFinalAudioBuffer` holds the final-pass PCM in memory only) and that the modifier-key and mouse-button event taps do not stall typing: they run off the main thread (`EventTapThread`) and release an active hold if macOS disables them. Keyboard shortcuts register through Carbon instead, so the copy does not claim that thread for every trigger.
2. **Keep no audio after the turn and defer a `SoundAnalysis` fallback.** [D40](#d40-positioning-and-trigger-conflict-choices-for-the-dec-2026-market-delta) already rejects writing `.noSpeech` audio to disk; holding recordings of 5 s or more in memory for a later retry is rejected too. Recovery offers the live words, not the audio, and a turn with no live words ends empty. A `SNClassifySoundRequest` fallback beside the Silero gate (`DictationSpeechGate`) waits as well. Reopening either needs its own opt-in issue with real-voice evidence of missed speech.
3. **Leave cursor context to [issue #183](https://github.com/johnny4young/secreteo/issues/183).** It stays opt-in, bounded to text before the caret, excludes secure fields and is disclosed to the user; [PR #376](https://github.com/johnny4young/secreteo/pull/376) carries the implementation and its limits.
4. **Keep Live Subtitles and meeting recorder parity in Portavoz.** Live Subtitles and meeting recorder expansion remain out of scope for Secreteo per [PRODUCT.md](PRODUCT.md) and [D2](#d2-scope-and-approved-losses), and belong on Portavoz instead.

## D43. Text near the cursor guides Polish spelling only, for one session

**Use Text Near Cursor for Spelling** (`dictationPolishCursorContext`) is off by default. With it on, a session whose mode is Polish reads, through Accessibility and off the main thread, at most 240 UTF-16 code units before the caret of the field that receives the text, within 75 ms, and Stop waits at most 50 ms for them. `DictationCursorContextReader` never reads secure fields, the terminal apps listed in `DictationProfilePreset.terminalBundleIdentifiers`, Secreteo's own windows, or anything while Secure Event Input is on. Safari hosts web text in helper processes, so the field's process may differ from the app's.

Editable text can hold secrets, and where a secret's value ends cannot be told. So if the text mentions one, in English or Spanish ("password", "contraseña", "token", "API key", `Authorization`), that dictation gets no hints at all. When the text starts mid-field, its first 80 units only serve that check, so a value whose label was cut off is not read. A secret with no label, or one further from it, is caught only if it looks random. `DictationScreenVocabulary` then finds the terms that look like names or identifiers; the first 20 without a digit are kept. Only those terms leave the reader. They are dropped if focus left the field or it turned secure by Stop, and when the session ends, and are never written to disk, the dictionary or a log.

The terms reach the model as untrusted spelling hints in `<context_terms>`. They are not vocabulary and are never protected. The checks on negations and length read `DictationCapsuleView` as "dictation capsule view" only when those words were spoken in a row. The user did not dictate them, so they go only to Apple's model or Ollama, never to a server that may run its model elsewhere ([D24](#d24-polish-sends-text-only-to-a-loopback-address-and-keeps-no-journal)); with those nothing is read, and the switch can only be turned off. Parts of a long dictation polished before Stop go without them, because only Stop can tell whether focus stayed. No new permission is involved, so the Accessibility copy names this read.

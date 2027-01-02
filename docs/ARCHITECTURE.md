# Architecture

Secreteo is a set of SwiftPM libraries, one thin app target that XcodeGen generates, and a stdio helper for agents ([D6](DECISIONS.md#d6-build-with-swiftpm-libraries-and-a-thin-xcodegen-target)). Read [Modules](#modules) first; the sections after it describe what each part does today.

## Modules

| Module | Holds | Depends on |
|---|---|---|
| `Apps/Secreteo` | The app target: `@main`, plist, catalogs, assets and the Sparkle wrapper. `project.yml` generates its project | `AppUI`, `secreteo-mcp`, Sparkle |
| `AppUI` | Composition root, status item, menu rows, Settings window, onboarding window, launch at login, single-instance lock, move to Applications | `DictationSession` |
| `DictationSession` | Session controller, capture, speech gate and measurement; text delivery; triggers; the panel, Settings panes, history window, menu dashboard, onboarding steps and App Intents | `DictationKit`, `DictationOwnership`, `DictationStore`, `LiveSpeech`, `MicCapture`, `Polish`, `SpeechCore`, `LocalModelStore` |
| `Polish` | The prompt, Apple Foundation Models, the Ollama and local loopback OpenAI-compatible server catalog, and the loopback-only gateway | `DictationKit` |
| `DictationKit` | The dictation domain, pure text rules and the on-device sentence embedding the app and the MCP server share | `SpeechCore` |
| `DictationStore` | The GRDB database: history, search, sentence vectors and statistics | `DictationKit`, `SpeechCore`, GRDB |
| `DictationAgents` | The read-only MCP server and its dictation tools | `DictationKit`, `DictationStore`, `SpeechCore` |
| `secreteo-mcp` | The stdio executable shipped in `Contents/Helpers` | `DictationAgents` |
| `DictationOwnership` | One global dictation at a time, shared with Portavoz | System frameworks only |
| `LiveSpeech` | The recognition engines, Silero and the model pins | `SpeechCore`, `LocalModelStore`, FluidAudio with `traits: []` |
| `MicCapture` | Microphone capture and its permission | `SpeechCore` |
| `SpeechCore` | Shared value types | Nothing |

A separate target exists only where it isolates compilation or tests. The dictation modules are copied from Portavoz ([PROVENANCE](PROVENANCE.md#dictation-code)), and [PARITY](PARITY.md) tracks what has arrived.

## Dependency rules

- `SpeechCore` imports no UI, store or models.
- `DictationSession` depends on ports (capture, recognition, delivery, Polish), not on the composition root.
- Store and providers implement ports, with no cycles.
- `AppUI` and the MCP executable compose. Nothing else does.
- `DictationFeature` is the one public type of `DictationSession`: it implements the `AppServices` protocol the controller asks through, and `AppUI` holds it and sees nothing else.
- MLX, Whisper and diarization never enter the graph. `DictationDomainTests` checks the pinned dependencies and the imports of the domain modules.

## Shell

### App and menu

- Onboarding shows once, when dictation exists in the build; closing it counts as finishing. Its steps live in `DictationSession/Onboarding`.
- The menu is a small dashboard. `DictationSession/Menu` draws the state, the one primary action with its real triggers, the last dictation and today's count; `MenuContentView` adds the app's rows below it.
- The last dictation shows the app and time it was dictated. It is held in memory with the text and shown only while Paste Last can deliver it.
- Today's count comes from a seven-day summary the statistics model keeps apart from the history window's range.
- Until dictation can run, the primary action is the next missing step (`DictationSetupStep`), the same one the Settings header fills in. Allow Accessibility opens System Settings and floats `AccessibilityGrantGuide`, the app's icon to drag into the list, beside it until the grant arrives.
- Menu rows that deliver words give focus back to the previous app first ([G11](GAPS.md#g11-menu-rows-and-focus)).

### Status item

- An `NSStatusItem` with `.terminationOnRemoval` and a watchdog keep the app from running without a visible icon.
- The watchdog checks every 0.75 s after launch, after a miss, and after an event that can take the icon away, and every 5 s otherwise ([G13](GAPS.md#g13-an-icon-loss-no-event-announces)).
- Opening the app again shows Settings, which is the way back when macOS hides the icon.
- `SecreteoGlyph` draws the capsule's faces once for SwiftUI and as the status item's template image, which follows `DictationFeature.statusFace`.

### Settings

- Settings is one fixed-width window with five tabs: Dictation, Text, Polish, History and General. Text and Polish show only while dictation is on.
- `AppUI/SettingsView` owns the tab bar, the General rows that belong to the app, and the height, which follows the tab until it scrolls.
- `DictationSettingsPane` gives each tab its dictation rows, and `DictationSession/Design/SettingsChrome.swift` holds the cards, rows and segments they are built from.
- The sheets and the model list live on the window's root, so they outlive the tab that opened them.

### Updates

- `Apps/Secreteo/SparkleUpdater.swift` wraps Sparkle behind `UpdateChecking`, so `AppUI` does not link it. `scripts/fetch-sparkle.sh` is the single source of the framework and its tools.
- A scheduled update sets a menu row instead of showing an alert.
- Sparkle's relaunch hook closes new global and practice admission and prewarming, then waits for the coordinator's last lease to release and for pending history and statistics write attempts to finish ([G7](GAPS.md#g7-updates-during-a-dictation)).
- Those writes register synchronously before their tasks start, including saves still queued after lease release. Undelivered words register the same way until they are copied, sent again, dismissed or replaced: words left in recovery, kept after a capture failure or sleep, or offered after no speech was detected.
- A failed write settles the wait through the existing error handling; it does not promise a successful commit.
- The hook resumes once and keeps admission closed until the update cycle finishes or aborts. It does not cover arbitrary app termination.

## Dictation

### Feature

- `SECRETEO_GLOBAL_DICTATION` is `YES` in every configuration, so every build creates `DictationFeature` ([D28](DECISIONS.md#d28-release-builds-run-global-dictation-from-010)). The Info.plist key it fills is still the switch.
- The panel lives in `DictationSession` because it reads the controller's internal state.
- The session reaches Polish through the `DictationTextPolishing` port ([D24](DECISIONS.md#d24-polish-sends-text-only-to-a-loopback-address-and-keeps-no-journal)).
- Text of up to 2,000 characters always goes to that port whole, in one request after capture ends. Past that, and without a recipe, `DictationIncrementalPolish` sends the confirmed sentences in groups of at least 400 characters, one request at a time, while it is still listening. That needs `mayPolishLive`: the conditions of `DictationPrewarmPolicy`, a memory profile other than Lightweight, at least 32 GB of memory (`DictationModelMemory.liveCapturePolishFloorBytes`), and Apple's model or the Ollama preset. It is asked again before each request; otherwise nothing is sent until capture ends. The last group waits for the sentence after it, and a sentence that opens with a correction ("I mean", "perdón") stays with the one before it. A failed request pauses this for 10 seconds. Memory pressure or Stop ends it, and a running request gives way to the batch pass. A revision that brings the text back to 2,000 characters or fewer cancels it. At Stop, Polish reuses the rewrites whose text did not change, retries the ones that failed and joins the rest into larger requests. Whatever misses the 5-second deadline keeps its clean text, and a notice says when that is only part of it. Recipes run only at Stop, on the whole text, up to 2,000 characters. Rewrites live in memory and end with the session.
- `ModifierKeyPTT`, `MouseButtonPTT` and `SpaceMuteMonitor` share `EventTapThread`, which owns each session event tap, its dedicated run-loop thread and its teardown.
- `ModifierKeyPTT` runs its session event tap on a dedicated background run loop with an idle fast path, so main-thread stalls never delay typing.
- `SpaceMuteMonitor` runs a session event tap on its own background run loop only while an opted-in hands-free dictation is listening ([D39](DECISIONS.md#d39-holding-space-mutes-a-hands-free-dictation-only-when-asked)), deferring `Space` for up to 250 ms, flushing pending spaces in FIFO order ahead of any other input, and marking muted capture chunks with `AudioChunk.isMuted`.
- System sleep cancels a dictation still preparing, listening, or delivering before its insert or correction edit is dispatched (speech check, polish, translation). Recognized global words stay available for Copy without renewing Paste last. Native Stop and the session lease drain through the existing cancellation path. An insert or edit already dispatched keeps its clipboard restoration; display sleep and text expiry do not cancel capture.

### What dictation reads from other apps

All readers use Accessibility only, and only when the user opted in.

| Reader | Reads | Limits |
|---|---|---|
| `DictationScreenVocabularyReader` | Up to 24 terms from the active window, held in RAM for that session only ([CTC spike](spikes/ctc-vocabulary-boosting.md)) | Up to 100 nodes, off the main thread; skips secure fields and editable bodies |
| `DictationCursorContextReader` | Up to 20 spelling hints from the text right before the caret, for Polish only, held in RAM for that session only ([D43](DECISIONS.md#d43-text-near-the-cursor-guides-polish-spelling-only-for-one-session)) | Up to 240 UTF-16 code units in 75 ms, off the main thread; Stop waits at most 50 ms; skips secure fields and known terminal apps, and gives no terms when the text mentions a password, token or key |
| `DictationBrowserURLReader` | The active page's hostname of any app with a saved website rule, from `AXWebArea`'s `AXURL` | 200 ancestors, then 400 nodes and 40 levels, 300 ms in total, off the main thread beside capture; recognition waits at most 350 ms for it when a website rule sets a language, and delivery at most 75 ms; no Apple Events permission; runs only when the application has saved domain profiles |

`DictationKit` holds the pure halves: `DictationScreenVocabulary`, and `DictationBrowserDomain` for hostname normalization and specificity matching.

### Panel

`DictationSession/Design` holds the ink-and-amber palette and the serif ([D31](DECISIONS.md#d31-the-brasa-identity-replaces-the-first-icon), [D37](DECISIONS.md#d37-ink-and-paper-carry-the-product-and-amber-is-only-your-voice)); `AppUI` reads the same tokens. `SecreteoType` is the sans size scale, `SecreteoMotion` the three durations a surface outside the panel may animate with (nil under Reduce Motion), and `SecreteoButtonStyle`, `SecreteoLinkStyle` and `SecreteoPressStyle` the shared button styles; `SecreteoButtonFeedback` decides what a press, a hover and a disabled control look like for all three and for the rewrite card's chips. `SettingsMenu` is the one closed face of a menu in Settings and History, over the system's own list, and `SettingsSelectionPlate` the plate that slides under the chosen tab or segment. The recording capsule's own controls stay plain. `DictationPanelLayout` is the one authority for the panel's size. `packaging/AppIcon.svg` is the source of the icon, and `scripts/render-app-icon.swift` renders it into the asset catalog.

While a dictation runs, the panel is `DictationCapsuleView`, a 520 × 56 pt dark capsule:

- `DictationLacquer` is glass by default and solid lacquer when `DictationPanelSurface` is `.solid` or Reduce Transparency or Increase Contrast is on.
- `DictationLiquidLevel` draws the voice as light from below and stops redrawing at Stop.
- `DictationCapsuleRim` lights only the leading end while you speak (`isOpen`) and both ends once an outcome closes it.
- `DictationCapsuleTranscript` sets the engine's partial tail in italic serif until it is confirmed, and `DictationCapsuleBudget` keeps 45 % of the line for the words.
- `DictationCapsuleMotion` turns every animation off once the microphone closes.
- A panel under its caret grows downward (`DictationPanelAnchor.origin(resizing:)`).

When the dictation ends:

- Words that went out, verified or only sent, close the panel at once and leave only the menu bar's face. The face shows `notSaved` for a moment if the history save then fails (`DictationHistoryFailure`).
- The capsule contracts to `DictationResultPill` only when the result carries a Polish notice or a spoken correction to offer, or when opted-in edit learning sees a manual fix at one of the `DictationEditLearning.observationDelays` checkpoints after the paste.
- Outcomes that leave words to act on (not sent, no speech, or a failure with recognized words) open into `DictationOutcomeCard`. Its SwiftUI content is measured, `DictationPanelLayout.outcomeSize` keeps its height between the capsule and the screen, and the card grows from the same pinned edge.

With the small indicator chosen, the same panel shows `DictationAsideView` instead:

- It draws the parentheses alone, placed by `DictationCompactIndicator.origin` under the caret (bottom center without one) and sized by its two options. `DictationAsideShape` maps the level to the gap and the bars.
- A click sets `compactIndicatorExpanded` for that dictation.
- A refused delivery opens its card where the glyph stood: the window takes the card's frame at once, with the glyph's 4 pt clear margin taken off and its trailing controls kept away from the glyph.
- Like the capsule, the indicator animates nothing between Stop and the outcome (`DictationCapsuleMotion.indicatorChange`). Once the outcome is settled its card, hidden until its content is measured, grows over 320 ms (`settledChange`).
- Its time stops at Stop, and a result with a notice or an offered correction opens `DictationResultPill`, with the pill's own hold and fade.

Rewrite Selection is a card in the same language: `SelectionRewriteView` draws on the same `DictationLacquer`, `DictationRimStroke`, card buttons and transcript, and `SelectionRewriteLayout` sizes its panel from the quoted lines, the notice and the preview. It also translates between English and Spanish on macOS 26 and later, through the dictation translator and a check with known limits ([G26](GAPS.md#g26-the-translation-check-has-limits)).

## Ownership

`DictationOwnership` is the [ownership protocol](specs/ownership-protocol.md): state format, locks, admission, handoff and peer detection. Portavoz is adopting this product at a pinned revision, so a test keeps its imports to system frameworks.

## History and search

- `DictationStore` has its own schema ([D23](DECISIONS.md#d23-the-dictation-database-moves-forward-only-and-an-older-build-leaves-a-newer-one-alone)). It depends only on `DictationKit` and `SpeechCore`, so the MCP server can open it read-only.
- `DictationFeature` opens the database and holds the history and statistics models. The history window lives in `DictationSession/History`, with its search by meaning ([D25](DECISIONS.md#d25-history-search-adds-meaning-to-words-on-this-mac-and-never-downloads-for-it)), and `AppUI` hosts it from the menu.
- A database that cannot be opened leaves history unavailable and dictation working.
- History reads retry after concurrent writes or vector changes; cancelled searches remain retryable with the same filter.
- Backfill uses a date-and-ID cursor so unembeddable rows cannot hide older dictations.
- `DictationSemanticIndex` evicts its cached vector library on memory pressure and reloads lazily on the next semantic search.

## Agents and Shortcuts

- `secreteo-mcp` opens the enclosing app's database read-only on its first call, and reads only while the user lets agents and Shortcuts read the history. The consent is a column of the database, checked in the same read as the rows. `--doctor` opens it the same way and reads only the consent, never a dictation. A read-only open never writes the database, but SQLite may recreate a missing `-shm` file.
- A search adds meaning to words as the history window does, comparing the query against vectors the app saved; the helper never writes one.
- The helper loads Apple's embedding on its first search and keeps it, about 14 MiB of footprint that unloading would not return. Reading 10,000 saved vectors takes about 90 ms per search in Release.
- The App Intents live in `DictationSession/Intents` and reach the app through a chain of `AppIntentsPackage` types. `DictateTextIntentSession` runs one dictation for Dictate Text and answers once its lease is released, so the next action can dictate at once. Words that a handoff, a microphone failure, sleep or its own time limit leaves behind stay in recovery, and the Shortcut gets the error, never partial text.

## Models

- Models live in the shared store ([D9](DECISIONS.md#d9-shared-model-folder)). Before downloading, an install clones the files Portavoz already has in `Portavoz/Models`, keeps only those that hash right, and never writes there.
- Parakeet takes a store lease before loading and keeps it while an engine, observer wrapper or transcription job still uses the weights, so another app defers removal until they unload.
- During capture Parakeet streams capsule previews with `SlidingWindowAsrManager`. On Stop it settles dictations up to 45 s with an in-memory `AsrManager` pass over `DictationFinalAudioBuffer`, sharing the loaded weights ([D34](DECISIONS.md#d34-dictation-previews-live-and-settles-bounded-turns-with-an-in-memory-batch-pass)).
- Macs up to 8 GiB default to `Parakeet` (`v3`), and larger Macs default to `Parakeet Ultra`.
- Silero leases its verified installation once in a shared `WarmModel<SileroVoiceActivityModel>`. The speech gate and auto-stop reuse it, and it unloads on idle, memory pressure or ownership loss. It keeps the lease through detector and inference lifetimes, including cancellation while inference is still returning.

## Testing hooks and tooling

- UI tests launch with `-use-temp-store`, which gives them their own instance lock, no real launch at login and no onboarding, and with `-show-menu-content`, which mounts the real menu content in a window. `-show-onboarding` brings onboarding back for its own tests.
- `-dictation-timing-log <absolute path>` appends one content-free line per dictation: times, outcome and lost frames ([spec](specs/dictation-timing-log.md)). The shipped identity ignores it.
- `Tests/Plans/Smoke.txt` lists the PR tests, and `scripts/run-ui-tests.sh full` runs everything.
- `Fixtures/` holds the public synthetic dictation corpus and search fixture. The `scripts/dictation_*.py` tools admit, render and score them offline under `python3 -I`, and the legacy tooling step runs their tests ([quality protocol](DICTATION-QUALITY.md)).
- `scripts/spike_two_apps.py` and `scripts/spike-agent.swift` run [Spike 1](spikes/two-apps-at-once.md#how-to-run) against both installed apps, in an account kept for it.

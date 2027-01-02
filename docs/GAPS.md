# Gaps

Known limits and unresolved work.

## G1. Two apps at once

The cost of running Secreteo and Portavoz together is not measured yet: caption latency, time to first text, audio loss and footprint. Thresholds are written before measuring. Releases ship before it is measured ([D29](DECISIONS.md#d29-manual-gates-do-not-block-a-release-yet)).

## G2. Smaller Macs are unmeasured

Secreteo requires Apple silicon. Every measurement so far comes from one M4 Max with 36 GB of memory. Macs with a smaller chip or less memory have not been measured, so no minimum memory is declared. The README and the site say the same.

## G3. Core ML compiles per app

Even with one shared download, each app compiles its own Core ML copy: the result depends on both the path and the app. Parakeet takes about 14 seconds on an M4 Max, and smaller chips are unmeasured. Onboarding shows a warm-up step ([measurements](spikes/model-path-and-specialization.md)). The compiled copy is kept per macOS build, so the app loads the model once at each launch and lets it go, and the first dictation after a macOS update does not wait for the compile.

## G4. Second download with an older Portavoz

A Portavoz version that does not know the shared store downloads the model again if Secreteo is installed first.

## G5. No Polish without a provider

A Mac with neither Apple Foundation Models (macOS 26 or later) nor a local loopback OpenAI-compatible server (Ollama, LM Studio, `llama-server`, `mlx_lm.server`, or a custom loopback URL) has no Polish or Rewrite.

## G6. Things that do not transfer from Portavoz

Microphone and Accessibility grants, Shortcuts, MCP client configuration, and history. Personal Vocabulary and Text Replacements merge during the manual import from Portavoz rather than overwriting Secreteo's entries, and **Import Dictionary…** also accepts `portavoz-settings` v1 files. Secreteo now implements the opt-in bidirectional sync protocol ([shared-dictionary-protocol.md](specs/shared-dictionary-protocol.md)), while Portavoz's side of the integration remains pending in the Portavoz repository. An unreadable saved Text Replacements or Polish Recipes list is left untouched and reported rather than overwritten, and the dictionary is not exported while its replacements are unreadable.

## G7. Updates during a dictation

A scheduled update shows as a menu row. Sparkle's relaunch-postponement hook closes new dictation admission and waits until every capture/delivery lease, native Stop, clipboard restore and pending history/statistics write attempt has finished. Write failures retain their existing handling. An aborted or finished update cycle clears the pending callback and reopens admission.

Sparkle 2.11.2 asks the hook only on its relaunch path: Install and Relaunch from the update alert, or a delegate's immediate install. An automatic update installs when the app quits and never asks the hook, and [Sparkle documents](https://sparkle-project.org/documentation/api-reference/Protocols/SPUUpdaterDelegate.html) other paths that omit it (including a prior update without relaunch), so this is not a general termination barrier.

The [release dry run](RELEASING.md#dry-run) proves the Sparkle, hook and relaunch wiring on packaged builds with a synthetic lease: an instrumented 9.0.0 holds a practice lease through the real coordinator and forces the relaunch path, Sparkle postpones, the old app stays running and installed, and once the lease ends Sparkle installs and relaunches 9.0.1 by itself. That lease captures nothing, so native Stop, the clipboard restore, pending writes and real audio I/O during an update are still covered only by synthetic unit tests and the runbook.

## G8. Ownership on a network home

`flock` behavior on a home directory on a network volume is unverified. The [ownership protocol](specs/ownership-protocol.md) fails closed where `flock` reports it is unsupported. A volume that accepts `flock` without enforcing it across processes would not be detected.

## G9. Delivery limits a real device has to settle

Delivery logic has only run against scratch pasteboards and injected events. These remain open:

- A session-route paste verifies that the system-wide focused element belongs to the frontmost app's PID. Legitimate out-of-process XPC/ViewBridge fields (such as Open/Save panels) therefore fail closed to recovery instead of pasting blindly.
- Caret and text reads in another app run off the main thread with 250 ms each, but the checks that the same regular field still has focus run on it, so an app that answers slowly can still hold up the interface for up to 100 ms per request.
- The pasteboard offers no atomic compare and replace, so another app's write in the instant between the check and the replacement is lost.
- Unverified pastes return the clipboard on a fixed 1.5 second timer, so an editor that stalls longer pastes the restored contents; verified pastes accelerate restoration to 50 ms after AX readback confirms delivery. Terminals are never verified, so they always wait the 1.5 seconds; a shorter delay needs a measurement in each terminal under load.
- Typed delivery skips the clipboard and that timer only for text without line breaks or tabs. Those texts are pasted in every app, because typing them presses Return or Tab, so an app that blocks pasting cannot receive it. Typed text longer than 16,384 UTF-16 units is never verified. Typing into real remote desktops, chats and editors is still unverified, and so is whether typing through the session route leaves the hardware key counter that detects the user's own input unchanged.
- Terminal emulators use context-only AX readback (skipping baseline equality checks and post-paste verification polling so live TUI redraws neither refuse delivery nor stall for 750 ms). As a result, terminal deliveries report as dispatched rather than verified, so spoken correction and edit learning do not run in terminals, and a correction phrase is pasted as text.
- Terminal emulators that expose no focused AX element at all route to the session path and fail closed to recovery (`.focusUnavailable`) when system-wide focus cannot verify a regular field belonging to the terminal's PID; each terminal's AX tree remains to be recorded on a real Mac.
- Terminal delivery strips trailing newlines (and any trailing whitespace after them) so pasted dictations cannot submit a shell command. Internal newlines stay intact for bracketed paste, which means multiline pastes can still execute individual lines in non-bracketed-paste receivers (`ssh`, `docker exec`, or raw REPLs).
- One unreadable clipboard type refuses the paste and sends the text to recovery. How often real clipboards do this is unmeasured.
- A correction whose replacement fails leaves the caret where the selection moved it.
- The Fn and modifier tap never consumes an event and runs on a dedicated background run loop so main-thread stalls cannot delay typing. A listen-only tap may still need the Input Monitoring permission, so it remains an active session tap.
- A synthetic copy can arrive after its one second late window and stay on the clipboard, and a real copy inside that window is replaced by the old contents. The pasteboard does not say who wrote.

## G10. Words after a failure or a lock

- Words in recovery, or kept after a capture failure, stay in memory until the user closes or restarts, even across a lock. Losing a long dictation to an automatic lock is the worse outcome, so only Paste last and the controller's other copies expire.
- A lock during a delivery clears Paste last, and the delivery then stores the same words for up to 15 more minutes.
- A retry from recovery after a lock cannot update its history row, because the draft is gone.

## G11. Menu rows and focus

Dictate and the paste rows give focus back to the app that was frontmost when the menu opened, then act. If that app does not take focus within half a second the action still runs, and its words can miss. XCUITest cannot reach the status item, so a test drives the same hand-back from the window-mounted menu, and the popover's own path has not been clicked on a real Mac. Closing the menu with no action leaves focus in Secreteo, as it did before.

## G12. A model Secreteo did not install

- While dictation is on, a readiness check that verifies a model dictation uses but this app has no claim on, because another app installed it or a crash came before the claim, writes Secreteo's claim. Until that check runs, and while dictation is off, another app's collection can still delete the model, which costs one more download. Settings removes only models dictation is not using.
- Parakeet and Silero hold a store lease while loaded, except on a volume with no `flock`, where only claims protect them.

## G13. An icon loss no event announces

The watchdog's events cover both halves of its check: `isVisible` through key-value observing, and the button's window through a hidden subview. Neither the per-app Menu Bar setting on macOS 26 nor a display change has been tried on a real Mac, so a loss there may only show on the 5 s timer, about 7 s after it happens. The check sees whether the item has a window, not whether it was painted.

## G14. Portavoz settings left out of the import

The import copies only settings Secreteo's Settings can show and change. Activation and every trigger stay out, because the two apps must not answer the same keys. The microphone needs its own confirmation, since another input can change a Bluetooth profile. Polish's engine stays out because Portavoz's is its summary engine, which may be MLX. Portavoz Dev's settings are not read.

## G18. Search by meaning has limits

Shortcuts and the MCP server find by meaning only dictations the app has already given a vector: one saved a moment ago, or an older one its background pass has not reached, matches by words only, and new vectors can shift the meaning matches between two pages of one search. A Mac without the system's Latin embedding assets searches by words only, and Secreteo offers no way to fetch them. Questions in one language rarely find a dictation in the other, which the public corpus measures at zero.

## G19. Paths only tests have run

These are ported, and tests cover their logic. None has been checked on a real Mac. [D29](DECISIONS.md#d29-manual-gates-do-not-block-a-release-yet) keeps that check optional until Secreteo has customers, and the [runbook](RUNBOOK.md) has the steps.

- Microphone capture: engine start and route changes on a real device. The recovery limits, 8 retries within 5 s, are estimates: no slow Bluetooth headset has been timed against them.
- The global shortcut, pressed in another app.
- Push to talk with Fn, a modifier or a mouse button, held in another app.
- Hold Space to Mute in another app, including Secure Input fields.
- Selection Rewrite on a real selection in another app.
- Cancel during prepare and during Stop, with a real capture.
- A microphone or Accessibility permission revoked while Secreteo runs.
- The panel and compact indicator anchored to a real caret in another app.
- Browser website rules via real `AXWebArea` `AXURL` in Safari, Chrome, Arc, and a browser outside the curated list.
- Active-window vocabulary capture in real apps.
- Apple Speech regional and "Prioritize Vocabulary Over Punctuation" asset downloads.
- Read-only `secreteo-mcp` integration from a real MCP client.
- Dictating on macOS 15: `verify-macos-15` covers launch, onboarding, Settings and `secreteo-mcp` on a hosted runner, which has no microphone or Accessibility permission, so capture, delivery and the Fn key are unverified there.

Delivery into another app, which covers retry, recovery, the clipboard restore, capitals and spacing from the caret, readback and spoken corrections, is in [G9](#g9-delivery-limits-a-real-device-has-to-settle).

## G20. Shipped builds keep no symbols

The release build writes `Secreteo.app.dSYM` and `secreteo-mcp.dSYM` next to the app in the runner's derived data. `scripts/verify_release.py` keeps them out of the DMG, and `release.yml` uploads only the DMG, its checksum, the feed and the notes, so the runner discards them. A rebuild of the same commit gets new UUIDs, so crash reports from shipped releases cannot be symbolicated.

## G21. Website rules have edges

A rule's host is a DNS name of two or more ASCII labels, or `localhost`: IP addresses, other single-label hosts and underscores are refused, non-ASCII domains need their punycode form, and a shared suffix such as `github.io` counts as one site. Gecko-based browsers (such as Firefox, Waterfox and Zen) keep their content Accessibility tree dormant until an assistive client enables `AXEnhancedUserInterface` on the process, so without it only native window chrome is exposed (`AXWebArea` is absent) and website rules fall back to the browser's application profile or the default mode; once active, `AXWebArea` exposes `AXURL` normally. The address bar falls back the same way. So does a field whose own page cannot be read, or a focus on a part of the browser's own interface that is not a text field, unless the focus stays there until the window has been read, everything in the window outside its pages can be read, within 400 elements and 40 levels, and every page there is an http or https page of the same host; a page of an extension, or a browser that draws its own interface as a page (such as Vivaldi), therefore gives no rule in that case. If the browser does not name the focused field as the dictation starts, a move to another tab within the next 300 ms can go unnoticed, and that tab's rule applies. If the focus has left the captured field or cannot be read, the field itself must answer each read within 0.1 s, the limit that delivery sets on it. A browser that does not answer within 300 ms falls back too, and so does a dictation or **Paste Last** that has already waited 75 ms at delivery.

## G22. Uncustomized macOS Dictation shortcut

Settings warns about macOS Dictation's double-press shortcut when `Dictation Enabled` is on in `com.apple.assistant.support` and either `com.apple.symbolichotkeys` carries an enabled entry `164`, or entry `164` is absent or disabled while `com.apple.HIToolbox` `AppleFnUsageType` is `3` (Press 🌐 Key Twice). When entry `164` is absent and `AppleFnUsageType` is not `3` (such as a Mac without a Globe key whose default shortcut may be Right Command), that hardware-dependent default is not inferred, so Settings shows no warning until an enabled `164` entry exists.

## G23. Packaged web apps without HTTP(S) schemes

Settings discovers browsers for **Add Website…** from installed applications that declare `http` or `https` as a primary URL handler, plus any application that already has a saved website rule. Packaged web apps that expose an `AXWebArea` without registering `http` or `https` do not appear in the browser picker unless a website rule for their bundle identifier is already present; probing another app's Accessibility tree before a rule exists is deliberately avoided ([D36](DECISIONS.md#d36-website-rules-read-only-the-pages-host)).

## G24. A copied line can look like a selection

When a field does not expose its selection through Accessibility, Rewrite Selection reads it with ⌘C, and many editors answer with the current line when nothing is selected. VS Code says so in the copy, and a single line that ends in a line break is confirmed first and offered as Copy only. An editor that copies the line without its line break and without saying so, such as CodeMirror 6, cannot be told apart from a real selection. Neither can several empty VS Code cursors on one line, which VS Code reports exactly like a selected line of plain text. In both cases the card offers Replace, and it pastes the rewrite next to the original line.

## G25. The release-updates service lives in a separate repository

The service behind `updates.johnny4young.dev` lives in a separate private repository (`johnny4young/newsletter-worker`), outside this repository's CI. It implements server-side Turnstile verification, per-IP and per-email KV rate limiting, 48-hour double opt-in confirmation via Resend, and per-product or global unsubscribe across Cloudflare D1 and Resend, which the website's privacy pages describe. Nothing here checks those pages against the service. Its Resend sync is not retried, unconfirmed records are never deleted, and no webhook copies an unsubscribe made in Resend back to D1. Dashboard-only Cloudflare settings (such as Turnstile pre-clearance cookies or Web Analytics) remain outside version control in both repositories.

## G26. The translation check has limits

Before Rewrite Selection offers a translation, `DictationPolishFidelity.translationViolation` compares what each side says about amounts, times, month days, minus signs, percent, the most common currencies, links with a scheme, mentions, paths that start at the root or home folder, protected terms, and whether anything is negated. It is a partial guard, so the preview still has to be read.

- **It compares what is present, not where.** Two amounts, signs, symbols or paths that trade places pass, and so does one negation lost among several.
- **It does not know every word.** Changed months, weekdays, AM or PM, and names the user has not taught the app pass. So do ordinals outside a date, signs said as words, less common currencies, fractions and multiples such as a third, a dozen or twice, negations written as a prefix or without their apostrophe, and links or paths in a shorter form.
- **It refuses some correct translations.** That happens when one language counts or negates and the other does not, and when a Spanish number in the user's own text can be read two ways, as in "2,500 millones".

"Say how" translates only a request it recognizes in full, for the whole selection. Any other wording goes to Polish, which never translates.

## G27. Rewrite Selection cannot always tell where focus is

Before ⌘C, Rewrite Selection checks that the same app and field still have focus and that the field is not a password. Whether the field is a password is read before the last run loop turn and again after it, then focus, and either password answer can refuse. No check covers what comes after: a field that becomes a password field, or, in an app that reports no focused element, a move to one, between the last read and the app handling ⌘C. An app switch or quit during that second read is not seen either; ⌘C still goes only to the app the rewrite started in. When the app gives no answer it asks again after a short pause, three tries in all, and copies nothing in a reported field that still gives none; a reported field whose security is still unreadable when the rewrite starts is refused at once. A reported field the app then says is gone is asked about the same way and counts as moved focus. Some Electron, Java and remote clients report no focused element when the shortcut fires, even when asked once more after the field is read, and an app that does not answer that question is treated the same way: for them only the app is compared, so a move to another field inside it goes unnoticed, and a field whose security cannot be read is copied from. A field read as secure is always refused. For an app that reports no focused element the read goes through the system-wide Accessibility element, which keeps Accessibility's own timeout (1.5 s as measured): a timeout set on it would apply to the whole process. It runs on the main thread, because the focused field can be Secreteo's own and Accessibility then runs Secreteo's views on the calling thread, so a hung app holds Secreteo that long on each read. Rewrite therefore does not repeat a read that took 100 ms or more until Replace: its later checks reuse that answer, and a password field that appears meanwhile is not seen. Dictation's paste into such an app reads the field before borrowing the clipboard, lets the run loop turn, asks which app is frontmost and reads the field again right before ⌘V: an app switch during that last read is not seen. The opposite also happens: when an app never answers, reports no element for all three tries while its interface updates, or reports a new one by itself, nothing is copied even though focus did not move. A selection the field exposes through Accessibility is read without ⌘C, under the same rule: only while the field reads as a regular one, at capture and again before replacing.

## G28. Another local server may not be local

Secreteo can prove where a Polish request goes, not where the model runs. LM Studio with LM Link, or a proxy such as LiteLLM, answers at a loopback address and can run the model on another machine or in a cloud. Neither `/v1/models` nor LM Studio's documented `/api/v1/models` says so. A model whose own list marks it remote is refused; for the rest, the only guard is the one-time acceptance ([D24](DECISIONS.md#d24-polish-sends-text-only-to-a-loopback-address-and-keeps-no-journal)). Ollama is checked model by model. A server under a path prefix that does not answer `/api/tags` as Ollama is also refused when `/api/tags` at a parent path or at the root times out, or answers with an empty body, a web page, a redirect, or a status other than `200`, `404`, `405` and `501`, because that hides whether Ollama is behind it. Settings then says that the local server is not responding, as for any list it cannot read.

## G29. Spoken lists outside a plain multi-line field

A spoken list goes without its line breaks into the terminal apps listed in `DictationProfilePreset.terminalBundleIdentifiers`; one that Polish, translation or a spoken correction changed goes there on one line. A terminal that is not on that list gets the list with line breaks. So does a terminal inside an editor, such as the one in VS Code, because it reports the editor as its app, unless that app has a Code / Terminal profile when the dictation starts. Paste Last does not read that profile. Copy keeps the line breaks, because Secreteo does not know where copied words go. Rewrite Selection starts no list in a listed terminal, but a recipe may still write one.

A single-line field may join the items, and with text already on the caret's line the first bullet starts on that line.

## G30. Symlinked dictation store paths

When the store folder, `Dictations.sqlite` or an SQLite file beside it (`-wal`, `-shm`, `-journal`) is a symlink, the app and `secreteo-mcp` both refuse the history, and `--doctor` reports `symbolicLink`. Someone who moved the store elsewhere with a symlink has no history until the real folder or file is back in its place. The refusal covers a `--db` path too. A symlink higher in the path is still followed.

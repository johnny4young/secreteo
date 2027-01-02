# Release runbook

The manual gates of [RELEASING](RELEASING.md#manual-gates-on-the-release-mac), as steps on the release Mac. Each step says what you should see and which [PARITY](PARITY.md) row or [GAPS](GAPS.md) entry its result updates. Write results in a docs PR. Optional for now ([D29](DECISIONS.md#d29-manual-gates-do-not-block-a-release-yet)).

Before any step that runs the app, add a line to the physical test reservations, and remove it after. Use synthetic text and the disposable build where a step says so; never the real Portavoz library.

## 0. Build

```sh
make install
```

You should see `/Applications/Secreteo Dev.app`. Steps that say **release build** use the DMG from the GitHub release instead.

## 1. Models

| Step | Expect | Updates |
|---|---|---|
| Fill a scratch store and run `make test-model-gated` as in [RELEASING](RELEASING.md#model-gate) | A `PASS` line for every lane | Release contract: memory |
| Open Settings > Speech Models | Parakeet v3 and the voice detector listed with their sizes | Model download and storage |

## 2. Spikes

| Step | Expect | Updates |
|---|---|---|
| [Spike 1: two apps at once](spikes/two-apps-at-once.md) | Every threshold there passes | G1, One owner per Mac |
| [Spike 2: a clean account](spikes/clean-account.md), **release build** | All seven steps pass | G13, Permissions on a clean account |

## 3. Triggers

Dictation on, Secreteo the owner: if the menu offers Use Secreteo for Dictation, choose it first, because no app owns dictation until a user takes it. Target: TextEdit, a new document.

| Step | Expect | Updates |
|---|---|---|
| Press the dictation shortcut from Settings (⌃⌥⌘D unless changed), say "the meeting moves to Monday", press it again | The sentence lands in TextEdit once, capitalized | Global shortcut |
| Set Fn as push to talk; hold it, speak, release | The words land once when you release | Push to talk, Fn and modifiers |
| Set a mouse button; hold it, speak, release | Same as Fn | Push to talk, mouse |
| Select a word in TextEdit, press the Rewrite shortcut from Settings | The selection is rewritten in place | Selection Rewrite |
| Turn on Correct the Last Dictation by Voice; dictate "change Monday to Friday" | The last dictation changes in place | Spoken correction in delivery |

## 4. Delivery

| Step | Expect | Updates |
|---|---|---|
| Dictate into Notes, Slack or another Electron app, and Safari's address bar | Text lands once in each, nothing extra on the clipboard | Readback and verified delivery, G9 |
| Copy an image, dictate, then paste with ⌘V | The image comes back after 1.5 s, or right after the paste is verified | Clipboard restored, G9 |
| Dictate into Ghostty, iTerm2, WezTerm, Kitty, Alacritty, Warp, Terminal.app, and Herdr (plain shell and active TUI) | Record each terminal's focused AX element, role/subrole, route (`pinned` vs `session`), and whether words land cleanly without false target-changed refusals or 750 ms stalls | G9 |
| Dictate a multiline prompt (internal newline + spoken "new line" at the end) in each terminal (bracketed-paste shell vs non-bracketed receiver such as `ssh`/`docker exec`/REPL) | Trailing newline is stripped and never submits in bracketed-paste shells; document non-bracketed receiver behavior as a known limit | G9 |
| Run rapid consecutive dictations under heavy terminal output and with the [timing log](specs/dictation-timing-log.md) on | Panel/indicator anchors cleanly (or falls back to pointer rather than a screen corner), clipboard never pastes stale contents, and record per-terminal safe restore delay plus p50/p95 delivery latency | G9 |
| Dictate with the caret mid-sentence after a lowercase word | No capital and one space | Capitals and spacing from the caret |
| Dictate into a password field | Nothing is pasted; the words wait in the panel | Retry with no double paste |
| Start a dictation, switch apps before it pastes, then press Reinsert in the panel | The words land once, in the app you reinserted in | Retry with no double paste, Text recovery |
| Start a dictation and press Esc while it prepares, then again during Stop | No text lands and the next dictation starts clean | Cancel during prepare and during Stop |
| Revoke Microphone in System Settings while Secreteo runs, then dictate | Secreteo says what is missing; granting it again works without a relaunch | Permissions revoked |
| Revoke Accessibility in System Settings while Secreteo runs, then dictate | Secreteo says what is missing; granting it again works without a relaunch | Permissions revoked |
| Dictate into TextEdit with the panel, then with the compact indicator | Each appears next to the caret, not at a screen corner | Panel, compact indicator and waveform |
| Unplug a USB microphone mid-dictation | The words so far stay in the panel to copy | Microphone capture, G10 |
| With the [timing log](specs/dictation-timing-log.md) on, switch to a Bluetooth headset mid-dictation, five times | Dictation continues, and `audio.restartRetries` stays well under 8 | Microphone capture |
| Open the menu from another app and choose Dictate | Focus returns to that app and the words land there | G11 |
| Add a website rule for `github.com` (Code) and dictate in Safari or Chrome on `github.com` vs another tab | The `github.com` tab uses Code mode; the other tab falls back to the browser's app profile | G19 |
| Turn on Use Words From Active Window and dictate a visible identifier from a code editor or terminal window | Clean or Polish spells the identifier without saving screen text | G19 |
| Turn on Use Text Near Cursor for Spelling in Polish mode and dictate a proper noun or identifier sitting right before the caret in Slack, Mail, Safari, or an editor | Polish spells the term from `<context_terms>` without saving it or affecting Literal/Clean sessions | G19 |
| Switch to Apple Speech, turn on Prioritize Vocabulary Over Punctuation, prepare the regional model and dictate a Personal Vocabulary term | The asset downloads cleanly and recognition prefers the vocabulary term | G19 |
| Enable Let Agents and Shortcuts Read History and call `list_dictations` / `search_dictations` through `secreteo-mcp` | Returns saved dictations as JSON text and `structuredContent`, and omits expired rows | G19 |

## 5. Ownership

With the disposable Portavoz build of Spike 1:

| Step | Expect | Updates |
|---|---|---|
| Turn on dictation in both apps | Only one owns the shortcut; the other says who does | One owner per Mac |
| Take ownership in the other app | The handoff completes within 2 s and the first app stops answering | One owner per Mac |
| Quit the owner with Activity Monitor's Force Quit | The other app can take ownership after its recovery | One owner per Mac |
| With Portavoz 1.3 and its dictation on, turn on dictation in Secreteo | Secreteo refuses and names Portavoz; nothing is armed | One owner per Mac |
| With Secreteo armed, turn on Portavoz 1.3's dictation, then press Fn | Write down whether both apps answer: the protocol only promises best effort here | One owner per Mac |

## 6. Updates and install, **release build**

| Step | Expect | Updates |
|---|---|---|
| `brew install --cask johnny4young/tap/secreteo` on an account without it | Installs, opens, no Gatekeeper warning | Clean Homebrew install |
| From the previous version, Check for Updates | Sparkle installs the new version and relaunches | A real Sparkle update |
| Accept an update while a dictation is still pasting | The relaunch waits for the paste | G7 |

## 7. VoiceOver

Turn on VoiceOver and go through Settings, the menu, onboarding and Dictation History. Every control reads a name and a state, and none is skipped. Updates: release contract.

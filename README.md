# Secreteo

Global, local, private dictation from your Mac's menu bar.

Hold a key, speak, and the text lands in whatever app you are using. Speech recognition runs on your Mac.

[![Secreteo's Brasa capsule streaming mixed English and Spanish dictation ("Deploy el fix de Kubernetes hoy") under the caret in Notes](site/media/hero-demo.webp)](https://secreteo.app)

*Live bilingual ES↔EN streaming under your caret, with provisional words in italics settling as you speak — [see the live demo at secreteo.app](https://secreteo.app).*

## Install

```sh
brew install --cask johnny4young/tap/secreteo
```

Or download the disk image from [the latest release](https://github.com/johnny4young/secreteo/releases/latest). Updates arrive through the app.

| 1-click **Always write** learning | Compact indicator under the caret |
|---|---|
| ![Result pill offering Always write “Kubernetes” above Teach Replacement](site/media/always-write-demo.webp) | ![Compact lacquer indicator with elapsed time under the caret in Notes](site/media/compact-indicator-demo.webp) |
| Fix a misheard word once after pasting and click **Always write** to save it alongside phonetic matches (`cubernetis` → `Kubernetes`). | Shrink the capsule to moving parentheses (with optional elapsed time) while keeping full cards for actions and recovery. |

## What it does

- **Triggers:** hold-to-talk with `Fn`, a right modifier key, a mouse button, or a held shortcut (from 0.25 s for quick replies), or dictate hands-free with `⌃⌥⌘D` or an optional double tap of the modifier key.
- **Live bilingual streaming under your caret:** streams words in real time on your Mac — via Parakeet, Parakeet Ultra, or Apple Speech — in Spanish, English, and code-switched Spanglish (`Automatic` filters to Latin-script English and Spanish so short replies do not drift into Cyrillic), anchored under your cursor across Spaces and full-screen apps, and releases idle weights automatically when memory is tight.
- **Per-app language & instant translation:** Application Profiles set language (`English`, `Spanish`, or `Automatic`), on-paste translation (`ES → EN` or `EN → ES` without an external LLM step), and Chat, Email, or Code / Terminal presets that keep `camelCase`, `snake_case`, and CLI flags intact.
- **Learns from your fixes in 1 click:** with opt-in post-paste learning, fix a misheard word after pasting and an **Always write** pill offers to remember it (or use **Teach Replacement** from History), enriching Personal Vocabulary alongside bilingual phonetic matching (`cubernetis` → `Kubernetes`) and JSON dictionary backup.
- **Clean mode without an LLM:** removes filler words, formats spoken punctuation, self-corrections (`scratch that`, `borra eso`), and bilingual spoken URLs/paths (`https://github.com/secreteo`), and expands multiline voice snippets.
- **Verified delivery & recovery:** verifies via Accessibility readback that text entered readable fields (and blocks stray pastes when focus shifts or a field is secure, restoring your clipboard ~50 ms after paste), opening a keyboard-driven recovery card with **Reinsert** and **Paste Without Restoring** whenever delivery is refused.
- **Local Polish & Selection Rewrite:** optional refinement (opt-in `⌃⌥⌘R` on any selection) via Apple Intelligence or a local Ollama server (`http://localhost:11434`), guided by your Personal Vocabulary and learned accent patterns.
- **Private History & integrations:** optional local database with lexical + on-device semantic search, Apple Shortcuts, and a read-only MCP helper (`secreteo-mcp`).

## Requirements

- macOS 15 (Sequoia) or later (Apple Speech, Apple Intelligence Polish/Rewrite, and on-device Translation require macOS 26 or later)
- Apple silicon. Measured only on an M4 Max with 36 GB of memory; smaller Macs are unmeasured.

## What leaves your Mac

Nothing by default. Audio and text stay on the device.

| Network use | When |
|---|---|
| Speech model download from Hugging Face | Once per model, after you agree |
| Apple Speech or Translation language pack from Apple | Once per language, when you prepare it in Settings and macOS lacks it |
| Update check through Sparkle | On schedule or when you ask |
| Polish through Ollama | When you use it or open its settings, to local models on the Ollama server on this Mac (`http://localhost:11434`) |

## Permissions

Two permissions only — Secreteo never asks for Screen & System Audio Recording or installs virtual audio drivers.

| Permission | Why |
|---|---|
| Microphone | To hear you while you dictate |
| Accessibility | To detect the trigger key, place and verify text in the focused field, learn opt-in corrections, and read opt-in words from the active window and, for website rules, the site a browser tab shows |

## Read-only MCP

Enable **Settings › History › Let Agents and Shortcuts Read History**, then register the bundled read-only stdio helper with Claude Code or any MCP client:

```sh
claude mcp add secreteo -- /Applications/Secreteo.app/Contents/Helpers/secreteo-mcp
```

`search_dictations` searches your local history by words first and then by on-device meaning (when Apple's language model is available):

```json
{
  "allowed": true,
  "total": 2,
  "offset": 0,
  "byMeaning": 1,
  "items": [
    {
      "id": "8E3C7C80-4F82-4A9B-8F1F-2B9A5C71D4E2",
      "createdAt": "2026-12-27T10:07:00Z",
      "applicationName": "Slack",
      "delivery": "inserted",
      "mode": "clean",
      "preview": "Deploy el fix de Kubernetes hoy.",
      "truncated": false,
      "matchedByMeaning": false
    },
    {
      "id": "3A91F2C4-7B10-4D6E-9C44-1F8E0B2D6A19",
      "createdAt": "2026-12-26T18:42:00Z",
      "applicationName": "Notes",
      "delivery": "inserted",
      "mode": "clean",
      "preview": "Roll out the cluster patch before Friday.",
      "truncated": false,
      "matchedByMeaning": true
    }
  ]
}
```

## Coming from Portavoz

Secreteo takes over the dictation that started in [Portavoz](https://github.com/johnny4young/portavoz), which stays focused on meetings. History does not transfer, and macOS asks for both permissions again because this is a new app. Shortcuts and MCP clients have to be set up again by hand.

Update Portavoz to 1.4 or later, or turn its dictation off: an older Portavoz with dictation on keeps Secreteo from dictating, so the two never answer the same key.

## Build from source

See [CONTRIBUTING.md](CONTRIBUTING.md).

## Support

Secreteo is free and MIT-licensed. If it saves you time, you can support notarized macOS builds and ongoing maintenance via [GitHub Sponsors](https://github.com/sponsors/johnny4young).

## License

[MIT](LICENSE). Third-party components are listed in [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).

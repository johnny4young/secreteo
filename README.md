# Secreteo

Global, local, private dictation from your Mac's menu bar.

Hold a key, speak, and the text lands in whatever app you are using. Speech recognition runs on your Mac.

## Install

```sh
brew install --cask johnny4young/tap/secreteo
```

Or download the disk image from [the latest release](https://github.com/johnny4young/secreteo/releases/latest). Updates arrive through the app.

## What it does

- **Triggers:** hold-to-talk with `Fn`, a right modifier key, a mouse button, or a held shortcut (from 0.25 s for quick replies), or dictate hands-free with `⌃⌥⌘D` or an optional double tap of the modifier key.
- **Live bilingual streaming under your caret:** streams words in real time on your Mac — via Parakeet, Parakeet Ultra, or Apple Speech — in Spanish, English, and code-switched Spanglish (`Automatic` filters to Latin-script English and Spanish so short replies do not drift into Cyrillic), anchored under your cursor across Spaces and full-screen apps, and releases idle weights automatically when memory is tight.
- **Per-app language & instant translation:** Application Profiles set language (`English`, `Spanish`, or `Automatic`), on-paste translation (`ES → EN` or `EN → ES` without an external LLM step), and Chat, Email, or Code / Terminal presets that keep `camelCase`, `snake_case`, and CLI flags intact.
- **Learns from your fixes in 1 click:** with opt-in post-paste learning, fix a misheard word after pasting and an **Always write** pill offers to remember it (or use **Teach Replacement** from History), enriching Personal Vocabulary alongside bilingual phonetic matching (`cubernetis` → `Kubernetes`) and JSON dictionary backup.
- **Clean mode without an LLM:** removes filler words, formats spoken punctuation, self-corrections (`scratch that`, `borra eso`), and bilingual spoken URLs/paths (`https://github.com/secreteo`), and expands multiline voice snippets.
- **Verified delivery & recovery:** verifies via Accessibility readback that text entered readable fields (and blocks stray pastes when focus shifts or a field is secure, restoring your clipboard ~50 ms after paste), opening a keyboard-driven recovery card with **Reinsert** and **Paste Without Restoring** whenever delivery is refused.
- **Local Polish & Selection Rewrite:** optional refinement (opt-in `⌃⌥⌘R` on any selection) via Apple Intelligence or a local Ollama server (`http://localhost:11434`), guided by your Personal Vocabulary and learned accent patterns.
- **Private History & integrations:** optional local database with lexical + on-device semantic search, Apple Shortcuts, and a read-only MCP helper (`secreteo-mcp`).

## Why Secreteo

Compared with cloud dictation suites and newer local-first utilities, Secreteo combines:

- **Zero-cloud local speech & Polish:** runs Parakeet, Parakeet Ultra, or Apple Speech strictly on-device with no accounts, no cloud fallback, and optional refinement only through Apple Intelligence or a loopback Ollama model on this Mac.
- **Native bilingual ES ↔ EN code-switching:** Automatic mode filters to Latin-script English and Spanish so short replies never drift into Cyrillic, with per-app and per-website rules read via Accessibility (no Automation permission).
- **Verified delivery instead of blind paste:** Accessibility readback checks that text landed in the intended field, restores your clipboard ~50 ms after verified paste, and opens a recovery card whenever focus shifts or a field is secure.
- **Read-only agent access (`secreteo-mcp`):** local stdio MCP server with lexical + on-device semantic search gated by an explicit opt-in toggle.
- **Measured key-release-to-paste latency:** 498.6 ms median / 551.9 ms p95 (`stopRequested → deliveryReturned`, including a ~284 ms trailing-speech tail; 112.9 ms median final Parakeet Ultra pass) across 15 warm real-voice bilingual utterances on an Apple M4 Max (36 GB, macOS 27.2.1, Clean mode without Polish; see [docs/DICTATION-QUALITY.md](docs/DICTATION-QUALITY.md#13-key-release-to-cursor-latency-baseline-2026-12-26)). Smaller Macs are unmeasured.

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

## Coming from Portavoz

Secreteo takes over the dictation that started in [Portavoz](https://github.com/johnny4young/portavoz), which stays focused on meetings. History does not transfer, and macOS asks for both permissions again because this is a new app. Shortcuts and MCP clients have to be set up again by hand.

Update Portavoz to 1.4 or later, or turn its dictation off: an older Portavoz with dictation on keeps Secreteo from dictating, so the two never answer the same key.

## Build from source

See [CONTRIBUTING.md](CONTRIBUTING.md).

## Support

Secreteo is free and MIT-licensed. If it saves you time, you can support notarized macOS builds and ongoing maintenance via [GitHub Sponsors](https://github.com/sponsors/johnny4young).

## License

[MIT](LICENSE). Third-party components are listed in [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).

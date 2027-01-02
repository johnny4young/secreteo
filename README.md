# Secreteo

[![CI](https://github.com/johnny4young/secreteo/actions/workflows/ci.yml/badge.svg)](https://github.com/johnny4young/secreteo/actions/workflows/ci.yml)
[![Latest release](https://img.shields.io/github/v/release/johnny4young/secreteo)](https://github.com/johnny4young/secreteo/releases/latest)
[![Platform](https://img.shields.io/badge/platform-macOS%2015%2B%20%C2%B7%20Apple%20Silicon-black)](https://github.com/johnny4young/secreteo#requirements)
[![Discussions](https://img.shields.io/github/discussions/johnny4young/secreteo)](https://github.com/johnny4young/secreteo/discussions)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

Global, local, private dictation from your Mac's menu bar.

Hold a key, speak, and the text lands in whatever app you are using. Speech recognition runs on your Mac.

<a href="https://secreteo.app"><img src="site/media/hero-demo.webp" alt="Secreteo's capsule streaming the mixed English and Spanish sentence Deploy el fix de Kubernetes hoy over a note" width="651" height="440"></a>

*Live bilingual ES↔EN streaming under your caret, with provisional words in italics settling as you speak — [see the live demo at secreteo.app](https://secreteo.app).*

## Install

```sh
brew install --cask johnny4young/tap/secreteo
```

Or download the disk image from [the latest release](https://github.com/johnny4young/secreteo/releases/latest). Updates arrive through the app.

| 1-click **Always write** learning | Compact indicator under the caret |
|---|---|
| <img src="site/media/always-write-demo.webp" alt="Result pill saying cubernetis was changed to Kubernetes, with an Always write button, above the Teach Replacement sheet" width="624" height="340"> | <img src="site/media/compact-indicator-demo.webp" alt="Small indicator under the caret in Notes, above the Show Elapsed Time and Show a Backdrop options" width="624" height="358"> |
| With opt-in post-paste learning, fix a misheard word and click **Always write** to save it as a text replacement (`cubernetis` → `Kubernetes`). | Shrink the capsule to moving parentheses (with optional elapsed time and backdrop) while keeping full cards for actions and recovery. |

## What it does

- **Triggers:** hold-to-talk with `Fn`, a right modifier key, a mouse button, or a held shortcut (from 0.25 s for quick replies), or dictate hands-free with `⌃⌥⌘D` or an optional double tap of the modifier key.
- **Live bilingual streaming under your caret:** streams words in real time on your Mac — via Parakeet, Parakeet Ultra, or Apple Speech — in Spanish, English, and code-switched Spanglish (`Automatic` filters to Latin-script English and Spanish so short replies do not drift into Cyrillic), anchored under your cursor across Spaces and full-screen apps, and releases idle weights automatically when memory is tight.
- **Per-app language & instant translation:** Application Profiles set language (`English`, `Spanish`, or `Automatic`), on-paste translation (`ES → EN` or `EN → ES` without an external LLM step), and Chat, Email, or Code / Terminal presets that keep `camelCase`, `snake_case`, and CLI flags intact; Code / Terminal also writes spoken file mentions (`@Sources/ParakeetEngine.swift`).
- **Learns from your fixes in 1 click:** with opt-in post-paste learning, fix a misheard word after pasting and an **Always write** pill offers to remember it (or use **Teach Replacement** from History), enriching Personal Vocabulary alongside bilingual phonetic matching (`cubernetis` → `Kubernetes`) and JSON dictionary backup.
- **Clean mode without an LLM:** removes filler words, formats spoken punctuation, self-corrections (`scratch that`, `borra eso`), bilingual spoken URLs/paths (`https://github.com/secreteo`), and amounts (`$20.50`, `35%`; left in words while **Correct the Last Dictation by Voice** is on), turns spoken lists (`first, … second, …`) into bullets, keeps a command as words after `literal`, and expands multiline voice snippets.
- **Verified delivery & recovery:** verifies via Accessibility readback that text entered readable fields (and blocks stray pastes when focus shifts or a field is secure, restoring your clipboard ~50 ms after paste), opening a keyboard-driven recovery card with **Reinsert** and **Paste Without Restoring** whenever delivery is refused.
- **Local Polish & Selection Rewrite:** optional refinement (opt-in `⌃⌥⌘R` on any selection) via Apple Intelligence or a local server on this Mac (Ollama, LM Studio, `llama-server`, `mlx_lm.server`), guided by your Personal Vocabulary and learned accent patterns.
- **Private History & integrations:** optional local database with lexical + on-device semantic search, Apple Shortcuts, and a read-only MCP helper (`secreteo-mcp`).

## Why Secreteo

Compared with cloud dictation suites and newer local-first utilities, Secreteo combines:

- **Zero-cloud speech, zero audio on disk, opt-in local Polish:** runs Parakeet, Parakeet Ultra, or Apple Speech strictly on-device with audio kept in memory (never written to disk for live streaming or the 45 s final pass, so crashes leave no orphaned recordings), no accounts, no telemetry, no cloud fallback or cloud text retention, and optional refinement only through Apple Intelligence or a server on this Mac. Ollama models are checked to be local; any other server decides where its model runs, so Secreteo asks before the first use.
- **Native bilingual ES ↔ EN code-switching:** Automatic mode filters to Latin-script English and Spanish so short replies never drift into Cyrillic, with per-app rules (a Code / Terminal preset covers terminal apps) and per-website rules read via Accessibility (no Automation permission).
- **Verified delivery:** Accessibility readback checks that text landed in readable fields, restores your clipboard ~50 ms after verified paste, and opens a recovery card whenever focus shifts or a field is secure.
- **Non-blocking triggers:** global triggers run on a dedicated background `CGEventTap` thread (`EventTapThread`) and reset active holds if macOS disables the tap, so main-thread stalls never delay typing or leave stuck modifiers.
- **Read-only agent access (`secreteo-mcp`):** local stdio MCP server with lexical + on-device semantic search gated by an explicit opt-in toggle.
- **Measured key-release-to-paste latency:** 498.6 ms median / 551.9 ms p95 (`stopRequested → deliveryReturned`, including a ~284 ms trailing-speech tail) across 15 warm real-voice bilingual utterances on an Apple M4 Max (36 GB, macOS 27.2.1, Clean mode without Polish; see [docs/DICTATION-QUALITY.md](docs/DICTATION-QUALITY.md#13-key-release-to-cursor-latency-baseline-2026-12-26)). Smaller Macs are unmeasured.

## Local speech benchmark

Measured **2026-12-29** in our local lab on an Apple M4 Max (36 GB, macOS 27.2.1) across four human suites (`FLEURS es_419`, `FLEURS en_us`, Latin American accents CO/AR/CL, and Spanish-accented English `L2-ARCTIC`) plus synthetic technical Spanglish. Strict WER (%, lower is better) and process `phys_footprint`; smaller Macs are unmeasured.

| Model | `es_419` | `en_us` | `es_latam` | `en_l2_es` | Spanglish | 4-suite human avg | RTFx (`es_419`) | Peak RAM |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| **Parakeet Ultra** *(shipped, default >8 GB)* | 2.32% | 5.07% | 4.34% | 2.66% | 30.78% | **3.60%** | 166.5× | 73 MiB |
| **Parakeet v3** *(shipped, default ≤8 GB)* | 3.66% | 5.35% | 4.49% | 2.75% | 31.57% | **4.06%** | 166.9× | 72 MiB |
| **Cohere Transcribe 2.0 Full** *(lab)* | 1.67% | 3.22% | 4.27% | 2.83% | 18.82% | **3.00%** | 8.5× | 107 MiB |
| **Cohere Transcribe 2.0 Nano** *(lab)* | 2.47% | 4.33% | 4.34% | 3.54% | 22.94% | **3.67%** | 45.8× | 93 MiB |
| **Whisper Large-v3-Turbo** *(lab)* | 2.52% | 4.87% | 3.84% | 4.25% | 16.47% | **3.87%** | 36.0× | 2,099 MiB |
| **TinyASR (`en-es-it-pt`, INT4)** *(lab)* | 4.82% | 10.35% | 7.16% | 8.15% | 44.90% | **7.62%** | 38.5× | 260 MiB |

*Why TinyASR is not included yet:* despite its 31 MiB download and Apache-2.0 license, it runs on CPU with higher in-process memory peaks (260 MiB batch, 484 MiB live streaming) and more than twice the human WER of Parakeet Ultra, while locking each session to one language without ES↔EN code-switching.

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
| Polish through a local server | When you use it or open its settings, to the loopback address of the server you choose (Ollama by default, at `http://localhost:11434`). A server other than Ollama may send the text on, so Secreteo asks before the first use |
| Ollama model download, by Ollama itself | When you press **Install** next to a model in Settings › Polish |

## Permissions

Two permissions only — Secreteo never asks for Screen & System Audio Recording or installs virtual audio drivers.

| Permission | Why |
|---|---|
| Microphone | To hear you while you dictate |
| Accessibility | To detect the trigger key, place and verify text in the focused field, learn opt-in corrections, and read opt-in words from the active window and, for website rules, the site a browser tab shows |

## Connect to AI agents (MCP)

Secreteo ships a read-only stdio MCP helper (`secreteo-mcp`) inside the app bundle. It opens no network port and returns dictations only while **Let Agents and Shortcuts Read History** is on in **Settings → History**. That switch appears once **Save Dictation History** is on.

```sh
claude mcp add secreteo -- /Applications/Secreteo.app/Contents/Helpers/secreteo-mcp
```

To verify your database path, permissions, schema, sharing policy, and embedding readiness — or to print client config without editing files — run:

```sh
/Applications/Secreteo.app/Contents/Helpers/secreteo-mcp --doctor [--db <path>]
/Applications/Secreteo.app/Contents/Helpers/secreteo-mcp --print-config <claude-code|cursor|json> [--db <path>]
```

It exposes three read-only tools — `list_dictations`, `search_dictations` (lexical + on-device semantic search), and `get_dictation` — and works with any MCP client that supports stdio servers.

## Troubleshooting

- **Pressing `Fn` opens the Emoji Picker or macOS Dictation:** set *System Settings → Keyboard → Press 🌐 key to* to **Do Nothing**.
- **`Right Command` or `Right Option` also starts Claude Desktop Quick Write:** both are among its default keys on macOS. Keep Secreteo on `Fn` in **Settings → Dictation → Triggers**, or change Quick Write's keys in Claude Desktop under **Settings → Desktop app → Quick write**.
- **Menu bar icon hidden by notch or menu bar overflow:** launch Secreteo again from Applications or Spotlight to open Settings directly.
- **Text was not inserted:** Secreteo does not paste into password fields or after focus moves. Its recovery card always offers **Copy**, and adds **Reinsert** or **Paste Without Restoring** only when they can work.

## Coming from Portavoz

Secreteo takes over the dictation that started in [Portavoz](https://github.com/johnny4young/portavoz), which stays focused on meetings. History does not transfer, and macOS asks for both permissions again because this is a new app. Shortcuts and MCP clients have to be set up again by hand.

Update Portavoz to 1.4 or later, or turn its dictation off: an older Portavoz with dictation on keeps Secreteo from dictating, so the two never answer the same key.

## Build from source

See [CONTRIBUTING.md](CONTRIBUTING.md).

## Community

Have a setup question or want to share Polish recipes, dictionaries, or MCP workflows? Join [GitHub Discussions](https://github.com/johnny4young/secreteo/discussions) ([Q&A](https://github.com/johnny4young/secreteo/discussions/categories/q-a) · [Show and tell](https://github.com/johnny4young/secreteo/discussions/categories/show-and-tell)).

## Support

Secreteo is free and MIT-licensed. If it saves you time, you can support notarized macOS builds and ongoing maintenance via [GitHub Sponsors](https://github.com/sponsors/johnny4young).

## License

[MIT](LICENSE). Third-party components are listed in [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).

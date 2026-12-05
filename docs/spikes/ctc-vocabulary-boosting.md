# Spike: CTC vocabulary rescoring (`parakeet-ctc-110m`) over Parakeet Ultra

Evaluates whether FluidAudio's auxiliary CTC keyword spotter and constrained rescorer (`CtcKeywordSpotter` + `VocabularyRescorer`, backed by `FluidInference/parakeet-ctc-110m-coreml`) should be added alongside Parakeet Ultra to boost active-window technical vocabulary during dictation.

## Question

Does rescoring Parakeet Ultra batch transcripts with `parakeet-ctc-110m` improve bilingual technical dictation enough to justify a ~225 MB extra Core ML bundle, an extra CPU + ANE inference pass on every utterance, and an additional resident model under the [D26](../DECISIONS.md#d26-total-memory-has-a-budget-written-before-it-was-measured) 450 MiB footprint budget?

## Acceptance gate, written before measuring

Integrate `parakeet-ctc-110m` into `LocalModelStore` only if all three hold:

1. **Net Spanglish gain:** clear word-error-rate reduction on code-switched Spanish + English technical dictation (`spanglish_dev_synth`, 40 clips, 510 words, 37 technical terms in the active vocabulary).
2. **Zero monolingual regression:** word error rate on `FLEURS es_419` (150 clips, 3,883 words) and `FLEURS en_us` (150 clips, 3,139 words) does not regress when the same 37 technical terms are active.
3. **Budget and store compliance:** resting footprint stays within `D26` (`<= 450 MiB`), and all model assets load strictly from `LocalModelStore` ([D9](../DECISIONS.md#d9-shared-model-folder)) without forking FluidAudio ([D13](../DECISIONS.md#d13-fluidaudio-from-upstream-with-no-traits)).

## Method

Release benchmark on an M4 Max comparing standalone `AsrManager` (`Parakeet Ultra`, INT8 encoder) against `AsrManager` + `CtcKeywordSpotter` + `VocabularyRescorer` (`parakeet-ctc-110m`) under two threshold profiles:

- **Default (`cbw = 4.5`):** FluidAudio's size-aware recall defaults (`ContextBiasingConstants.rescorerConfig(forVocabSize: 37)`).
- **Conservative (`cbw = 0.0, minSimilarity = 0.7`):** FluidAudio's dictation-safe override (`#967`), where a candidate term must win on acoustic score without a positive context-bias bonus.

Active 37-term technical vocabulary across all three suites: `rebase`, `branch`, `pull request`, `endpoint`, `OAuth`, `timeout`, `staging`, `throughput`, `standup`, `hotfix`, `webhook`, `Stripe`, `benchmark`, `Core ML`, `latency`, `footprint`, `feedback`, `pipeline`, `Kubernetes`, `Redis`, `Postgres`, `Jira`, `CloudWatch`, `Safari`, `Slack`, `websocket`, `rollback`, `TestFlight`, `Swift`, `Neural Engine`, `Figma`, `JSON`, `localhost`, `Ollama`, `Apple Intelligence`, `Vulkan`, `GitHub Actions`.

## Result

| Suite | Metric | Parakeet Ultra | + CTC (`conservative`) | + CTC (`default`) |
|---|---|---:|---:|---:|
| **`FLEURS es_419`** (150 clips) | Strict WER | **2.32%** | 2.40% (+0.08 pp) | 3.61% (+1.29 pp) |
| | RTFx / p95 | **166.5x** / 120 ms | 118.8x / 208 ms | 32.6x / 1,127 ms |
| **`FLEURS en_us`** (150 clips) | Strict WER | **5.07%** | 5.10% (+0.03 pp) | 5.32% (+0.25 pp) |
| | RTFx / p95 | **159.4x** / 73 ms | 125.1x / 125 ms | 58.0x / 325 ms |
| **`spanglish_dev_synth`** (40 clips) | Strict WER | 30.78% | **29.41%** (-1.37 pp) | 30.39% (-0.39 pp) |
| | RTFx / p95 | **94.6x** / 48 ms | 41.6x / 141 ms | 11.1x / 804 ms |
| **Human 2-suite average** | Strict WER | **3.69%** | 3.75% (+0.06 pp) | 4.46% (+0.77 pp) |

### Observed failure modes

- **Cross-lingual phonetic false positives in Spanish:** `parakeet-ctc-110m` is an English-only CTC model. On Spanish audio, Spanish syllables score close to active English vocabulary tokens, replacing `por el aire` -> `pipeline`, `la agencia` -> `latency`, `mantuvo con el` -> `mantuvo Core ML`, `entre ellas, la` -> `entre Ollama`, and `La Meca` -> `Latency` under default bias, and still regressing `es_419` (`2.32%` -> `2.40%`) under `cbw = 0.0, minSimilarity = 0.7`.
- **English homophone replacements without dictionary protection:** even at `cbw = 0.0, minSimilarity = 0.7`, the CTC spotter replaced valid English words such as `strike a wall` -> `Stripe a wall` (`default` also replaced `Throughout` -> `Throughput`, `standards` -> `standup`, `Johnson` -> `JSON`, and `hostages` -> `Postgres`).
- **CPU MelSpectrogram bottleneck:** upstream forces `CtcModels.melSpectrogramConfiguration().computeUnits = .cpuOnly` (`#1074`) because Neural Engine placement produced all-blank CTC frames on Apple Silicon, cutting Spanglish throughput from `94.6x` to `41.6x` (`conservative`) and `11.1x` (`default`).
- **Hardcoded cache root in upstream wrapper:** `VocabularyBoostingSession.init` resolves `CtcTokenizer` and `VocabularyRescorer` against `CtcModels.defaultCacheDirectory` (`~/Library/Application Support/FluidAudio/Models/`) rather than accepting an explicit `LocalModelStore` directory, requiring either lower-level `VocabularyRescorer` wiring or an upstream change to stay compliant with [D9](../DECISIONS.md#d9-shared-model-folder).

## Verdict

Do not integrate `parakeet-ctc-110m`. It fails Criterion 2 on both `es_419` and `en_us`, yields only a 1.37 percentage-point gain (7 of 510 words) on synthetic Spanglish at 3x higher p95 latency and ~225 MB of extra download weight, and introduces unguarded English replacements over valid words.

Ship **0 MB ephemeral Screen Vocabulary** instead: extract up to 24 structured technical and proper terms from the active window's Accessibility hierarchy into session-only RAM and feed them to `DictationVocabularyNormalizer` (which enforces bilingual `DictationLexicon` protection via `NLEmbedding` so fuzzy and plural matches never overwrite known English or Spanish dictionary words) and `Polish`.

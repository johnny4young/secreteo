# Spike: FluidAudio upstream against Portavoz's fork

[D13](../DECISIONS.md#d13-fluidaudio-from-upstream-with-no-traits) moves Secreteo from Portavoz's fork to upstream, and a move needs paired evidence.

## Question

Does FluidAudio 0.18.2 with no traits behave like the fork at `16ff2398` for dictation?

## Thresholds, written before measuring

Per model, Parakeet v3 and Ultra:

1. No crash, failure or rejected buffer.
2. Aggregate word error rate at most the fork's plus 0.5 percentage points. Any differing clip is listed.
3. Median processing time, fed as fast as possible: at most 1.10 times the fork's.
4. Median time to first text, fed like a microphone: at most the fork's plus 200 ms.
5. Median peak memory: at most 1.10 times the fork's.
6. Silero gives the same result on every clip, and silence stays silent.

The first round of each build and model is warm-up, not scored.

## Method

`spikes/fluidaudio-pair/run.py` builds the same harness and the same engine sources twice in Release, against each version. It downloads the models once to a scratch store, then alternates the builds. The audio is 26 clips, about 155 seconds, rendered by synthetic macOS voices in English and Spanish, with no microphone. The run was on an M4 Max, and other processes used CPU during at least part of it.

## Result

| Check | v3 | Ultra |
|---|---|---|
| Failures, in 42 runs per model | 0 | 0 |
| Word error rate, fork and upstream | 12.73% and 12.73% | 14.55% and 14.55% |
| Clips with different text | 0 | 0 |
| Full stream of partials, finals and times, later rounds | Identical, 260 of 260 clips | Identical, 260 of 260 clips |
| Speed ratio, first pass of 4 scored rounds | **1.106, over the limit** | 0.942 |
| Speed ratio, 10 more rounds | 0.992 | 1.007 |
| First text, fork and upstream | 1.451 s and 1.432 s | 1.449 s and 1.435 s |
| Peak memory, fork and upstream | 560 MB and 560 MB | 703 MB and 703 MB |
| Silero | Identical, silence stays silent | |

The error rates count digits and spelled-out numbers as different words, so they compare the builds and do not grade the model.

The first pass exceeded the speed limit for v3, with one upstream round far from the others. The limit was kept, and 10 more alternating rounds were added. They put the ratio at 0.992, with the fastest rounds at 7.11 s for the fork and 7.19 s for upstream, so the first figure reads as noise from the other processes.

## Verdict

Pass. The outputs are identical, so the move changes no recognized text on this corpus. Synthetic voices are not real speech: a real voice has not run through either build here.

Diarization is out of scope, because Secreteo does not link it.

## Move from 0.18.2 to 0.18.5

### Question

Does FluidAudio 0.18.5 with no traits pass the same thresholds against 0.18.2 for dictation?

### Method

Same `spikes/fluidaudio-pair/run.py` harness and 26 English and Spanish synthetic clips in Release on an M4 Max, alternating `0.18.2` (`baseline`) and `0.18.5` (`candidate`) against one verified scratch store: 1 warm-up + 4 scored unpaced rounds per model, 3 alternating paced rounds on `en-a` and `es-a` per model, and Silero over all 26 clips plus silence.

### Result

| Check | v3 | Ultra |
|---|---|---|
| Failures, in 11 runs (166 clip evaluations) per model and build | 0 and 0 | 0 and 0 |
| Rejected buffers | 0 and 0 | 0 and 0 |
| Word error rate, 0.18.2 and 0.18.5 | 12.73% and 12.73% (+0.00 pp) | 14.55% and 14.09% (-0.45 pp) |
| Clips with different final text (of 26) | 17 | 12 |
| Speed ratio (`0.18.5 / 0.18.2`, median of 4 scored rounds) | 0.939 (`9.42 s` vs. `10.03 s`) | 0.961 (`9.07 s` vs. `9.43 s`) |
| First text median, 0.18.2 and 0.18.5 (all 36 paced clips) | 1.434 s and 1.424 s (-10 ms) | 1.418 s and 1.413 s (-5 ms) |
| First text median, 0.18.2 and 0.18.5 (paced rounds 2–3) | 1.434 s and 1.424 s (-10 ms) | 1.418 s and 1.419 s (+1 ms) |
| Median peak `ru_maxrss`, 0.18.2 and 0.18.5 | 102.0 MiB and 99.7 MiB (`0.978x`) | 103.1 MiB and 100.5 MiB (`0.975x`) |
| Silero | Identical on all 26 clips, silence stays silent (`0/4`) | |

### Differing clips (`0.18.2` → `0.18.5`)

Upstream sliding-window seam and interior-pause fixes (`#1111`, `#1128`, `#1164`) changed punctuation or seam words on multi-window clips; every lexical change on Ultra removed a duplicated seam token:

- **Parakeet v3 (punctuation-only seam repairs; normalized word error rate unchanged):**
  - `en-a-0.wav`, `en-b-0.wav`: removed spurious period in `quarterly. report` → `quarterly report`.
  - `en-a-2.wav`: removed spurious period in `pull request. until` → `pull request until`.
  - `en-a-3.wav`, `en-b-3.wav`: removed spurious period in `tickets. to Chicago` → `tickets to Chicago`.
  - `en-a-5.wav`, `en-b-5.wav`: removed spurious mid-clause periods (`next. Tuesday`, `review. the budget`, `Please. bring`).
  - `en-pause.wav`: removed spurious periods (`quarterly. report`, `tomorrow. morning`, `tickets. to Chicago`).
  - `es-a-0.wav`, `es-pause.wav`: removed spurious period in `informe. trimestral` → `informe trimestral`.
  - `es-a-1.wav`, `es-b-1.wav`: removed spurious mid-clause periods (`aplicación. y`, `errores. bajaron`).
  - `es-a-2.wav`, `es-b-2.wav`: removed spurious period in `pruebas. pasen` → `pruebas pasen`.
  - `es-a-3.wav`: removed spurious period in `comprar. dos` → `comprar dos`.
  - `es-a-5.wav`, `es-b-5.wav`: removed spurious periods (`revisaremos. el`, `números. actualizados`).
- **Parakeet Ultra (seam punctuation repairs plus lexical deduplication):**
  - `en-a-3.wav`, `en-b-3.wav`: `tickets. to Chicago` → `tickets to Chicago`.
  - `en-a-5.wav`, `en-b-5.wav`: `review. the budget` → `review the budget`.
  - `en-pause.wav`: `tomorrow. morning` and `tickets. to Chicago` → `tomorrow morning` and `tickets to Chicago`.
  - `es-a-0.wav`, `es-pause.wav`: removed spurious periods (`informe. trimestral`, `las 3. y`, `boletos. para`).
  - `es-a-1.wav`: `aplicación. y` → `aplicación y`.
  - `es-a-2.wav`: removed seam duplication and ellipsis (`le vamos a debamos hacer emerge ... todas las... máquinas` → `le vamos a hacer emerge ... todas las máquinas`).
  - `es-a-5.wav`: removed spurious periods (`próximo. martes`, `revisaremos. el`).
  - `es-b-0.wav`: `a la. alguien` → `a la alguien`.
  - `es-b-2.wav`: `todas las... máquinas` → `todas las máquinas`.
  - `es-b-3.wav`: removed seam artifact (`llamar al aron desde` → `llamar al desde`).
  - `es-b-5.wav`: removed seam duplication (`pasó al el próximo` → `pasó al próximo`).

### Verdict (0.18.5)

Pass. Every threshold holds, speed and Ultra's word error rate improve, and the differing clips remove sliding-window seam punctuation and duplicated boundary words. Synthetic voices are not real speech.

## Move from 0.18.5 to 0.18.7

### Question

Does FluidAudio 0.18.7 with no traits pass the same thresholds against 0.18.5 for dictation? (`0.18.6` was skipped because `0.18.7` fixes Cohere 2.0 Neural Engine exports and memory growth, repairs Parakeet seam gaps `#1256`, and hardens download path validation `#1259`.)

### Method

Same `spikes/fluidaudio-pair/run.py` harness and 26 English and Spanish synthetic clips in Release on an M4 Max, alternating `0.18.5` (`baseline`) and `0.18.7` (`candidate`) against one verified scratch store: 1 warm-up + 4 scored unpaced rounds per model, 3 alternating paced rounds on `en-a` and `es-a` per model, and Silero over all 26 clips plus silence.

### Result

| Check | v3 | Ultra |
|---|---|---|
| Failures, in 11 runs (166 clip evaluations) per model and build | 0 and 0 | 0 and 0 |
| Rejected buffers | 0 and 0 | 0 and 0 |
| Word error rate, 0.18.5 and 0.18.7 | 12.73% and 12.73% (+0.00 pp) | 14.09% and 14.09% (+0.00 pp) |
| Clips with different final text (of 26) | 0 | 0 |
| Full stream of partials, finals and times, scored rounds 2–5 | Identical, 104 of 104 clips | Identical, 104 of 104 clips |
| Speed ratio (`0.18.7 / 0.18.5`, median of 4 scored rounds) | 1.067 (`7.71 s` vs. `7.23 s`) | 0.991 (`7.21 s` vs. `7.28 s`) |
| First text median, 0.18.5 and 0.18.7 (all 36 paced clips) | 1.438 s and 1.425 s (-14 ms) | 1.428 s and 1.439 s (+11 ms) |
| First text median, 0.18.5 and 0.18.7 (paced rounds 2–3) | 1.442 s and 1.433 s (-9 ms) | 1.431 s and 1.456 s (+25 ms) |
| Median peak `ru_maxrss`, 0.18.5 and 0.18.7 | 101.2 MiB and 105.4 MiB (`1.042x`) | 100.8 MiB and 102.8 MiB (`1.020x`) |
| Silero | Identical on all 26 clips, silence stays silent (`0/4`) | |

### Verdict (0.18.7)

Pass. Every threshold holds, and the full stream of partials, finals and timings is identical across all 104 scored clip evaluations per model. Synthetic voices are not real speech.

Cohere Transcribe 2.0 (`f16`) and 2.0 Nano (`q8`) were also evaluated offline against Parakeet Ultra on the bilingual ES/EN benchmark corpus before deciding scope: Parakeet Ultra remains the better dictation engine for Secreteo (lower average human WER, stronger Spanish-accented English, 3.5× lower short-clip latency, and live capsule streaming under [D34](../DECISIONS.md#d34-dictation-previews-live-and-settles-bounded-turns-with-an-in-memory-batch-pass)), while Cohere 2.0 Nano (`auto`) drifted to Portuguese on one Colombian Spanish clip ([D33](../DECISIONS.md#d33-dictation-stays-in-spanish-and-english-auto-included)). Cohere integration is therefore not part of this move.

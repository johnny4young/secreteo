#!/usr/bin/env python3
"""Runs the same clips through two FluidAudio builds, alternating, in a scratch store. Run from this folder."""
from __future__ import annotations

import json
import os
import shutil
import struct
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
ENGLISH = [
    "Please send the quarterly report to Ana before Friday at three thirty in the afternoon.",
    "We shipped version two point four of the app, and the crash rate dropped by twelve percent.",
    "I don't think we should merge this pull request until the tests pass on every machine.",
    "Remind me to call the dentist tomorrow morning, and then book two tickets to Chicago.",
    "Yes, that works for me.",
    "The meeting moved to next Tuesday. Nobody on the team could join today, so we will review the budget then. "
    "Please bring the updated numbers.",
]
# Escaped so the source stays ASCII English prose.
SPANISH = [
    "Por favor envía el informe trimestral a Ana antes del viernes a las tres y media de la tarde.",
    "Publicamos la versión dos punto cuatro de la aplicación y los errores bajaron un doce por ciento.",
    "No creo que debamos hacer el merge hasta que las pruebas pasen en todas las máquinas.",
    "Recuérdame llamar al dentista mañana por la mañana y luego comprar dos boletos para Bogotá.",
    "Sí, eso me funciona.",
    "La reunión pasó al próximo martes. Nadie del equipo pudo conectarse hoy, así que revisaremos el presupuesto "
    "entonces. Por favor trae los números actualizados.",
]
VOICES = {"en": ["Eddy (English (US))", "Flo (English (US))"], "es": ["Eddy (Spanish (Mexico))", "Flo (Spanish (Mexico))"]}


def say(voice: str, text: str, name: str, folder: str = "clips") -> None:
    subprocess.run(["say", "-v", voice, "-o", str(HERE / folder / name), "--file-format=WAVE",
                    "--data-format=LEF32@16000", text], check=True)


def wav_duration(path: Path) -> float:
    data = path.read_bytes()
    offset = 12
    byte_rate = 0
    while offset + 8 <= len(data):
        chunk_id, chunk_size = struct.unpack_from("<4sI", data, offset)
        offset += 8
        if chunk_id == b"fmt ":
            byte_rate = struct.unpack_from("<I", data, offset + 8)[0]
        elif chunk_id == b"data" and byte_rate:
            return chunk_size / float(byte_rate)
        offset += chunk_size + (chunk_size & 1)
    raise RuntimeError(f"could not determine WAV duration for {path}")


def clips() -> None:
    (HERE / "clips").mkdir(exist_ok=True)
    (HERE / "long-clips").mkdir(exist_ok=True)
    references = {}
    for language, texts in (("en", ENGLISH), ("es", SPANISH)):
        for index, voice in enumerate(VOICES[language]):
            for number, text in enumerate(texts):
                name = f"{language}-{'ab'[index]}-{number}.wav"
                say(voice, text, name)
                references[name] = text
            # Exceed 15 s so AsrManager takes the multi-window ChunkProcessor path.
            long_name = f"{language}-{'ab'[index]}-long.wav"
            long_text = " ".join(texts[:4])
            say(voice, long_text, long_name, folder="long-clips")
            duration = wav_duration(HERE / "long-clips" / long_name)
            if duration <= 15.0:
                raise RuntimeError(f"{long_name} is {duration:.2f}s; must exceed 15s for multi-window batch check")
        pause = f"{language}-pause.wav"
        say(VOICES[language][0], f"{texts[0]} [[slnc 1500]] {texts[3]}", pause)
        references[pause] = f"{texts[0]} {texts[3]}"
    (HERE / "refs.json").write_text(json.dumps(references, ensure_ascii=False, indent=1))


def build(name: str) -> None:
    (HERE / "Package.resolved").unlink(missing_ok=True)
    subprocess.run(["swift", "build", "-c", "release", "--product", "fluid-bench", "--scratch-path", f".build-{name}"],
                   cwd=HERE, env={**os.environ, "BENCH_FLUID": name}, check=True)


def binary(name: str) -> str:
    return str(HERE / f".build-{name}/release/fluid-bench")


VALID_PHASES = {"all", "setup", "unpaced", "paced", "paced-v3", "paced-ultra", "silero", "batch-silence", "post"}


def main(rounds: int, phase: str = "all") -> None:
    if phase not in VALID_PHASES:
        raise ValueError(f"unknown phase {phase!r}; expected one of {sorted(VALID_PHASES)}")
    store = os.environ.get("BENCH_STORE") or str(HERE / "store")
    results = HERE / "results"
    results.mkdir(exist_ok=True)
    if phase in ("all", "setup"):
        for target in ("SpeechCore", "LiveSpeech"):
            shutil.rmtree(HERE / "Sources" / target, ignore_errors=True)
            shutil.copytree(ROOT / "Sources" / target, HERE / "Sources" / target)
        clips()
        for name in ("baseline", "candidate"):
            build(name)
        subprocess.run([binary("candidate"), "install", store], check=True)
    if phase in ("all", "unpaced"):
        for round_ in range(1, rounds + 1):
            order = ["baseline", "candidate"] if round_ % 2 else ["candidate", "baseline"]
            for checkpoint in ("v3", "ultra"):
                for name in order:
                    subprocess.run([binary(name), "run", store, checkpoint, str(HERE / "clips"),
                                    str(results / f"{name}-{checkpoint}-unpaced-{round_:02d}.json"), "unpaced"],
                                   check=True, timeout=900)
    if phase in ("all", "paced", "paced-v3", "paced-ultra"):
        checkpoints = ("v3", "ultra") if phase in ("all", "paced") else (phase.split("-", 1)[1],)
        for round_ in range(1, 4):
            order = ["baseline", "candidate"] if round_ % 2 else ["candidate", "baseline"]
            for checkpoint in checkpoints:
                for name in order:
                    for prefix in ("en-a", "es-a"):
                        subprocess.run([binary(name), "run", store, checkpoint, str(HERE / "clips"),
                                        str(results / f"{name}-{checkpoint}-paced-{prefix}-{round_}.json"), "paced", prefix],
                                       check=True, timeout=900)
    if phase in ("all", "silero", "post"):
        for name in ("baseline", "candidate"):
            output = subprocess.run([binary(name), "silero", store, str(HERE / "clips")],
                                    check=True, capture_output=True, text=True).stdout
            (results / f"{name}-silero.txt").write_text(output)
    if phase in ("all", "batch-silence", "post"):
        for checkpoint in ("v3", "ultra"):
            for name in ("baseline", "candidate"):
                subprocess.run([binary(name), "batch-silence", store, checkpoint, str(HERE / "long-clips"),
                                str(results / f"{name}-{checkpoint}-batch-silence.json")],
                               check=True, timeout=900)


if __name__ == "__main__":
    main(int(sys.argv[1]) if len(sys.argv) > 1 else 15, sys.argv[2] if len(sys.argv) > 2 else "all")

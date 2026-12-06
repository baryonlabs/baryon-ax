"""Measure the speech-to-text models of the catalog on synthetic Korean speech.

What it measures, per model, with the sidecar's own decoding path (server.transcribe: the same
padding, options and repetition guard a real request gets):

    cer_clean     character error rate on the clips as synthesized (16 kHz)
    cer_phone     the same clips squeezed through the 8 kHz phone band and back (a SIP call)
    cer_noisy     the same clips with pink noise added at 10 dB SNR
    phantom_rate  share of noise-only segments (no speech at all) that came back as text;
                  the segments are loud enough to pass the gateway's quiet-segment gate
    rtf           processing seconds per second of audio (lower is faster)
    rss_mb        resident memory of a process that loaded the model and decoded once
    disk_mb       size of the model files on disk

The clips come from make_samples.sh (macOS ko_KR voices reading sentences_ko.txt); no real
recordings are used or stored. Run:

    deploy/stt/bench/make_samples.sh /tmp/stt-samples
    STT_MODEL_DIR=/path/to/models python deploy/stt/bench/bench.py /tmp/stt-samples > results.json

Each model runs in its own process so its memory can be measured on its own.
"""

from __future__ import annotations

import json
import os
import re
import resource
import subprocess
import sys
import time
import wave
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))

SNR_DB = 10.0
NOISE_SEGMENTS = 24
_PUNCT = re.compile(r"[\s.,!?~·'\"\-…。？！，]")


def read(path: Path) -> np.ndarray:
    with wave.open(str(path)) as w:
        assert w.getframerate() == 16000 and w.getsampwidth() == 2 and w.getnchannels() == 1, path
        return np.frombuffer(w.readframes(w.getnframes()), dtype="<i2").astype(np.float32) / 32768.0


def edit_distance(a: str, b: str) -> int:
    row = list(range(len(b) + 1))
    for i, ca in enumerate(a, 1):
        prev, row[0] = row[0], i
        for j, cb in enumerate(b, 1):
            prev, row[j] = row[j], min(row[j] + 1, row[j - 1] + 1, prev + (ca != cb))
    return row[-1]


def clean(text: str) -> str:
    return _PUNCT.sub("", text)


def phone_band(samples: np.ndarray) -> np.ndarray:
    """16 kHz -> 8 kHz -> 16 kHz with the gateway's own resampler (deploy/phone/gateway/audio.py)."""
    def resample(x: np.ndarray, source: int, target: int) -> np.ndarray:
        if source > target:
            width = max(1, round(source / target))
            x = np.convolve(x, np.ones(width, dtype=np.float32) / width, mode="same")
        count = max(1, int(round(len(x) * target / source)))
        return np.interp(np.linspace(0, len(x) - 1, count), np.arange(len(x)), x).astype(np.float32)
    return resample(resample(samples, 16000, 8000), 8000, 16000)


def pink(n: int, rng: np.random.Generator) -> np.ndarray:
    spectrum = np.fft.rfft(rng.standard_normal(n))
    spectrum /= np.sqrt(np.maximum(np.arange(len(spectrum)), 1))
    x = np.fft.irfft(spectrum, n).astype(np.float32)
    return x / (np.sqrt(np.mean(x ** 2)) + 1e-9)


def with_noise(samples: np.ndarray, rng: np.random.Generator) -> np.ndarray:
    noise = pink(len(samples), rng)
    power = np.sqrt(np.mean(samples ** 2))
    return (samples + noise * power / (10 ** (SNR_DB / 20))).astype(np.float32)


def noise_segments(clips: list[np.ndarray], rng: np.random.Generator) -> list[np.ndarray]:
    """Speech-free segments of 1-3 s: pink noise, brown rumble, mains hum, and time-reversed
    speech at low level (babble with no words). Each is scaled to RMS 0.012 with peaks over 0.1,
    which is louder than the gateway's quiet gate (RMS 0.004, peak 0.1)."""
    out = []
    for i in range(NOISE_SEGMENTS):
        n = int(16000 * rng.uniform(1.0, 3.0))
        kind = i % 4
        if kind == 0:
            x = pink(n, rng)
        elif kind == 1:
            x = np.cumsum(rng.standard_normal(n)).astype(np.float32)
            x -= np.convolve(x, np.ones(400) / 400, mode="same").astype(np.float32)
        elif kind == 2:
            t = np.arange(n) / 16000
            x = sum(np.sin(2 * np.pi * 60 * k * t) / k for k in range(1, 6)).astype(np.float32)
            x += 0.3 * pink(n, rng)
        else:
            source = clips[int(rng.integers(len(clips)))][::-1]
            x = np.resize(source, n).astype(np.float32) + 0.2 * pink(n, rng) * float(np.sqrt(np.mean(source ** 2)))
        x = x / (np.sqrt(np.mean(x ** 2)) + 1e-9) * 0.012
        if np.max(np.abs(x)) < 0.11:
            x[int(rng.integers(n))] = 0.11
        out.append(x.astype(np.float32))
    return out


def measure(model_id: str, samples_dir: Path) -> dict:
    import server  # the sidecar's own recognizer and decoding path
    from catalog import CATALOG

    spec = CATALOG[model_id]
    base_rss = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
    paths = sorted(samples_dir.glob("*.wav"))
    clips = [read(p) for p in paths]
    refs = [clean(p.with_suffix(".txt").read_text(encoding="utf-8").strip()) for p in paths]
    rng = np.random.default_rng(7)
    conditions = {"clean": clips, "phone": [phone_band(c) for c in clips], "noisy": [with_noise(c, rng) for c in clips]}
    noise = noise_segments(clips, np.random.default_rng(11))

    server.load(spec, "ko")
    server.transcribe(spec, clips[0], 16000, "ko")  # warm up (first decode allocates)
    result: dict = {"model": model_id, "clips": len(clips)}
    seconds = processing = 0.0
    examples = []
    for name, audio in conditions.items():
        errors = total = 0
        for ref, x in zip(refs, audio):
            started = time.perf_counter()
            text = server.transcribe(spec, x, 16000, "ko")["text"]
            processing += time.perf_counter() - started
            seconds += len(x) / 16000
            errors += edit_distance(clean(text), ref)
            total += len(ref)
            if name == "clean" and len(examples) < 3 and clean(text) != ref:
                examples.append({"ref": ref, "hyp": text})
        result[f"cer_{name}"] = round(errors / total, 4)
    phantoms = []
    for x in noise:
        text = server.transcribe(spec, x, 16000, "ko")["text"]
        if len(clean(text)) >= 2:
            phantoms.append(text)
    rss = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
    scale = 1 if sys.platform == "darwin" else 1024  # bytes on macOS, KiB on Linux
    result.update(
        phantom_rate=round(len(phantoms) / len(noise), 3), phantom_examples=phantoms[:4],
        rtf=round(processing / seconds, 4), sec_per_10s=round(processing / seconds * 10, 2),
        rss_mb=int(rss * scale / 2**20), model_rss_mb=int((rss - base_rss) * scale / 2**20),
        disk_mb=int(sum((server.model_path(spec) / f).stat().st_size for f in spec.files.values()) / 2**20),
        threads=server.THREADS, errors_clean=examples,
    )
    return result


def main() -> None:
    if len(sys.argv) >= 3 and sys.argv[1] == "--one":
        print(json.dumps(measure(sys.argv[2], Path(sys.argv[3])), ensure_ascii=False))
        return
    samples_dir = Path(sys.argv[1])
    from catalog import CATALOG
    import server

    models = sys.argv[2:] or [s.id for s in CATALOG.values() if s.task == "stt" and "ko" in s.languages and server.installed(s)]
    results = []
    for model_id in models:
        out = subprocess.run([sys.executable, __file__, "--one", model_id, str(samples_dir)],
                             capture_output=True, text=True, check=True, env=os.environ)
        results.append(json.loads(out.stdout.strip().splitlines()[-1]))
        print(f"measured {model_id}", file=sys.stderr)
    print(json.dumps({"machine": os.uname().machine, "system": os.uname().sysname, "results": results},
                     ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()

"""Speech model catalog (speech-to-text and text-to-speech) for the Baryon AX voice sidecar.

Every model runs locally with sherpa-onnx (Apache-2.0): audio never leaves the
server. Models are downloaded on demand from the sherpa-onnx model release and
unpacked under STT_MODEL_DIR.

Measured quality, size and speed (MEASURED below, from bench/bench.py on synthetic Korean
speech; the voice app's "전사 방식" picker shows them):

  sensevoice-ko  recommended: 0.25 s per 10 s of speech, 5.8% character errors, and it rarely
                 turns noise into words; inserts spaces inside words
  whisper-turbo  most accurate (5.1%) with the best spacing and English terms (HWP, 문서), but
                 about 20x slower, and it turns almost any noise that reaches it into a fluent
                 sentence ("다음 영상에서 만나요."); needs a repetition guard on very short clips
  whisper-tiny   small multilingual fallback, poor Korean

The 2025-09-09 SenseVoice export decoded Korean as Cantonese with sherpa-onnx
2.0.2, so the catalog pins the 2024-07-17 export.

Text-to-speech (live voice conversation):

  supertonic-3   Supertone Supertonic 3, 31 languages incl. Korean, 10 voices,
                 ~0.4-0.8 s per sentence on CPU (8 steps). Whisper turbo read
                 its Korean output back verbatim.
"""

from __future__ import annotations

from dataclasses import dataclass, field

RELEASES = "https://github.com/k2-fsa/sherpa-onnx/releases/download"


@dataclass(frozen=True)
class ModelSpec:
    id: str
    name: str
    kind: str                       # sense_voice | whisper | nemo_transducer | supertonic
    archive: str                    # file name in the sherpa-onnx model release
    directory: str                  # directory inside the archive
    files: dict[str, str]           # role -> file name inside the directory
    size_mb: int                    # download size
    languages: tuple[str, ...]
    license: str
    badges: tuple[str, ...] = ()    # "recommended", "fast", "english"
    notes: str = ""
    options: dict[str, str] = field(default_factory=dict)
    task: str = "stt"               # stt | tts
    release: str = "asr-models"     # sherpa-onnx release tag holding the archive

    @property
    def url(self) -> str:
        return f"{RELEASES}/{self.release}/{self.archive}"


CATALOG: dict[str, ModelSpec] = {spec.id: spec for spec in [
    ModelSpec(
        id="whisper-turbo",
        name="Whisper Large v3 Turbo",
        kind="whisper",
        archive="sherpa-onnx-whisper-turbo.tar.bz2",
        directory="sherpa-onnx-whisper-turbo",
        files={"encoder": "turbo-encoder.int8.onnx", "decoder": "turbo-decoder.int8.onnx", "tokens": "turbo-tokens.txt"},
        size_mb=537,
        languages=("ko", "en", "ja", "zh", "multi"),
        license="MIT (OpenAI Whisper)",
        notes="Most accurate Korean (spacing, English terms). About 1 s per short utterance on CPU; "
              "invents sentences from noise.",
        options={"max_tokens_per_second": "10"},
    ),
    ModelSpec(
        id="sensevoice-ko",
        name="SenseVoice Small (ko·en·ja·zh·yue)",
        kind="sense_voice",
        archive="sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17.tar.bz2",
        directory="sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17",
        files={"model": "model.int8.onnx", "tokens": "tokens.txt"},
        size_mb=155,
        languages=("ko", "en", "ja", "zh", "yue"),
        license="FunASR Model License (check terms before commercial redistribution)",
        badges=("recommended", "fast"),
        notes="Tens of milliseconds per utterance on CPU. May insert spaces inside Korean words.",
    ),
    ModelSpec(
        id="whisper-tiny",
        name="Whisper Tiny",
        kind="whisper",
        archive="sherpa-onnx-whisper-tiny.tar.bz2",
        directory="sherpa-onnx-whisper-tiny",
        files={"encoder": "tiny-encoder.int8.onnx", "decoder": "tiny-decoder.int8.onnx", "tokens": "tiny-tokens.txt"},
        size_mb=110,
        languages=("ko", "en", "ja", "zh", "multi"),
        license="MIT (OpenAI Whisper)",
        notes="Smallest multilingual model; lower Korean accuracy.",
        options={"max_tokens_per_second": "10"},
    ),
    ModelSpec(
        id="parakeet-tdt-v3",
        name="Parakeet TDT 0.6B v3",
        kind="nemo_transducer",
        archive="sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8.tar.bz2",
        directory="sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8",
        files={"encoder": "encoder.int8.onnx", "decoder": "decoder.int8.onnx", "joiner": "joiner.int8.onnx", "tokens": "tokens.txt"},
        size_mb=464,
        languages=("en", "de", "fr", "es", "it", "pt", "nl", "pl", "multi-eu"),
        license="CC-BY-4.0 (NVIDIA)",
        badges=("english",),
        notes="25 European languages, no Korean. Use for English/European teams.",
    ),
    ModelSpec(
        id="supertonic-3",
        name="Supertonic 3 (음성 합성)",
        kind="supertonic",
        task="tts",
        release="tts-models",
        archive="sherpa-onnx-supertonic-3-tts-int8-2026-05-11.tar.bz2",
        directory="sherpa-onnx-supertonic-3-tts-int8-2026-05-11",
        files={"duration_predictor": "duration_predictor.int8.onnx", "text_encoder": "text_encoder.int8.onnx",
               "vector_estimator": "vector_estimator.int8.onnx", "vocoder": "vocoder.int8.onnx",
               "tts_json": "tts.json", "unicode_indexer": "unicode_indexer.bin", "voice_style": "voice.bin"},
        size_mb=145,
        languages=("ko", "en", "ja", "de", "es", "fr", "multi"),
        license="OpenRAIL-M (Supertone; use restrictions apply)",
        badges=("recommended",),
        notes="Speaks the answers in live conversation. 10 voices, about 0.5 s per sentence on CPU.",
        options={"num_steps": "8"},
    ),
]}

DEFAULT_MODEL = "sensevoice-ko"
DEFAULT_TTS_MODEL = "supertonic-3"


# --- measured quality, size and speed -----------------------------------------------------------
#
# deploy/stt/bench/bench.py on 36 synthetic Korean clips (12 sentences x the macOS ko_KR voices
# Yuna, Jian and Sora, made by bench/make_samples.sh; no real recordings), decoded through
# server.transcribe with 2 threads on an Apple M4 Pro, sherpa-onnx 2.0.3, int8 models, 2026-12-06.
#   cer_*    character error rate, spaces and punctuation ignored: clean 16 kHz, through the 8 kHz
#            phone band, and with pink noise at 10 dB SNR
#   phantom  share of 24 speech-free segments (noise, hum, reversed speech, loud enough to pass the
#            gateway's quiet gate) that came back as text
#   rtf      processing seconds per second of audio; memory_mb is the resident memory of a process
#            that loaded the model and decoded; disk_mb is the model files on disk
# Re-run the bench after changing a model or the decoding path and update these numbers.
MEASURE_BASIS = ("합성 한국어 36문장(macOS 음성 3종) · Apple M4 Pro CPU 2스레드 · "
                 "소음 착각은 말소리 없는 소음 24구간 중 글자가 나온 비율")
MEASURED: dict[str, dict] = {
    "whisper-turbo": {"cer_clean": 0.0511, "cer_phone": 0.0688, "cer_noisy": 0.0811, "phantom": 0.958,
                      "rtf": 0.5205, "memory_mb": 1790, "disk_mb": 988,
                      "summary": "글자는 가장 정확하지만 느리고, 소음을 그럴듯한 문장으로 지어내요"},
    "sensevoice-ko": {"cer_clean": 0.0582, "cer_phone": 0.0882, "cer_noisy": 0.1076, "phantom": 0.125,
                      "rtf": 0.0247, "memory_mb": 889, "disk_mb": 228,
                      "summary": "거의 같은 정확도에 20배 빠르고, 소음을 말로 착각하는 일이 적어요 (띄어쓰기가 어색할 수 있어요)"},
    "whisper-tiny": {"cer_clean": 0.2522, "cer_phone": 0.3457, "cer_noisy": 0.545, "phantom": 1.0,
                     "rtf": 0.0566, "memory_mb": 428, "disk_mb": 98,
                     "summary": "가볍지만 한국어를 자주 틀려요"},
}


def quality_label(cer: float) -> str:
    return "높음" if cer <= 0.07 else "보통" if cer <= 0.15 else "낮음"


def speed_label(rtf: float) -> str:
    return "빠름" if rtf < 0.1 else "보통" if rtf < 0.3 else "느림"


def measured(spec: ModelSpec) -> dict:
    """Quality, size and speed for the picker. Models without Korean measurements say so instead
    of showing a guess."""
    m = MEASURED.get(spec.id)
    if not m:
        label = "측정 안 함" if "ko" in spec.languages else "한국어 미지원"
        return {"quality": {"label": label, "basis": ""}, "speed": {}, "phantom": {}}
    return {
        "quality": {"label": quality_label(m["cer_clean"]), "cer_clean": m["cer_clean"], "cer_phone": m["cer_phone"],
                    "cer_noisy": m["cer_noisy"], "summary": m["summary"], "basis": MEASURE_BASIS},
        "speed": {"label": speed_label(m["rtf"]), "rtf": m["rtf"], "sec_per_10s": round(m["rtf"] * 10, 2),
                  "basis": MEASURE_BASIS},
        "phantom": {"rate": m["phantom"], "basis": MEASURE_BASIS},
        "memory_mb": m["memory_mb"], "disk_mb": m["disk_mb"],
    }

#!/usr/bin/env python3
"""Warm persistent Apple Silicon MLX neural TTS worker for Zeus.

Reads newline-delimited JSON commands from stdin and writes JSONL events
to stdout without ever printing library logs to stdout.
"""

from __future__ import annotations

import os
import sys

# Redirect library prints/warnings away from stdout before any heavy imports.
REAL_STDOUT = sys.stdout
sys.stdout = sys.stderr

os.environ.setdefault("HF_HOME", os.path.expanduser("~/.cache/huggingface"))
os.environ.setdefault("TOKENIZERS_PARALLELISM", "false")

import gc
import inspect
import json
import logging
import tempfile
import time
import warnings
from pathlib import Path
from typing import Any, Optional, Tuple

import mlx.core as mx
import numpy as np
import soundfile as sf

warnings.filterwarnings("ignore")
for noisy_logger in ("transformers", "huggingface_hub", "httpx", "phonemizer", "spacy"):
    logging.getLogger(noisy_logger).setLevel(logging.ERROR)

from mlx_audio.tts.utils import load_model
from mlx_audio.utils import load_audio

DEFAULT_VOICES_DIR = Path(
    os.environ.get(
        "ZEUS_VOICES_DIR",
        os.path.expanduser("~/Library/Application Support/Zeus/voices"),
    )
)
HUB_DIR = Path(os.environ.get("HF_HOME", os.path.expanduser("~/.cache/huggingface"))) / "hub"

_loaded_model_id: Optional[str] = None
_loaded_model: Any = None
_ref_audio_cache: dict[Tuple[str, int], mx.array] = {}


def emit(payload: dict[str, Any]) -> None:
    REAL_STDOUT.write(json.dumps(payload, ensure_ascii=False) + "\n")
    REAL_STDOUT.flush()


def resolve_local_snapshot(model_id: str) -> Optional[Path]:
    candidate = Path(model_id)
    if candidate.is_dir() and (candidate / "config.json").is_file():
        return candidate

    repo_dir = HUB_DIR / f"models--{model_id.replace('/', '--')}" / "snapshots"
    if not repo_dir.is_dir():
        return None
    snapshots = [
        p
        for p in sorted(repo_dir.iterdir(), key=lambda x: x.stat().st_mtime, reverse=True)
        if p.is_dir() and (p / "config.json").is_file()
    ]
    return snapshots[0] if snapshots else None


def is_model_cached(model_id: str) -> bool:
    return resolve_local_snapshot(model_id) is not None


def unload_current_model() -> None:
    global _loaded_model_id, _loaded_model
    if _loaded_model is not None:
        _loaded_model = None
        _loaded_model_id = None
        gc.collect()
        if hasattr(mx, "clear_cache"):
            try:
                mx.clear_cache()
            except Exception:
                pass


def ensure_model(model_id: str, snapshot_path: Optional[str] = None) -> Any:
    global _loaded_model_id, _loaded_model
    if _loaded_model is not None and _loaded_model_id == model_id:
        return _loaded_model

    unload_current_model()
    target: Any = None
    if snapshot_path:
        explicit = Path(snapshot_path).expanduser()
        if explicit.is_dir() and (explicit / "config.json").is_file():
            target = explicit
    if target is None:
        target = resolve_local_snapshot(model_id) or model_id
    t0 = time.perf_counter()
    model = load_model(target)
    elapsed_ms = int((time.perf_counter() - t0) * 1000)
    print(f"[zeus-tts] Loaded {model_id} from {target} in {elapsed_ms} ms", file=sys.stderr, flush=True)
    _loaded_model_id = model_id
    _loaded_model = model
    return model


def resolve_reference_prompt(
    voice: str,
    ref_audio_path: str,
    ref_text: str,
    sample_rate: int,
) -> Tuple[Optional[mx.array], Optional[str]]:
    chosen_audio: Optional[Path] = None
    chosen_text = ref_text.strip()

    expanded_ref = Path(ref_audio_path).expanduser() if ref_audio_path else None
    if expanded_ref is not None and expanded_ref.is_file():
        chosen_audio = expanded_ref
    else:
        candidates = []
        if voice:
            candidates.append(DEFAULT_VOICES_DIR / f"ref_{voice}.wav")
        if voice.startswith(("am_", "bm_", "em_", "jm_", "pm_", "zm_")):
            candidates.append(DEFAULT_VOICES_DIR / "ref_am_michael.wav")
        candidates.append(DEFAULT_VOICES_DIR / "ref_af_heart.wav")
        candidates.append(DEFAULT_VOICES_DIR / "ref_af_sky.wav")
        for cand in candidates:
            if cand.is_file():
                chosen_audio = cand
                break

    if chosen_audio is None:
        return None, None

    if not chosen_text:
        txt_sidecar = chosen_audio.with_suffix(".txt")
        if txt_sidecar.is_file():
            chosen_text = txt_sidecar.read_text(encoding="utf-8").strip()

    cache_key = (str(chosen_audio), int(sample_rate))
    cached = _ref_audio_cache.get(cache_key)
    if cached is None:
        cached = load_audio(str(chosen_audio), sample_rate=int(sample_rate))
        _ref_audio_cache[cache_key] = cached

    return cached, (chosen_text if chosen_text else None)


def to_pcm_float_array(audio_obj: Any) -> np.ndarray:
    if audio_obj is None:
        return np.zeros((0,), dtype=np.float32)
    arr = np.asarray(audio_obj, dtype=np.float32).reshape(-1)
    if arr.size == 0:
        return arr
    peak = float(np.max(np.abs(arr)))
    if peak > 0.99:
        arr = arr * (0.98 / peak)
    return np.clip(arr, -1.0, 1.0)


def filter_kwargs(fn: Any, candidate_kwargs: dict[str, Any]) -> dict[str, Any]:
    sig = inspect.signature(fn)
    has_var_kw = any(p.kind == inspect.Parameter.VAR_KEYWORD for p in sig.parameters.values())
    if has_var_kw:
        return {k: v for k, v in candidate_kwargs.items() if v is not None}
    allowed = set(sig.parameters.keys())
    return {k: v for k, v in candidate_kwargs.items() if k in allowed and v is not None}


def handle_synthesize(req: dict[str, Any]) -> None:
    req_id = str(req.get("id") or "req")
    model_id = str(req.get("model") or "mlx-community/Kokoro-82M-bf16")
    text = str(req.get("text") or "").strip()
    voice = str(req.get("voice") or "af_heart").strip()
    speed = float(req.get("speed") or 1.05)
    ref_audio_path = str(req.get("ref_audio") or "").strip()
    ref_text = str(req.get("ref_text") or "").strip()
    snapshot_path = str(req.get("snapshot_path") or "").strip() or None
    use_stream = bool(req.get("stream", True))
    out_dir = Path(str(req.get("out_dir") or tempfile.gettempdir()))
    out_dir.mkdir(parents=True, exist_ok=True)

    if not text:
        emit({"id": req_id, "event": "error", "error": "Empty text"})
        return

    t0 = time.perf_counter()
    try:
        model = ensure_model(model_id, snapshot_path=snapshot_path)
        model_sr = int(getattr(model, "sample_rate", 24000) or 24000)
        lower_id = model_id.lower()

        if "kokoro" in lower_id:
            valid_langs = {"a", "b", "e", "f", "h", "i", "j", "p", "z"}
            lang_code = voice[0].lower() if (voice and voice[0].lower() in valid_langs) else "a"
            kwargs = filter_kwargs(
                model.generate,
                {
                    "text": text,
                    "voice": voice or "af_heart",
                    "speed": speed,
                    "lang_code": lang_code,
                    "verbose": False,
                },
            )
            gen = model.generate(**kwargs)
        elif "fish" in lower_id:
            ref_mx, resolved_ref_text = resolve_reference_prompt(
                voice=voice,
                ref_audio_path=ref_audio_path,
                ref_text=ref_text,
                sample_rate=model_sr,
            )
            kwargs = filter_kwargs(
                model.generate,
                {
                    "text": text,
                    "ref_audio": ref_mx,
                    "ref_text": resolved_ref_text,
                    "speed": speed,
                    "temperature": 0.7,
                    "top_p": 0.7,
                    "top_k": 30,
                    "max_tokens": 1024,
                    "chunk_length": 220,
                    "stream": use_stream,
                    "streaming_interval": float(req.get("streaming_interval") or 0.8),
                    "verbose": False,
                },
            )
            gen = model.generate(**kwargs)
        else:
            ref_mx, _ = resolve_reference_prompt(
                voice=voice,
                ref_audio_path=ref_audio_path,
                ref_text=ref_text,
                sample_rate=model_sr,
            )
            kwargs = filter_kwargs(
                model.generate,
                {
                    "text": text,
                    "ref_audio": ref_mx,
                    "voice": voice or None,
                    "speed": speed,
                    "stream": use_stream,
                    "streaming_interval": float(req.get("streaming_interval") or 1.0),
                    "verbose": False,
                },
            )
            gen = model.generate(**kwargs)

        chunk_index = 0
        for result in gen:
            audio_np = to_pcm_float_array(getattr(result, "audio", None))
            if audio_np.size == 0:
                continue
            chunk_sr = int(getattr(result, "sample_rate", model_sr) or model_sr)
            wav_path = out_dir / f"zeus-tts-{req_id}-{chunk_index:03d}.wav"
            sf.write(str(wav_path), audio_np, chunk_sr, subtype="PCM_16")
            elapsed_ms = int((time.perf_counter() - t0) * 1000)
            emit(
                {
                    "id": req_id,
                    "event": "chunk",
                    "index": chunk_index,
                    "wav": str(wav_path),
                    "ms": elapsed_ms,
                    "sample_rate": chunk_sr,
                    "samples": int(audio_np.size),
                }
            )
            chunk_index += 1

        total_ms = int((time.perf_counter() - t0) * 1000)
        emit({"id": req_id, "event": "done", "total_ms": total_ms, "chunks": chunk_index})
    except Exception as exc:
        emit({"id": req_id, "event": "error", "error": str(exc)})


def main() -> int:
    emit(
        {
            "event": "ready",
            "hf_home": os.environ.get("HF_HOME", ""),
            "voices_dir": str(DEFAULT_VOICES_DIR),
            "cached_models": [
                m
                for m in (
                    "mlx-community/Kokoro-82M-bf16",
                    "mlx-community/fish-audio-s2-pro-8bit",
                    "mlx-community/chatterbox-8bit",
                )
                if is_model_cached(m)
            ],
        }
    )

    for raw_line in sys.stdin:
        line = raw_line.strip()
        if not line:
            continue
        try:
            req = json.loads(line)
        except json.JSONDecodeError as exc:
            emit({"event": "error", "error": f"Invalid JSON: {exc}"})
            continue

        cmd = str(req.get("cmd") or "").lower()
        if cmd == "quit":
            unload_current_model()
            emit({"id": req.get("id"), "event": "bye"})
            return 0
        if cmd == "ping":
            emit(
                {
                    "id": req.get("id"),
                    "event": "pong",
                    "ok": True,
                    "loaded_model": _loaded_model_id,
                    "voices_dir": str(DEFAULT_VOICES_DIR),
                }
            )
        elif cmd == "warmup":
            req_id = req.get("id")
            model_id = str(req.get("model") or "mlx-community/Kokoro-82M-bf16")
            snapshot_path = str(req.get("snapshot_path") or "").strip() or None
            t0 = time.perf_counter()
            try:
                ensure_model(model_id, snapshot_path=snapshot_path)
                emit(
                    {
                        "id": req_id,
                        "event": "warmed",
                        "ok": True,
                        "model": model_id,
                        "ms": int((time.perf_counter() - t0) * 1000),
                    }
                )
            except Exception as exc:
                emit({"id": req_id, "event": "error", "error": str(exc)})
        elif cmd == "synthesize":
            handle_synthesize(req)
        else:
            emit({"id": req.get("id"), "event": "error", "error": f"Unknown cmd: {cmd}"})

    unload_current_model()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

#!/usr/bin/env python3
"""Warm NVIDIA Parakeet-TDT-0.6B-v2 (8-bit MLX) STT worker for Zeus.

Binary stdin protocol: uint32 little-endian id, uint32 sample_count, then float32 LE 16 kHz mono samples.
JSON stdout protocol: {"ready": true} on startup, {"id": N, "text": "..."} per request.
Runs strictly offline (HF_HUB_OFFLINE=1), writes no audio to disk, exits cleanly when stdin closes.
"""

import json
import os
import struct
import sys

os.environ["HF_HUB_OFFLINE"] = "1"
out = sys.stdout
sys.stdout = sys.stderr


def send(**row):
    out.write(json.dumps(row) + "\n")
    out.flush()


def main():
    if len(sys.argv) < 2:
        send(error="missing model snapshot path")
        return 2
    model_path = sys.argv[1]
    import mlx.core as mx
    import mlx.nn as nn
    import numpy as np
    from parakeet_mlx import from_pretrained
    from parakeet_mlx.audio import get_logmel

    mx.set_cache_limit(64 * 1024 * 1024)
    model = from_pretrained(model_path)
    nn.quantize(
        model,
        group_size=64,
        bits=8,
        class_predicate=lambda _, m: isinstance(m, nn.Linear) and m.weight.shape[-1] % 64 == 0,
    )
    mx.eval(model.parameters())
    mx.clear_cache()

    def hear(samples):
        logmel = get_logmel(mx.array(samples), model.preprocessor_config)
        return model.generate(logmel)[0].text.strip()

    for seconds in (1, 2, 3):
        hear(np.zeros(seconds * 16_000, np.float32))
    send(ready=True)

    pipe = sys.stdin.buffer
    while True:
        head = pipe.read(8)
        if len(head) < 8:
            break
        req_id, count = struct.unpack("<II", head)
        if count > 16_000 * 60:
            send(id=req_id, error="audio_too_long")
            break
        raw = pipe.read(count * 4)
        if len(raw) < count * 4:
            break
        try:
            samples = np.frombuffer(raw, "<f4")
            text = hear(samples)
            send(id=req_id, text=text)
        except Exception as exc:  # noqa: BLE001
            send(id=req_id, error=str(exc))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

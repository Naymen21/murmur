"""Murmur's bridge to OpenAI Whisper (https://github.com/openai/whisper).

Keeps one Whisper model loaded and answers requests over stdin/stdout, one JSON object per line.

  request:  {"audio": "/path/to/clip.f32", "language": "en", "prompt": "Priya, Kubernetes"}
            (audio = raw little-endian float32 samples, 16 kHz mono)
  response: {"text": "..."}  or  {"error": "..."}

On start it prints {"ready": true, "model": "small", "device": "mps"} once the model is loaded.

It runs on the CPU by default. `--device mps` uses the Mac's GPU instead: about 0.2 s faster per
sentence, but in testing it dropped punctuation or misspelled names on 2 of 6 clips, so it's off.
The GPU is warmed up before "ready", because its first run compiles shaders and takes seconds.
"""
import os

os.environ.setdefault("PYTORCH_ENABLE_MPS_FALLBACK", "1")

import argparse
import json
import sys
import warnings

warnings.filterwarnings("ignore")


def reply(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--model", default="small")
    parser.add_argument("--device", default="cpu", choices=["auto", "mps", "cpu"])
    args = parser.parse_args()

    try:
        import numpy as np
        import whisper
    except Exception as exc:  # noqa: BLE001
        reply({"fatal": f"Whisper isn't installed: {exc}"})
        return

    try:
        model = whisper.load_model(args.model, device="cpu")  # downloads on first use
    except Exception as exc:  # noqa: BLE001
        reply({"fatal": f"Couldn't load Whisper model '{args.model}': {exc}"})
        return

    device = "cpu"
    cpu_model = model
    if args.device in ("auto", "mps"):
        try:
            import torch

            if torch.backends.mps.is_available():
                # Whisper keeps a sparse tensor that Metal can't hold; make it dense first.
                model.alignment_heads = model.alignment_heads.to_dense()
                gpu_model = model.to("mps")
                gpu_model.transcribe(np.zeros(16000, dtype=np.float32), fp16=False, language="en", temperature=0.0)
                model, device = gpu_model, "mps"
                cpu_model = None
        except Exception:  # noqa: BLE001
            model = whisper.load_model(args.model, device="cpu")
            device = "cpu"

    reply({"ready": True, "model": args.model, "device": device})

    def run(m, audio, req):
        return m.transcribe(
            audio,
            fp16=False,
            language=req.get("language") or None,
            initial_prompt=req.get("prompt") or None,
            condition_on_previous_text=False,
            temperature=0.0,
        )

    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            req = json.loads(line)
            audio = np.fromfile(req["audio"], dtype=np.float32)
            if audio.size < 16000 * 0.3:
                reply({"text": ""})
                continue
            try:
                result = run(model, audio, req)
            except Exception:  # noqa: BLE001
                if device == "cpu":
                    raise
                # The GPU failed: switch to the CPU for good and try again.
                cpu_model = cpu_model or whisper.load_model(args.model, device="cpu")
                model, device = cpu_model, "cpu"
                result = run(model, audio, req)
            # Drop segments Whisper itself thinks are silence (avoids "Thank you." hallucinations).
            parts = [
                s["text"].strip()
                for s in result.get("segments", [])
                if not (s.get("no_speech_prob", 0) > 0.6 and s.get("avg_logprob", 0) < -1.0)
            ]
            reply({"text": " ".join(p for p in parts if p)})
        except Exception as exc:  # noqa: BLE001
            reply({"error": str(exc)})


if __name__ == "__main__":
    main()

"""Murmur's bridge to OpenAI Whisper (https://github.com/openai/whisper).

Keeps one Whisper model loaded and answers requests over stdin/stdout, one JSON object per line.

  request:  {"audio": "/path/to/clip.f32", "language": "en", "prompt": "Priya, Kubernetes"}
            (audio = raw little-endian float32 samples, 16 kHz mono)
  response: {"text": "..."}  or  {"error": "..."}

On start it prints {"ready": true, "model": "small"} once the model is loaded.
"""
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
    args = parser.parse_args()

    try:
        import numpy as np
        import whisper
    except Exception as exc:  # noqa: BLE001
        reply({"fatal": f"Whisper isn't installed: {exc}"})
        return

    try:
        model = whisper.load_model(args.model)  # downloads on first use
    except Exception as exc:  # noqa: BLE001
        reply({"fatal": f"Couldn't load Whisper model '{args.model}': {exc}"})
        return

    reply({"ready": True, "model": args.model})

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
            result = model.transcribe(
                audio,
                fp16=False,
                language=req.get("language") or None,
                initial_prompt=req.get("prompt") or None,
                condition_on_previous_text=False,
                temperature=0.0,
            )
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

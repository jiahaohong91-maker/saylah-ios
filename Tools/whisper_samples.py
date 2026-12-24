#!/usr/bin/env python3
"""Runs the accent-test recordings through Whisper, the open speech model that
can run on an iPhone, and adds what it heard to the manifest.

  whisper_samples.py <folder>

Two sizes are run: "small" (about 480 MB on a phone; what offline dictation
keyboards usually ship) and "large-v3-turbo" (600 MB to 1 GB in the compressed
iPhone versions; the best that fits a recent iPhone). This runs on a Linux
machine, so it shows what the models hear, not how fast a phone would be; the
compressed iPhone versions are the same models and hear the same or slightly
worse. The language is left for Whisper to detect, and the Singlish word list
is given as its starting hint, which is how an app would bias it.
"""
import json
import os
import subprocess
import sys
import time

HINT = ("Singapore English with some Mandarin. Words: Kor Kor, Jie Jie, Mei Mei, Alamak, Aiyo, Aiyah, Wa Lao Eh, "
        "Pai Seh, shiok, sian, makan, tabao, kopitiam, bo jio, lah, lor, leh, sia. 中文用简体字。")


def simplified(text):
    """Whisper writes Mandarin in either script; the references use Simplified,
    so convert, as an app would for a user who chose Simplified."""
    try:
        import opencc
        return opencc.OpenCC("t2s").convert(text)
    except Exception:
        return text


def sound(path):
    """The recording as 16 kHz mono samples between -1 and 1."""
    import numpy
    raw = subprocess.run(["ffmpeg", "-loglevel", "error", "-i", path, "-ar", "16000", "-ac", "1", "-f", "s16le", "-"],
                         check=True, capture_output=True).stdout
    return numpy.frombuffer(raw, dtype=numpy.int16).astype(numpy.float32) / 32768.0


def main(folder):
    from faster_whisper import WhisperModel
    path = os.path.join(folder, "manifest.json")
    with open(path, encoding="utf8") as f:
        items = json.load(f)
    for size, field in (("small", "whisper_small"), ("large-v3-turbo", "whisper_turbo")):
        began = time.time()
        model = WhisperModel(size, device="cpu", compute_type="int8")
        print(f"\n=== Whisper {size} (loaded in {time.time() - began:.0f} s) ===")
        for item in items:
            try:
                segments, info = model.transcribe(sound(os.path.join(folder, item["file"])), beam_size=5, initial_prompt=HINT,
                                                  condition_on_previous_text=False)
                heard = simplified(" ".join(s.text.strip() for s in segments).strip())
                item[field] = heard
                print(f"{item['file']}  [{info.language}]")
                print("   said: ", item.get("text", "")[:240])
                print("   heard:", heard[:240] or "(nothing)")
            except Exception as e:  # one bad recording should not hide the rest
                item[field] = ""
                print(f"{item['file']}: FAILED ({type(e).__name__}: {e})")
        del model
    with open(path, "w", encoding="utf8") as f:
        json.dump(items, f, ensure_ascii=False, indent=1)
    if not any(item.get("whisper_turbo") for item in items):
        print("\nWhisper heard nothing in any recording: something is wrong with the test itself.")
        sys.exit(1)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        print(__doc__)
        sys.exit(2)
    main(sys.argv[1])

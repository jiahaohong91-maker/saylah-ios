#!/usr/bin/env python3
"""Runs the accent-test recordings through Whisper, the open speech model that
can run on an iPhone, and adds what it heard to the manifest.

  whisper_samples.py <folder>

Two sizes are run: "small" (about 480 MB on a phone; what offline dictation
keyboards usually ship) and "large-v3-turbo" (600 MB to 1 GB in the compressed
iPhone versions; the best that fits a recent iPhone). This runs on a Linux
machine, so it shows what the models hear, not how fast a phone would be; the
compressed iPhone versions are the same models and hear the same or slightly
worse.

Whisper writes in one language at a time and must first decide which. Each
size is run two ways:
  - left to pick from every language it knows, as most apps ship it;
  - made to choose between English and Chinese only, which an app for a
    speaker of those two could do. The large model is also tried with the
    Singlish word list as its starting hint, and the better of the two goes
    forward.
The manifest gets the best of these for each size (whisper_small,
whisper_turbo), so the comparison with Gemini is as fair to Whisper as it can be.
"""
import json
import os
import re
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


def pieces(text):
    """Chinese characters and lowercase words, for counting mistakes."""
    return re.findall(r"[\u4e00-\u9fff]|[a-z0-9']+", text.lower())


def mistakes(reference, heard):
    a, b = pieces(reference), pieces(heard)
    row = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        previous, row[0] = row[0], i
        for j, y in enumerate(b, 1):
            previous, row[j] = row[j], min(row[j] + 1, row[j - 1] + 1, previous + (x != y))
    return row[len(b)], len(a)


def listen(model, audio, language=None, hint=None):
    segments, info = model.transcribe(audio, beam_size=5, language=language, initial_prompt=hint,
                                      condition_on_previous_text=False)
    return simplified(" ".join(s.text.strip() for s in segments).strip()), info.language


def english_or_chinese(model, audio):
    """Whisper's own choice between just these two languages."""
    try:
        _, _, every = model.detect_language(audio)
        chance = dict(every)
        return "zh" if chance.get("zh", 0) > chance.get("en", 0) else "en"
    except Exception as e:
        print(f"   (could not weigh the two languages: {type(e).__name__}: {e})")
        return "en"


def main(folder):
    from faster_whisper import WhisperModel
    path = os.path.join(folder, "manifest.json")
    with open(path, encoding="utf8") as f:
        items = json.load(f)
    sounds = {item["file"]: sound(os.path.join(folder, item["file"])) for item in items}
    report = []
    for size, field in (("small", "whisper_small"), ("large-v3-turbo", "whisper_turbo")):
        began = time.time()
        model = WhisperModel(size, device="cpu", compute_type="int8")
        print(f"\n=== Whisper {size} (loaded in {time.time() - began:.0f} s) ===")
        ways = ["any language", "English or Chinese"] + (["English or Chinese, with word list"] if field == "whisper_turbo" else [])
        totals = {way: [0, 0] for way in ways}
        heard = {way: {} for way in ways}
        strays = []
        for item in items:
            audio = sounds[item["file"]]
            print(f"{item['file']}")
            print("   said:              ", item.get("text", "")[:200])
            try:
                text, picked = listen(model, audio)
                heard[ways[0]][item["file"]] = text
                if picked not in ("en", "zh"):
                    strays.append((item["file"], picked))
                print(f"   any language [{picked}]:  {text[:200] or '(nothing)'}")
                language = english_or_chinese(model, audio)
                text, _ = listen(model, audio, language=language)
                heard[ways[1]][item["file"]] = text
                print(f"   English or Chinese [{language}]: {text[:200] or '(nothing)'}")
                if len(ways) > 2:
                    text, _ = listen(model, audio, language=language, hint=HINT)
                    heard[ways[2]][item["file"]] = text
                    print(f"   ... with word list:  {text[:200] or '(nothing)'}")
            except Exception as e:  # one bad recording should not hide the rest
                print(f"   FAILED ({type(e).__name__}: {e})")
            for way in ways:
                wrong, count = mistakes(item.get("text", ""), heard[way].get(item["file"], ""))
                totals[way][0] += wrong
                totals[way][1] += count
        best = min(ways[1:], key=lambda way: totals[way][0])
        for item in items:
            item[field] = heard[best].get(item["file"], "")
        report.append(f"\nWhisper {size}:")
        for way in ways:
            wrong, count = totals[way]
            report.append(f"  {way}: {wrong} of {count} words or characters wrong ({100 * wrong / max(1, count):.0f}%)"
                          + ("  <- goes forward" if way == best else ""))
        report.append(f"  left to pick any language, it took {len(strays)} of {len(items)} recordings for another language: "
                      + (", ".join(f"{name} as {language}" for name, language in strays) or "none"))
        del model
    print("\n".join(report))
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

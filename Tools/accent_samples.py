#!/usr/bin/env python3
"""Collects recordings for the Singapore accent test.

  accent_samples.py download <folder>   real Singaporean speakers, no key needed
  accent_samples.py synth <folder>      Singlish sentences in a synthetic voice
                                        (needs GEMINI_API_KEY; best effort)
  accent_samples.py mixed <folder>      real speakers mixing Mandarin and English
                                        mid-sentence (the ASCEND collection)

"download" fetches a few recordings from IMDA's National Speech Corpus, the
Singapore government's collection of local English speech, as published in
the examples of the AudioBench leaderboard on Hugging Face. They are fetched
when the test runs and are not stored in this repository.

Both commands add to <folder>/manifest.json, which the AccentCheck tool reads.
"""
import base64
import io
import json
import os
import re
import sys
import time
import urllib.error
import urllib.request
import wave

SPACE = ("https://huggingface.co/spaces/AudioLLMs/AudioBench-Leaderboard-Extend/resolve/"
         "9d76dc26e95b529a4aa4bacad70c9088e34e7486/examples/ASR/")
PARTS = [
    ("IMDA-Part1-ASR-Test", "Read sentences"),
    ("IMDA-Part2-ASR-Test", "Read sentences with local names"),
    ("IMDA-Part3-ASR-Test", "Conversation"),
    ("IMDA-Part4-ASR-Test", "Conversation, mixed languages"),
    ("IMDA-Part5-ASR-Test", "Debate and finance talk"),
    ("IMDA-Part6-ASR-Test", "Call-centre style"),
]

# Sentences built around the words to test. "words" are sent as My words,
# the way a user would have taught them; "expect" must come back.
SYNTHETIC = [
    {"text": "Alamak, I left my wallet at home. Pai seh, can you pay first?", "expect": ["Alamak", "Pai Seh"]},
    {"text": "Kor Kor, later you fetch me from school can or not?", "expect": ["Kor Kor"]},
    {"text": "Wa lao eh, the queue so long, wait until sian already.", "expect": ["Wa Lao Eh", "sian"]},
    {"text": "Please lah, don't be like that, just help me this one time.", "expect": ["lah"]},
    {"text": "Aiyah, never mind lor, we tabao and eat at home.", "expect": ["Aiyah", "lor", "tabao"]},
    {"text": "Eh, you all go makan never jio me, bo jio sia.", "expect": ["makan", "bo jio", "sia"]},
    {"text": "The laksa at that kopitiam damn shiok, die die must try.", "expect": ["kopitiam", "shiok"]},
    {"text": "Devi, tonight no need to cook, we tabao chicken rice.", "words": ["Devi"], "expect": ["Devi", "tabao"]},
    {"text": "这个报价我觉得太贵了, can we nego a bit more?", "expect": []},
    {"text": "Tomorrow morning I got a call with the China team, so 我们下午再谈.", "expect": []},
]


def load_manifest(folder):
    path = os.path.join(folder, "manifest.json")
    if os.path.exists(path):
        with open(path, encoding="utf8") as f:
            return json.load(f)
    return []


def save_manifest(folder, items):
    with open(os.path.join(folder, "manifest.json"), "w", encoding="utf8") as f:
        json.dump(items, f, ensure_ascii=False, indent=1)


def fetch(url, headers=None, body=None, timeout=120):
    """Reads a web address, trying again when the server is briefly unavailable."""
    for attempt in range(4):
        req = urllib.request.Request(url, data=body, headers=headers or {})
        try:
            with urllib.request.urlopen(req, timeout=timeout) as r:
                return r.read()
        except urllib.error.HTTPError as e:
            if e.code not in (429, 500, 502, 503, 504) or attempt == 3:
                raise
        except urllib.error.URLError:
            if attempt == 3:
                raise
        time.sleep(5 * (attempt + 1))


def clean_reference(text):
    """NSC transcripts mark noises and particles; keep only the words."""
    text = re.sub(r"\((ppb|ppc|ppl|ppo)\)", " ", text, flags=re.I)
    text = re.sub(r"<(unk|fil|spk|non|s|z|nen)/?>", " ", text, flags=re.I)
    text = re.sub(r"</?[a-z]+>", " ", text, flags=re.I)          # <mandarin>..</mandarin> keeps its words
    text = re.sub(r"[\[\]()!#*_~]", " ", text)                    # [oh], (um), !wah, #name#
    return re.sub(r"\s+", " ", text).strip()


def wav_seconds(data):
    try:
        with wave.open(io.BytesIO(data)) as w:
            return w.getnframes() / float(w.getframerate()), w.getframerate(), w.getnchannels()
    except (wave.Error, EOFError):
        return 0.0, 0, 0


def download(folder):
    import pyarrow as pa
    items = [i for i in load_manifest(folder) if not i["file"].startswith("nsc-")]
    total = 0
    for part, label in PARTS:
        url = SPACE + part + "/data-00000-of-00001.arrow"
        try:
            raw = fetch(url)
            table = pa.ipc.open_stream(io.BytesIO(raw)).read_all()
        except Exception as e:  # one part missing should not stop the others
            print(f"{part}: could not be read ({type(e).__name__}: {e})")
            continue
        rows = table.to_pylist()
        kept = 0
        for n, row in enumerate(rows):
            audio = ((row.get("context") or {}).get("audio") or {})
            data = audio.get("bytes")
            said = ((row.get("answer") or {}).get("text") or "")
            if not data or not said:
                continue
            seconds, rate, channels = wav_seconds(data)
            if seconds < 1 or seconds > 75:
                continue
            reference = clean_reference(said)
            # A long recording with only a few words written down is not a usable reference.
            if not reference or len(reference.split()) < seconds / 2.5:
                continue
            name = f"nsc-{part.split('-')[1].lower()}-{n}.wav"
            with open(os.path.join(folder, name), "wb") as f:
                f.write(data)
            items.append({"file": name, "text": reference, "source": f"Real Singaporean speakers: {label}"})
            print(f"{name}  {seconds:5.1f} s  {rate} Hz x{channels}  {reference[:110]}")
            kept += 1
            if kept >= 3:
                break
        total += kept
        if kept == 0:
            print(f"{part}: no usable recording (columns: {table.column_names})")
    save_manifest(folder, items)
    print(f"\n{total} real recordings ready")
    if total == 0:
        sys.exit(1)


def gemini(path, key, body=None):
    url = "https://generativelanguage.googleapis.com/v1beta/" + path
    headers = {"x-goog-api-key": key}
    data = None
    if body is not None:
        headers["Content-Type"] = "application/json"
        data = json.dumps(body).encode()
    try:
        return json.loads(fetch(url, headers, data))
    except urllib.error.HTTPError as e:
        try:
            message = json.loads(e.read().decode(errors="replace")).get("error", {}).get("message", "")
        except ValueError:
            message = ""
        raise RuntimeError(f"Gemini answered {e.code}: {message[:200]}")


def synth(folder):
    key = os.environ.get("GEMINI_API_KEY", "").strip()
    if not key:
        print("GEMINI_API_KEY is not set; skipping the synthetic sentences.")
        return
    names = []
    for m in gemini("models?pageSize=1000", key).get("models", []):
        name = m.get("name", "").replace("models/", "")
        if "tts" in name.lower() and "generateContent" in m.get("supportedGenerationMethods", []):
            names.append(name)
    if not names:
        print("This key has no speech-making model; skipping the synthetic sentences.")
        return
    flash = sorted(n for n in names if "flash" in n.lower())
    model = (flash or sorted(names))[-1]
    print("making speech with", model)
    items = [i for i in load_manifest(folder) if not i["file"].startswith("synthetic-")]
    made = 0
    for n, sentence in enumerate(SYNTHETIC):
        prompt = ("Say this the way a Singaporean would say it to a friend, in a natural Singapore English (Singlish) accent, "
                  "at a normal chatting pace. Say the Mandarin parts in Mandarin: " + sentence["text"])
        body = {"contents": [{"parts": [{"text": prompt}]}],
                "generationConfig": {"responseModalities": ["AUDIO"],
                                     "speechConfig": {"voiceConfig": {"prebuiltVoiceConfig": {"voiceName": "Kore"}}}}}
        try:
            reply = gemini(f"models/{model}:generateContent", key, body)
            part = None
            for p in reply["candidates"][0]["content"]["parts"]:
                part = p.get("inlineData") or p.get("inline_data") or part
            if not part:
                raise RuntimeError("no audio in the reply")
            mime = part.get("mimeType") or part.get("mime_type") or ""
            pcm = base64.b64decode(part["data"])
            name = f"synthetic-{n + 1}.wav"
            path = os.path.join(folder, name)
            if "wav" in mime.lower():
                with open(path, "wb") as f:
                    f.write(pcm)
            else:
                rate = int((re.search(r"rate=(\d+)", mime) or [0, "24000"])[1])
                with wave.open(path, "wb") as w:
                    w.setnchannels(1)
                    w.setsampwidth(2)
                    w.setframerate(rate)
                    w.writeframes(pcm)
            item = {"file": name, "text": sentence["text"], "source": "Synthetic voice asked to speak Singlish",
                    "expect": sentence.get("expect", [])}
            if sentence.get("words"):
                item["words"] = sentence["words"]
            items.append(item)
            made += 1
            print(f"{name}  {sentence['text']}")
        except Exception as e:
            print(f"sentence {n + 1}: could not be made ({e})")
            if made == 0 and n >= 1:
                print("Stopping: speech-making is not working with this key or model.")
                break
    save_manifest(folder, items)
    print(f"\n{made} synthetic recordings ready")


# Sentences where the speaker takes something back. "typed" must be in what
# SayLah would type and "not_typed" must not, when the tidy-up level is Clean up.
CHANGE_OF_MIND = [
    {"text": "Let's meet on Thursday, no wait, Friday.", "typed": ["Friday"], "not_typed": ["Thursday"]},
    {"text": "Please buy two packets of milk, sorry, I mean three packets.", "typed": ["three"], "not_typed": ["two"]},
    {"text": "Send the report to Michael, actually no, send it to Sarah.", "typed": ["Sarah"], "not_typed": ["Michael"]},
]


def change_of_mind(folder):
    """Speaks the change-of-mind sentences with the espeak-ng computer voice
    (no Gemini needed, and no accent: this only tests the tidy-up logic)."""
    import subprocess
    items = [i for i in load_manifest(folder) if not i["file"].startswith("mind-")]
    for n, sentence in enumerate(CHANGE_OF_MIND):
        name = "mind-%d.wav" % (n + 1)
        raw = os.path.join(folder, "raw-" + name)
        try:
            subprocess.run(["espeak-ng", "-v", "en-us", "-s", "150", "-w", raw, sentence["text"]], check=True)
            subprocess.run(["ffmpeg", "-loglevel", "error", "-y", "-i", raw, "-ar", "16000", "-ac", "1",
                            "-c:a", "pcm_s16le", os.path.join(folder, name)], check=True)
            os.remove(raw)
        except (OSError, subprocess.CalledProcessError) as e:
            print("sentence %d: could not be spoken (%s)" % (n + 1, e))
            continue
        items.append({"file": name, "text": sentence["text"], "source": "Changing your mind mid-sentence (computer voice)",
                      "typed": sentence["typed"], "not_typed": sentence["not_typed"]})
        print(name, "", sentence["text"])
    save_manifest(folder, items)


ASCEND = "https://huggingface.co/datasets/CAiRE/ASCEND/resolve/main/"
ASCEND_LIST = "https://huggingface.co/api/datasets/CAiRE/ASCEND/tree/main/main"


def mixed(folder, limit=8):
    """Adds real recordings of people switching between Mandarin and English
    mid-sentence, from ASCEND (spontaneous conversation recorded in Hong Kong,
    CC BY-SA 4.0, https://huggingface.co/datasets/CAiRE/ASCEND). The speakers
    are not Singaporean; what these test is the mixing of the two languages.
    Fetched when the test runs and not stored in this repository."""
    import pyarrow.parquet as pq
    try:
        files = [e["path"] for e in json.loads(fetch(ASCEND_LIST)) if os.path.basename(e["path"]).startswith("test-")]
        table = pq.read_table(io.BytesIO(fetch(ASCEND + sorted(files)[0], timeout=600)))
    except Exception as e:
        print(f"The mixed-language recordings could not be fetched ({type(e).__name__}: {e})")
        return
    items = [i for i in load_manifest(folder) if not i["file"].startswith("mix-")]
    rows = table.to_pylist()
    print(f"ASCEND test set: {len(rows)} recordings; columns {table.column_names}")
    usable = []
    for n, row in enumerate(rows):
        data = (row.get("audio") or {}).get("bytes")
        said = clean_reference(row.get("transcription") or "")
        words = re.findall(r"[\u4e00-\u9fff]|[A-Za-z0-9']+", said)
        chinese = [w for w in words if re.match(r"[\u4e00-\u9fff]", w)]
        english = len(words) - len(chinese)
        if not data or row.get("language") != "mixed":
            continue
        seconds, rate, channels = wav_seconds(data)
        # A full sentence with a real share of both languages.
        if not (4 <= seconds <= 14 and len(chinese) >= 2 and english >= 2 and len(words) >= seconds * 1.5):
            continue
        # MIXED_KIND=english keeps only sentences that are mostly English with some Mandarin in them.
        led_by_english = english > len(chinese)
        if os.environ.get("MIXED_KIND") == "english" and not led_by_english:
            continue
        if os.environ.get("MIXED_KIND") != "english" and len(chinese) < 4:
            continue
        usable.append((n, row, data, said, seconds, rate, channels, led_by_english))
    # Spread the choice across the set, so it is not one speaker or one conversation.
    step = max(1, len(usable) // limit)
    kept = 0
    for n, row, data, said, seconds, rate, channels, led_by_english in usable[::step][:limit]:
        name = f"mix-{n}.wav"
        with open(os.path.join(folder, name), "wb") as f:
            f.write(data)
        kind = "mostly English with Mandarin mixed in" if led_by_english else "mostly Mandarin with English mixed in"
        items.append({"file": name, "text": said, "source": f"Real speakers, {kind} (not Singaporean)"})
        print(f"{name}  {seconds:5.1f} s  {rate} Hz x{channels}  speaker {row.get('original_speaker_id')}  {said[:110]}")
        kept += 1
    save_manifest(folder, items)
    print(f"\n{kept} mixed-language recordings ready (of {len(usable)} usable)")


if __name__ == "__main__":
    commands = {"download": download, "synth": synth, "change-of-mind": change_of_mind, "mixed": mixed}
    if len(sys.argv) != 3 or sys.argv[1] not in commands:
        print(__doc__)
        sys.exit(2)
    os.makedirs(sys.argv[2], exist_ok=True)
    commands[sys.argv[1]](sys.argv[2])

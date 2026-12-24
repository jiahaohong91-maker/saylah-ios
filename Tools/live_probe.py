#!/usr/bin/env python3
"""Plays recordings into Gemini's streaming speech model the way the keyboard
does while you talk, and reports what came back and how quickly.

  live_probe.py <folder>      needs GEMINI_API_KEY; reads <folder>/manifest.json

The same recordings as the Singapore accent test are used. For each one the
sound is sent in small pieces at speaking speed, and the tool notes when the
first words appeared, how the text grew, and how long after the last sound the
final text arrived. Nothing is stored; the key is never printed.

Optional settings (environment):
  LIVE_MODEL   model name, default gemini-3.5-transcribe-live
  LIVE_ONLY    only recordings whose file name starts with this
  LIVE_LIMIT   stop after this many recordings
"""
import asyncio
import base64
import json
import os
import re
import struct
import subprocess
import sys
import time

HOST = "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
MODEL = os.environ.get("LIVE_MODEL") or "gemini-3.5-transcribe-live"
CHUNK = 3200  # 100 ms of 16 kHz 16-bit mono

SINGLISH = ["Kor Kor", "Jie Jie", "Mei Mei", "Alamak", "Aiyo", "Aiyah", "Wa Lao Eh", "Pai Seh", "shiok", "sian",
            "makan", "tabao", "kopitiam", "bo jio", "lah", "lor", "leh", "sia", "can or not", "paiseh"]


def pcm16k(path):
    """The recording as raw 16 kHz mono 16-bit sound."""
    out = subprocess.run(["ffmpeg", "-loglevel", "error", "-i", path, "-ar", "16000", "-ac", "1", "-f", "s16le", "-"],
                         check=True, capture_output=True)
    return out.stdout


def words(text):
    """Lowercase words, with each Chinese character counted on its own."""
    return re.findall(r"[\u4e00-\u9fff]|[a-z0-9']+", text.lower())


def word_errors(reference, heard):
    """Share of the reference words that were wrong (substituted, missing or extra)."""
    a, b = words(reference), words(heard)
    if not a:
        return 0.0
    row = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        previous, row[0] = row[0], i
        for j, y in enumerate(b, 1):
            previous, row[j] = row[j], min(row[j] + 1, row[j - 1] + 1, previous + (x != y))
    return row[len(b)] / len(a)


def safe(error, key):
    return (type(error).__name__ + ": " + str(error)).replace(key, "<key>")[:300]


def loudness(piece):
    """How loud a piece of sound is, 0...1."""
    count = len(piece) // 2
    if count == 0:
        return 0.0
    total = 0
    for (sample,) in struct.iter_unpack("<h", piece[:count * 2]):
        total += sample * sample
    return (total / count) ** 0.5 / 32768


# The keyboard's rule for a long dictation: after this many seconds, the next
# short pause starts a new stretch; with no pause, a new stretch starts anyway.
SPLIT_AFTER, SPLIT_PAUSE, SPLIT_AT_MOST, QUIET = 18.0, 0.4, 28.0, 0.012


async def run(key, pcm, vocabulary, mode="VERBATIM", manual=False, show=False, split=False):
    """Streams one recording. Returns a dict of what happened."""
    import websockets
    setup = {"setup": {
        "model": "models/" + MODEL,
        "generationConfig": {"responseModalities": ["TEXT"]},
        "inputAudioTranscription": {"languageCodes": [], "customVocabulary": vocabulary, "mode": mode},
    }}
    if manual:
        setup["setup"]["realtimeInputConfig"] = {"automaticActivityDetection": {"disabled": True}}
    result = {"interims": [], "finals": [], "other": [], "first": None, "closed": None, "ended": None, "done": 0}
    async with websockets.connect(HOST + "?key=" + key, max_size=None, open_timeout=20) as socket:
        await socket.send(json.dumps(setup))
        began = None

        async def listen():
            async for raw in socket:
                message = json.loads(raw.decode("utf8") if isinstance(raw, bytes) else raw)
                now = time.monotonic()
                if show and len(result["other"]) + len(result["interims"]) + len(result["finals"]) < 14:
                    print("      <", json.dumps(message, ensure_ascii=False)[:260])
                content = message.get("serverContent") or {}
                interim = (content.get("interimInputTranscription") or {}).get("text")
                final = (content.get("inputTranscription") or {}).get("text")
                if interim:
                    if result["first"] is None and began:
                        result["first"] = now - began
                    result["interims"].append((now, interim))
                if final:
                    if result["first"] is None and began:
                        result["first"] = now - began
                    result["finals"].append((now, final))
                if content.get("generationComplete"):
                    result["done"] += 1
                if not interim and not final:
                    result["other"].append((now, sorted(message.keys()) + sorted(content.keys())))

        listener = asyncio.create_task(listen())
        await asyncio.sleep(0.4)  # room for the "setup complete" reply
        began = time.monotonic()
        if manual:
            await socket.send(json.dumps({"realtimeInput": {"activityStart": {}}}))
        stretch, quiet, result["splits"] = 0.0, 0.0, []
        held, answered = None, 0  # sound held back between two stretches; answers seen when the hold began
        for n, start in enumerate(range(0, len(pcm), CHUNK)):
            piece = pcm[start:start + CHUNK]
            message = json.dumps({"realtimeInput": {"audio": {
                "data": base64.b64encode(piece).decode("ascii"), "mimeType": "audio/pcm;rate=16000"}}})
            if held is not None:
                held.append(message)
                # Google has answered for the stretch that ended (or 2 s have passed): start the next one.
                if len(result["finals"]) + result["done"] > answered or len(held) >= 20:
                    await socket.send(json.dumps({"realtimeInput": {"activityStart": {}}}))
                    for waiting in held:
                        await socket.send(waiting)
                    held = None
            else:
                await socket.send(message)
            stretch += 0.1
            quiet = quiet + 0.1 if loudness(piece) < QUIET else 0.0
            if split and manual and held is None and ((stretch >= SPLIT_AFTER and quiet >= SPLIT_PAUSE) or stretch >= SPLIT_AT_MOST):
                # A new stretch may only start once Google has answered for this one;
                # a start sent straight after an end is ignored, and that stretch is lost.
                await socket.send(json.dumps({"realtimeInput": {"activityEnd": {}}}))
                held, answered = [], len(result["finals"]) + result["done"]
                result["splits"].append((n + 1) * 0.1)
                stretch, quiet = 0.0, 0.0
            # Keep to speaking speed, without drifting.
            await asyncio.sleep(max(0, began + (n + 1) * 0.1 - time.monotonic()))
        if held is not None:
            await socket.send(json.dumps({"realtimeInput": {"activityStart": {}}}))
            for waiting in held:
                await socket.send(waiting)
        if manual:
            await socket.send(json.dumps({"realtimeInput": {"activityEnd": {}}}))
        else:
            await socket.send(json.dumps({"realtimeInput": {"audioStreamEnd": True}}))
        result["ended"] = time.monotonic()
        # Wait for the tail: until nothing has arrived for 4 s (at most 20 s).
        while time.monotonic() - result["ended"] < 20:
            await asyncio.sleep(0.25)
            last = max([result["ended"]] + [t for t, _ in result["interims"] + result["finals"] + result["other"]])
            if listener.done() or time.monotonic() - last > 4:
                break
        if listener.done():
            result["closed"] = "the server closed the connection"
            if listener.exception():
                result["closed"] = safe(listener.exception(), key)
        listener.cancel()
    return result


def report(item, seconds, r, key):
    finals = [text for _, text in r["finals"]]
    heard = " ".join(t.strip() for t in finals).strip()
    tail = (r["finals"][-1][0] - r["ended"]) if r["finals"] else None
    line = "   first words after %s s; %d live updates; %d final piece(s)" % (
        "%.1f" % r["first"] if r["first"] is not None else "-", len(r["interims"]), len(finals))
    if tail is not None:
        line += "; last piece %.1f s %s the sound ended" % (abs(tail), "after" if tail >= 0 else "before")
    print(line)
    print("   heard:", heard or "(nothing)")
    if not heard and r["interims"]:
        print("   last live text:", r["interims"][-1][1])
    if r["closed"]:
        print("   note:", r["closed"])
    score = None
    if item.get("text") and heard:
        score = word_errors(item["text"], heard)
        print("   words wrong: %d%%" % round(score * 100))
    for want in item.get("expect", []) + item.get("typed", []):
        print("   %s %s" % ("has  " if want.lower() in heard.lower() else "MISSING", want))
    for unwanted in item.get("not_typed", []):
        print("   %s %s" % ("still has" if unwanted.lower() in heard.lower() else "dropped  ", unwanted))
    return score, heard


async def long_dictation(key, folder, items):
    """One long dictation: the real recordings back to back with short pauses."""
    real = [i for i in items if i["file"].startswith("nsc-")]
    if len(real) < 3:
        return
    pause = b"\0" * int(32000 * 0.7)
    joined = pause.join(pcm16k(os.path.join(folder, i["file"])) for i in real)
    long_item = {"text": " ".join(i["text"] for i in real)}
    for split in (True, False):
        print("\n=== One long dictation, %.0f s, %s ===" % (
            len(joined) / 32000, "split into stretches at pauses, as the keyboard does" if split else "sent as one stretch"))
        try:
            r = await run(key, joined, SINGLISH, manual=True, split=split)
        except Exception as e:
            print("   FAILED:", safe(e, key))
            continue
        origin = r["ended"] - len(joined) / 32000
        marks = [(t, "live ", text) for t, text in r["interims"][::8]] + [(t, "FINAL", text) for t, text in r["finals"]]
        marks += [(origin + at, "SPLIT", "") for at in r.get("splits", [])]
        for t, kind, text in sorted(marks):
            print("   %5.1f s  %s %3d chars  %s … %s" % (t - origin, kind, len(text), text[:34], text[-46:]))
        print("   other messages:", sorted({" ".join(kinds) for _, kinds in r["other"]}))
        if r["interims"]:
            last = r["interims"][-1][1]
            print("   last live text: %d chars, words wrong %d%%" % (len(last), round(100 * word_errors(long_item["text"], last))))
        report(long_item, len(joined) / 32000, r, key)


async def main(folder):
    key = os.environ.get("GEMINI_API_KEY", "").strip()
    if not key:
        print("No GEMINI_API_KEY, so nothing was sent.")
        return 0
    with open(os.path.join(folder, "manifest.json"), encoding="utf8") as f:
        items = json.load(f)
    only = os.environ.get("LIVE_ONLY", "")
    if only:
        items = [i for i in items if i["file"].startswith(only)]
    limit = int(os.environ.get("LIVE_LIMIT") or 0)
    if limit:
        items = items[:limit]
    print("Model:", MODEL, "| recordings:", len(items))
    if os.environ.get("LIVE_LONG"):
        await long_dictation(key, folder, items)
        return 0
    scores, failures = {}, 0
    # The keyboard says exactly when speech starts and ends (the mic key going
    # down and up), so that is how most of the test is run.
    for n, item in enumerate(items):
        pcm = pcm16k(os.path.join(folder, item["file"]))
        seconds = len(pcm) / 32000
        print("\n%s  (%.1f s)  %s" % (item["file"], seconds, item.get("source", "")))
        print("   said: ", item.get("text", "")[:300])
        vocabulary = SINGLISH + item.get("words", [])
        try:
            r = await run(key, pcm, vocabulary, manual=True, show=(n == 0))
        except Exception as e:  # keep going: one bad recording should not hide the rest
            failures += 1
            print("   FAILED:", safe(e, key))
            if failures >= 3 and not scores:
                print("\nThree failures and no success: stopping.")
                return 1
            continue
        score, _ = report(item, seconds, r, key)
        if score is not None:
            scores.setdefault(item.get("source", "?"), []).append(score)

    print("\n=== Words wrong, by kind of recording ===")
    for source, values in scores.items():
        print("%3d%%  %s (%d)" % (round(100 * sum(values) / len(values)), source, len(values)))

    await long_dictation(key, folder, items)

    print("\n=== Google decides where speech starts and ends, first recordings ===")
    for item in items[:4] + [i for i in items if i["file"] == "nsc-part4-0.wav"]:
        pcm = pcm16k(os.path.join(folder, item["file"]))
        print("\n%s" % item["file"])
        try:
            r = await run(key, pcm, SINGLISH + item.get("words", []))
            report(item, len(pcm) / 32000, r, key)
        except Exception as e:
            print("   FAILED:", safe(e, key))
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 2:
        print(__doc__)
        sys.exit(2)
    sys.exit(asyncio.run(main(sys.argv[1])))

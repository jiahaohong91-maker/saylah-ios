#!/usr/bin/env python3
"""Builds Keyboard/Resources/pinyin.sqlite, the dictionary behind the
keyboard's basic Chinese (pinyin) typing.

Sources, both MIT licensed:
  jieba     word list with frequencies   https://github.com/fxsjy/jieba
  pypinyin  pinyin for words/characters  https://github.com/mozillazg/python-pinyin

Run:  pip install jieba pypinyin && python3 Tools/build_pinyin_db.py
"""
import os
import sqlite3
import sys

import jieba
from pypinyin import Style, lazy_pinyin, pinyin

MAX_WORDS = 110_000
OUT = os.path.join(os.path.dirname(__file__), "..", "Keyboard", "Resources", "pinyin.sqlite")


def is_cjk(word):
    return all("\u4e00" <= ch <= "\u9fff" for ch in word)


def key(syllables):
    return "".join(syllables).replace("ü", "v").lower()


def main():
    dict_path = os.path.join(os.path.dirname(jieba.__file__), "dict.txt")
    words = []
    with open(dict_path, encoding="utf-8") as f:
        for line in f:
            parts = line.split()
            if len(parts) < 2:
                continue
            w, freq = parts[0], int(parts[1])
            if 1 <= len(w) <= 4 and is_cjk(w):
                words.append((w, freq))
    words.sort(key=lambda x: -x[1])
    singles = [(w, f) for w, f in words if len(w) == 1]
    multi = [(w, f) for w, f in words if len(w) > 1][:MAX_WORDS]

    rows = set()
    for w, f in multi:
        k = key(lazy_pinyin(w, style=Style.NORMAL))
        if k.isascii() and k.isalpha():
            rows.add((k, w, f))
    for w, f in singles:
        readings = pinyin(w, style=Style.NORMAL, heteronym=True)[0]
        for i, r in enumerate(readings):
            k = key([r])
            if k.isascii() and k.isalpha():
                # The commonest reading keeps the full frequency.
                rows.add((k, w, f if i == 0 else max(1, f // 20)))

    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    if os.path.exists(OUT):
        os.remove(OUT)
    db = sqlite3.connect(OUT)
    db.execute("CREATE TABLE d (py TEXT NOT NULL, word TEXT NOT NULL, freq INTEGER NOT NULL)")
    db.executemany("INSERT INTO d VALUES (?, ?, ?)", sorted(rows))
    db.execute("CREATE INDEX d_py ON d (py, freq DESC)")
    db.commit()
    db.execute("VACUUM")
    db.close()
    print(f"{len(rows)} entries, {os.path.getsize(OUT) / 1e6:.1f} MB -> {os.path.normpath(OUT)}")


if __name__ == "__main__":
    sys.exit(main())

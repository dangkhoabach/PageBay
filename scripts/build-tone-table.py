#!/usr/bin/env python3
"""Counts Vietnamese syllables and pairs of neighbours for ToneFixer.

    scripts/build-tone-table.py <folder of .txt files> > PageBayApp/Resources/tones-vi.txt

The table in the repository was counted over the text of Vietnamese laws,
decrees and circulars published in the official gazette (congbao.chinhphu.vn),
which are outside copyright. It holds counts of single syllables and pairs, no
sentences.
"""
import collections
import pathlib
import re
import sys
import unicodedata

WORD = re.compile(r"[^\W\d_]+")
BREAK = re.compile(r"[.;:!?()\"“”/\d]+")
MIN_WORD, MIN_PAIR = 5, 3

words, pairs, files = collections.Counter(), collections.Counter(), 0
for path in sorted(pathlib.Path(sys.argv[1]).glob("*.txt")):
    files += 1
    # The same paragraph stands in many decrees; once is enough.
    for paragraph in dict.fromkeys(unicodedata.normalize("NFC", path.read_text(encoding="utf-8")).lower().splitlines()):
        for part in BREAK.split(paragraph):
            found = [w for w in WORD.findall(part) if len(w) <= 7]
            words.update(found)
            pairs.update(zip(found, found[1:]))

kept = [w for w, n in words.most_common() if n >= MIN_WORD]
number = {w: i for i, w in enumerate(kept)}
print(f"# {files} documents, {sum(words.values())} syllables")
for w in kept:
    print(f"{w}\t{words[w]}")
print()
for (a, b), n in pairs.most_common():
    if n >= MIN_PAIR and a in number and b in number:
        print(f"{number[a]}\t{number[b]}\t{n}")

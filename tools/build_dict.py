#!/usr/bin/env python3
"""Build the plugin's word lists from hermitdave/FrequencyWords.

Usage: build_dict.py LANG SOURCE OUT
  LANG    en | es
  SOURCE  <lang>_50k.txt from https://github.com/hermitdave/FrequencyWords
          (content/2018/<lang>/), lines of "word count"
  OUT     output file: lines of "word<TAB>count", most frequent first

Kept: words of 2+ letters from the language's alphabet. English contractions,
which the source splits at the apostrophe ("don" + "'t"), are rebuilt from
the fragments' counts. English words starting with "i'" are written "I'".
"""
import re
import sys

ALPHABETS = {
    "en": "a-z",
    "es": "a-záéíóúüñ",
}

# English contractions whose stem only occurs as part of the contraction:
# the stem's count is the contraction's count.
EN_STEM_CONTRACTIONS = {
    "don": "don't", "didn": "didn't", "doesn": "doesn't", "isn": "isn't",
    "wasn": "wasn't", "couldn": "couldn't", "wouldn": "wouldn't",
    "shouldn": "shouldn't", "haven": "haven't", "hasn": "hasn't",
    "aren": "aren't", "weren": "weren't", "hadn": "hadn't", "ain": "ain't",
    "mustn": "mustn't", "needn": "needn't",
}

# Contractions whose stem is a word of its own: the count of the fragment
# ("'m", "'ll", ...) is shared among them by the given weights.
EN_FRAGMENT_CONTRACTIONS = {
    "'m": {"i'm": 1.0},
    "'ll": {"i'll": 0.35, "you'll": 0.2, "we'll": 0.15, "it'll": 0.1, "he'll": 0.08,
            "they'll": 0.06, "she'll": 0.04, "that'll": 0.02},
    "'re": {"you're": 0.5, "we're": 0.25, "they're": 0.25},
    "'ve": {"i've": 0.45, "you've": 0.25, "we've": 0.2, "they've": 0.1},
    "'d": {"i'd": 0.4, "you'd": 0.2, "he'd": 0.1, "we'd": 0.1, "she'd": 0.08, "they'd": 0.07,
           "it'd": 0.05},
    "'s": {"it's": 0.3, "that's": 0.2, "what's": 0.1, "he's": 0.1, "there's": 0.08,
           "she's": 0.06, "let's": 0.06, "who's": 0.03, "where's": 0.02, "here's": 0.02},
}

# "'t" minus the stem contractions above is shared by these.
EN_T_REMAINDER = {"can't": 0.7, "won't": 0.3}

# Fragments and apostrophe-less spellings of contractions.
EN_DROP = {"ll", "ve", "re"}


def load(path):
    rows = []
    for line in open(path, encoding="utf-8"):
        parts = line.split()
        if len(parts) == 2:
            rows.append((parts[0], int(parts[1])))
    return rows


def build(lang, rows):
    counts = dict(rows)
    words = {}
    alpha = re.compile(f"[{ALPHABETS[lang]}]{{2,}}")
    drop = EN_DROP | set(EN_STEM_CONTRACTIONS) if lang == "en" else set()
    for w, c in rows:
        if alpha.fullmatch(w) and w not in drop:
            words[w] = words.get(w, 0) + c

    if lang == "en":
        contractions = {}
        for stem, word in EN_STEM_CONTRACTIONS.items():
            if stem in counts:
                contractions[word] = counts[stem]
        for frag, shares in EN_FRAGMENT_CONTRACTIONS.items():
            for word, share in shares.items():
                contractions[word] = int(counts.get(frag, 0) * share)
        remainder = counts.get("'t", 0) - sum(counts.get(s, 0) for s in EN_STEM_CONTRACTIONS)
        for word, share in EN_T_REMAINDER.items():
            contractions[word] = int(max(remainder, 0) * share)
        for word, c in contractions.items():
            if c > 0:
                words[word] = c
                words.pop(word.replace("'", ""), None)

    if lang == "en":
        words = {("I" + w[1:] if w.startswith("i'") else w): c for w, c in words.items()}
    return sorted(words.items(), key=lambda kv: (-kv[1], kv[0]))


def main():
    lang, source, out = sys.argv[1:4]
    rows = build(lang, load(source))
    with open(out, "w", encoding="utf-8") as f:
        for w, c in rows:
            f.write(f"{w}\t{c}\n")
    print(f"{lang}: {len(rows)} words -> {out}")


if __name__ == "__main__":
    main()

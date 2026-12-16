#!/usr/bin/env python3
"""Summarise swipe paths recorded by swipetype.koplugin.

Usage: analyze_paths.py swipetype-paths.jsonl [--words words.txt] [--all]

Per claimed path, and in aggregate:
  - samples per second and the time gaps between samples;
  - the delay and distance from touch to the first pan event;
  - keys a straight line between consecutive samples crosses that no sample landed on
    ("missed" keys: crossed between two samples);
  - with --words (one word per line, in swipe order), whether the word's letters
    appear in order in the recorded keys;
  - input lag (handler time minus event time), when the device clock allowed it.
--all includes paths that were not claimed.
"""
import argparse
import json
import math
import statistics


def pct(values, p):
    if not values:
        return None
    s = sorted(values)
    return s[min(len(s) - 1, int(round(p / 100 * (len(s) - 1))))]


def key_at(rects, x, y):
    for r in rects:
        if r["x"] <= x < r["x"] + r["w"] and r["y"] <= y < r["y"] + r["h"]:
            return r["k"]
    return None


def dedup(seq):
    out = []
    for k in seq:
        if k is not None and (not out or out[-1] != k):
            out.append(k)
    return out


def interpolated_keys(rects, points):
    seq = []
    for a, b in zip(points, points[1:]):
        n = max(1, int(math.hypot(b["x"] - a["x"], b["y"] - a["y"])))
        for i in range(n + 1):
            f = i / n
            seq.append(key_at(rects, a["x"] + (b["x"] - a["x"]) * f, a["y"] + (b["y"] - a["y"]) * f))
    return dedup(seq)


def unmatched(interp, keys):
    """Visits in `interp` left over after matching `keys` against it in order."""
    out, j = [], 0
    for k in interp:
        if j < len(keys) and k == keys[j]:
            j += 1
        else:
            out.append(k)
    return out


def is_subsequence(word, keys):
    it = iter(k.lower() for k in keys)
    return all(ch in it for ch in word)


def fmt(v, unit=""):
    return "-" if v is None else f"{v:.1f}{unit}"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("log")
    ap.add_argument("--words")
    ap.add_argument("--all", action="store_true")
    args = ap.parse_args()

    records = [json.loads(line) for line in open(args.log, encoding="utf-8") if line.strip()]
    actions = {}
    for r in records:
        actions[r.get("action", "?")] = actions.get(r.get("action", "?"), 0) + 1
    paths = [r for r in records if args.all or r.get("claimed")]
    words = [w.strip().lower() for w in open(args.words, encoding="utf-8") if w.strip()] if args.words else []

    all_gaps, all_rates, all_lags, first_pan_ms, first_pan_px = [], [], [], [], []
    n_missed = n_word_ok = n_word_ok_interp = 0
    print(f"{'#':>3} {'word':10} {'ms':>6} {'pts':>4} {'pts/s':>6} {'gap p50':>7} {'gap max':>7} "
          f"{'1st pan':>7} {'lag p50':>7}  keys | missed")
    for i, r in enumerate(paths):
        pts = r["points"]
        pans = [p for p in pts if p["g"] == "pan"]
        gaps = [b["t"] - a["t"] for a, b in zip(pans, pans[1:])]
        span = pans[-1]["t"] - pans[0]["t"] if len(pans) > 1 else 0
        rate = (len(pans) - 1) / span * 1000 if span > 0 else None
        lags = [p["lag"] for p in pts if "lag" in p]
        all_gaps += gaps
        all_lags += lags
        if rate:
            all_rates.append(rate)
        if pans:
            first_pan_ms.append(pans[0]["t"])
            first_pan_px.append(math.hypot(pans[0]["x"] - pts[0]["x"], pans[0]["y"] - pts[0]["y"]))

        keys = r["keys"]
        missed = []
        rects = r.get("key_rects") or []
        if rects:
            interp = interpolated_keys(rects, pts)
            missed = unmatched(interp, keys)
            if missed:
                n_missed += 1
        word = words[i] if i < len(words) else ""
        if word:
            ok = is_subsequence(dedup(word), keys)
            n_word_ok += ok
            if rects:
                n_word_ok_interp += is_subsequence(dedup(word), interpolated_keys(rects, pts))
            word = word + ("" if ok else "!")
        print(f"{i + 1:>3} {word:10} {r['duration_ms']:>6.0f} {len(pts):>4} {fmt(rate):>6} "
              f"{fmt(pct(gaps, 50)):>7} {fmt(max(gaps) if gaps else None):>7} "
              f"{fmt(pans[0]['t'] if pans else None):>7} {fmt(pct(lags, 50)):>7}  "
              f"{r['keys_str']} | {'-'.join(missed)}")

    print()
    print("actions:", ", ".join(f"{k}={v}" for k, v in sorted(actions.items())))
    print(f"paths: {len(paths)}")
    if all_rates:
        print(f"samples/s: median {statistics.median(all_rates):.1f}, min {min(all_rates):.1f}, max {max(all_rates):.1f}")
    if all_gaps:
        print(f"gap between pan samples (ms): p50 {pct(all_gaps, 50):.1f}, p90 {pct(all_gaps, 90):.1f}, "
              f"p99 {pct(all_gaps, 99):.1f}, max {max(all_gaps):.1f}")
    if first_pan_ms:
        print(f"touch -> first pan: median {statistics.median(first_pan_ms):.0f} ms, "
              f"median {statistics.median(first_pan_px):.0f} px")
    if all_lags:
        print(f"input lag (ms): p50 {pct(all_lags, 50):.1f}, p90 {pct(all_lags, 90):.1f}, max {max(all_lags):.1f}")
    else:
        print("input lag: not available (touch clock source unknown)")
    print(f"paths whose straight-line interpolation crosses keys no sample hit: {n_missed}/{len(paths)}")
    if words:
        n = min(len(words), len(paths))
        print(f"word letters in order in recorded keys: {n_word_ok}/{n} "
              f"(with interpolated keys: {n_word_ok_interp}/{n})")


if __name__ == "__main__":
    main()

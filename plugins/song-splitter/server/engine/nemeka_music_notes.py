"""Which of the notes heard are really played: the ear of nemeka_music.py listens twice, this file decides.

A held chord heard by windows of two seconds comes back cut in pieces, each piece with a new attack nobody played.
Each note is looked at in the sound (does it rise here? how loud, against its neighbours and the octave below?) and in
the other listening (was it already sounding there?). Small decision trees, trained on 40 synthetic songs written for
this (`nemeka_music_notes.json`), give its chance to be real.
"""
import json
from collections import Counter
from pathlib import Path

LOW, HIGH = 33, 108
KEEP = .30            # chance under which a note is not played
JOIN, HELD = .12, .35  # a false attack prolongs the note before it when that one was held


def sound(y, sr=16000):
    """Level of each pitch every 10 ms in dB, and how much is starting at each instant."""
    import numpy as np, librosa
    hop = sr // 100
    C = np.abs(librosa.cqt(y, sr=sr, hop_length=hop, fmin=librosa.midi_to_hz(LOW), n_bins=84, bins_per_octave=12, filter_scale=.5))
    S = np.abs(librosa.stft(y, n_fft=512, hop_length=hop))
    f = np.maximum(0, np.diff(np.log1p(50 * S), axis=1, prepend=0)).mean(0)
    return 20 * np.log10(C + 1e-5 * C.max() + 1e-12), f / (np.percentile(f, 95) + 1e-9)


def together(passes, near=.06):
    """The same note in several listenings is one candidate."""
    out, last = [], {}
    for n in sorted(([*n[:5], i] for i, p in enumerate(passes) for n in p), key=lambda n: n[0]):
        c = last.get(n[2])
        if c and n[0] - c[0][0] <= near and n[5] not in [m[5] for m in c]:
            c.append(n)
        else:
            last[n[2]] = c = [n]
            out.append(c)
    return out


def looked_at(passes, y):
    """Candidates [start, end, pitch, strength, program] and what is known of each."""
    import numpy as np
    E, flux = sound(y)
    T, usual = E.shape[1], np.median(E.max(0))
    start = lambda c: float(np.median([n[0] for n in c]))
    C = sorted(together(passes), key=start)
    at, votes = np.array([start(c) for c in C]), np.array([len(c) for c in C])
    of = [{} for _ in passes]
    for i, p in enumerate(passes):
        for n in p:
            of[i].setdefault(n[2], []).append(n)
    notes, known, last = [], [], {}
    for c in C:
        a, d, p = start(c), float(np.median([n[1] - n[0] for n in c])), c[0][2]
        i, q, who = min(T - 3, max(0, round(a * 100))), min(83, max(0, p - LOW)), [n[5] for n in c]
        held = sum(j not in who and any(n[0] < a - .07 and n[1] > a + .04 for n in of[j].get(p, [])) for j in range(len(passes)))
        rise = [E[q + k, max(0, i - 1):i + 9].max() - E[q + k, max(0, i - 8):max(1, i - 1)].mean() for k in (0, 12, 19, 24) if q + k < 84]
        here = lambda k: E[k, i:i + 10].max()
        level = here(q) - usual
        beside = max(here(min(83, q + 1)), here(max(0, q - 1))) - usual - level
        under = max([here(q - k) for k in (12, 19, 24) if q >= k] or [usual - 60]) - usual - level
        before = last.get(p)
        known.append([len(c) / len(passes), held, rise[0], max(rise), level, beside, under, min(d, 3),
                      min(1, max(-.1, a - before[1])) if before else 1, min(1.5, a - before[0]) if before else 1.5,
                      votes[np.abs(at - a) < .035].sum() - len(c), flux[max(0, i - 2):i + 4].max(), p])
        notes.append([a, a + d, p, c[0][3], Counter(n[4] for n in c).most_common(1)[0][0]])
        last[p] = [a, a + d]
    return notes, np.round(np.array(known, float), 5)


def chance(known):
    """The trees: each one adds a little for or against."""
    import numpy as np
    m = json.loads(Path(__file__).with_name("nemeka_music_notes.json").read_text())
    s = np.full(len(known), m["start"])
    for t in m["trees"]:
        feature, limit, left, right, value = (np.array(x) for x in t)
        at = np.zeros(len(known), int)
        while True:
            go = left[at] > 0
            if not go.any():
                break
            at = np.where(go, np.where(known[np.arange(len(known)), feature[at]] <= limit[at], left[at], right[at]), at)
        s += value[at]
    return 1 / (1 + np.exp(-s))


def real(passes, y):
    """Every listening of the same sound -> the notes that were played."""
    rare = [n[:5] for n in passes[0] if not LOW <= n[2] <= HIGH]
    passes = [[n for n in p if LOW <= n[2] <= HIGH] for p in passes]
    if not any(passes):
        return rare
    notes, known = looked_at(passes, y)
    return sorted(rare + settle(notes, chance(known)))


def settle(notes, chances, keep=KEEP):
    out, last = [], {}
    for n, c in zip(notes, chances):
        before = last.get(n[2])
        if c < keep:
            if before is not None and n[0] - before[1] < JOIN and before[1] - before[0] > HELD:
                before[1] = max(before[1], n[1])
            continue
        if before is not None:
            if n[0] - before[0] < .06:
                continue
            before[1] = min(before[1], n[0] - .01) if before[1] > n[0] - .01 else before[1]
        n = list(n)
        out.append(n)
        last[n[2]] = n
    return out

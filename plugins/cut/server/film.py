"""The film: a list of pieces, and what can be done to it. No ffmpeg here, only times."""

import copy

LEAST = 0.05  # A piece shorter than that is not one.
CRUMB = 0.25  # Between two silences, less than that is a click, not a word.


class Wrong(Exception):
    """Something the person, or the model, can correct."""


def length(clips):
    return sum(c["end"] - c["start"] for c in clips)


def at(clips, time):
    """(index, time inside the video) of a moment of the film."""
    passed = 0.0
    for i, c in enumerate(clips):
        long = c["end"] - c["start"]
        if time < passed + long or i == len(clips) - 1:
            return i, min(c["end"], c["start"] + max(0.0, time - passed))
        passed += long
    raise Wrong("The film is empty. Open a video first.")


def one(clips, number):
    if not clips:
        raise Wrong("The film is empty. Open a video first.")
    if not isinstance(number, int) or not 1 <= number <= len(clips):
        raise Wrong(f"There is no piece {number}. The film has {len(clips)}.")
    return number - 1


def split(clips, time):
    i, inside = at(clips, time)
    c = clips[i]
    if inside - c["start"] < LEAST or c["end"] - inside < LEAST:
        raise Wrong("There is already a cut there.")
    return clips[:i] + [c | {"end": inside}, c | {"start": inside}] + clips[i + 1:]


def cut_out(clips, begin, finish):
    begin, finish = sorted((max(0.0, begin), min(length(clips), finish)))
    if finish - begin < LEAST:
        raise Wrong("There is nothing between these two times.")
    out, passed = [], 0.0
    for c in clips:
        long = c["end"] - c["start"]
        before, after = min(long, max(0.0, begin - passed)), min(long, max(0.0, finish - passed))
        for a, b in ((0.0, before), (after, long)):
            if b - a >= LEAST:
                out.append(c | {"start": c["start"] + a, "end": c["start"] + b})
        passed += long
    return out


def without(clips, quiet, keep=0.12):
    """The film without the quiet passages. `quiet` gives, for each piece, passages in the time of its video."""
    out = []
    for c, passages in zip(clips, quiet):
        start = c["start"]
        for a, b in passages:
            # A breath is kept on each side, or the words bump into each other.
            a, b = a + (keep if a > c["start"] else 0), b - (keep if b < c["end"] else 0)
            if b - a < LEAST:
                continue
            if a - start >= CRUMB:
                out.append(c | {"start": start, "end": a})
            start = b
        if c["end"] - start >= CRUMB or (not passages and c["end"] - start >= LEAST):
            out.append(c | {"start": start})
    return out


def move(clips, number, to):
    i, to = one(clips, number), one(clips, to)
    out = copy.copy(clips)
    out.insert(to, out.pop(i))
    return out


def trim(clips, number, start, end, video_length):
    i = one(clips, number)
    start = max(0.0, clips[i]["start"] if start is None else start)
    end = min(video_length, clips[i]["end"] if end is None else end)
    if end - start < LEAST:
        raise Wrong("The end must be after the start.")
    return clips[:i] + [clips[i] | {"start": start, "end": end}] + clips[i + 1:]

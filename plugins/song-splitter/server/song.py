"""A song taken apart: its tracks, what is on, how loud, and the files that come out of it."""

import json
import math
import os
import re
import shutil
import subprocess
from pathlib import Path

import mido
import numpy as np
import soundfile as sf

STEMS = {"voice": "Voice", "bass": "Bass", "drums": "Drums", "rest": "Everything else"}
WORDS = {"Voice": "voice", "Bass": "bass", "Drums": "drums", "Everything else": "other instruments"}
SAID = {"voice": "voice", "voices": "voice", "vocals": "voice", "vocal": "voice", "bass": "bass", "drums": "drums", "drum": "drums",
        "rest": "rest", "other": "rest", "others": "rest", "other instruments": "rest", "everything else": "rest", "instruments": "rest"}
NAMES = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]


class Wrong(Exception):
    """Said to the person, in plain words."""


def stems(said):
    """What the model wrote, as track names. A model sometimes writes "bass, drums" in one piece."""
    words = said if isinstance(said, list) else [said] if said else []
    out = []
    for w in [x.strip(" []\"'").lower() for s in words for x in re.split("[,;]", str(s))]:
        if not w:
            continue
        if w not in SAID:
            raise Wrong(f"“{w}” is not a track. There are: voice, bass, drums, rest (every other instrument).")
        if STEMS[SAID[w]] not in out:
            out.append(STEMS[SAID[w]])
    return out


def listed(words):
    return words[0] if len(words) == 1 else ", ".join(words[:-1]) + " and " + words[-1] if words else ""


def clock(s):
    return f"{int(s) // 60}:{int(s) % 60:02d}"


def plain(name):
    t = re.sub(r"[/:\\\x00-\x1f\x7f]", " ", name).strip(" .")[:80]
    return t or "Song"


def free(folder, name):
    """A name nobody has: a song made again never writes over the first one."""
    to, n = folder / name, 2
    stem, ext = (Path(name).stem, Path(name).suffix) if Path(name).suffix in (".wav", ".mid") else (name, "")
    while to.exists():
        to, n = folder / f"{stem} {n}{ext}", n + 1
    return to


def mark(path):
    """The same file, whatever its name and its folder: asked twice, it is not taken apart twice."""
    import hashlib
    size, h = Path(path).stat().st_size, hashlib.sha256()
    with open(path, "rb") as f:
        h.update(f.read(1 << 20))
        f.seek(max(0, size - (1 << 20)))
        h.update(f.read())
    return f"{size}-{h.hexdigest()[:24]}"


def clone(a, b):
    """A copy that takes no room (the disk shares it)."""
    Path(b).parent.mkdir(parents=True, exist_ok=True)
    if subprocess.run(["/bin/cp", "-c", str(a), str(b)], capture_output=True).returncode:
        shutil.copyfile(a, b)


class Song:
    """One folder: the tracks, the notes, and song.json, which says what they are."""

    def __init__(self, folder):
        self.folder = Path(folder)
        self.sheet = json.loads((self.folder / "song.json").read_text("utf-8"))

    @property
    def name(self):
        return self.sheet.get("song") or self.folder.name

    def save(self):
        p = self.folder / "song.json"
        new = p.with_suffix(".new")
        new.write_text(json.dumps(self.sheet, ensure_ascii=False), "utf-8")
        new.replace(p)

    # What can be mixed: the tracks that, added up, are the whole song.
    @property
    def lanes(self):
        t = [x for x in self.sheet["tracks"] if (self.folder / x["file"]).exists()]
        four = [x for n in STEMS.values() for x in t if x["name"] == n]
        if any(x["name"] != "Voice" for x in four):
            return four
        own = [x for x in t if not x["name"].startswith(("Without ", "Only "))]
        return [x for x in own if x["name"] == "Voice"] + [x for x in own if x["name"] != "Voice"]

    @property
    def gains(self):
        off, volume = set(self.sheet.get("off", [])), self.sheet.get("volume", {})
        return {x["name"]: 0.0 if x["name"] in off else float(volume.get(x["name"], 1)) for x in self.lanes}

    def set(self, off=None, volume=None):
        names = [x["name"] for x in self.lanes]
        if off is not None:
            self.sheet["off"] = [n for n in names if n in off]
        if volume is not None:
            self.sheet["volume"] = {n: round(min(1.0, max(0.0, float(v))), 3) for n, v in volume.items() if n in names and float(v) < 0.985}
        self.save()

    def left(self, off):
        """Refuses what would leave nothing to hear, and says why."""
        names = [x["name"] for x in self.lanes]
        if names and all(n in off for n in names):
            raise Wrong(f"Nothing would be left: the only thing in “{self.name}” is {listed([WORDS.get(n, n.lower()) for n in names])}. It is already taken apart and its files are ready: "
                        "do not split it again, tell the person." if len(names) == 1 else "Nothing would be left: every track would be out. Keep at least one.")

    def label(self, gains=None, skip=()):
        g = {n: v for n, v in (gains or self.gains).items() if n not in skip}
        on, off = [n for n in g if g[n] > 0], [WORDS.get(n, n.lower()) for n in g if g[n] <= 0]
        if not on:
            return "Everything is off"
        base = "The whole song" if not off else f"Only {WORDS.get(on[0], on[0].lower())}" if len(on) == 1 else "Without " + listed(off)
        return ", ".join([base] + [f"{WORDS.get(n, n.lower())} at {max(1, round(g[n] * 100))} %" for n in on if g[n] < 1])

    def part_gain(self, part, gains=None):
        """How loud a part of the MIDI is: like the track where it is heard."""
        g = gains or self.gains
        if part in ("Bass", "Drums") and part in g:
            return g[part]
        for n in ("Everything else", "Instrumental"):
            if n in g:
                return g[n]
        return next(iter(g.values()), 1.0)

    @property
    def midi(self):
        m = self.sheet.get("midi")
        return self.folder / m if m and (self.folder / m).exists() else None

    # Files.
    def mix(self):
        """The sound as it is heard now, in one file. The same mix twice makes one file."""
        g = self.gains
        kept = [(self.folder / x["file"], g[x["name"]]) for x in self.lanes if g[x["name"]] > 0]
        if not kept:
            raise Wrong("Everything is off: turn a track on first.")
        to = self.folder / "mixes" / (self.label().replace(" %", "") + ".wav")
        to.parent.mkdir(exist_ok=True)
        add(kept, to)
        return to

    def mixed_midi(self):
        """The notes as they are heard now, or nothing when none is left."""
        if not self.midi:
            return None
        g = {p["name"]: self.part_gain(p["name"]) for p in self.sheet.get("parts", [])}
        if g and all(v <= 0 for v in g.values()):
            return None
        if all(v >= 1 for v in g.values()):
            return self.midi
        name = self.label(skip=("Voice",)).replace(" %", "")
        to = self.folder / "mixes" / f"{self.name} {name[0].lower() + name[1:]}.mid"
        to.parent.mkdir(exist_ok=True)
        less(self.midi, to, lambda n: self.part_gain(n))
        return to

    def shown(self):
        """What the page draws."""
        s, g = self.sheet, self.gains
        off, volume = set(s.get("off", [])), s.get("volume", {})
        return {"id": self.folder.name, "song": self.name, "seconds": s.get("seconds", 0), "bpm": s.get("bpm"), "steady": s.get("steady", True), "key": s.get("key"),
                "label": self.label(), "silent": all(v <= 0 for v in g.values()),
                "lanes": [{"name": x["name"], "shown": "Other instruments" if x["name"] == "Everything else" else x["name"], "file": x["file"], "shape": x.get("shape", ""),
                           "on": x["name"] not in off, "volume": volume.get(x["name"], 1)} for x in self.lanes],
                "midi": self.sheet.get("midi") if self.midi else None, "parts": s.get("parts", [])}

    def said(self, where=None):
        """What the model reads: the facts, and what is left to do by hand."""
        s = self.sheet
        t = f"“{self.name}”, {clock(s.get('seconds', 0))}. Tracks: {', '.join(x['name'] for x in self.lanes)}. What is on now: {self.label()}."
        if not s.get("voice", True):
            t += " No voice was heard in it."
        if self.midi:
            facts = [f"{'' if s.get('steady', True) else 'about '}{s['bpm']:g} BPM"] if s.get("bpm") else []
            facts += [s["key"]] if s.get("key") else []
            t += f" Notes: {', '.join(p['name'] + ' (' + str(p['notes']) + ')' for p in s.get('parts', []))}{'; ' + ', '.join(facts) if facts else ''}."
            t += " Drums and bass are usually right; chords and melodies are a good base, with some notes to correct by ear."
            if not s.get("steady", True):
                t += " The tempo moves, so the bars will not line up with a grid."
        if where:
            t += f" The files are in the folder of the conversation, in “{where}”."
        return t + self.heard() + " The page beside the conversation plays it, with a switch and a volume for each track: do not list the files, say in a sentence or two what came out."

    def heard(self):
        """The notes of a short tune, in words."""
        if not self.midi:
            return ""
        beat, lines, count = 60 / max(1, self.sheet.get("bpm") or 120), [], 0
        for t in notes(self.midi)["tracks"]:
            if t["drums"]:
                continue
            count += len(t["notes"])
            lines.append(t["name"] + ": " + ", ".join(f"{NAMES[p % 12]}{p // 12 - 1} {a * beat:.2f} {n * beat:.2f}" for a, n, p, _ in t["notes"]))
        return f" The notes heard (name, start and length in seconds): {'. '.join(lines)}." if lines and count <= 80 else ""


def add(tracks, to):
    """Adds the tracks up, block by block. Two readings: the loudest point first, so it never saturates."""
    def blocks():
        files = [(sf.SoundFile(str(p)), g) for p, g in tracks]
        try:
            size = max(len(f) for f, _ in files)
            for at in range(0, size, 65536):
                out = np.zeros((min(65536, size - at), files[0][0].channels), dtype="float32")
                for f, g in files:
                    y = f.read(len(out), dtype="float32", always_2d=True)
                    out[:len(y)] += y * g
                yield out
        finally:
            for f, _ in files:
                f.close()
    info = sf.info(str(tracks[0][0]))
    top = max((float(np.abs(b).max()) for b in blocks()), default=0)
    k = 0.999 / top if top > 0.999 else 1
    half = to.with_name("." + to.name)
    with sf.SoundFile(str(half), "w", info.samplerate, info.channels, "PCM_16", format="WAV") as o:
        for b in blocks():
            o.write(b * k)
    half.replace(to)


def less(source, to, gain):
    """The same MIDI, each part at its volume. Off, it goes; the ear is square, so half as loud is two thirds of the dial."""
    m = mido.MidiFile(str(source))
    out = mido.MidiFile(type=m.type, ticks_per_beat=m.ticks_per_beat)
    for t in m.tracks:
        played = [x for x in t if x.type == "note_on" and x.velocity]
        g = gain(t.name) if played else 1
        if g <= 0:
            continue
        if g < 1:
            t = mido.MidiTrack([mido.Message("control_change", channel=played[0].channel, control=7, value=round(100 * math.sqrt(g)))] + list(t))
        out.tracks.append(t)
    half = to.with_name("." + to.name)
    out.save(str(half))
    half.replace(to)


def notes(path):
    """The notes, to draw them: [start, length, pitch, force], in beats."""
    m = mido.MidiFile(str(path))
    tracks, length = [], 0.0
    for t in m.tracks:
        now, on, out, drums = 0, {}, [], False
        for x in t:
            now += x.time
            if x.type not in ("note_on", "note_off"):
                continue
            drums = drums or x.channel == 9
            if x.note in on:
                a, v = on.pop(x.note)
                out.append([round(a / m.ticks_per_beat, 3), round((now - a) / m.ticks_per_beat, 3), x.note, v])
            if x.type == "note_on" and x.velocity:
                on[x.note] = (now, x.velocity)
        length = max(length, now / m.ticks_per_beat)
        if out:
            tracks.append({"name": t.name, "drums": drums, "notes": sorted(out)})
    return {"length": length, "tracks": tracks}


def adopt(folder, songs):
    """A “… tracks” folder made before, or made by the engine: it becomes a song of the plugin."""
    folder = Path(folder)
    names = ["Instrumental", *STEMS.values(), "The whole sound"]
    sheet = {}
    for n in ("song.json", ".song.json"):
        if (folder / n).exists():
            try:
                sheet = json.loads((folder / n).read_text("utf-8"))
            except ValueError:
                pass
    known = {t["name"]: t for t in sheet.get("tracks", [])}
    tracks = [known.get(n, {"name": n, "file": n + ".wav", "shape": ""}) for n in names if (folder / f"{n}.wav").exists()]
    if not tracks:
        raise Wrong(f"There are no tracks in “{folder.name}”.")
    midi = sorted((p.name for p in folder.glob("*.mid")), key=len)
    name = sheet.get("song") or (Path(midi[0]).stem if midi else re.sub(r" tracks( \d+)?$", "", folder.name))
    to = free(songs, plain(name))
    half = songs / ("." + to.name)
    shutil.rmtree(half, ignore_errors=True)
    half.mkdir(parents=True)
    for t in tracks:
        clone(folder / t["file"], half / t["file"])
        if not t.get("shape"):
            t["shape"] = shape(folder / t["file"])
    sheet.update(song=name, tracks=tracks, voice=any(t["name"] == "Voice" for t in tracks), seconds=sheet.get("seconds") or round(sf.info(str(folder / tracks[0]["file"])).duration, 1))
    sheet["midi"] = midi[0] if midi else None
    if midi:
        clone(folder / midi[0], half / midi[0])
        sheet["parts"] = [{"name": t["name"], "notes": len(t["notes"])} for t in notes(folder / midi[0])["tracks"]]
    gone = [STEMS[s] for s in sheet.pop("without", []) if s in STEMS]
    sheet.pop("folder", None)
    sheet.setdefault("off", [] if len(gone) >= len(tracks) else gone)
    (half / "song.json").write_text(json.dumps(sheet, ensure_ascii=False), "utf-8")
    half.replace(to)
    return Song(to)


def shape(path, n=120):
    """One letter per bar, from “0” (nothing) to “l” (the loudest)."""
    with sf.SoundFile(str(path)) as f:
        step = max(1, math.ceil(len(f) / n))
        tops = [float(np.abs(b).max()) if len(b) else 0.0 for b in f.blocks(step, dtype="float32")]
    top = max(tops) or 1
    return "".join(chr(48 + min(60, round(60 * x / top))) for x in tops)


def deliver(song, folder):
    """Its files in the folder of the conversation, where the person finds them."""
    to = free(folder, song.name + " tracks")
    to.mkdir()
    for t in song.sheet["tracks"]:
        clone(song.folder / t["file"], to / t["file"])
    if song.midi:
        clone(song.midi, to / song.midi.name)
    return to

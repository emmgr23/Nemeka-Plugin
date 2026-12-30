"""Song Splitter, without Nemeka and without its models. `python3 -m unittest tests/test_song.py` with mido, numpy and soundfile."""

import json
import os
import sys
import tempfile
import unittest
from pathlib import Path

import mido
import numpy as np
import soundfile as sf

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "plugins/song-splitter/server"))
import song as songs  # noqa: E402


def tone(path, level, seconds=1.0):
    sf.write(str(path), np.full((int(44100 * seconds), 2), level, dtype="float32"), 44100)


class Words(unittest.TestCase):
    def test_what_a_model_writes(self):
        self.assertEqual(songs.stems(["voice", "bass"]), ["Voice", "Bass"])
        self.assertEqual(songs.stems('["Vocals, drums"]'), ["Voice", "Drums"])
        self.assertEqual(songs.stems(None), [])
        with self.assertRaises(songs.Wrong):
            songs.stems(["guitar"])

    def test_names(self):
        self.assertEqual(songs.plain("AC/DC: live. "), "AC DC  live")
        self.assertEqual(songs.plain("..."), "Song")


class Files(unittest.TestCase):
    def setUp(self):
        self.dir = Path(os.path.realpath(tempfile.mkdtemp()))

    def test_added_up_and_never_too_loud(self):
        tone(self.dir / "a.wav", .5)
        tone(self.dir / "b.wav", .8, 2)
        songs.add([(self.dir / "a.wav", 1), (self.dir / "b.wav", 1)], self.dir / "c.wav")
        y, _ = sf.read(str(self.dir / "c.wav"))
        self.assertEqual(len(y), 88200)
        self.assertLessEqual(np.abs(y).max(), 1)
        self.assertAlmostEqual(y[1000, 0] / y[60000, 0], 1.3 / .8, places=2)

    def test_notes_and_a_quieter_part(self):
        m = mido.MidiFile(ticks_per_beat=480)
        for name, channel, pitch in (("Bass", 0, 40), ("Drums", 9, 36)):
            t = mido.MidiTrack([mido.MetaMessage("track_name", name=name), mido.Message("note_on", channel=channel, note=pitch, velocity=90, time=480),
                                mido.Message("note_off", channel=channel, note=pitch, time=240)])
            m.tracks.append(t)
        m.save(str(self.dir / "x.mid"))
        n = songs.notes(self.dir / "x.mid")
        self.assertEqual([(t["name"], t["drums"], t["notes"]) for t in n["tracks"]], [("Bass", False, [[1.0, .5, 40, 90]]), ("Drums", True, [[1.0, .5, 36, 90]])])
        songs.less(self.dir / "x.mid", self.dir / "y.mid", {"Bass": .25, "Drums": 0}.get)
        y = mido.MidiFile(str(self.dir / "y.mid"))
        self.assertEqual([t.name for t in y.tracks], ["Bass"])
        self.assertEqual([x.value for x in y.tracks[0] if x.type == "control_change"], [50])

    def test_a_folder_made_before(self):
        old, kept = self.dir / "jungle tracks", self.dir / "songs"
        old.mkdir()
        kept.mkdir()
        for n in ("Voice", "Bass"):
            tone(old / f"{n}.wav", .3)
        (old / ".song.json").write_text(json.dumps({"song": "jungle", "bpm": 101, "without": ["voice"], "tracks": [{"name": "Voice", "file": "Voice.wav", "shape": "0l"}]}))
        s = songs.adopt(old, kept)
        sheet = json.loads((s.folder / "song.json").read_text())
        self.assertEqual((sheet["song"], sheet["bpm"], sheet["off"], [t["name"] for t in sheet["tracks"]]), ("jungle", 101, ["Voice"], ["Voice", "Bass"]))
        self.assertTrue((s.folder / "Bass.wav").exists() and (old / "Bass.wav").exists())
        self.assertEqual(songs.adopt(old, kept).folder.name, "jungle 2")
        with self.assertRaises(songs.Wrong):
            songs.adopt(self.dir / "songs", kept)

    def test_nothing_left_is_said_before_it_is_done(self):
        old, kept = self.dir / "talk tracks", self.dir / "songs"
        old.mkdir()
        kept.mkdir()
        tone(old / "Voice.wav", .3)
        s = songs.adopt(old, kept)
        with self.assertRaises(songs.Wrong) as e:
            s.left(["Voice"])
        self.assertIn("only thing", str(e.exception))
        s.left(["Bass"])
        self.assertEqual(s.sheet["off"], [])

    def test_the_same_song_under_another_name(self):
        tone(self.dir / "a.wav", .5)
        (self.dir / "b.wav").write_bytes((self.dir / "a.wav").read_bytes())
        tone(self.dir / "c.wav", .4)
        self.assertEqual(songs.mark(self.dir / "a.wav"), songs.mark(self.dir / "b.wav"))
        self.assertNotEqual(songs.mark(self.dir / "a.wav"), songs.mark(self.dir / "c.wav"))


if __name__ == "__main__":
    unittest.main()

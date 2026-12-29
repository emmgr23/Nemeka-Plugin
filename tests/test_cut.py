"""Cut, without Nemeka. `python3 -m unittest tests/test_cut.py` with the packages of plugins/cut/requirements.txt."""

import importlib
import os
import re
import shutil
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DATA = Path(os.path.realpath(tempfile.mkdtemp()))
os.environ["NEMEKA_DATA"] = str(DATA)
sys.path.insert(0, str(ROOT / "plugins/cut/server"))
import film  # noqa: E402

try:
    import video
    cut = importlib.import_module("main")
except ImportError:
    video = cut = None

A, B = {"video": "a", "start": 0.0, "end": 10.0, "volume": 1.0}, {"video": "b", "start": 5.0, "end": 8.0, "volume": 1.0}


class Times(unittest.TestCase):
    def test_find(self):
        self.assertEqual(film.at([A, B], 4), (0, 4.0))
        self.assertEqual(film.at([A, B], 11), (1, 6.0))
        self.assertEqual(film.at([A, B], 99), (1, 8.0))

    def test_split_and_cut(self):
        two = film.split([A, B], 4)
        self.assertEqual([(c["start"], c["end"]) for c in two], [(0, 4), (4, 10), (5, 8)])
        with self.assertRaises(film.Wrong):
            film.split(two, 4)
        out = film.cut_out([A, B], 8, 11)
        self.assertEqual([(c["start"], c["end"]) for c in out], [(0, 8), (6, 8)])
        self.assertEqual(film.cut_out([A], 0, 10), [])
        self.assertEqual([(c["start"], c["end"]) for c in film.cut_out([A], 9, 2)], [(0, 2), (9, 10)], "the two times, in any order")

    def test_silences(self):
        out = film.without([A], [[(2.0, 3.0), (9.0, 10.0)]], keep=0.1)
        self.assertEqual([(round(c["start"], 2), round(c["end"], 2)) for c in out], [(0, 2.1), (2.9, 9.1)])
        self.assertEqual(film.without([A], [[]]), [A])
        self.assertEqual(film.without([A], [[(0.0, 10.0)]]), [])

    def test_move_and_trim(self):
        self.assertEqual([c["video"] for c in film.move([A, B, A], 2, 1)], ["b", "a", "a"])
        self.assertEqual(film.trim([A], 1, None, 40, 12)[0]["end"], 12)
        with self.assertRaises(film.Wrong):
            film.trim([A], 1, 9, 3, 12)
        with self.assertRaises(film.Wrong):
            film.move([A], 1, 2)


class Asked:
    """What Nemeka says with each call."""
    def __init__(self, folder=None):
        self.request_context = type("C", (), {"meta": {"dev.emmgr.nemeka/folder": str(folder)} if folder else None})


@unittest.skipUnless(video, "needs mcp and imageio-ffmpeg")
class Films(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        (DATA / "files").mkdir(exist_ok=True)
        video.run("-y", "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=30:duration=12", "-f", "lavfi", "-i", "aevalsrc='0.4*sin(440*2*PI*t)*(lt(mod(t,4),3))':d=12:s=48000",
                  "-c:v", "libx264", "-preset", "ultrafast", "-c:a", "aac", DATA / "files/talk.mp4")
        video.run("-y", "-f", "lavfi", "-i", "testsrc=size=360x640:rate=25:duration=3", "-c:v", "libx264", "-preset", "ultrafast", "-an", DATA / "files/tall.mp4")

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(DATA, ignore_errors=True)

    def test_from_the_video_to_the_file(self):
        f = cut.add_video("files/talk.mp4")
        self.assertEqual((f["film"], len(f["pieces"]), round(f["length"])), ("talk", 1, 12))
        f = cut.cut_silences()
        self.assertEqual(len(f["pieces"]), 3)
        self.assertAlmostEqual(f["length"], 9.7, delta=0.3)
        self.assertEqual(round(cut.undo()["length"]), 12)
        self.assertEqual(len(cut.redo()["pieces"]), 3)
        f = cut.add_video("files/tall.mp4")
        self.assertEqual(f["pieces"][-1]["video"], "tall.mp4")
        for asked, times in (({}, "The film from 0:00.0 to"), ({"time": 3, "until": 1}, "The film from 0:01.0 to 0:03.0")):
            said, picture = cut.look(**asked)
            self.assertIn(times, said.text)
            self.assertEqual(said.text.count("(piece"), 20)
            self.assertEqual(len(re.findall(r"#[0-9a-f]{6}\)", said.text)), 20, "one colour for each picture")
            self.assertTrue(picture.data.startswith("/9j/"))
        self.assertIn("piece 4", cut.look(time=11)[0].text)
        cut.move(4, 1)
        cut.volume(0.5, 2)
        f = cut.cut_out(1, 2)
        s = cut.strip("talk.mp4")
        self.assertTrue((DATA / s["picture"]).exists() and len(s["sound"]) > 100 and s["count"] >= 20)
        said, picture = cut.look(1.5)
        self.assertGreater(len(picture.data), 2000)
        done = cut.export(Asked(), "My film")
        self.assertEqual((done["done"], done["file"], done["saved"]), (True, "out/My film.mp4", None))
        made = video.read(DATA / done["file"])
        self.assertAlmostEqual(made["length"], f["length"], delta=0.15)
        self.assertEqual((made["width"], made["height"], made["sound"]), (360, 640, True), "the size of the first piece")

    def test_a_video_of_the_conversation(self):
        folder = Path(os.path.realpath(tempfile.mkdtemp()))
        self.addCleanup(shutil.rmtree, folder, True)
        (folder / "vacances").mkdir()
        shutil.copy(DATA / "files/tall.mp4", folder / "vacances/plage.mp4")
        here = Asked(folder)
        self.addCleanup((DATA / "last.txt").write_text, "")
        f = cut.open_video("vacances/plage.mp4", here)
        self.assertEqual((len(f["pieces"]), f["pieces"][0]["video"]), (1, "plage.mp4"))
        self.assertEqual(len(cut.open_video("vacances/plage.mp4", here, add=True)["pieces"]), 2)
        self.assertEqual(len(list((DATA / "files").glob("plage*"))), 1, "the same video is not copied twice")
        self.assertEqual(len(cut.open_video("vacances/plage.mp4", here)["pieces"]), 1, "opening starts a new film")
        cut.cut_out(0, 1)
        self.assertEqual([cut.export(here, "court.mp4")["saved"] for _ in range(2)], ["court.mp4", "court (2).mp4"])
        self.assertAlmostEqual(video.read(folder / "court.mp4")["length"], 2, delta=0.15)
        for name in ("../x.mp4", "absent.mp4"):
            with self.assertRaisesRegex(cut.ToolError, "Videos there: court"):
                cut.open_video(name, here)
        with self.assertRaisesRegex(cut.ToolError, "no folder"):
            cut.open_video("a.mp4", Asked())

    def test_what_is_refused(self):
        with self.assertRaises(cut.ToolError):
            cut.add_video("../../etc/passwd")
        with self.assertRaises(cut.ToolError):
            cut.open_film("../../x")
        (DATA / "files/no.mp4").write_bytes(b"not a video")
        with self.assertRaises(cut.ToolError):
            cut.add_video("files/no.mp4")


if __name__ == "__main__":
    unittest.main()

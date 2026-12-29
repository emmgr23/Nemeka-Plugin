"""Cut: a film that the person and Nemeka edit together."""

import base64
import json
import os
import re
import shutil
import time
from pathlib import Path
from threading import RLock, Thread

import film as pieces
import video
from mcp.server.mcpserver import Context, MCPServer
from mcp.server.mcpserver.exceptions import ToolError
from mcp.types import ImageContent, TextContent, ToolAnnotations

app = MCPServer("cut")
DATA = Path(os.environ.get("NEMEKA_DATA", "."))
FILMS, VIDEOS, CACHE, OUT = DATA / "films", DATA / "files", DATA / "cache", DATA / "out"
for folder in (FILMS, VIDEOS, CACHE, OUT):
    folder.mkdir(parents=True, exist_ok=True)
ONE = RLock()
LOOKS = ToolAnnotations(readOnlyHint=True)
BOARD, ROW = 20, 5
PAGE = {"ui": {"visibility": ["app"]}}
making = {"part": None, "file": None, "why": None, "saved": None}
FILM = {".mp4", ".mov", ".m4v", ".webm", ".mkv"}


# The film is one file. Undo is a list of what it was.

def load():
    last = DATA / "last.txt"
    p = FILMS / f"{last.read_text('utf-8').strip()}.json" if last.exists() else None
    if p and p.exists():
        return json.loads(p.read_text("utf-8"))
    return {"name": "", "videos": {}, "clips": [], "before": [], "after": []}


def save(f):
    p = FILMS / f"{f['name']}.json"
    new = p.with_suffix(".new")
    new.write_text(json.dumps(f, ensure_ascii=False), "utf-8")
    new.replace(p)
    (DATA / "last.txt").write_text(f["name"], "utf-8")


def clock(s):
    return f"{int(s // 60)}:{s % 60:04.1f}"


def shown(f, did=""):
    """What the page draws and the model reads."""
    out, passed = [], 0.0
    for n, c in enumerate(f["clips"], 1):
        long = c["end"] - c["start"]
        out.append({"number": n, "video": c["video"], "from": round(passed, 3), "to": round(passed + long, 3), "start": round(c["start"], 3), "end": round(c["end"], 3), "volume": c["volume"]})
        passed += long
    return {"film": f["name"], "length": round(passed, 3), "pieces": out, "videos": {k: {x: v[x] for x in ("length", "width", "height", "sound")} for k, v in f["videos"].items()},
            "undo": len(f["before"]), "redo": len(f["after"]), "did": did}


def change(what, did):
    """One change of the pieces, with its way back."""
    with ONE:
        f = load()
        if not f["clips"]:
            raise ToolError("There is no video yet. Open one of the conversation with open_video, or the person opens one with the button on the page.")
        try:
            clips = what(f)
        except (pieces.Wrong, video.Broken) as e:
            raise ToolError(str(e)) from None
        if not clips:
            raise ToolError("Nothing would be left of the film.")
        f["before"] = (f["before"] + [f["clips"]])[-100:]
        f["after"], f["clips"] = [], clips
        save(f)
        return shown(f, did(f) if callable(did) else did)


@app.tool(annotations=LOOKS)
def film() -> dict:
    """The film as it is now: its pieces in order, with their numbers and times."""
    return shown(load())


@app.tool(annotations=LOOKS)
def look(time: float | None = None, until: float | None = None) -> list[TextContent | ImageContent]:
    """See the film. Without a time: twenty pictures spread over all of it. With `time` and `until`: twenty pictures between the two, to find where something changes. With `time` alone: that moment, larger."""
    f = load()

    def one(at, **size):
        i, inside = pieces.at(f["clips"], at)
        v = f["videos"][f["clips"][i]["video"]]
        return i + 1, video.picture(v["path"], min(inside, v["length"] - 0.1), **size)
    try:
        if time is not None and until is None:
            n, data = one(time)
            said = f"The film at {clock(time)}, piece {n}. Average colour {video.colours([data])[0]}."
        else:
            whole = pieces.length(f["clips"])
            begin, finish = sorted((min(max(0.0, time or 0.0), whole), min(max(0.0, whole if until is None else until), whole)))
            times = [begin + (finish - begin) * (k + 0.5) / BOARD for k in range(BOARD)]
            seen = [one(t, height=144, width=256) for t in times]
            data = video.board([d for _, d in seen], ROW)
            colour = video.colours([d for _, d in seen])
            rows = [", ".join(f"{clock(times[k])} (piece {seen[k][0]}, {colour[k]})" for k in range(r, r + ROW)) for r in range(0, BOARD, ROW)]
            said = f"The film from {clock(begin)} to {clock(finish)}, {ROW} pictures in a row, from left to right, each with its average colour:\n" + "\n".join(f"Row {n}: {r}" for n, r in enumerate(rows, 1))
    except (pieces.Wrong, video.Broken) as e:
        raise ToolError(str(e)) from None
    return [TextContent(type="text", text=said), ImageContent(type="image", data=base64.b64encode(data).decode(), mimeType="image/jpeg")]


@app.tool()
def split(time: float) -> dict:
    """Cut one piece in two at a moment of the film. Nothing is removed."""
    return change(lambda f: pieces.split(f["clips"], time), f"Cut at {clock(time)}")


@app.tool()
def cut_out(begin: float, finish: float) -> dict:
    """Take out what is between two moments of the film."""
    return change(lambda f: pieces.cut_out(f["clips"], begin, finish), f"Took out {clock(begin)} to {clock(finish)}")


@app.tool()
def remove(piece: int) -> dict:
    """Take one piece out of the film, by its number."""
    def go(f):
        i = pieces.one(f["clips"], piece)
        return f["clips"][:i] + f["clips"][i + 1:]
    return change(go, f"Took out piece {piece}")


@app.tool()
def move(piece: int, to: int) -> dict:
    """Move a piece to another place in the film, both by number."""
    return change(lambda f: pieces.move(f["clips"], piece, to), f"Moved piece {piece} to {to}")


@app.tool()
def trim(piece: int, start: float | None = None, end: float | None = None) -> dict:
    """Change where a piece begins or ends, in the time of its own video. Can also make it longer."""
    return change(lambda f: pieces.trim(f["clips"], piece, start, end, f["videos"][f["clips"][pieces.one(f["clips"], piece)]["video"]]["length"]), f"Trimmed piece {piece}")


@app.tool()
def cut_silences(quieter_than: float = -35, longer_than: float = 0.6) -> dict:
    """Take out the silences of the whole film. `quieter_than` in decibels, `longer_than` in seconds."""
    before = pieces.length(load()["clips"])

    def go(f):
        quiet = [video.silences(f["videos"][c["video"]]["path"], c["start"], c["end"], quieter_than, longer_than) if f["videos"][c["video"]]["sound"] else [] for c in f["clips"]]
        out = pieces.without(f["clips"], quiet)
        if not any(quiet) or abs(pieces.length(out) - before) < pieces.LEAST:
            raise pieces.Wrong("No silence like that in the film.")
        return out
    return change(go, lambda f: f"Took out the silences, {before - pieces.length(f['clips']):.1f} s shorter")


@app.tool()
def volume(level: float, piece: int | None = None) -> dict:
    """How loud: 1 is as filmed, 0 is silent, 2 is twice. One piece, or the whole film without a number."""
    if not 0 <= level <= 4:
        raise ToolError("The level goes from 0 to 4.")

    def go(f):
        only = None if piece is None else pieces.one(f["clips"], piece)
        return [c | {"volume": level} if only in (None, i) else c for i, c in enumerate(f["clips"])]
    return change(go, f"Volume at {round(level * 100)} %")


def back(come, go, did):
    with ONE:
        f = load()
        if not f[come]:
            raise ToolError("There is nothing to " + ("undo." if come == "before" else "do again."))
        f[go].append(f["clips"])
        f["clips"] = f[come].pop()
        save(f)
        return shown(f, did)


@app.tool()
def undo() -> dict:
    """Take back the last change."""
    return back("before", "after", "Undone")


@app.tool()
def redo() -> dict:
    """Do again what was just undone."""
    return back("after", "before", "Done again")


def beside(ctx):
    """The folder of the conversation that asks, when there is one."""
    said = (ctx.request_context.meta or {}).get("dev.emmgr.nemeka/folder")
    folder = Path(said).resolve() if said else None
    return folder if folder and folder.is_dir() else None


def free(folder, name):
    """A name nobody has in this folder: nothing is ever written over."""
    to, n = folder / name, 2
    while to.exists():
        to, n = folder / f"{Path(name).stem} ({n}){Path(name).suffix}", n + 1
    return to


def render(f, to, folder):
    first = f["videos"][f["clips"][0]["video"]]
    # The size of the first video, even numbers only, never above 4K.
    k = min(1.0, 3840 / max(first["width"], first["height"]))
    size = [max(2, round(first[x] * k / 2) * 2) for x in ("width", "height")]
    try:
        half = to.with_suffix(".part.mp4")
        video.make(f["clips"], f["videos"], size, first["fps"], half, lambda part: making.update(part=part))
        half.replace(to)
        given = free(folder, to.name) if folder else None
        if given:
            shutil.copy(to, given)
        making.update(part=None, file=f"out/{to.name}", saved=given and given.name)
    except Exception as e:  # Said to whoever asks how far it is.
        making.update(part=None, why=str(e))


@app.tool()
def export(ctx: Context, name: str = "", here: bool = True) -> dict:
    """Make the film into an MP4 file, in the folder of the conversation. Only when the person asks for it."""
    f = load()
    if not f["clips"]:
        raise ToolError("There is no film to export yet.")
    if making["part"] is not None:
        raise ToolError("A film is already being made.")
    clean = re.sub(r"[^\w .-]", "", name or f["name"]).strip(" .") or "film"
    making.update(part=0.0, file=None, why=None, saved=None)
    Thread(target=render, args=(f, OUT / f"{clean.removesuffix('.mp4')}.mp4", beside(ctx) if here else None), daemon=True).start()
    for _ in range(80):
        time.sleep(0.5)
        if making["part"] is None:
            break
    return progress()


@app.tool(annotations=LOOKS)
def progress() -> dict:
    """How far the export is."""
    if making["why"]:
        raise ToolError("The film could not be made. " + making["why"])
    if making["part"] is not None:
        return {"done": False, "percent": round(making["part"] * 100)}
    if not making["file"]:
        return {"done": False, "file": None, "note": "Nothing is being made."}
    return {"done": True, "file": making["file"], "saved": making["saved"],
            "note": f"Ready: {making['saved']} is in the folder of the conversation." if making["saved"] else "Ready. The person saves it with the button on the page."}


@app.tool()
def open_video(name: str, ctx: Context, add: bool = False) -> dict:
    """Open a video that is in the folder of the conversation, by its name. It starts a new film; with `add`, it goes at the end of the film that is open."""
    folder = beside(ctx)
    if not folder:
        raise ToolError("This conversation has no folder. The person opens the video with the button on the page.")
    p = (folder / name).resolve()
    if not p.is_relative_to(folder) or not p.is_file():
        there = sorted(str(x.relative_to(folder)) for x in folder.rglob("*") if x.suffix.lower() in FILM)[:20]
        raise ToolError(f"“{name}” is not in the folder of the conversation. " + (f"Videos there: {', '.join(there)}." if there else "There is no video there."))
    kept = VIDEOS / p.name
    if not kept.exists() or (kept.stat().st_size, int(kept.stat().st_mtime)) != (p.stat().st_size, int(p.stat().st_mtime)):
        try:
            video.read(p)
        except video.Broken as e:
            raise ToolError(str(e)) from None
        kept = free(VIDEOS, p.name)
        shutil.copy2(p, kept)
    if not add:
        (DATA / "last.txt").write_text("", "utf-8")
    return put(kept)


# Only for the page.

@app.tool(meta=PAGE)
def add_video(path: str) -> dict:
    """Put a video the person just picked at the end of the film."""
    p = (DATA / path).resolve()
    if not p.is_relative_to(VIDEOS.resolve()) or not p.is_file():
        raise ToolError("This video is not in the folder of Cut.")
    return put(p)


def put(p):
    try:
        info = video.read(p)
    except video.Broken as e:
        raise ToolError(str(e)) from None
    with ONE:
        f = load()
        if not f["name"]:
            f["name"] = re.sub(r"[^\w .-]", "", p.stem)[:60] or "film"
            n = 2
            while (FILMS / f"{f['name']}.json").exists():
                f["name"], n = f"{f['name'].split(' (')[0]} ({n})", n + 1
        f["videos"][p.name] = info | {"path": str(p)}
        if f["clips"]:
            f["before"] = (f["before"] + [f["clips"]])[-100:]
        f["after"] = []
        f["clips"] = f["clips"] + [{"video": p.name, "start": 0.0, "end": info["length"], "volume": 1.0}]
        save(f)
        return shown(f, f"Added {p.name}")


@app.tool(meta=PAGE, annotations=LOOKS)
def strip(name: str) -> dict:
    """The small pictures and the sound of a video, for the timeline."""
    f = load()
    if name not in f["videos"]:
        raise ToolError("This video is not in the film.")
    v = f["videos"][name]
    try:
        return video.strip(v["path"], CACHE / name, v) | {"picture": f"cache/{name}/strip.jpg"}
    except video.Broken as e:
        raise ToolError(str(e)) from None


@app.tool(meta=PAGE, annotations=LOOKS)
def films() -> list[str]:
    """The films made here, the last one first."""
    return [p.stem for p in sorted(FILMS.glob("*.json"), key=lambda p: -p.stat().st_mtime)]


@app.tool(meta=PAGE)
def open_film(name: str = "") -> dict:
    """Open another film, or a new one without a name."""
    with ONE:
        if name and not (FILMS / f"{name}.json").resolve().is_relative_to(FILMS.resolve()):
            raise ToolError("There is no such film.")
        (DATA / "last.txt").write_text(name, "utf-8")
        return shown(load())


if __name__ == "__main__":
    app.run()

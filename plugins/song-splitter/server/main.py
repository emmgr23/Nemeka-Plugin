"""Song Splitter: the voice and the instruments of a song, each on its own, and its notes as MIDI. All on this Mac."""

import json
import os
import shutil
import signal
import subprocess
import sys
import threading
from pathlib import Path

import song as songs
from mcp.server.mcpserver import Context, MCPServer
from mcp.server.mcpserver.exceptions import ToolError
from mcp.types import ToolAnnotations

app = MCPServer("song-splitter")
DATA, TOOLS = Path(os.environ.get("NEMEKA_DATA", ".")).resolve(), Path(os.environ.get("NEMEKA_TOOLS", "."))
SONGS, FILES = DATA / "songs", DATA / "files"
SONGS.mkdir(parents=True, exist_ok=True)
ENGINE = Path(__file__).parent / "engine" / "nemeka_music.py"
SOUNDS = {".mp3", ".m4a", ".wav", ".flac", ".aif", ".aiff", ".aac", ".caf", ".ogg", ".opus", ".mp4", ".mov", ".m4v"}
LOOKS, PAGE = ToolAnnotations(readOnlyHint=True), {"ui": {"visibility": ["app"]}}
STEPS = {"read": "Opening the song", "voice": "Separating the voice", "tracks": "Separating the instruments", "notes": "Writing the notes", "save": "Finding the tempo"}
ONE = threading.RLock()
work = {"song": None, "step": None, "part": 0.0, "midi": True, "program": None, "stopped": False}


def beside(ctx):
    """The folder of the conversation that asks, when there is one."""
    said = (ctx.request_context.meta or {}).get("dev.emmgr.nemeka/folder")
    folder = Path(said).resolve() if said else None
    return folder if folder and folder.is_dir() else None


def last(name=None):
    if name is not None:
        (DATA / "last.txt").write_text(name, "utf-8")
        return name
    p = DATA / "last.txt"
    return p.read_text("utf-8").strip() if p.exists() else ""


def every():
    return sorted((p.parent for p in SONGS.glob("*/song.json") if not p.parent.name.startswith(".")), key=lambda p: -p.stat().st_mtime)


def current(name=""):
    """The song that is named, or the one on the page."""
    all_ = every()
    want = (name or last()).strip().lower()
    for test in (lambda p: p.name.lower() == want, lambda p: want and want in p.name.lower()):
        found = next((p for p in all_ if test(p)), None)
        if found:
            return songs.Song(found)
    if name:
        raise ToolError(f"There is no song “{name}” here. Songs: {', '.join(p.name for p in all_[:20]) or 'none yet'}.")
    if not all_:
        raise ToolError("No song was taken apart yet. Use `split_song` with a song, or the person opens one with the button on the page.")
    return songs.Song(all_[0])


def where(path, folder):
    """The file the model or the person means. A name that is nearly right is enough, when only one fits."""
    p = Path(path.strip())
    if p.is_absolute():
        tries = [p]
    else:
        tries = [b / p for b in (folder, FILES, DATA) if b]
    for t in tries:
        if t.exists():
            return t.resolve()

    def key(s):
        import unicodedata
        return "".join(c for c in unicodedata.normalize("NFKD", s).lower() if c.isalnum())
    if folder:
        near = [x for x in folder.iterdir() if not x.name.startswith(".") and (key(x.name) == key(p.name) or (x.suffix.lower() in SOUNDS and key(x.stem) == key(p.stem)))]
        if len(near) == 1:
            return near[0]
        there = [x.name for x in sorted(folder.iterdir()) if x.suffix.lower() in SOUNDS or x.name.endswith(" tracks")][:12]
        raise ToolError(f"There is no “{p.name}” in the folder of the conversation. " + (f"Sounds there: {', '.join(there)}." if there else "There is no sound there."))
    raise ToolError(f"There is no “{p.name}” I may open. The person adds the song to the conversation, or opens it with the button on the page.")


def take_apart(source, midi, say=lambda text, part: None):
    """Runs the engine in its own process: stopping it stops everything, and its memory is given back."""
    with ONE:
        if work["song"]:
            raise ToolError(f"It is already working on {work['song']}. One song at a time.")
        name = songs.plain(source.stem)
        work.update(song=name, step="read", part=0.0, midi=midi, program=None, stopped=False)
    out = SONGS / ".making" / name
    shutil.rmtree(out.parent, ignore_errors=True)
    out.parent.mkdir(parents=True)
    done = why = None
    try:
        p = subprocess.Popen([sys.executable, str(ENGINE), "work", "--models", str(TOOLS), "--song", str(source), "--out", str(out), "--name", name, "--midi", "1" if midi else "0"],
                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, start_new_session=True,
                             # Its compiled Python is kept: the libraries open twice as fast the next time.
                             env={**{k: v for k, v in os.environ.items() if k != "PYTHONDONTWRITEBYTECODE"}, "PYTHONPYCACHEPREFIX": str(DATA / ".cache" / "pyc"), "TOKENIZERS_PARALLELISM": "false"})
        work["program"] = p
        for line in p.stdout:
            try:
                m = json.loads(line)
            except ValueError:
                continue
            done, why = m.get("done", done), m.get("error", why)
            if m.get("step") in STEPS:
                work.update(step=m["step"], part=float(m.get("part") or 0))
                say(STEPS[m["step"]], work["part"])
        p.wait()
        if work["stopped"]:
            raise ToolError("The person stopped it. Nothing was made.")
        if why or not done:
            raise ToolError(why or "The engine stopped without a word. Close a big app and try again.")
        done.update(song=name, source=songs.mark(source), asked=midi)
        (out / "song.json").write_text(json.dumps(done, ensure_ascii=False), "utf-8")
        s = songs.adopt(out, SONGS)
        last(s.folder.name)
        return s
    finally:
        work.update(song=None, step=None, program=None)
        shutil.rmtree(out.parent, ignore_errors=True)


@app.tool()
async def split_song(path: str, ctx: Context, without: list[str] | None = None, midi: bool = True) -> str:
    """Take a song apart: the voice, the bass, the drums and the other instruments, each on its own track, and its notes as MIDI. `path` is the song, or its “… tracks” folder made before (nothing is computed again). `without` is what the person wants removed: voice, bass, drums, rest (every other instrument). “Only the drums” is ["voice", "bass", "rest"]. `midi` false when they only want the sound. It takes one to a few minutes."""
    import anyio
    folder = beside(ctx)
    source = where(path, folder)
    try:
        gone = songs.stems(without)
        said = {"text": "", "at": 0.0}

        def go():
            if source.is_dir():
                same = next((songs.Song(p) for p in every() if f"{p.name} tracks" == source.name), None)
                return same or songs.adopt(source, SONGS)
            mine = songs.mark(source)
            for p in every():
                old = songs.Song(p)
                if old.sheet.get("source") == mine and (not midi or old.midi or old.sheet.get("asked")):
                    return old
            return take_apart(source, midi, lambda text, part: said.update(text=f"{text} {round(part * 100)} %", at=part))
        result = {}

        async def run():
            result["song"] = await anyio.to_thread.run_sync(go)
        async with anyio.create_task_group() as g:
            async def tell():
                n, before = 0, ""
                while "song" not in result:
                    if said["text"] != before:
                        n, before = n + 1, said["text"]
                        await ctx.report_progress(n, message=before)
                    await anyio.sleep(1)
            g.start_soon(tell)
            await run()
        s = result["song"]
        last(s.folder.name)
        note = ""
        try:
            s.left(gone)
        except songs.Wrong as e:
            gone, note = [], f" Nothing was turned off. {e}"
        s.set(off=gone)
        given = None
        if folder:
            given = source if source.is_dir() else place(s, folder)
            if gone:
                keep(s, given)
        return s.said(given.name if given else None) + note
    except* songs.Wrong as e:
        raise ToolError(str(e.exceptions[0])) from None
    except* ToolError as e:
        raise ToolError(str(e.exceptions[0])) from None


def place(s, folder):
    """Its folder in the conversation: the one already there, or a new one."""
    there = next((p for p in sorted(folder.glob("* tracks*")) if p.is_dir() and p.name.startswith(s.name + " tracks")), None)
    return there or songs.deliver(s, folder)


def keep(s, folder):
    """The mix and its MIDI, next to the tracks."""
    made = [s.mix()]
    if (m := s.mixed_midi()) and m != s.midi:
        made.append(m)
    for f in made:
        songs.clone(f, folder / f.name)
    return made


@app.tool()
def change_mix(ctx: Context, without: list[str] | None = None, volumes: dict[str, float] | None = None, song: str = "") -> str:
    """Choose what is heard in a song already taken apart, and save it as one sound file and one MIDI. `without` is always the WHOLE list of what must be out: voice, bass, drums, rest; an empty list brings everything back. `volumes` goes from 0 to 1, like {"bass": 0.5}. It takes a second."""
    s = current(song)
    try:
        if without is not None:
            s.left(songs.stems(without))
        s.set(off=songs.stems(without) if without is not None else None, volume=None if volumes is None else {songs.stems(k)[0]: v for k, v in volumes.items()})
        last(s.folder.name)
        folder = beside(ctx)
        there = place(s, folder) if folder else None
        made = keep(s, there) if there else [s.mix(), s.mixed_midi()]
        return f"{s.label()}. Saved: {', '.join(f.name for f in made if f)}" + (f", in “{there.name}”, in the folder of the conversation." if there else ". The person saves it with the button on the page.")
    except songs.Wrong as e:
        raise ToolError(str(e)) from None


@app.tool(annotations=LOOKS)
def look_at_song(song: str = "") -> str:
    """What is in a song: its tracks, what is on, its tempo, its key, its notes when it is short, and the other songs here."""
    s = current(song)
    others = [p.name for p in every() if p != s.folder]
    return s.said() + (f" Other songs here: {', '.join(others[:20])}." if others else "")


# Only for the page.

@app.tool(annotations=LOOKS, meta=PAGE)
def state(song: str = "") -> dict:
    """The song on the page, and what is being done."""
    try:
        s = current(song).shown()
    except ToolError:
        s = None
    return {"song": s, "songs": [p.name for p in every()], "work": progress()}


@app.tool(annotations=LOOKS, meta=PAGE)
def progress() -> dict:
    """How far the work is."""
    steps = [k for k in STEPS if k != "read" and (work["midi"] or k not in ("notes", "save"))]
    return {"song": work["song"], "step": work["step"], "part": work["part"], "steps": [{"id": k, "text": STEPS[k]} for k in steps]}


@app.tool(meta=PAGE)
async def open_song(path: str) -> dict:
    """Take apart a song the person just picked."""
    import anyio
    p = (DATA / path).resolve()
    if not p.is_relative_to(DATA) or not p.is_file():
        raise ToolError("This song is not in the folder of the plugin.")
    try:
        s = await anyio.to_thread.run_sync(lambda: take_apart(p, True))
    except songs.Wrong as e:
        raise ToolError(str(e)) from None
    p.unlink(missing_ok=True)
    return s.shown()


@app.tool(meta=PAGE)
def choose(song: str) -> dict:
    """Show another song."""
    s = current(song)
    last(s.folder.name)
    return s.shown()


@app.tool(meta=PAGE)
def set_mix(off: list[str], volume: dict[str, float]) -> dict:
    """The switches and the volumes of the page."""
    s = current()
    s.set(off=off, volume=volume)
    return {"label": s.label(), "silent": all(v <= 0 for v in s.gains.values())}


@app.tool(annotations=LOOKS, meta=PAGE)
def notes(song: str = "") -> dict:
    """The notes, to draw them."""
    s = current(song)
    return songs.notes(s.midi) if s.midi else {"length": 0, "tracks": []}


@app.tool(meta=PAGE)
def hear_notes() -> dict:
    """The notes played by the instruments of this Mac, one file per track of the song."""
    s = current()
    if not s.midi:
        raise ToolError("This song has no notes.")
    names, out = [x["name"] for x in s.lanes], {}
    own = [n for n in ("Bass", "Drums") if n in names]
    rest = next((n for n in ("Everything else", "Instrumental") if n in names), names[0])
    import play
    (s.folder / "notes").mkdir(exist_ok=True)
    for lane in {*own, rest}:
        to = s.folder / "notes" / f"{lane}.wav"
        none = to.with_suffix(".none")
        if not to.exists() and not none.exists() and not play.render(s.midi, to, lambda part: (part == lane) if lane in own else part not in own):
            none.touch()
        if to.exists():
            out[lane] = f"notes/{to.name}"
    return {"files": out}


@app.tool(meta=PAGE)
def save_mix(midi: bool = False) -> dict:
    """The mix, or its MIDI, as one file to give back."""
    s = current()
    try:
        f = s.mixed_midi() if midi else s.mix()
    except songs.Wrong as e:
        raise ToolError(str(e)) from None
    if not f:
        raise ToolError("There are no notes left in this mix.")
    return {"file": str(f.relative_to(DATA)), "name": f.name if midi else f"{s.name}, {f.stem[0].lower() + f.stem[1:]}.wav"}


@app.tool(meta=PAGE)
def stop() -> dict:
    """Stop the work."""
    p = work["program"]
    if p and p.poll() is None:
        work["stopped"] = True
        try:
            os.killpg(p.pid, signal.SIGKILL)
        except OSError:
            p.kill()
    return progress()


@app.tool(annotations=ToolAnnotations(destructiveHint=True), meta=PAGE)
def forget_song(song: str) -> dict:
    """Remove a song from the plugin. What is in the conversations stays."""
    s = current(song)
    shutil.rmtree(s.folder)
    last("")
    return state()


def settle():
    """The songs taken apart before this plugin existed: Nemeka left a copy of them."""
    kept = SONGS / ".before"
    for f in sorted(kept.iterdir()) if kept.is_dir() else []:
        try:
            s = songs.adopt(f, SONGS)
            last(s.folder.name)
        except Exception as e:
            print(f"{f.name}: {e}", file=sys.stderr)
    shutil.rmtree(kept, ignore_errors=True)
    shutil.rmtree(SONGS / ".making", ignore_errors=True)


if __name__ == "__main__":
    threading.Thread(target=settle, daemon=True).start()
    app.run()

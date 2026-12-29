"""What ffmpeg knows how to do: read a video, find its silences, take a picture, make the film."""

import json
import re
import subprocess
from pathlib import Path

import imageio_ffmpeg

FFMPEG = imageio_ffmpeg.get_ffmpeg_exe()


class Broken(Exception):
    """ffmpeg refused, with its own words."""


def run(*arguments, seconds=600, fed=None):
    r = subprocess.run([FFMPEG, "-hide_banner", "-nostdin", *map(str, arguments)], input=fed, capture_output=True, timeout=seconds)
    said = r.stderr.decode("utf-8", "replace")
    if r.returncode:
        lines = [x for x in said.splitlines() if x.strip()]
        raise Broken(lines[-1] if lines else "ffmpeg stopped.")
    return r.stdout, said


def read(path):
    """Its length, size, pictures per second, and whether it has sound."""
    r = subprocess.run([FFMPEG, "-hide_banner", "-nostdin", "-i", str(path)], capture_output=True, timeout=60)
    said = r.stderr.decode("utf-8", "replace")
    length = re.search(r"Duration: (\d+):(\d+):(\d+(?:\.\d+)?)", said)
    picture = re.search(r"Stream #.*Video:.*?(\d{2,5})x(\d{2,5})", said)
    if not length or not picture:
        raise Broken("This file is not a video that can be read.")
    h, m, s = length.groups()
    width, height = int(picture[1]), int(picture[2])
    turned = re.search(r"displaymatrix: rotation of (-?\d+(?:\.\d+)?) degrees", said)
    if turned and abs(round(float(turned[1]))) % 180 == 90:
        width, height = height, width
    fps = re.search(r"(\d+(?:\.\d+)?) fps", said)
    return {"length": round(int(h) * 3600 + int(m) * 60 + float(s), 3), "width": width, "height": height,
            "fps": min(float(fps[1]), 60.0) if fps else 30.0, "sound": "Audio:" in said}


def silences(path, start, end, quieter=-35.0, longer=0.6):
    """The quiet passages between two moments of a video, in its own time."""
    _, said = run("-ss", start, "-to", end, "-i", path, "-vn", "-af", f"silencedetect=noise={quieter}dB:d={longer}", "-f", "null", "-")
    out, begin = [], None
    for kind, at in re.findall(r"silence_(start|end): (-?\d+(?:\.\d+)?)", said):
        at = max(0.0, float(at)) + start
        if kind == "start":
            begin = at
        elif begin is not None:
            out.append((begin, min(at, end)))
            begin = None
    if begin is not None:
        out.append((begin, end))
    return out


def picture(path, at, height=480, width=None):
    """One picture, as JPEG. With a width, always that size, black around."""
    fit = f"scale={width}:{height}:force_original_aspect_ratio=decrease,pad={width}:{height}:-1:-1:black,setsar=1" if width else f"scale=-2:{height}"
    out, _ = run("-ss", max(0, at), "-i", path, "-frames:v", 1, "-vf", fit, "-f", "image2pipe", "-c:v", "mjpeg", "-q:v", 4, "-", seconds=60)
    if not out:
        raise Broken("There is no picture at that moment.")
    return out


def board(pictures, row):
    """Several pictures of one size on a single one, from left to right."""
    out, _ = run("-f", "image2pipe", "-c:v", "mjpeg", "-i", "-", "-frames:v", 1, "-vf", f"tile={row}x{-(-len(pictures) // row)}:padding=4", "-f", "image2pipe", "-c:v", "mjpeg", "-q:v", 4, "-", seconds=60, fed=b"".join(pictures))
    return out


def colours(pictures):
    """The average colour of each picture, "#rrggbb": a model that sees no picture still knows where something changes."""
    out, _ = run("-f", "image2pipe", "-c:v", "mjpeg", "-i", "-", "-vf", "scale=1:1:flags=area,format=rgb24", "-f", "rawvideo", "-", seconds=60, fed=b"".join(pictures))
    return ["#" + out[i:i + 3].hex() for i in range(0, len(out) - 2, 3)]


def strip(path, to, info, height=54, most=240):
    """One wide picture made of small ones, and the shape of the sound. Made once, kept beside the video."""
    to = Path(to)
    if (to / "strip.json").exists():
        return json.loads((to / "strip.json").read_text("utf-8"))
    to.mkdir(parents=True, exist_ok=True)
    every = max(0.5, info["length"] / most)
    count = max(1, int(info["length"] / every))
    width = max(2, round(info["width"] * height / info["height"] / 2) * 2)
    columns = 40
    run("-i", path, "-an", "-vf", f"fps=1/{every},scale={width}:{height},tile={columns}x{-(-count // columns)}", "-frames:v", 1, "-q:v", 5, "-y", to / "strip.jpg")
    sound = []
    if info["sound"]:
        raw, _ = run("-i", path, "-vn", "-ac", 1, "-ar", 2000, "-f", "u8", "-")
        step = max(1, len(raw) // 1600)
        sound = [max(abs(b - 128) for b in raw[i:i + step]) for i in range(0, len(raw), step)]
        top = max(sound) or 1
        sound = [round(v * 100 / top) for v in sound]
    out = {"every": every, "count": count, "columns": columns, "width": width, "height": height, "sound": sound}
    (to / "strip.json").write_text(json.dumps(out), "utf-8")
    return out


def make(clips, files, size, fps, to, tell):
    """The film. `tell` gets how far it is, from 0 to 1."""
    width, height = size
    inputs, chain, joined = [], [], ""
    for n, c in enumerate(clips):
        inputs += ["-ss", c["start"], "-to", c["end"], "-i", files[c["video"]]["path"]]
        chain.append(f"[{n}:v:0]scale={width}:{height}:force_original_aspect_ratio=decrease,pad={width}:{height}:-1:-1:black,setsar=1,fps={fps},format=yuv420p,setpts=PTS-STARTPTS[v{n}]")
        length = c["end"] - c["start"]
        # A piece without sound gets a silence of its own length: otherwise the rest would slide.
        source = f"[{n}:a:0]volume={c['volume']}," if files[c["video"]]["sound"] else f"anullsrc=r=48000:cl=stereo,atrim=0:{length},"
        chain.append(f"{source}aresample=48000,aformat=channel_layouts=stereo,apad,atrim=0:{length},asetpts=PTS-STARTPTS[a{n}]")
        joined += f"[v{n}][a{n}]"
    chain.append(f"{joined}concat=n={len(clips)}:v=1:a=1[v][a]")
    total = sum(c["end"] - c["start"] for c in clips)
    p = subprocess.Popen([FFMPEG, "-hide_banner", "-nostdin", "-y", "-progress", "pipe:1", "-nostats", "-loglevel", "error", *map(str, inputs), "-filter_complex", ";".join(chain),
                          "-map", "[v]", "-map", "[a]", "-c:v", "libx264", "-preset", "veryfast", "-crf", "19", "-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart", str(to)],
                         stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    with p:
        for line in p.stdout:
            if line.startswith("out_time_us=") and line[12:].strip().lstrip("-").isdigit():
                tell(min(1.0, max(0, int(line[12:])) / 1_000_000 / total))
        said = p.stderr.read()
    if p.returncode:
        raise Broken((said.strip().splitlines() or ["ffmpeg stopped."])[-1])
    tell(1.0)

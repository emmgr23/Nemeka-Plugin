"""Builds a plugin from its source, starts it locked, and packs it. With no key of any kind.

On Linux, because GitHub lends few Macs and gives up after a quarter of an hour without one. What people get is
built for the Mac all the same; a twin of it starts here. `OnlyMac` when that cannot be: then, and only then, a Mac.
What comes out: `out/<id>-<version>.mcpb` and `out/result.json`.
"""

import json
import os
import shutil
import stat
import subprocess
import sys
import zipfile
from pathlib import Path

import cage
import plugin

# The one of Nemeka: a package that has nothing ready for it would not install there either.
PYTHON = os.environ.get("PLUGIN_PYTHON", "3.15")
HERE = sys.platform == "darwin"  # On a Mac, the twin is the plugin itself.
MAC = "aarch64-apple-darwin"
ZIG = ["uvx", "-q", "--from", "cargo-zigbuild==0.25.1", "--with", "ziglang==0.17.1", "cargo-zigbuild", "zigbuild", "--target", MAC]


class OnlyMac(Exception):
    """Nothing wrong with it, but Linux cannot build it or start it."""


def cargo(command, folder, target, linux):
    """The one program it makes. `linux` when a failure may come from Linux and not from the plugin."""
    r = subprocess.run([*command, "--release"], cwd=folder, capture_output=True, text=True, timeout=1500, env={**os.environ, "CARGO_TARGET_DIR": str(target)})
    if r.returncode:
        errors = [x for x in r.stderr.splitlines() if x.startswith("error")]
        # A linker or a build script that wants the Mac: not a fault in the code.
        if linux and any(x.startswith(("error: linking with", "error: failed to run custom build command")) for x in errors):
            raise OnlyMac(" ".join(errors[:2])[:300])
        raise plugin.Wrong("It does not build. " + " ".join(errors[:3])[:300])
    made = [p for p in (target / (MAC if MAC in command else ".") / "release").iterdir() if p.is_file() and os.access(p, os.X_OK) and p.suffix == ""]
    if len(made) != 1:
        raise plugin.Wrong("Cargo must make exactly one program.")
    return made[0]


def packages(m, env, *more):
    """Ready-made packages only: building one would run its code here, outside the cage."""
    if not m["requirements"]:
        return ""
    r = subprocess.run(["uv", "pip", "install", "-q", "--only-binary", ":all:", "-p", str(env), *more, *m["requirements"]], capture_output=True, text=True, timeout=900,
                       env={**os.environ, "MACOSX_DEPLOYMENT_TARGET": "26.0"})
    return r.stderr.strip()[-300:] or "uv said nothing." if r.returncode else ""


def program(folder, m, work):
    """The program to start, and the folders it may read."""
    folder = Path(os.path.realpath(folder))
    if m["program"] == "binary":
        twin = folder / m["entry"]
        if (folder / "Cargo.toml").is_file():
            if not HERE:
                subprocess.run(["rustup", "target", "add", MAC], cwd=folder, capture_output=True, timeout=300, check=True)
            made = cargo(["cargo", "build"] if HERE else ZIG, folder, work / "target", linux=not HERE)
            twin.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(made, twin)
            if not HERE:
                twin = cargo(["cargo", "build"], folder, work / "twin", linux=True)
        elif not twin.is_file():
            raise plugin.Wrong(f"The program “{m['entry']}” is not there, and there is no Cargo.toml to build it from.")
        elif not HERE:
            raise OnlyMac("Its program is already built, for the Mac.")
        (folder / m["entry"]).chmod(0o755)
        return [str(twin)] + [a.replace("${__dirname}", str(folder)) for a in m["arguments"]], [] if HERE else [str(work / "twin")]
    env = work / "env"
    subprocess.run(["uv", "venv", "-q", "--python", PYTHON, str(env)], check=True, timeout=300)
    lacks = packages(m, env) if HERE else packages(m, env, "--python-platform", MAC, "--target", str(work / "mac"))
    if lacks:
        raise plugin.Wrong("Its Python packages could not be installed on a Mac. " + lacks)
    if not HERE and packages(m, env):
        raise OnlyMac("Its Python packages only exist for the Mac.")
    python = env / "bin/python"
    base = Path(os.path.realpath(python)).parent.parent
    return [str(python), "-u", str(folder / m["entry"])], [os.path.realpath(env), str(base)]


def pack(folder, m, to):
    """A package that is the same, byte for byte, each time it is made from the same files."""
    folder = Path(folder)
    with zipfile.ZipFile(to, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        for p in plugin.files(folder):
            name = str(p.relative_to(folder))
            info = zipfile.ZipInfo(name, (2026, 1, 1, 0, 0, 0))
            run = name == m["entry"] and m["program"] == "binary"
            info.external_attr = (stat.S_IFREG | (0o755 if run else 0o644)) << 16
            info.compress_type = zipfile.ZIP_DEFLATED
            z.writestr(info, p.read_bytes())


def weigh(*folders):
    """What it takes on a Mac, with its packages: the package alone says much less."""
    return sum(p.lstat().st_size for f in folders for p in Path(f).rglob("*") if p.is_file() and not p.is_symlink())


def build(source, m, out):
    out = Path(out)
    work = out / "work"
    shutil.rmtree(work, ignore_errors=True)
    work.mkdir(parents=True)
    try:
        start, runtime = program(source, m, Path(os.path.realpath(work)))
        try:
            found = cage.tools(start, os.path.realpath(source), runtime, m)
        except RuntimeError as e:
            raise plugin.Wrong(f"It does not start in its locked space. {e}") from None
        file = out / f"{m['id']}-{m['version']}.mcpb"
        pack(source, m, file)
        return file, [t["name"] for t in found], weigh(source, work / ("env" if HERE else "mac"))
    finally:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    out = Path("out")
    m = json.loads((out / "plugin.json").read_text("utf-8"))
    try:
        file, tools, installed = build(out / "source", m, out)
        (out / "result.json").write_text(json.dumps({"file": file.name, "tools": tools, "installed": installed}), "utf-8")
        print(f"{m['id']} {m['version']}: starts locked, {len(tools)} tool(s).")
    except OnlyMac as e:
        (out / "mac.txt").write_text(str(e), "utf-8")
        print(f"It needs a Mac. {e}")
    except plugin.Wrong as e:
        (out / "wrong.txt").write_text(str(e), "utf-8")
        print(e)
        sys.exit(1)

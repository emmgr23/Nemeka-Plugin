"""Builds a plugin from its source, starts it locked, and packs it. On a Mac, with no key of any kind.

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


def program(folder, m, work):
    """The program to start, and the folders it may read."""
    folder = Path(os.path.realpath(folder))
    if m["program"] == "binary":
        if (folder / "Cargo.toml").is_file():
            r = subprocess.run(["cargo", "build", "--release"], cwd=folder, capture_output=True, text=True, timeout=1500, env={**os.environ, "CARGO_TARGET_DIR": str(work / "target")})
            if r.returncode:
                errors = [x for x in r.stderr.splitlines() if x.startswith("error")]
                raise plugin.Wrong("It does not build. " + " ".join(errors[:3])[:300])
            made = [p for p in (work / "target/release").iterdir() if p.is_file() and os.access(p, os.X_OK) and p.suffix == ""]
            if len(made) != 1:
                raise plugin.Wrong("Cargo must make exactly one program.")
            (folder / m["entry"]).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(made[0], folder / m["entry"])
        if not (folder / m["entry"]).is_file():
            raise plugin.Wrong(f"The program “{m['entry']}” is not there, and there is no Cargo.toml to build it from.")
        (folder / m["entry"]).chmod(0o755)
        return [str(folder / m["entry"])] + [a.replace("${__dirname}", str(folder)) for a in m["arguments"]], []
    env = work / "env"
    subprocess.run(["uv", "venv", "-q", "--python", PYTHON, str(env)], check=True, timeout=300)
    if m["requirements"]:
        # Ready-made packages only: building one would run its code here, outside the cage.
        r = subprocess.run(["uv", "pip", "install", "-q", "--only-binary", ":all:", "-p", str(env), *m["requirements"]], capture_output=True, text=True, timeout=900)
        if r.returncode:
            raise plugin.Wrong("Its Python packages could not be installed. " + r.stderr.strip()[-300:])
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
        return file, [t["name"] for t in found], weigh(source, work / "env")
    finally:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    out = Path("out")
    m = json.loads((out / "plugin.json").read_text("utf-8"))
    try:
        file, tools, installed = build(out / "source", m, out)
        (out / "result.json").write_text(json.dumps({"file": file.name, "tools": tools, "installed": installed}), "utf-8")
        print(f"{m['id']} {m['version']}: starts locked, {len(tools)} tool(s).")
    except plugin.Wrong as e:
        (out / "wrong.txt").write_text(str(e), "utf-8")
        print(e)
        sys.exit(1)

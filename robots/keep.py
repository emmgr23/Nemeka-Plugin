"""Writes the page of a community plugin that passed. Runs nothing of it: it only reads.

Gives back, on the standard output, what the issue should say.
"""

import datetime
import hashlib
import json
import shutil
import sys
import zipfile
from pathlib import Path

import plugin

REPO = "emmgr23/Nemeka-Plugin"


def picture(package, path, to):
    with zipfile.ZipFile(package) as z:
        info = z.getinfo(path)
        if info.file_size > 5_000_000:
            raise plugin.Wrong(f"“{path}” is larger than 5 MB.")
        data = z.read(path)
    if not data.startswith((b"\x89PNG", b"\xff\xd8\xff")):
        raise plugin.Wrong(f"“{path}” is not a PNG or JPEG picture.")
    to.parent.mkdir(parents=True, exist_ok=True)
    to.write_bytes(data)


def keep(out, root="."):
    out, root = Path(out), Path(root)
    claimed = json.loads((out / "plugin.json").read_text("utf-8"))
    built = json.loads((out / "result.json").read_text("utf-8"))
    package, installed = out / built["file"], built.get("installed")
    # THE PACKAGE IS WHAT PEOPLE GET: what the store shows is read from it, not from what the build said.
    with zipfile.ZipFile(package) as z:
        for n in z.namelist():
            plugin.inside(n)
        m = plugin.manifest(z.read("manifest.json").decode("utf-8"))
    if m["version"] != claimed["version"] or claimed["id"].split(".")[-1] != m["id"].split(".")[-1]:
        raise plugin.Wrong("The package is not the plugin that was read.")
    page = root / "community" / f"{claimed['id']}.json"
    before = json.loads(page.read_text("utf-8")) if page.exists() else {}
    if before and before["by"].lower() != claimed["by"].lower():
        raise plugin.Wrong("This name belongs to someone else.")
    today = datetime.date.today().isoformat()
    tag = f"{claimed['id']}-{m['version']}"
    icon = f"icons/{claimed['id']}{Path(m['icon']).suffix.lower()}"
    picture(package, m["icon"], root / icon)
    pictures = []
    for n, p in enumerate(m["pictures"][:4]):
        pictures.append(f"pictures/{claimed['id']}-{n + 1}{Path(p).suffix.lower()}")
        picture(package, p, root / pictures[-1])
    entry = {
        "id": claimed["id"], "name": m["name"], "by": claimed["by"], "official": False, "summary": m["summary"], "about": m["about"],
        "icon": icon, "pictures": pictures, "source": claimed["source"], "address": claimed["address"], "commit": claimed["commit"], "license": m["license"],
        "version": m["version"], "nemeka": m["nemeka"], "file": f"https://github.com/{REPO}/releases/download/{tag}/{tag}.mcpb",
        "sha256": hashlib.sha256(package.read_bytes()).hexdigest(), "size": package.stat().st_size,
        "installed": installed if isinstance(installed, int) and 0 < installed < 20_000_000_000 else None,
        "permissions": m["permissions"], "devices": m["devices"], "first": before.get("first", today), "published": today,
    }
    page.parent.mkdir(exist_ok=True)
    page.write_text(json.dumps(entry, ensure_ascii=False, indent=1) + "\n", "utf-8")
    final = out / f"{tag}.mcpb"
    if package != final:
        shutil.copy2(package, final)
    return entry, tag


if __name__ == "__main__":
    try:
        entry, tag = keep("out")
        Path("out/tag.txt").write_text(tag, "utf-8")
        print(f"**{entry['name']} {entry['version']}** is in the store.\n\nIt was built from your public code ({entry['commit'][:7]}), started locked, and checked. "
              "Nemeka shows it within the hour.\n\nFor the next version, change `version` in `manifest.json` and push. The robot looks every night.")
    except plugin.Wrong as e:
        Path("out/wrong.txt").write_text(str(e), "utf-8")
        print(e)
        sys.exit(1)

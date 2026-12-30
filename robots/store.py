"""Makes `site/store.json`, the one file Nemeka reads, and the pictures beside it."""

import datetime
import json
import shutil
import sys
import urllib.request
from pathlib import Path

SHOWN = ["id", "name", "by", "official", "summary", "about", "icon", "pictures", "source", "license", "version", "nemeka", "file", "sha256", "size", "installed",
         "signature", "permissions", "devices", "suits", "published"]


def downloads(repo="emmgr23/Nemeka-Plugin"):
    """How many times each file was taken, from the counters of GitHub."""
    out = {}
    for page in range(1, 11):
        try:
            with urllib.request.urlopen(f"https://api.github.com/repos/{repo}/releases?per_page=100&page={page}", timeout=30) as a:
                found = json.load(a)
        except Exception:
            break
        for r in found:
            for f in r["assets"]:
                name = f["name"].rsplit("-", 1)[0]
                out[name] = out.get(name, 0) + f["download_count"]
        if len(found) < 100:
            break
    return out


def make(root=".", to="site", counts=None):
    root, to = Path(root), Path(to)
    shutil.rmtree(to, ignore_errors=True)
    to.mkdir(parents=True)
    counts = counts or {}
    away = json.loads((root / "withdrawn.json").read_text("utf-8")) if (root / "withdrawn.json").exists() else []
    hidden = {w["id"] for w in away if not w.get("upTo")}
    ours = [json.loads(p.read_text("utf-8")) for p in sorted(root.glob("plugins/*/store.json"))]
    theirs = [json.loads(p.read_text("utf-8")) for p in sorted(root.glob("community/*.json"))]
    # The first ones shown: ours, then the most used, then the newest.
    theirs.sort(key=lambda e: e["published"], reverse=True)
    theirs.sort(key=lambda e: -counts.get(e["id"], 0))
    plugins = []
    for e in ours + theirs:
        if e["id"] in hidden:
            continue
        line = {k: e[k] for k in SHOWN if e.get(k) not in (None, [], "")}
        line.setdefault("permissions", {})
        if counts.get(e["id"]):
            line["downloads"] = counts[e["id"]]
        plugins.append(line)
        for picture in [e.get("icon")] + e.get("pictures", []):
            if picture and not picture.startswith("https://"):
                (to / picture).parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(root / picture, to / picture)
    store = {"format": 1, "made": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"), "plugins": plugins,
             "withdrawn": [{k: w[k] for k in ("id", "why", "upTo") if k in w} for w in away]}
    (to / "store.json").write_text(json.dumps(store, ensure_ascii=False, separators=(",", ":")), "utf-8")
    return store


if __name__ == "__main__":
    s = make(counts=downloads() if "--count" in sys.argv else None)
    print(f"{len(s['plugins'])} plugin(s), {len(s['withdrawn'])} withdrawn.")

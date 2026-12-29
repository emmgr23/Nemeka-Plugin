"""Which community plugins have a new version? Prints a list for the workflow."""

import json
import urllib.request
from pathlib import Path

import look


def number(version):
    head, _, pre = version.partition("-")
    return [int(n) for n in head.split(".")] + [0] * (4 - len(head.split("."))), not pre, pre


def news(root="."):
    out = []
    for p in sorted(Path(root).glob("community/*.json")):
        kept = json.loads(p.read_text("utf-8"))
        owner, repo, ref, folder = look.link(kept["address"])
        url = f"https://raw.githubusercontent.com/{owner}/{repo}/{ref or 'HEAD'}/{folder + '/' if folder else ''}manifest.json"
        try:
            with urllib.request.urlopen(url, timeout=20) as a:
                version = json.load(a)["version"]
            if number(version) > number(kept["version"]):
                out.append(kept["id"])
        except Exception:
            continue  # Gone, or not readable tonight: what is in the store stays.
    return out


if __name__ == "__main__":
    print(json.dumps(news()))

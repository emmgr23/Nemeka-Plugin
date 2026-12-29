"""A link was shared: is it a plugin, is it theirs, is anything missing?

Runs nothing of the plugin. Reads the issue from GitHub by its number, never from a shell line.
Writes `out/plugin.json`, and the folder to build in `out/source`.
"""

import datetime
import json
import os
import re
import shutil
import subprocess
import sys
import urllib.request
from pathlib import Path

import plugin

API = "https://api.github.com"


def ask(path):
    r = urllib.request.Request(API + path, headers={"Accept": "application/vnd.github+json", "User-Agent": "Nemeka-Plugin"})
    if os.environ.get("GH_TOKEN"):
        r.add_header("Authorization", "Bearer " + os.environ["GH_TOKEN"])
    with urllib.request.urlopen(r, timeout=30) as a:
        return json.load(a)


def link(text):
    """(owner, repo, ref or None, folder) of a GitHub address."""
    found = re.search(r"github\.com/([A-Za-z0-9-]+)/([A-Za-z0-9._-]+)(?:/tree/([A-Za-z0-9._-]+)(?:/([A-Za-z0-9._/-]*))?)?", text or "")
    if not found:
        raise plugin.Wrong("This is not a GitHub link. It looks like github.com/someone/their-plugin.")
    owner, repo, ref, folder = found.groups()
    folder = (folder or "").strip("/")
    if folder:
        plugin.inside(folder)
    return owner, re.sub(r"\.git$", "", repo), ref, folder


def field(body, label):
    """One answer of an issue form: the lines under “### label”."""
    part = re.search(rf"^### {re.escape(label)}\s*\n+(.*?)(?=\n### |\Z)", body or "", re.S | re.M)
    return part.group(1).strip() if part else ""


def theirs(owner, repo, who):
    """The project is public, and belongs to the person who shares it."""
    try:
        info = ask(f"/repos/{owner}/{repo}")
    except Exception:
        raise plugin.Wrong("Nothing could be read there. Is the project public?") from None
    if info.get("private"):
        raise plugin.Wrong("The project is not public.")
    if info["owner"]["login"].lower() == who.lower():
        return
    if info["owner"]["type"] == "Organization":
        try:
            ask(f"/orgs/{owner}/public_members/{who}")
            return
        except ValueError:
            return  # 204, no body: a public member.
        except Exception:
            pass
    raise plugin.Wrong(f"This project belongs to {info['owner']['login']}. Only its owner can share it.")


def old_enough(who):
    made = datetime.datetime.fromisoformat(ask(f"/users/{who}")["created_at"].replace("Z", "+00:00"))
    if (datetime.datetime.now(datetime.timezone.utc) - made).days < 30:
        raise plugin.Wrong("Your GitHub account is less than thirty days old. Come back in a few weeks, nothing is lost.")


def not_too_many(who, community):
    today = datetime.date.today().isoformat()
    kept = [json.loads(p.read_text("utf-8")) for p in Path(community).glob("*.json")]
    if sum(1 for k in kept if k["by"].lower() == who.lower() and k.get("first") == today) >= 3:
        raise plugin.Wrong("Three new plugins a day at most. Share this one tomorrow.")


def fetch(owner, repo, ref, folder, to):
    """One precise version of its public code, without its history."""
    whole = Path(to).with_name("whole")
    shutil.rmtree(whole, ignore_errors=True)
    r = subprocess.run(["git", "clone", "--depth", "1", "--no-tags", *(["--branch", ref] if ref else []), "--", f"https://github.com/{owner}/{repo}.git", str(whole)],
                       capture_output=True, text=True, timeout=300, env={**os.environ, "GIT_TERMINAL_PROMPT": "0"})
    if r.returncode:
        raise plugin.Wrong("Its code could not be read. Is the project public, and the branch right?")
    commit = subprocess.run(["git", "-C", str(whole), "rev-parse", "HEAD"], capture_output=True, text=True).stdout.strip()
    source = whole / folder if folder else whole
    if not source.is_dir() or not source.resolve().is_relative_to(whole.resolve()):
        raise plugin.Wrong(f"There is no folder “{folder}” in this project.")
    shutil.rmtree(to, ignore_errors=True)
    Path(to).mkdir(parents=True)
    for p in plugin.files(source):
        where = Path(to) / p.relative_to(source)
        where.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(p, where)
    shutil.rmtree(whole, ignore_errors=True)
    return commit


def known_holes(packages):
    """The known holes of its Python packages, from osv.dev."""
    asked = [(m.group(1), m.group(2)) for m in (re.match(r"^([A-Za-z0-9._-]+)(?:\[.*\])?==([^;,\s]+)$", p) for p in packages) if m]
    if not asked:
        return []
    body = json.dumps({"queries": [{"package": {"name": n, "ecosystem": "PyPI"}, "version": v} for n, v in asked]}).encode()
    try:
        with urllib.request.urlopen(urllib.request.Request("https://api.osv.dev/v1/querybatch", body, {"Content-Type": "application/json"}), timeout=60) as a:
            results = json.load(a)["results"]
    except Exception:
        return []
    return [f"{n} {v}" for (n, v), r in zip(asked, results) if any(x["id"].startswith("MAL-") for x in r.get("vulns", []))]


def look(address, who, community, out, known=None):
    owner, repo, ref, folder = link(address)
    if known is None:
        theirs(owner, repo, who)
        old_enough(who)
    commit = fetch(owner, repo, ref, folder, Path(out) / "source")
    source = Path(out) / "source"
    m = plugin.folder(source)
    lacks = plugin.missing(source)
    if lacks:
        raise plugin.Wrong("It still needs " + ", ".join(lacks) + ".")
    seen = plugin.signs(source)
    if seen:
        raise plugin.Wrong("Something in it looks wrong. " + ". ".join(seen[:5]) + ".")
    bad = known_holes(m["requirements"])
    if bad:
        raise plugin.Wrong("It uses a package known to be malicious: " + ", ".join(bad) + ".")
    short = m["id"].split(".")[-1]
    m["id"] = f"{owner.lower()}.{short}"
    if not plugin.ID.match(m["id"]):
        raise plugin.Wrong(f"“{m['id']}” cannot be a plugin name.")
    if known is None and not (Path(community) / f"{m['id']}.json").exists():
        not_too_many(who, community)
    m.update(by=owner, commit=commit, source=f"https://github.com/{owner}/{repo}" + (f"/tree/{ref or 'HEAD'}/{folder}" if folder else ""), address=address)
    (Path(out) / "plugin.json").write_text(json.dumps(m, ensure_ascii=False, indent=1), "utf-8")
    return m


if __name__ == "__main__":
    out = Path("out")
    out.mkdir(exist_ok=True)
    known, number = os.environ.get("KNOWN"), os.environ.get("ISSUE")
    try:
        if number:
            issue = ask(f"/repos/{os.environ['GITHUB_REPOSITORY']}/issues/{int(number)}")
            m = look(field(issue["body"], "Your project"), issue["user"]["login"], "community", out)
        else:  # A new version of a plugin that is already here (nightly).
            kept = json.loads((Path("community") / f"{known}.json").read_text("utf-8"))
            m = look(kept["address"], kept["by"], "community", out, known=kept)
        print(f"{m['id']} {m['version']}: read.")
    except plugin.Wrong as e:
        (out / "wrong.txt").write_text(str(e), "utf-8")
        print(e)
        sys.exit(1)

"""Three different people report the same plugin: it leaves the store until someone looks.

The owner of the store puts a label on the report: `switch-off` (gone everywhere, with the reason) or `put-back`.
"""

import json
import os
import re
import sys
from pathlib import Path

import look

ENOUGH = 3
LOOKING = "Several people reported it. It is being looked at."


def away(root="."):
    p = Path(root) / "withdrawn.json"
    return json.loads(p.read_text("utf-8")) if p.exists() else []


def save(items, root="."):
    (Path(root) / "withdrawn.json").write_text(json.dumps(items, ensure_ascii=False, indent=1) + "\n", "utf-8")


def which(body):
    name = look.field(body, "Which plugin").strip().lower()
    return name if re.fullmatch(r"[a-z0-9.-]{1,64}", name) else None


def count(issues, name):
    """The different people behind the open reports of this plugin."""
    return len({i["user"]["login"].lower() for i in issues if i.get("state", "open") == "open" and which(i.get("body")) == name})


def decide(event, issues, root="."):
    issue = event["issue"]
    name = which(issue["body"])
    known = {p.stem for p in Path(root).glob("community/*.json")} | {p.parent.name for p in Path(root).glob("plugins/*/store.json")}
    if name not in known:
        return None, "There is no plugin with this name in the store."
    items = [w for w in away(root) if w["id"] != name]
    label = (event.get("label") or {}).get("name") if event.get("action") == "labeled" else None
    if label == "put-back":
        save(items, root)
        return name, "It was looked at, and it is back in the store."
    if label == "switch-off":
        why = look.field(issue["body"], "What is wrong") or "It broke the rules."
        save(items + [{"id": name, "why": why + "."}], root)
        return name, "It is switched off, also for the people who already have it."
    if label:
        return None, None
    n = count(issues, name)
    if n >= ENOUGH and not any(w["id"] == name for w in away(root)):
        save(items + [{"id": name, "why": LOOKING}], root)
        return name, f"Thank you. {n} people reported it: it left the store until it has been looked at."
    return None, "Thank you, this is noted."


if __name__ == "__main__":
    event = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text("utf-8"))
    issues = look.ask(f"/repos/{os.environ['GITHUB_REPOSITORY']}/issues?labels=report&state=open&per_page=100")
    # An account made yesterday does not count.
    def old(i):
        try:
            look.old_enough(i["user"]["login"])
            return True
        except Exception:
            return False
    changed, said = decide(event, [i for i in issues if old(i)])
    Path("said.txt").write_text(said or "", "utf-8")
    Path("changed.txt").write_text(changed or "", "utf-8")
    print(said or "Nothing to do.")
    sys.exit(0)

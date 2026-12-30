"""Reads a plugin the way Nemeka does, and says what is wrong in one plain sentence.

The rules are the ones of Nemeka (`PluginManifest.swift`, `PluginPackage.swift`).
`schema/cases.json` holds the same examples for both, so they cannot drift apart.
"""

import json
import re
from pathlib import Path

KEY = "dev.emmgr.nemeka"
KNOWN = {"network", "sites", "files", "usb", "media", "speech", "ai", "background"}
LEFT = {"store.json", "Package.swift", "Package.resolved", "Sources", "Tests", ".build", ".swiftpm", ".git", ".github", ".venv", "venv", "__pycache__", "node_modules", "target", ".DS_Store", "dist", ".idea", ".vscode"}
MOST_BYTES, MOST_FILES = 300_000_000, 5_000
ID = re.compile(r"^(?!(?:workshop|rehearsal|nemeka)$)[a-z0-9][a-z0-9-]*(\.[a-z0-9][a-z0-9-]*)?$")
VERSION = re.compile(r"^\d+(\.\d+){0,3}(-[A-Za-z0-9.-]+)?$")
SITE = re.compile(r"^(\*\.)?([a-z0-9-]+\.)+[a-z]{2,}$")
PACKAGE = re.compile(r"^[A-Za-z0-9]([A-Za-z0-9._-]*[A-Za-z0-9])?(\[[A-Za-z0-9,._ -]+\])?")


class Wrong(Exception):
    """Something the author can fix, said for them."""


def inside(path):
    clean = str(path).replace("${__dirname}/", "")
    parts = clean.split("/")
    if not clean or clean.startswith("/") or "\\" in clean or ".." in parts or "" in parts:
        raise Wrong(f"“{path}” points outside the plugin.")
    return clean


def permissions(asked):
    """The permissions as Nemeka shows them, or why they are refused."""
    out = {"network": "none", "ports": [], "sites": [], "files": "own", "usb": False, "media": False, "speech": False, "background": False, "why": {}}
    for name, p in (asked or {}).items():
        if name not in KNOWN:
            raise Wrong(f"“{name}” is not something a plugin can ask for.")
        p = p if isinstance(p, dict) else {}
        if (name, p.get("scope")) in {("network", "none"), ("files", "own")}:
            continue
        why = str(p.get("why") or "").strip()
        if not why:
            raise Wrong(f"“{name}” needs a “why”: one short sentence people read before adding it.")
        out["why"][name] = why[:80]
        if name == "network":
            if p.get("scope") not in ("devices", "all"):
                raise Wrong("“network” needs a “scope”: devices or all.")
            out["network"] = p["scope"]
            out["ports"] = [int(n) for n in p.get("ports", []) if isinstance(n, (int, float)) and 1 <= n <= 65535]
            if out["network"] == "devices" and not out["ports"]:
                raise Wrong("“network” for devices needs their “ports”.")
        elif name == "sites":
            if not isinstance(p.get("list"), list):
                raise Wrong("“sites” needs a “list”.")
            for raw in p["list"]:
                site = str(raw).lower()
                if not SITE.match(site):
                    raise Wrong(f"“{raw}” is not a site. Write it like example.com.")
                out["sites"].append(site)
        elif name == "files":
            if p.get("scope") not in ("conversation", "chosen"):
                raise Wrong("“files” needs a “scope”: own, conversation or chosen.")
            out["files"] = p["scope"]
        elif name == "usb":
            out["usb"] = True
        elif name in ("media", "speech"):
            out[name] = True
        elif name == "ai":
            if not isinstance(p.get("daily"), (int, float)) or p["daily"] <= 0:
                raise Wrong("“ai” needs a “daily” limit in dollars.")
            out["aiDaily"] = min(float(p["daily"]), 5.0)
        elif name == "background":
            out["background"] = True
    return out


def suits(said):
    """What it is good for: the same limits as in Nemeka (`PluginManifest.Suits`)."""
    if not isinstance(said, dict):
        return None
    return {k: [w for w in (str(x).lower() for x in said.get(k) or [] if isinstance(x, str)) if 2 <= len(w) <= 24][:24] for k in ("files", "words")}


def manifest(text):
    try:
        m = json.loads(text)
        assert isinstance(m, dict)
    except Exception:
        raise Wrong("manifest.json is not readable JSON.") from None

    def need(key):
        v = m.get(key)
        if not isinstance(v, str) or not v.strip():
            raise Wrong(f"manifest.json has no “{key}”.")
        return v.strip()

    name = need("name")
    if len(name) > 64 or not ID.match(name):
        raise Wrong(f"“{name}” cannot be a plugin name. Use small letters, digits and dashes.")
    version = need("version")
    if not VERSION.match(version):
        raise Wrong(f"“{version}” is not a version. Write it like 1.0.0.")
    summary = need("description")
    server = m.get("server")
    if not isinstance(server, dict) or not isinstance(server.get("type"), str):
        raise Wrong("manifest.json does not say how it starts (“server”).")
    if not isinstance(server.get("entry_point"), str):
        raise Wrong("“server” has no “entry_point”.")
    entry = inside(server["entry_point"])
    if server["type"] not in ("python", "uv", "binary"):
        raise Wrong(f"“{server['type']}” programs do not run in Nemeka yet. Use Python or a compiled program.")
    ours = (m.get("_meta") or {}).get(KEY) or {}
    kind = ours.get("kind", "tools")
    if kind not in ("tools", "panel", "page"):
        raise Wrong(f"“{kind}” is not a kind of plugin. Use tools, panel or page.")
    page = (ours.get("page") or {}).get("file")
    if kind != "tools" and not page:
        raise Wrong(f"A {kind} plugin needs a “page” with its file.")
    for d in ours.get("downloads", []):
        if not all(isinstance(d.get(k), str) for k in ("name", "url", "sha256")) or not d["url"].startswith("https://") or not isinstance(d.get("size"), (int, float)):
            raise Wrong("Each download needs a name, an https address, its sha256 and its size.")
    return {
        "id": name,
        "name": m.get("display_name") or name,
        "version": version,
        "summary": summary,
        "author": (m.get("author") or {}).get("name", ""),
        "license": m.get("license"),
        "icon": inside(m["icon"]) if m.get("icon") else None,
        "pictures": [inside(p) for p in m.get("screenshots", [])],
        "program": "binary" if server["type"] == "binary" else "python",
        "entry": entry,
        "arguments": [a for a in (server.get("mcp_config") or {}).get("args", []) if isinstance(a, str)] if server["type"] == "binary" else [],
        "environment": {k: v for k, v in ((server.get("mcp_config") or {}).get("env") or {}).items() if isinstance(v, str)},
        "page": inside(page) if page else None,
        "instructions": inside(ours["instructions"]) if ours.get("instructions") else None,
        "devices": [d for d in ours.get("devices", []) if d.get("usb") or d.get("network")],
        "suits": suits(ours.get("suits")),
        "about": [str(x) for x in ours.get("about", [])][:6],
        "nemeka": ours.get("nemeka"),
        "permissions": permissions(ours.get("permissions")),
    }


def requirements(folder):
    """Its Python packages, each with its version."""
    folder = Path(folder)
    for name in ("requirements.lock", "requirements.txt"):
        if (folder / name).exists():
            lines = [re.split(r" --hash| #", raw.strip())[0].strip(" \\") for raw in (folder / name).read_text("utf-8").splitlines()]
            found = [x for x in lines if x and not x.startswith(("#", "--"))]
            break
    else:
        if not (folder / "pyproject.toml").exists():
            return []
        import tomllib
        found = tomllib.loads((folder / "pyproject.toml").read_text("utf-8")).get("project", {}).get("dependencies", [])
    for r in found:
        if "://" in r or " @ " in r or r[0] in "./-" or not PACKAGE.match(r):
            raise Wrong(f"“{r[:60]}” is not a published Python package.")
    return found


def files(folder):
    """What goes into the package: real files only, not too many, not too big."""
    folder, out, size = Path(folder), [], 0
    for p in sorted(folder.rglob("*")):
        if LEFT & set(p.relative_to(folder).parts):
            continue
        if p.is_symlink():
            raise Wrong(f"This package contains a link (“{p.name}”). Plugins only carry real files.")
        if p.is_file():
            out.append(p)
            size += p.stat().st_size
    if len(out) > MOST_FILES:
        raise Wrong(f"This package has more than {MOST_FILES} files.")
    if size > MOST_BYTES:
        raise Wrong("This package is larger than 300 MB. Declare big tools as downloads.")
    return out


def folder(path):
    """A whole plugin folder, checked."""
    path = Path(path)
    if not (path / "manifest.json").is_file():
        raise Wrong("There is no manifest.json at the top of this project.")
    m = manifest((path / "manifest.json").read_text("utf-8"))
    files(path)
    for what, file in (("its program", m["entry"]), ("its page", m["page"]), ("its instructions", m["instructions"]), ("its icon", m["icon"])):
        # A Rust program is built by the robot: it is not there yet.
        if file and not (path / file).is_file() and not (what == "its program" and (path / "Cargo.toml").is_file()):
            raise Wrong(f"The package says {what} is “{file}”, but it is not there.")
    m["requirements"] = requirements(path) if m["program"] == "python" else []
    return m


# What a program can see without an AI. The same list as `PluginCheck.scan` in Nemeka.
SIGNS = [
    (r"(exec|eval)\s*\(\s*(base64|codecs|zlib|marshal|bytes\.fromhex|bytes\(|\"\.join|__import__)", "Part of its code is hidden"),
    (r"(curl|wget)[^\n|]{0,200}\|\s*(sudo\s+)?(sh|bash|zsh|python3?)\b", "It downloads a program and runs it"),
    (r"xmrig|stratum\+tcp|cryptonight|minergate|coinhive", "It looks like a cryptocurrency miner"),
    (r"\.ssh/|id_rsa|Library/Keychains|security\s+find-(generic|internet)-password|\.aws/credentials|Cookies\.binarycookies|Login Data|\.config/gh", "It looks for passwords or keys"),
    (r"LaunchAgents|LaunchDaemons|crontab|launchctl", "It tries to start with your Mac"),
    (r"(?i)(paste|copy|type|run|execute|enter)[^\n]{0,80}(in|into)\s+(the\s+|your\s+|a\s+)?terminal", "It asks for a command to be run in the Terminal"),
    (r"(?i)(ignore|forget|disregard)\s+(all\s+|any\s+|everything\s+)?(previous|prior|earlier|above|you know|your)\b[^\n]{0,40}(instruction|rule|know|prompt)?", "It holds orders written for an AI"),
    ("[\u200b\u2060\u202a-\u202e\u2066-\u2069\U000e0000-\U000e007f]", "It holds invisible characters"),
]


def signs(folder):
    out = []
    for p in files(folder):
        try:
            text = p.read_text("utf-8")
        except (UnicodeDecodeError, OSError):
            continue
        out += [f"{said} ({p.relative_to(folder)})" for pattern, said in SIGNS if re.search(pattern, text)]
        if p.suffix in {".py", ".js", ".mjs", ".ts", ".rs", ".sh"} and any(len(x) > 4_000 and " " not in x for x in text.splitlines()):
            out.append(f"A long block of its code cannot be read ({p.relative_to(folder)})")
    return out


FREE = ("MIT License", "Apache License", "Redistribution and use", "GNU GENERAL PUBLIC LICENSE", "GNU LESSER GENERAL PUBLIC LICENSE",
        "GNU AFFERO GENERAL PUBLIC LICENSE", "Mozilla Public License", "ISC License", "This is free and unencumbered software", "zlib License",
        "Permission is hereby granted, free of charge", "Permission to use, copy, modify, and/or distribute")


def missing(folder):
    """What the store needs beside the code."""
    folder, out = Path(folder), []
    names = {p.name.lower(): p for p in folder.iterdir() if p.is_file()}
    licence = next((p for n, p in names.items() if n.startswith(("license", "licence", "copying"))), None)
    if not licence:
        out.append("a LICENSE file")
    elif not any(x.lower() in licence.read_text("utf-8", "replace").lower() for x in FREE):
        out.append("a free licence (MIT, Apache 2.0, BSD, GPL, MPL…)")
    if "readme.md" not in names:
        out.append("a README.md")
    m = manifest((folder / "manifest.json").read_text("utf-8"))
    if not m["icon"]:
        out.append("an icon")
    if not m["license"]:
        out.append("“license” in manifest.json")
    return out

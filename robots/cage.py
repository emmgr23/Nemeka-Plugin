"""Starts a plugin in the same locked space as Nemeka, and asks for its tools.

On a Mac, the profile is the one of Nemeka (`PluginCage.swift`): `cage-sample.sb` is compared on both sides.
On Linux, `bwrap` closes the same doors: no network, no home, and it writes only in its own folders.
"""

import json
import os
import re
import selectors
import subprocess
import sys
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).parent
LISTS = json.loads((HERE / "cage.json").read_text())


def profile(code, data, tools, conversations, runtime, permissions, relay, home):
    q = lambda p: '"' + p.replace("\\", "\\\\").replace('"', '\\"') + '"'
    many = lambda kind, items: " ".join(f"({kind} {q(i)})" for i in items)
    writable = [data, tools] + conversations
    readable = writable + [code] + runtime
    above = []
    for p in readable:
        d = os.path.dirname(p)
        while len(d) > 1:
            if d not in above:
                above.append(d)
            d = os.path.dirname(d)
    lines = ["(version 1)", "(allow default)", "(deny mach-lookup)",
             "(allow mach-lookup " + many("global-name", LISTS["services"] + (LISTS["media"] if permissions.get("media") else [])) + ")",
             "(deny mach-register)", "(deny appleevent-send)", "(deny job-creation)",
             "(deny process-exec " + many("literal", LISTS["closed"]) + ")",
             "(deny signal)", "(allow signal (target same-sandbox))"] + LISTS["alone"]
    if not permissions["usb"]:
        lines.append("(deny iokit-open)")
        if permissions.get("media"):
            lines.append("(allow iokit-open " + many("iokit-user-client-class", LISTS["chip"]) + ")")
    lines += ["(deny device-microphone)", "(deny device-camera)"]
    lines.append("(deny network*)")
    if relay:
        lines.append(f'(allow network-outbound (remote ip "localhost:{relay}"))')
    lines += ["(deny file-read* " + many("subpath", ["/Users", "/Volumes", "/Network", "/private/var/folders", "/private/tmp", home]) + ")",
              "(allow file-read-metadata " + many("literal", ["/"] + sorted(above)) + ")",
              "(allow file-read* " + many("subpath", readable) + ")",
              "(deny file-write*)",
              "(allow file-write* " + many("subpath", writable) + " "
              + many("literal", ["/dev/null", "/dev/zero", "/dev/stdout", "/dev/stderr", "/dev/tty", "/dev/dtracehelper"]) + ")"]
    if permissions["usb"]:
        lines.append('(allow file-read* file-write* file-ioctl (regex #"^/dev/(cu|tty)\\."))')
    lines.append("(deny file-write* " + many("subpath", [code] + runtime) + ")")
    return "\n".join(lines)


def _links(folder):
    """The links beside it that lead to it: uv starts `cpython-3.15`, which leads to `cpython-3.15.0`."""
    return [e.path for e in os.scandir(os.path.dirname(folder)) if e.is_symlink() and os.path.realpath(e.path) == folder]


def linux(code, own, runtime):
    hidden = [d for d in ("/home", "/root", "/tmp", "/mnt", "/media") if os.path.isdir(d)]
    line = ["bwrap", "--unshare-all", "--die-with-parent", "--new-session", "--ro-bind", "/", "/", "--dev", "/dev", "--proc", "/proc"]
    for d in hidden:
        line += ["--tmpfs", d]
    for p in [code, *runtime]:
        line += ["--ro-bind", p, p]
        line += [x for link in _links(p) for x in ("--symlink", os.readlink(link), link)]
    line += ["--bind", own, own]
    for d in hidden:
        line += ["--remount-ro", d]  # Empty, and closed: a plugin that writes there would not work in Nemeka either.
    return line


def tools(program, code, runtime, m, seconds=60):
    """Its tools, or a sentence that says why it does not start. No network at all here."""
    with tempfile.TemporaryDirectory() as t:
        t = os.path.realpath(t)
        data, big = t + "/data", t + "/tools"
        os.makedirs(data + "/.tmp"), os.makedirs(big)
        env = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": data, "TMPDIR": data + "/.tmp/", "LANG": "en_US.UTF-8", "LC_ALL": "en_US.UTF-8",
               "PYTHONUNBUFFERED": "1", "PYTHONDONTWRITEBYTECODE": "1", "PYTHONNOUSERSITE": "1", "NEMEKA_DATA": data, "NEMEKA_TOOLS": big, "NEMEKA_PLUGIN": "1",
               # What a person fills in is empty here: a plugin that needs a key must still start and say so.
               **{k: re.sub(r"\$\{user_config\.[^}]*\}", "", v).replace("${__dirname}", code) for k, v in m["environment"].items()}}
        if sys.platform != "darwin":
            lock = linux(code, t, runtime)
        else:
            lock = ["/usr/bin/sandbox-exec", "-p", profile(code, data, big, [], runtime, m["permissions"], None, os.path.realpath(os.path.expanduser("~")))]
        errors = tempfile.TemporaryFile("w+")
        p = subprocess.Popen(lock + program, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=errors, env=env, cwd=data, text=True)
        try:
            return _ask(p, seconds)
        except Exception as e:
            errors.seek(0)
            said = [x for x in errors.read().strip().splitlines() if x.strip()]
            raise RuntimeError((said[-1] if said else str(e) or "It said nothing.")[:300]) from None
        finally:
            p.kill()
            p.wait()
            for f in (p.stdin, p.stdout, errors):
                try:
                    f.close()
                except OSError:
                    pass


def _ask(p, seconds):
    end, heard = time.time() + seconds, selectors.DefaultSelector()
    heard.register(p.stdout, selectors.EVENT_READ)

    def call(n, method, params):
        p.stdin.write(json.dumps({"jsonrpc": "2.0", "id": n, "method": method, "params": params}) + "\n")
        p.stdin.flush()
        while time.time() < end:
            if not heard.select(timeout=1):
                if p.poll() is not None:
                    raise RuntimeError("It stopped by itself.")
                continue
            line = p.stdout.readline()
            if not line:
                raise RuntimeError("It stopped by itself.")
            try:
                m = json.loads(line)
            except ValueError:
                raise RuntimeError("It writes something else than MCP on its standard output. Use the standard error for messages.") from None
            if m.get("id") == n:
                if "error" in m:
                    raise RuntimeError(m["error"].get("message", "It refused."))
                return m["result"]
        raise RuntimeError("It does not answer.")

    call(1, "initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "nemeka-robot", "version": "1"}})
    p.stdin.write(json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}) + "\n")
    return call(2, "tools/list", {})["tools"]


SAMPLE = dict(code="/c/x", data="/d/x", tools="/t/x", conversations=["/v/x"], runtime=["/r/x"], relay=4242, home="/Users/someone",
              permissions={"usb": False})

if __name__ == "__main__":
    print(profile(**SAMPLE))

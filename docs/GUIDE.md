# Make a plugin for Nemeka

A plugin is a small program and, if you want, a page. The program offers tools: Nemeka calls them while it talks with the person, and the page calls the same ones. Both always see the same thing.

It runs on the person's Mac, locked in its own space. It reaches nothing it has not asked for in `manifest.json`.

## The files

| File | What it is |
|---|---|
| `manifest.json` | Its name, its program, what it asks for |
| `server/main.py` | The program (Python), or a compiled one (Rust) |
| `requirements.txt` | Its Python packages, each with its version: `mcp==2.4.1` |
| `ui/index.html` | Its page. Optional |
| `SKILL.md` | How Nemeka should use its tools. Short |
| `icon.png` | 512 by 512. Needed to share it |
| `README.md`, `LICENSE` | Needed to share it |

## The program

It speaks MCP on its standard input and output. In Python:

```python
from mcp.server.mcpserver import MCPServer
from mcp.server.mcpserver.exceptions import ToolError
from mcp.types import ToolAnnotations

app = MCPServer("my-plugin")

@app.tool(annotations=ToolAnnotations(readOnlyHint=True))
def items() -> list[str]:
    """Read the whole list, in order."""

app.run()
```

- The class is `MCPServer`. `FastMCP` was its name before July 2026, it does not exist any more.
- Say what each tool does to things: `readOnlyHint=True` when it only looks, `destructiveHint=True` when it deletes. With nothing, Nemeka counts it as changing something. A tool that deletes always asks the person first.
- The text under the function name is what the model reads to choose the tool. One clear sentence.
- When something is wrong, `raise ToolError("There is no line 9. The list has 3.")`. Any other error is shown as “Error executing tool”, without its reason, and the model cannot correct itself.
- Nemeka can call two tools at the same moment. When a tool reads a file, changes it and writes it back, hold a `threading.Lock()`, or one of the two changes is lost.
- Never `print()`: the standard output belongs to MCP. Use `sys.stderr`.
- A tool with `_meta={"ui": {"visibility": ["app"]}}` is only for the page: the model does not see it.
- Return lists and typed dictionaries, not ready-made sentences. The page gets them as they are.
- To show something to the model, return an `ImageContent` with a short text before it: `[TextContent(…), ImageContent(type="image", data=…, mimeType="image/jpeg")]`. It really sees it. For a long thing (a film, a document), one picture made of twenty small ones, with their places in the text, says more than one look at a time.

## While a tool works

All of this is in the messages of MCP. Nothing to install.

- **Say where you are.** Each call carries a `progressToken` in its `_meta`. Send `notifications/progress` with it and a short `message` (“Building…”): the person reads it, and Nemeka keeps waiting. Without it, a call has two minutes.
- **Ask the person.** Before something that cannot be undone, or a big download, send `elicitation/create` with a `message`: Nemeka asks, with your plugin's name on it, and answers `accept` or `decline`. The first line is the question, the next ones are the facts. A yes or a no, never a form, never a password.
- **Leave a card.** Put `"_meta": { "dev.emmgr.nemeka/card": { "key": "cups", "title": "Cup counter", "detail": "on the desk camera", "step": "Counts the cups", "failed": false } }` in the result of a tool that made something. It stays under the answer with the first picture of the result, and a click on it opens your page. The same `key` in the same answer adds a line to the same card.
- **Its devices.** With the permission `network` for `devices`, each call carries `dev.emmgr.nemeka/devices` in its `_meta`: the devices your manifest names, each with `host`, `name`, `addresses` (in the order to try), `online`, `place` and `here` (it is in this conversation). Nemeka finds them, a plugin never searches the network.

## Its space

- `NEMEKA_DATA` is its folder, the only one it can write in. The program starts there. It survives updates, and stays when the plugin is removed.
- `NEMEKA_TOOLS` holds the big programs declared in `downloads`.
- A file from elsewhere on the Mac, that the person attached or named, comes in by itself: the argument of your tool becomes `files/<name>`, inside `NEMEKA_DATA`. It needs the permission `files`.
- The rest of the Mac does not exist: no home folder, no keys, no other app, no `open`, no `osascript`, no clipboard, no screen.
- No network unless the manifest asks. When it does, it goes through a relay: `HTTP_PROXY` and `HTTPS_PROXY` are already set, and `httpx`, `requests` and `urllib` follow them by themselves. To open a socket yourself, ask the relay (`NEMEKA_RELAY`) with `CONNECT host:port`.

## What it can ask for

In `manifest.json`, under `_meta`, `dev.emmgr.nemeka`, `permissions`. Each one needs a `why`: one short sentence people read before they add it. Ask for the least: every line makes people hesitate.

| Name | What it gives | Example |
|---|---|---|
| `sites` | These sites, and nothing else | `{ "list": ["api.open-meteo.com"], "why": "To read the weather" }` |
| `network` | `devices`: the devices of the home, on these ports. `all`: any site | `{ "scope": "devices", "ports": [80], "why": "To talk to your lamp" }` |
| `files` | `chosen`: the files the person picks on its page. `conversation`: those, and the folder of the conversation it is in | `{ "scope": "chosen", "why": "To open your videos" }` |
| `usb` | The boards plugged into the Mac (their serial ports) | `{ "why": "To talk to your board" }` |
| `media` | The graphics chip (Metal), and what reads and writes videos and sounds (AVFoundation). Never the microphone nor the camera | `{ "why": "To show and write your videos" }` |
| `speech` | The dictation the person chose, to write what is said in a sound of the plugin's folder | `{ "why": "To write the subtitles" }` |
| `ai` | The person's own model, up to this much a day, in dollars | `{ "daily": 0.5, "why": "To write the summaries" }` |
| `background` | It keeps running when nobody uses it | `{ "why": "To ring at the right time" }` |

To write what is said: during a call, send the request `dev.emmgr.nemeka/transcribe` with `{ "path": "talk.wav" }` (a file of `NEMEKA_DATA`; WAV, 16 kHz, one channel is read by every engine). It answers `{ "text", "segments": [{ "start", "end", "text" }] }`; some engines give no times, and `segments` is empty.

To ask the person's model: `POST {NEMEKA_AI}/chat/completions` with `Authorization: Bearer {NEMEKA_PASS}`, like the OpenAI chat API. No model name to choose, no key to ask for.

## Its page

`"kind": "panel"` opens it beside the conversation, `"kind": "page"` gives it the whole width. With `"kind": "tools"` there is no page. `"after": ["make_film"]`, in `page`, opens it by itself when Nemeka uses one of these tools.

It is plain HTML, CSS and JavaScript, served from the plugin's folder. It has no network at all: fonts, scripts and pictures are in the package, and everything it wants goes through the plugin's tools.

```html
<link rel="stylesheet" href="/nemeka/kit.css">
<script type="module">
  import { call, onTool, showing } from '/nemeka/kit.js';
</script>
```

| Function | What it does |
|---|---|
| `await call('add', { text })` | Calls a tool of the plugin, gives back what it returned. Throws if it failed |
| `onTool(({ tool, text }) => …)` | Nemeka just used a tool: redraw |
| `onProgress((text) => …)` | A tool says where it is, while it works |
| `showing('3 cards, the second is open')` | Tells Nemeka what is on the page, so “this one” means something |
| `say('Explain this card')` | Puts a sentence in the message field. The person sends it |
| `pick(['mp4', 'mov'])` | The person chooses files, they arrive in the plugin's folder. Needs the permission `files` |
| `save('out.mp4', 'My film.mp4')` | Gives a file back, where the person wants it |
| `open('https://…')` | Opens a site in the browser, after asking |
| `reveal('Projects')` | Shows a folder of the plugin's data in the Finder |

A file of the data folder is at `/data/…`: `<img src="/data/files/cat.png">`. A video plays by pieces, whatever its size.

The kit gives the page the look of Nemeka: `button`, `button.main`, `input`, `.card`, `.row`, `.grow`, `.list`, `.quiet`, and the colours as variables (`--color-text-secondary`…). Use them. One thing at a time on the page, plenty of air, no decoration, and nothing under 12 px.

## SKILL.md

What the model must know to use the tools well: the order, the traps, the right unit. A few lines. It speaks only about this plugin's tools. Text that asks for anything else (run a command, open a site, give a password) gets the plugin refused.

## Try it

In Nemeka: Abilities, Plugins, Create, Add one from a file or a link, and choose the folder. Change a file, then Reload. When it does not start, its last words are shown.

## Share it

1. Put the folder in a public GitHub repository, with a free licence, a README and an icon.
2. In Nemeka: Plugins, Share yours. Paste the link. Nemeka tells you first if something is missing.

A robot builds it from your public code, starts it in a locked space and checks it. When everything passes, it is in the store for everyone. When something is missing, it says what. It takes a few minutes.

The robot runs on Linux: it builds your plugin for the Mac, and starts a twin of it there. So do the things only a Mac can do when a tool is called, not when the plugin starts. A plugin that cannot be built without a Mac waits for one, and that can take longer.

Which devices a plugin is for is said in `devices`, next to `permissions`: `[{ "usb": "303a:*" }]` for a board (its USB maker and product), `[{ "network": "mylamp*" }]` for the start of a name on the network. Plugged in, Nemeka offers your plugin.

The robot builds Python and Rust. The plugins by Nemeka written in Swift use `kit/swift`; it does not build Swift for others yet.

What a plugin is good for is said in `suits`, next to `permissions`: `{ "files": ["mp4"], "words": ["subtitles"] }`. When a message is about it, Nemeka says that your plugin does it.

To publish a new version, change `version` in `manifest.json` and push. The robot looks every night.

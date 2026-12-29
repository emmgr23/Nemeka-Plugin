"""A small plugin that works: a list the person and Nemeka keep together."""

import json
import os
from pathlib import Path
from threading import Lock

from mcp.server.mcpserver import MCPServer
from mcp.server.mcpserver.exceptions import ToolError
from mcp.types import ToolAnnotations

app = MCPServer("my-plugin")

# The only folder a plugin can write in. It survives updates.
FILE = Path(os.environ.get("NEMEKA_DATA", ".")) / "list.json"
# Nemeka can call two tools at the same moment: one change at a time.
ONE = Lock()


def read() -> list[str]:
    return json.loads(FILE.read_text("utf-8")) if FILE.exists() else []


def write(lines: list[str]) -> list[str]:
    new = FILE.with_suffix(".new")
    new.write_text(json.dumps(lines, ensure_ascii=False, indent=1), "utf-8")
    new.replace(FILE)
    return lines


@app.tool(annotations=ToolAnnotations(readOnlyHint=True))
def items() -> list[str]:
    """Read the whole list, in order."""
    return read()


@app.tool()
def add(text: str) -> list[str]:
    """Add one line at the end of the list."""
    with ONE:
        return write(read() + [text.strip()])


@app.tool(annotations=ToolAnnotations(destructiveHint=True))
def remove(number: int) -> list[str]:
    """Take one line out of the list. The first line is number 1."""
    with ONE:
        lines = read()
        if not 1 <= number <= len(lines):
            raise ToolError(f"There is no line {number}. The list has {len(lines)}.")
        del lines[number - 1]
        return write(lines)


if __name__ == "__main__":
    app.run()

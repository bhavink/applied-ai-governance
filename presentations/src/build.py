"""Build the presentation pages from pages.json, the chapter captures and the masks.

Run from anywhere:  python3 -I presentations/src/build.py

Every capture line, and every string in pages.json, is masked (real value -> placeholder) and
then scanned against the banned patterns. One match anywhere and nothing is written: the build
exits non-zero naming the file, the line and the pattern. On success it prints the written paths.

Capture format, one event per line:
  $ cmd        a command (lines after a command ending in a backslash continue it)
  > text       a prompt typed into an agent
  # text       a note, shown dimmed
  ! VERDICT x  a verdict or refusal line (first word is the verdict)
  | a | b |    a table row; the first row is the header, |---| rows are skipped, \\| escapes a pipe
  anything     output
Map captures (kind "map"):
  Label | detail       a node in the chain (* in front marks the one highlighted node)
  -> text              the arrow label between the previous node and the next
  + Label | detail     a side box shown beside the chain
"""
from __future__ import annotations

import json
import re
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent


class BuildError(Exception):
    pass


def load_masks(src: Path) -> tuple[list[tuple[str, str]], list[tuple[str, re.Pattern]]]:
    data = json.loads((src / "masks.json").read_text(encoding="utf-8"))
    subs = dict(data.get("substitutions", {}))
    banned = list(data.get("banned", []))
    local = src / "masks.local.json"
    if local.exists():
        extra = json.loads(local.read_text(encoding="utf-8"))
        subs.update(extra.get("substitutions", {}))
        banned += extra.get("banned", [])
    # Longest first, so a full host is replaced before a shorter fragment of it.
    ordered = sorted(subs.items(), key=lambda kv: len(kv[0]), reverse=True)
    compiled = [(b["name"], re.compile(b["pattern"])) for b in banned]
    return ordered, compiled


def mask(text: str, subs: list[tuple[str, str]]) -> str:
    for real, placeholder in subs:
        text = text.replace(real, placeholder)
    return text


def scan(text: str, where: str, banned: list[tuple[str, re.Pattern]]) -> None:
    for name, pattern in banned:
        if pattern.search(text):
            raise BuildError(f"{where}: banned pattern '{name}' matched after masking")


def parse_term(lines: list[str]) -> list[dict]:
    events: list[dict] = []
    table: list[list[str]] | None = None
    cont = False

    def flush_table() -> None:
        nonlocal table
        if table is not None:
            events.append({"k": "table", "head": table[0], "rows": table[1:]})
            table = None

    for raw in lines:
        line = raw.rstrip("\n")
        if cont:
            events.append({"k": "cmd", "t": line, "cont": True})
            cont = line.rstrip().endswith("\\")
            continue
        if line.startswith("|"):
            if re.fullmatch(r"\|[\s:|-]+\|?", line.strip()):
                continue
            cells = [c.strip().replace("\\|", "|")
                     for c in re.split(r"(?<!\\)\|", line.strip().strip("|"))]
            if table is None:
                table = [cells]
            else:
                table.append(cells)
            continue
        flush_table()
        if line.startswith("$ "):
            events.append({"k": "cmd", "t": line[2:]})
            cont = line.rstrip().endswith("\\")
        elif line.startswith("> "):
            events.append({"k": "you", "t": line[2:]})
        elif line.startswith("# "):
            events.append({"k": "note", "t": line[2:]})
        elif line.startswith("! "):
            verdict, _, rest = line[2:].partition(" ")
            events.append({"k": "verdict", "v": verdict, "t": rest.strip()})
        else:
            events.append({"k": "out", "t": line})
    flush_table()
    return events


def parse_map(lines: list[str]) -> dict:
    nodes: list[dict] = []
    side: list[dict] = []
    pending = ""
    for raw in lines:
        line = raw.strip()
        if not line:
            continue
        if line.startswith("->"):
            pending = line[2:].strip()
            continue
        target = side if line.startswith("+ ") else nodes
        if line.startswith("+ "):
            line = line[2:]
        mark = line.startswith("* ")
        if mark:
            line = line[2:]
        label, _, detail = line.partition("|")
        node = {"label": label.strip(), "detail": detail.strip(), "mark": mark}
        if target is nodes:
            node["arrow"] = pending
            pending = ""
        target.append(node)
    if sum(n["mark"] for n in nodes + side) > 1:
        raise BuildError("a map marks more than one node; vermillion marks one thing at a time")
    return {"nodes": nodes, "side": side}


def build(src: Path = HERE, out: Path | None = None) -> list[Path]:
    out = out or src.parent
    subs, banned = load_masks(src)
    pages = json.loads((src / "pages.json").read_text(encoding="utf-8"))
    template = (src / "template.html").read_text(encoding="utf-8")
    rendered: list[tuple[Path, str]] = []
    for page in pages["pages"]:
        chapters = []
        for ch in page["chapters"]:
            cap = src / "chapters" / ch["capture"]
            if not cap.is_file():
                raise BuildError(f"{cap.relative_to(src)}: capture missing for chapter '{ch['id']}'")
            lines = []
            for n, line in enumerate(cap.read_text(encoding="utf-8").splitlines(), 1):
                line = mask(line, subs)
                scan(line, f"chapters/{ch['capture']}:{n}", banned)
                lines.append(line)
            meta = {k: v for k, v in ch.items() if k != "capture"}
            meta_text = mask(json.dumps(meta, ensure_ascii=False), subs)
            scan(meta_text, f"pages.json: chapter '{ch['id']}'", banned)
            item = json.loads(meta_text)
            if ch["kind"] == "map":
                item["map"] = parse_map(lines)
            else:
                item["ev"] = parse_term(lines)
            chapters.append(item)
        head = {k: v for k, v in page.items() if k not in ("chapters", "out")}
        head_text = mask(json.dumps(head, ensure_ascii=False), subs)
        scan(head_text, f"pages.json: page '{page['id']}'", banned)
        data = dict(json.loads(head_text), chapters=chapters)
        blob = json.dumps(data, ensure_ascii=False).replace("</", "<\\/").replace("<!--", "<\\u0021--")
        html = template.replace("__TITLE__", _esc(data["title"])).replace("__DATA__", blob, 1)
        scan(html, f"{page['out']} (output)", banned)
        rendered.append((out / page["out"], html))
    written = []
    for path, html in rendered:   # nothing is written unless every page passed
        path.write_text(html, encoding="utf-8")
        written.append(path)
    return written


def _esc(s: str) -> str:
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


def main() -> int:
    try:
        for path in build():
            print(path)
    except (BuildError, OSError, json.JSONDecodeError, KeyError) as e:
        print(f"build failed: {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())

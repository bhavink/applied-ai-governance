"""Tests for the presentation build: the leak guard first, then completeness."""
from __future__ import annotations

import json
import shutil
import sys
from pathlib import Path

import pytest

SRC = Path(__file__).resolve().parent
sys.path.insert(0, str(SRC))
import build  # noqa: E402

REAL_HOST = "dbc-1a2b3c4d-5e6f.cloud.databricks.com"


@pytest.fixture
def src(tmp_path: Path) -> Path:
    copy = tmp_path / "src"
    shutil.copytree(SRC, copy, ignore=shutil.ignore_patterns("masks.local.json", "__pycache__", ".pytest_cache"))
    (tmp_path / "out").mkdir()
    return copy


def add_capture_line(src: Path, line: str) -> None:
    cap = src / "chapters" / "identity" / "u2m.txt"
    cap.write_text(cap.read_text(encoding="utf-8") + line + "\n", encoding="utf-8")


@pytest.mark.parametrize("value", [
    f"$ databricks auth login --host https://{REAL_HOST}",
    "token " + "eyJ" + "hbGciOiJSUzI1NiIsInR5cCI6IkpXVCJ9" + ".eyJ" + "zdWIiOiIxIn0.sig",  # split so secret scanners skip the fixture
    "sp 0c6f1d9e-3b2a-4f6e-9a1b-2c3d4e5f6a7b",
    "user jane.doe@corp.com",
    "pat " + "da" + "pi" + "0123456789abcdef",
    "key " + "AK" + "IA" + "ABCDEFGHIJKLMNOP",
    "see /Users/someone/notes.md",
])
def test_banned_value_fails_the_build(src: Path, value: str) -> None:
    add_capture_line(src, value)
    with pytest.raises(build.BuildError) as e:
        build.build(src, src.parent / "out")
    assert "chapters/identity/u2m.txt:" in str(e.value)
    assert not any((src.parent / "out").iterdir()), "nothing may be written when a page fails"


def test_local_banned_pattern_fails_the_build(src: Path) -> None:
    # Private names (internal tools, customers) are banned through masks.local.json, which is
    # never committed, so the public repo does not list them.
    (src / "masks.local.json").write_text(
        json.dumps({"banned": [{"name": "private name", "pattern": "(?i)\\bcodename-x\\b"}]}),
        encoding="utf-8")
    add_capture_line(src, "ask in the codename-x channel")
    with pytest.raises(build.BuildError, match="private name"):
        build.build(src, src.parent / "out")


def test_banned_value_in_pages_json_fails(src: Path) -> None:
    pages = json.loads((src / "pages.json").read_text(encoding="utf-8"))
    pages["pages"][0]["chapters"][0]["caption"] += " Ask bob@corp.com."
    (src / "pages.json").write_text(json.dumps(pages), encoding="utf-8")
    with pytest.raises(build.BuildError, match="pages.json"):
        build.build(src, src.parent / "out")


def test_masked_value_passes(src: Path) -> None:
    add_capture_line(src, f"$ databricks auth login --host https://{REAL_HOST}")
    (src / "masks.local.json").write_text(
        json.dumps({"substitutions": {REAL_HOST: "<workspace-host>"}}), encoding="utf-8")
    written = build.build(src, src.parent / "out")
    html = (src.parent / "out" / "identity-auth-foundations.html").read_text(encoding="utf-8")
    assert len(written) == 3
    assert REAL_HOST not in html
    assert "&lt;workspace-host&gt;" in html or "<workspace-host>" in html


def test_example_domains_and_public_endpoints_are_allowed() -> None:
    _, banned = build.load_masks(SRC)
    for ok in ["alice@partner-a.example", "ops@example.com",
               "https://accounts.cloud.databricks.com/oidc/accounts/<account-id>/v1/token",
               "usage records", "post_message"]:
        hits = [name for name, p in banned if p.search(ok)]
        assert not hits, f"{ok!r} matched {hits}"


def test_every_chapter_has_a_capture() -> None:
    pages = json.loads((SRC / "pages.json").read_text(encoding="utf-8"))
    missing = [ch["capture"] for p in pages["pages"] for ch in p["chapters"]
               if not (SRC / "chapters" / ch["capture"]).is_file()]
    assert not missing
    ids = [(p["id"], ch["id"]) for p in pages["pages"] for ch in p["chapters"]]
    assert len(ids) == len(set(ids)), "chapter ids are deep links and must be unique per page"


def test_committed_output_has_no_banned_pattern() -> None:
    _, banned = build.load_masks(SRC)
    pages = json.loads((SRC / "pages.json").read_text(encoding="utf-8"))
    for p in pages["pages"]:
        html = (SRC.parent / p["out"]).read_text(encoding="utf-8")
        hits = [name for name, pat in banned if pat.search(html)]
        assert not hits, f"{p['out']}: {hits}"


def test_output_matches_a_fresh_build(src: Path) -> None:
    build.build(src, src.parent / "out")
    pages = json.loads((SRC / "pages.json").read_text(encoding="utf-8"))
    for p in pages["pages"]:
        fresh = (src.parent / "out" / p["out"]).read_text(encoding="utf-8")
        committed = (SRC.parent / p["out"]).read_text(encoding="utf-8")
        assert fresh == committed, f"{p['out']} is stale: run python3 -I presentations/src/build.py"


def test_map_marks_one_node_at_most() -> None:
    with pytest.raises(build.BuildError):
        build.parse_map(["* A | one", "-> x", "* B | two"])


def test_capture_parsing() -> None:
    ev = build.parse_term([
        "$ curl -s https://<workspace-host>/x \\",
        "    -d a=b",
        "out",
        "# note",
        "> prompt",
        "! DENY because",
        "| a | b |",
        "|---|---|",
        "| x\\|y | z |",
    ])
    kinds = [e["k"] for e in ev]
    assert kinds == ["cmd", "cmd", "out", "note", "you", "verdict", "table"]
    assert ev[1]["cont"] is True
    assert ev[5]["v"] == "DENY"
    assert ev[6]["rows"] == [["x|y", "z"]]

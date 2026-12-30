# Presentation build

The three pages in `presentations/` are built from this folder. Do not edit the HTML by hand.

| File | What |
|---|---|
| `pages.json` | Each page and its chapters: title, kind (`term` or `map`), capture, caption, trap, prove |
| `chapters/<page>/*.txt` | The captures. Line prefixes: `$` command, `>` prompt, `#` note, `!` verdict, `|` table row. The format is documented at the top of `build.py` |
| `template.html` | The player shared by all three pages |
| `masks.json` | Banned patterns. The build refuses to write anything that still matches one after masking |
| `masks.local.json` | Your real-value to placeholder substitutions, plus `banned` patterns for private names (internal tools, customers) that must not be listed publicly. Gitignored, never committed |

## Refresh a chapter with a real capture

1. Run the commands against a demo workspace, never a work one.
2. Save each `$ command` line and its output into the chapter's capture file.
3. For every real value in the capture (host, IDs, emails, subjects), add a pair to `masks.local.json`:
   `{"substitutions": {"dbc-xxxx.cloud.databricks.com": "<workspace-host>"}}`.
4. Run `python3 -I presentations/src/build.py`. If a banned pattern remains, it names the file and line.
5. Review `git diff presentations/` by eye before committing.

## Test

```
python3 -m venv presentations/src/.venv
presentations/src/.venv/bin/pip install -r presentations/src/requirements-dev.txt
presentations/src/.venv/bin/python -m pytest -q presentations/src
```

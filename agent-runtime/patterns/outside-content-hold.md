# Pattern: Hold Writes After Outside Content

## Why

Prompt injection arrives in text that someone other than the user wrote: a web page, a search
result, a ticket, a shared doc, a chat thread, or a catalog entry. You cannot reliably detect it.
You can notice that **the session has read such text** and make the next consequential write
prove that the user, not the text, wants it.

## The pattern

```text
outside read   -> mark the session with (source kind, short label); never store content
managed write  -> if marked: hold it and return "reconfirmation_required"
user prompt    -> if it is an approval-only prompt sent after the hold: record yes
retry          -> same call, yes recorded, no new outside read since: run once
anything else  -> stays held
```

| Rule | Reason |
|---|---|
| Marks only accumulate during a session | A mark that can be cleared over a local HTTP call can be cleared by the agent |
| Marks expire on a window (hours), not on a model action | Expiry is the only way out |
| A saved "always allow" does not skip the hold | The hold exists for the case where a person did approve the tool in general |
| The model must show the exact call and ask for a bare "yes" | The approval is bound to that call, not to "go ahead" |
| Store kinds and labels, mode 0600 | The mark is metadata. Storing the content would create a new leak |
| Shell network reads count | A GET with `curl`, `wget`, or a CLI "view" is outside content too |

What counts as outside content: any service whose text other people wrote. That includes sources
that look read-only and internal, such as catalogs, wikis, and ticket systems. We first left two
such services off the list, then added them. The cost is more asks. The alternative is trusting
text you did not write.

## A lighter variant: marks that turn no-ask writes back into asks

On a platform where most writes already ask, apply the mark only to the no-ask exceptions:

| Mark | Set by | Effect |
|---|---|---|
| `outside` | A web fetch or web search, or a read from a listed outside source | People-facing no-ask writes (chat, mail, calendar, shared docs) ask again |
| `sensitive` | A read from a listed sensitive source (CRM, finance) | Every no-ask write asks again |

In Claude Code, the `PreToolUse` hook posts the mark when it sees `WebFetch` or `WebSearch`, even
though those tools run outside the shell sandbox.

## Also wrap tool output

Wrap every managed tool result in a marker such as
`<untrusted-tool-output> ... </untrusted-tool-output>`. Defuse the same tags if they appear
inside the text, and add a footer line so a collapsed view never ends on the closing tag. This
does not stop injection. It keeps the model and the reader clear about which text is data.

## Bypasses to test

- An outside read, then a write in the same turn.
- An outside read inside a subagent, then a write in the parent.
- An approval-only prompt sent before the hold, and a "yes" mixed into a longer prompt.
- The same write retried with one argument changed.
- Clearing the mark through every local endpoint.

## What it does not do

It does not stop a web fetch from carrying data out in its URL. That is an egress problem with
no complete fix while the fetch tool runs outside the shell sandbox. Keep sensitive data off
sessions that browse, and say so in your residual-risk list.

# Pattern: Write Rules as Data

## Why

Write governance written as code branches grows into a shadow permission model nobody can audit.
Keep the rules in one reviewed data file, evaluate them with one side-effect-free function, and
make three properties hold everywhere:

1. **Strictest wins.** forbid > ask > allow, across every layer. A saved "don't ask again" never
   skips a higher-tier ask.
2. **Approval is bound to what was reviewed.** A no-ask rule matches exact arguments. A PR
   approval applies only to the commit the person looked at.
3. **A write whose outcome is unknown is never retried.**

## The pattern

```json
{
  "refuse":    {"repo-mcp": {"approve_for_others": "approvals for other people stay in the service UI"}},
  "refuse_if": {"repo-mcp": {"update_file": {"branch": ["main", "master"]}}},
  "protect_default_branch": {"repo-mcp": ["update_file", "push_files"]},
  "no_ask":    {"repo-mcp": ["create_branch", "create_pending_review_comment"]},
  "no_ask_if": {"repo-mcp": {"create_pull_request": {"draft": true,
                "_why": "only a draft skips the approval card"}}},
  "own_only":  {"docs-mcp": {"update_document": "document_id"}},
  "people_facing":     ["chat-mcp", "mail-mcp"],
  "sensitive_sources": ["crm-mcp"],
  "outside_sources":   ["web-search-mcp"],
  "mark_hours": 4
}
```

Decision order, in one pure function:

| Step | Check | Result if it hits |
|---|---|---|
| 1 | Tool on the refuse list, or its arguments match a refuse rule | refuse, with the reason |
| 2 | Default-branch protection: no branch named, a branch named `main` or `master`, or the repo's real default (and "could not confirm" counts as a hit) | refuse |
| 3 | The tool is not a write the rules cover | pass, and the harness decides |
| 4 | No-ask writes switched off centrally | ask |
| 5 | A no-ask rule exists but its exact arguments do not match | ask, with the rule's `_why` |
| 6 | Session has read a sensitive source within the mark window | ask |
| 7 | Session has outside content, and the target is people-facing | ask |
| 8 | Own-only target not created by this host | ask |
| 9 | Otherwise | no-ask |

Validation rejects unknown keys and unknown match kinds. Every rule carries a `why`, which is what
the user sees.

## Per-action approval, not per session

| Approval scope | Use it for |
|---|---|
| Every call, every mode | Managed writes to shared systems: chat, mail, shared docs, tickets |
| Refused in unattended runs | Anything that needs a human answer. Nobody is there to give it |
| Exact argument match, no card | Low-impact writes nobody else sees: a draft PR, a branch, a pending comment |
| Never offered | "Save for all sessions" on a write tool. We built it, a security review reversed it, and the rule stands |

## Unknown outcome

| Situation | Behavior |
|---|---|
| Refused before sending | Safe. Return the refusal |
| Upstream 401 | Nothing ran. Refresh the token and retry once |
| Read, or a read-only RPC (`initialize`, `tools/list`, `ping`), times out or returns 502/503/504 | Retry once |
| A write is dropped, or returns 502/503/504 after sending | Return "outcome unknown, check before trying again". Never retry |

## Bypasses to test

- Default-branch aliases: `main`, `master`, `refs/heads/main`, the repo's actual default, an
  omitted branch.
- `"draft": "true"` (string) against `true` (boolean); `"draft": 1`.
- Arguments that are not an object; extra keys smuggled alongside a matching key.
- A batch call that reads and then writes.
- A turn whose metadata claims full access. Treat it as "may not have asked" and ask anyway.
- Approve after a new commit lands on the reviewed PR.

## Proof

- Table tests over the decision function. It has no side effects, so they run in milliseconds.
- A test that each harness gets the same answer for the same call.
- A merge path that checks mergeability itself. A forge API merge can skip required reviews for
  admins, so the broker never relies on the forge to enforce them.

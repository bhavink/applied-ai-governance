# Pattern: Kill Switch With a Trail

## Why

Sooner or later a release does something bad on every host at once. You need to stop it within
minutes, without SSH access to every machine. You also need the stop itself to be reviewable, so
a compromised account cannot use it to take everything down quietly, or to bring a revoked build
back.

## The pattern

```mermaid
flowchart LR
    PR["Pull request edits policy.json"] -->|"review and squash merge"| M["main"]
    M -->|"push, path filter on policy.json"| W["Publish workflow<br/>environment approval, admin bypass off"]
    W -->|"OIDC as a principal that can only write the control file"| F["Published control file"]
    W -->|"read back and compare"| F
    F -->|"polled every few minutes"| B["Broker on every host"]
    B -->|"refuse model, MCP and git calls; stop the host"| H["Host"]
```

Control file shape:

```json
{
  "version": 1,
  "pr": 412,
  "commit": "<40-hex merge commit>",
  "kill": {"scope": "below 0.5.23", "reason": "a broken release deletes skills on upgrade",
           "issue": "<link>"}
}
```

| Rule | Reason |
|---|---|
| Changes only by pull request | The stop has a reviewer, a diff, and a reason in history |
| The workflow refuses anything but a squash-merged PR commit | No direct pushes and no hand-edited files |
| The publishing principal can write only the control file | A leaked workflow token cannot change anything else |
| Read back after publish | A publish that silently failed is caught at publish time, not during the incident |
| `reason` at least 20 characters, scope `all` or `below <version>` | A kill without a reason, or with an unknown scope, is invalid |
| Development builds have no version | Only `all` stops them |
| A kill persists in the broker's own state (mode 0600) | A restart does not lift it. Only a new valid file does |

## Fail open or fail closed: choose per switch, and write it down

| Switch | Failure mode | Reason |
|---|---|---|
| **Kill** | A malformed file is ignored, so nothing changes | A bad publish must not stop every host, or restart a killed one |
| **Enable a risky feature** | Fail closed: on only with a fetched, valid file no older than a week where the flag is exactly `true` | Anything else (missing, stale, unknown key, non-boolean) means off |
| **Pause all sessions** | Fail open, with one visible warning a day | An outage at the file host would otherwise block every user |
| **Withdraw a version** | Installer refuses, launcher refuses to start | A known-bad build never runs again |
| **Minimum version** | Refuse to start and prompt an update | Old builds age out |

The kill row is the one people get wrong. It is a hard stop only when the file is well-formed.
Say so, and test the malformed cases.

## Bypasses to test

| Case | Expected |
|---|---|
| Not an object, `version: 2`, `pr` as a string, a short `commit` | Ignored, raises "not a control file" |
| Kill with no reason or a short reason | Ignored |
| Scope `some`, `below 0.5`, or a bare string | Ignored |
| Valid kill, then the broker restarts | Still killed |
| Valid kill, then the same file again | Still killed |
| A new valid file without a kill | Lifted |
| Version above the scope | Not killed |

## Proof

The cases above as unit tests over a pure decide function. Then a live drill on a staging host:
merge a kill, time how long until refusal, and confirm that host's calls stop.

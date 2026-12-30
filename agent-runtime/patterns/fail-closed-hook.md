# Pattern: A Hook That Fails Closed

## Why

Harness hooks such as Claude Code's `PreToolUse` let you add a decision the native rules cannot
make. They have two failure modes that quietly turn a guard into decoration:

1. **A crashed or timed-out hook is treated as no decision.** The call proceeds.
2. **A hook that is installed but never registered** in the active settings does nothing at all.

The pattern: every path through the hook that is not a confident allow emits **ask**. The whole
run has a deadline below the harness's hook timeout, and a test proves the hook is wired.

## The pattern

```python
#!/usr/bin/python3 -I
import json, signal, sys, urllib.request

DECIDER = "http://127.0.0.1:8765/decide"
TIMEOUT = 8      # per request
DEADLINE = 12    # whole run; must stay under the harness's hook timeout

def out(decision, reason):
    print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse",
          "permissionDecision": decision, "permissionDecisionReason": reason}}))
    sys.exit(0)

def main():
    signal.signal(signal.SIGALRM, lambda *a: out("ask", "couldn't check this in time, so it asks first"))
    signal.alarm(DEADLINE)
    try:
        event = json.load(sys.stdin)
        name, args = event.get("tool_name") or "", event.get("tool_input") or {}
        if not isinstance(name, str) or not isinstance(args, dict):
            raise ValueError
    except (ValueError, AttributeError):
        out("ask", "couldn't read this tool call, so it asks first")
    try:
        req = urllib.request.Request(DECIDER, method="POST",
              headers={"content-type": "application/json"},
              data=json.dumps({"tool": name, "args": args}).encode())
        d = json.load(urllib.request.urlopen(req, timeout=TIMEOUT))
        decision, reason = d["decision"], d.get("reason") or ""
    except Exception:
        out("ask", "couldn't reach the decision service, so it asks first")
    if decision in ("allow", "none"):
        return                      # no output: the harness's own rules decide
    if decision == "deny":
        out("deny", reason)
    out("ask", reason or "asks first")   # unknown decision values ask too

if __name__ == "__main__":
    main()
```

| Choice | Reason |
|---|---|
| `python3 -I` | Isolated mode: no user site-packages and no `PYTHON*` variables, so nothing the agent planted gets imported |
| No output for allow | The native rule still runs. The hook only tightens |
| One decision service | The broker answers for every harness, so Claude Code (hook) and Codex (refused at the broker) get the same decision |
| Pinned helper binaries | If a shell hook needs `jq`, call it by an absolute path the launcher resolved from a directory the sandbox cannot write. A `jq` planted on `PATH` would otherwise switch the guard off |
| Reason text | Says what happened and what to do next. It is a user message, not a stack trace |

## Bypasses to test

| Input | Expected |
|---|---|
| Not JSON, an empty body, a JSON array | ask |
| `tool_input` as a string, a list, or `null` | ask |
| Decider down, decider slower than the deadline | ask |
| Decider returns an unknown value, a missing key, or a non-JSON body | ask |
| Batch input that reads, then writes | Decided per call, with the write still asking |
| gzip or chunked body the decider cannot read | ask |

## Traps

- **The hook timeout is a cliff.** If your hook can run longer than the harness waits, the slow
  path fails open. Set the deadline below the timeout and test it with a decider that sleeps.
- **Hooks see only what the harness routes through them.** Web fetch, file tools outside the
  shell sandbox, and some executors may not pass through the same event. Map coverage per harness.
- **Fail-closed applies to required controls only.** Telemetry and advisory hooks should degrade
  visibly and let work continue.

## Proof

- Unit tests for every bypass row, run without a model.
- A **wiring test**: start the harness with the shipped settings and assert the hook is
  registered and trusted. The hook in the incident that taught us this was installed but never
  registered, and it guarded nothing.

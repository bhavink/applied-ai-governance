# Pattern: Credential Broker

## Why

Any credential the agent can read is a credential a steered agent can exfiltrate. Hiding it
in a file the agent "shouldn't" open is not enough. Run the agent with **no credential at all**
and put a small reverse proxy, the broker, between it and every upstream. The broker holds the
user's sign-in and adds the token only to requests it allows.

## The pattern

```mermaid
sequenceDiagram
    participant A as Agent (unprivileged user)
    participant B as Broker (separate OS user)
    participant G as Gateway / upstream API
    A->>B: request on loopback, placeholder token
    B->>B: normalize path, check allowlist, drop caller auth headers
    B->>G: same request with the user's real token
    G-->>B: response
    B-->>A: response, token never returned
```

| Piece | Rule |
|---|---|
| OS users | The agent runs as one user, and the broker runs as another. The broker's state directory is mode 0700 |
| Start | A setuid launcher takes no arguments, clears the environment, sets real, effective and saved uid and gid, drops supplementary groups, runs one fixed binary path, and opens the state directory with `O_NOFOLLOW` and then `fchdir`, so the path cannot be swapped after the check |
| Agent config | Points at the loopback broker URL with a placeholder token, for example `ANTHROPIC_AUTH_TOKEN=via-broker` |
| Allowlist | A path-prefix allowlist per upstream; everything else returns 403 |
| Headers | Drop the caller's `Authorization` and hop-by-hop headers, then set the broker's own |
| Refresh | The broker refreshes the token, so the agent never sees an expiry |
| Logs | One line per request: method, path class, status. No headers, no bodies |

```python
HOP = {"connection", "keep-alive", "proxy-authorization", "te", "trailers",
       "transfer-encoding", "upgrade", "host", "authorization", "content-length"}

def safe_path(path):
    """The allowlist is a prefix match, so refuse anything an upstream could
    normalize into a different path."""
    p = path
    for _ in range(2):                          # decode twice: catches double encoding
        p = urllib.parse.unquote(p)
    if "\\" in p or "//" in p or "\x00" in p:
        return False
    if re.search(r"%(2e|2f|5c)", path, re.I):   # encoded . / \ in the raw path
        return False
    return not any(seg in (".", "..") for seg in p.split("/"))

def forward_headers(incoming, token):
    fwd = {k: v for k, v in incoming.items() if k.lower() not in HOP}
    fwd["Authorization"] = "Bearer " + token
    return fwd
```

## Bypasses to test

| Attempt | Expected |
|---|---|
| `/allowed/../admin`, `/allowed/%2e%2e/admin`, `/allowed/%252e%252e/admin` | 400 |
| `/allowed//admin`, `/allowed\admin`, a NUL byte | 400 |
| A request carrying its own `Authorization: Bearer <stolen>` | Upstream sees the broker's token |
| Signal the broker, replace its binary, symlink its state directory | All fail as the agent user |
| Read the broker's home directory or `/proc/<broker-pid>/environ` | Permission denied |
| Run a write tool through the broker after the kill switch fires | Refused |

## Traps

- **Do not let the broker trust anything the agent controls.** That includes the `User-Agent`, a
  custom header, or the client's claimed harness name. If a rule relaxes for "requests from
  harness X", the agent can claim to be X from the shell unless the sandbox keeps the shell off
  the broker port. Name the sandbox as the control, or give each harness a secret the agent
  cannot read.
- **The token scope is the real ceiling.** If the upstream token can call every API, the
  allowlist is the only limit. Review allowlist changes as security changes.
- **Human-facing text comes from the broker, not from tools.** Sign-in codes and links live in a
  fixed session notice. A tool that returns a device code lets a steered agent phish the user.
- **Platform quirks break loopback names.** Some sandbox platforms rewrite `/etc/hosts` at boot.
  Use numeric loopback addresses, not custom host names.

## Proof

- A unit test for each bypass row above.
- A host test, run as the agent user, that tries to read, signal, and replace the broker.
- A gateway usage query showing the human's identity on calls the agent made.

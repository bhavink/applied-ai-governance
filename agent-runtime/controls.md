# Control Catalog

Each control has one row, stating what enforces it, how it is proven, and its honest state. Use the
same format for your own platform. A control without a proof column is decoration.

**State values.** *Met*: enforced and tested on the shipped build. *Accepted*: a known gap with a
written reason and an owner. *Open*: not yet in place.

## Identity and credentials

| Control | Mechanism | Verification | State |
|---|---|---|---|
| No credential the agent can read | Sign-in held by a separate OS user; the broker adds the token per request; agent config holds placeholders | Read attempts as the agent user; a test that a forged `Authorization` header is replaced | Met |
| Token used only on allowlisted APIs | Path-prefix allowlist with normalization refusal | Encoded and dot-segment bypass table | Met |
| Broker token scope | Upstream tokens are often all-APIs; the allowlist is the only narrowing | Allowlist reviewed as a security change | Accepted: narrow the scope when the platform supports it |
| Client identity is not authentication | A broker that relaxes a rule when the `User-Agent` names a particular harness is only as strong as the sandbox that keeps the agent off loopback | Gate probe that the shell cannot reach the broker port directly | Accepted, with the sandbox named as the enforcing control. Better: a per-harness secret the agent cannot read |
| OAuth only, with automatic refresh | PKCE sign-in; refresh inside the broker | Expired-token test | Met |
| Per-user attribution | The user's own token on every call, plus request tags | Gateway usage rows show the human | Met |
| Sign-in codes cannot be steered | Fixed session notice; tools never return codes | Tool output test | Met |

## Harness

| Control | Mechanism | Verification | State |
|---|---|---|---|
| Shell sandboxed, no escape | Claude Code `sandbox.enabled`, `failIfUnavailable`, `allowUnsandboxedCommands: false`; Codex sandbox modes locked in `requirements.toml` | Gate probe: an unsandboxed command is refused | Met |
| Every managed write asks | Claude Code `permissions.ask`; Codex granular approval policy | Each write tool called once per mode | Met |
| Saved allow cannot skip a write | Ask rules outrank allow rules | Add an allow rule, then re-run the write | Met |
| Users cannot disable rules | Bypass mode off; settings root-owned | Edit the user settings, then re-run | Met |
| Unattended runs make no remote change | Non-interactive mode refuses anything that needs approval | Headless run attempting a write | Met |
| Managed MCP only | `allowManagedMcpServersOnly`, an empty `allowedMcpServers` for plugins; Codex MCP identity pinned by exact URL | User-added server does not load | Met |
| Hooks fail closed where they can | A hook that cannot read its input or reach its decider returns ask, with a deadline under the harness timeout | Malformed input, slow decider, and dead decider tests | Met |
| Hooks crash or time out | Upstream harnesses treat a crashed or timed-out hook as no decision | Documented | Accepted: the sandbox remains the wall |
| Machine-level enforcement on laptops | Requires MDM-delivered managed settings | MDM inventory | Open wherever MDM is absent |

## Tools and writes

| Control | Mechanism | Verification | State |
|---|---|---|---|
| Strictest decision wins | forbid > ask > allow across every layer | Conflicting-rule table | Met |
| Write approval bound to what was reviewed | Exact-argument no-ask rules; PR approval only on the reviewed head commit | Changed-head and string-versus-boolean tests | Met |
| Default branch protected | Writes naming a default branch are refused; unknown default refuses | Alias table (`main`, `master`, the repo's real default) | Met |
| No blind retry of writes | Only reads and read-only RPC methods retry; others return "outcome unknown" | Dropped-after-send test | Met |
| Outside-content hold | A read of text other people wrote marks the session; the next people-facing write asks | Mark cannot be cleared over HTTP; hold survives a saved allow | Met |
| Web fetch exfiltration | Fetch runs outside the shell sandbox | Documented | Accepted: session mark plus write asks |
| Unreviewed tools | Unlisted tools count as writes or are hidden; a server's own `destructiveHint` is not trusted | Unknown-tool test | Met |
| Mutation budgets | Per-session and per-hour write and destructive-call counters, outside the model | Counter tests under a lock | Met |

## Network and supply chain

| Control | Mechanism | Verification | State |
|---|---|---|---|
| Shell reaches only allowlisted hosts | Sandbox `allowManagedDomainsOnly`, `strictAllowlist` | `curl` to an arbitrary host | Met |
| Domain allowlist is not full egress control | The allowlist admits everything sent to an allowed domain; tools that ignore the proxy variable break rather than leak | Documented | Accepted |
| Packages only from the proxy | Index and registry variables pinned in managed env; registry overrides refused | Override by flag, by variable, by abbreviation | Met |
| Pinned and verified inputs | Base image by digest; binaries checksum-pinned; lockfile installs with scripts off; `--require-hashes` | Pin tests in CI | Met |
| No fixable Critical or High shipped | Scanner gate before push, expiring exceptions, daily rescan | Scan test | Met |
| Image signed | Digest-pinned and built in CI, but not signed | Documented | Open |

## Operations and observability

| Control | Mechanism | Verification | State |
|---|---|---|---|
| Kill switch with a trail | PR-only policy file, gated publish, broker polls | Scope, restart, and lift tests | Met |
| Malformed kill file | A file that is not well-formed is ignored, so nothing changes | Malformed-file table | Accepted by design: a bad publish must not stop or restart every host. State it, because the switch is otherwise a hard stop |
| Idle exposure bounded | Idle stop with user-chosen bounded values; the platform cap is the backstop | Stay-awake test | Met |
| Metadata-only logs | One line per request; no headers or bodies; argument names and hashes, never values | Collector rejects unknown fields | Met |
| Destructive actions audited | Local append-only log of each destructive action that ran, with secrets removed | Audit row per destructive test | Met |

## Sources for the harness keys

- [Claude Code managed settings](https://code.claude.com/docs/en/managed-settings)
- [Claude Code sandboxing](https://code.claude.com/docs/en/sandboxing)
- [Codex security and sandbox](https://developers.openai.com/codex/security/)
- [Omnigent policies](https://github.com/omnigent-ai/omnigent/blob/main/docs/POLICIES.md)

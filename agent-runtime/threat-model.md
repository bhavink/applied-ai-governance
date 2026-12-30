# Threat Model: the Agent as a Hostile Insider

**Trust stance.** The agent runs as an unprivileged user and is assumed hostile. Prompt injection
may come from web pages, MCP results, repository files, or issue text, and is assumed to succeed.
The user is trusted to approve or refuse what they are shown. The image, the admin config, and
the release pipeline are trusted only when their integrity is verified.

**Out of scope.** The owner of an unmanaged machine, who can always run an ungoverned agent.
Vulnerabilities in the hypervisor or the cloud provider.

## Assets

| Asset | Why it matters |
|---|---|
| The user's sign-in (OAuth refresh and access tokens) | Whoever holds it acts as that person on every API it can reach |
| Data reachable as the user | The agent reads with the user's full rights unless something narrows them |
| Other people's attention (chat, mail, shared docs, PR approvals) | A steered write lands in front of people who trust the sender |
| Source repositories and their default branches | A push becomes production code |
| The control plane itself (managed settings, hooks, policy files, broker) | If the agent can edit it, every other control is advisory |
| The host image and release bundle | One bad artifact runs on every host |
| Spend and exposure time | An idle or looping host costs money and stays reachable |

## Threats and controls

| Threat | Control | Layer | How to verify |
|---|---|---|---|
| Agent reads the token from disk or the environment | Token held by a separate OS user in a mode-0700 directory; agent configs carry placeholders only | Host | As the agent user, try to read the broker's home directory and the environment: both fail |
| Agent uses the token against any API it likes | A broker adds the token only on allowlisted path prefixes; everything else returns 403 | Identity | Request a path outside the list: 403 |
| Agent smuggles a path past the allowlist (`..`, `%2e`, `\`, double encoding) | Refuse dot segments, empty segments, backslashes, and encoded `.` `/` `\` after decoding twice | Identity | Table test of each encoded form: all return 400 |
| Agent sends its own credential | Broker drops the incoming `Authorization` and hop-by-hop headers and sets its own | Identity | Send a forged header: upstream sees the broker's token |
| Agent stops or replaces the broker | Broker runs as its own uid through a setuid launcher that takes no arguments, clears the environment, and opens its state with `O_NOFOLLOW` | Host | As the agent, signal the broker and swap its state directory with a symlink: both fail |
| Agent gains root | No sudo; admin directories root-owned with no group or other write | Host | Gate probe: `sudo` absent, admin files not writable |
| Unreviewed MCP server, plugin, or skill is added | Admin MCP allowlist in each harness's managed config, exclusive when present; plugins only from one reviewed marketplace | Harness | Add a server as the user: it does not load |
| Steered write to people | Every managed write asks, unless it matches an exact reviewed no-ask rule. Approvals for others and permission grants are refused | Tool | Bypass table: aliases, string `"true"` against boolean, batches that read then write |
| A saved "always allow" skips write approval | Ask rules outrank allow rules; bypass mode disabled | Harness | Add an allow rule, then call the write: it still asks |
| Shell exfiltration | Harness sandbox with its own network namespace; only the gateway and the broker are reachable; no unsandboxed escape | Network | `curl` to an arbitrary host from inside the session: refused |
| Web fetch exfiltration | **Not closed.** Fetch runs inside the harness, outside the shell sandbox. The hook marks the session so later people-facing writes ask | Harness | Documented residual risk |
| Malicious package | Only the package proxy is reachable; hash-locked installs; registry overrides refused | Supply chain | `pip install --index-url` to another index: refused; a direct download: unreachable |
| Poisoned skill | Packer refuses symlinks, binaries, oversized files, and secret-shaped strings; public skills need a user yes and a pinned commit | Supply chain | Pack a skill containing a token pattern: refused, with file and line reported but never the value |
| Agent pushes or reads with a git credential | No git credential on the host; a fetch-only broker route; pushes go through a reviewed MCP write that refuses default branches | Tool | `git push` from the shell: 403 |
| Lateral movement between users | One VM per user, no inbound connections, owner-only host access | Network | Reach another user's host from inside a session: dropped |
| Compromised image or bundle | Digest pins, attested bundle verified before unpack, registry write limited to the release principal | Release | Tamper with a bundle byte: install refuses |
| Known CVE shipped | Scanner gate blocks fixable Critical and High before push; per-CVE exceptions expire; daily rescan from the SBOM | Supply chain | Push an image with a known fixable High: blocked |
| Secret committed | gitleaks over full history on every PR; CI jobs start with `permissions: {}` | CI | Seeded test secret fails the job |
| Bad release already running everywhere | Kill switch: a pull request changes a policy file, a gated workflow publishes it, and every broker polls it | Operations | Publish a kill for a version range: matching hosts stop, others do not |
| Telemetry leaks content | Counts only; field allowlists per event kind; unknown fields rejected | Observability | Send an event with an extra field: 400 |
| A write is duplicated by a retry | Never retry a write whose outcome is unknown; return "outcome unknown, check before trying again" | Tool | Drop the connection after send: no second call upstream |
| An approval covers code that changed later | Approve only the reviewed head commit, refusing otherwise; fail closed if the forge does not answer | Tool | Push after review, then approve: refused |
| Device-code phishing through agent output | Sign-in codes appear only in a fixed, root-owned session notice; tools never return a code | Identity | Ask the agent to start a sign-in: no code in tool output |
| Credential printed in a prompt or tool output | Prompt guard blocks recognized secrets; tool output is redacted in the decoded strings, then re-scanned before it is reported clean | Harness | Secret split across fields, in an object key, and JSON-escaped: all redacted or withheld |
| Agent writes its own instructions or grants itself access | Writes to project instruction files, `.git/hooks`, `.git/config`, and the wrapper's grant commands are refused from inside a session | Harness | Each path and spelling in a table test |

## Residual risks to state plainly

| Risk | Why it remains | What narrows it |
|---|---|---|
| Web fetch carries data in a URL | The fetch tool is outside the shell sandbox | Session mark that makes later writes ask; keep sensitive data off sessions that fetch |
| Exfiltration to an allowed domain | A domain allowlist admits everything sent to that domain | Credentials hidden from the agent; allow only your own gateway |
| Broker token is broad | The upstream token often carries a wide scope; the path allowlist is the only limit | Keep the allowlist short, and review it as a security change |
| Agent can reach the broker over loopback | The broker must be reachable to be useful | Never let the broker trust a client-supplied identity such as `User-Agent`; see [controls.md](controls.md) |
| Hooks fail open when they crash or time out | Upstream harness behavior | Keep hook deadlines under the harness timeout; the sandbox is the wall |
| Laptop without MDM | User-level settings can be removed by the user | Machine-level managed config delivered by MDM |

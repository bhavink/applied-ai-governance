# Governed Agent Runtime

A coding agent holds a shell, a set of MCP tools, and a credential that acts as a real person. One
poisoned web page, README, or tool result can steer it. The question this section answers: **how do
you let people run Claude Code or Codex against real systems, so that a steered agent still cannot
leak data, act as someone else, or make a change nobody approved, without slowing everyday work?**

The answer that holds up in practice:

- **Treat the agent as a hostile insider.** Assume prompt injection succeeds. Every control must
  hold when the model is actively trying to get around it.
- **Put no control inside the agent.** A system prompt explains policy. It does not enforce it.
  Enforcement lives in the sandbox, the launcher, the policy engine, the gateway, and the data
  platform, none of which the agent can edit.
- **Enforce each threat at the layer that can actually see it.** Parsing a shell string is a
  convenience. The sandbox is the wall.
- **Keep friction at trust boundaries.** Reads, searches, and edits inside the workspace run
  freely. Approvals appear when an action leaves the workspace, touches other people, or cannot
  be undone.

Everything here comes from building and running a governed coding-agent platform. Each control
listed has a test, and the known gaps are stated alongside it.

## The five layers

```mermaid
flowchart TD
    U["User at a terminal or browser"] -->|"prompt"| H["1. Harness: Claude Code or Codex<br/>native sandbox, permissions, hooks, managed settings"]
    H -->|"every tool call and shell command"| O["2. Omnigent policies<br/>ALLOW / ASK / DENY with session state"]
    O -->|"model and MCP calls as the user"| G["3. Unity Gateway<br/>permissions, limits, budgets, usage records"]
    H -->|"shell network traffic"| N["4. Network<br/>sandbox allowlist, serverless egress control, Private Network Gateway"]
    G -->|"SQL and tool calls under the user's identity"| D["5. Unity Catalog<br/>grants, row filters, column masks, USE CONNECTION"]
```

| Layer | What it is good at | What it cannot see | Reference |
|---|---|---|---|
| **1. Harness-native** | Filesystem and network confinement of the shell, per-tool ask/deny rules, lifecycle hooks, settings the user cannot override when delivered root-owned | Anything outside its own process, such as a second harness, a direct HTTP client, or another machine | [Claude Code sandboxing](https://code.claude.com/docs/en/sandboxing), [managed settings](https://code.claude.com/docs/en/managed-settings), [hooks](https://code.claude.com/docs/en/hooks), [Codex security](https://developers.openai.com/codex/security/) |
| **2. Omnigent policies** | One policy set across harnesses. Stateful decisions (what this session already read, spent, or changed), cost budgets, git-host and chat policies, tool allowlists | Calls the harness makes outside the policy hook. For example, Codex `apply_patch` file edits go through Codex's own approval path, and Git and chat policies do not see a script calling an API with a token | [Omnigent policies](https://github.com/omnigent-ai/omnigent/blob/main/docs/POLICIES.md), [Omnigent on Databricks](https://docs.databricks.com/aws/en/omnigent/) |
| **3. Unity Gateway and `ug`** | A single governed path for model and MCP traffic, the user's identity on every call, `EXECUTE` permission per model service, rate limits, budgets, usage tables, managed MCP services and skills | The shell, local files, and any traffic that does not go through the gateway | [AI governance guide](https://docs.databricks.com/aws/en/ai-gateway/ai-governance), [unity-gateway CLI](https://github.com/databricks/unity-gateway) |
| **4. Network** | On the host: the harness sandbox domain allowlist. On Databricks serverless: [serverless egress control](https://docs.databricks.com/aws/en/security/network/serverless-network-security/network-policies) (deny by default) and [Private Network Gateway](https://www.databricks.com/blog/introducing-private-network-gateway) (a private path into your VPC, VNet, or on-premises network) | What travels inside an allowed destination. A domain allowlist is not data loss prevention | Linked in the previous column |
| **5. Data** | The final data decision, made as the real user: grants, row filters, column masks, `USE CONNECTION` | Whether the user should have asked, and what happens to the answer afterwards | [Unity Catalog access control](https://docs.databricks.com/aws/en/data-governance/unity-catalog/access-control) |

Facts about each layer that change designs:

- **Omnigent comes in two forms.** Open-source Omnigent runs on your own server and accepts custom
  Python policies. Managed Omnigent on Databricks supports built-in contextual policies and custom
  CEL policies, but [not custom Python policies](https://docs.databricks.com/aws/en/omnigent/).
  Policies evaluate from session to agent spec to server-wide, and a DENY short-circuits the rest.
- **Omnigent's `enforce_sandbox` network option is a single on/off switch** (`allow_network`).
  Use the sandbox's own egress rules, or the harness allowlist, for per-domain control.
- **Serverless egress control and Private Network Gateway do nothing for an agent on a laptop.**
  They govern traffic leaving Databricks serverless compute. A laptop agent's shell reaches the
  internet through the laptop's own network. The egress policy is evaluated before traffic
  reaches the Private Network Gateway, so a destination can resolve and still be refused.
  Availability of Private Network Gateway varies by cloud: public preview on Azure, private
  preview on AWS at the time of writing.
- **Gateway routing governs model calls, not agent actions.** Putting `ug` in front of Claude
  Code does not sandbox its shell or decide which MCP tools it may call.

## Tools behind the gateway: custom MCP servers

When you build your own MCP server in front of Databricks data and compute, it is the choke point
where scopes, grants, and audit meet. These five rules make it one:

| Rule | Why |
|---|---|
| The server never manufactures identity | It calls Databricks with the token it received (the user's OBO token, or an exchanged token), so row filters and masks fire for the real caller |
| Scopes cap the token; grants decide the access | `sql`, `genie`, and `serving` gate which APIs a token can call. Unity Catalog grants, `EXECUTE`, and `USE CONNECTION` decide what it can reach. Revoking either one blocks the call |
| External credentials live in UC connections | `CREATE CONNECTION ... TYPE HTTP` with the secret stored inside it, and `GRANT USE CONNECTION` to the roles that need it. Revoking takes effect immediately, needs no redeploy, and is audited. This stops a confused-deputy call even when the agent is steered |
| Every call is traced and audited, denials included | One record per call: request id, caller, tool, status, latency. The audit write runs in the background and never blocks the response, and tokens are never logged |
| Bound the expensive calls | Rate-limit Genie per workspace and return a retry hint; cap SQL concurrency; back off on 429 |

Register the server with Unity Gateway so agents reach it as a managed MCP service, not through
local config. For new multi-agent orchestration, build a custom agent loop on Databricks Apps.
The Supervisor API is a deprecated Beta. Identity mechanics are in [../identity/](../identity/).

```sql
CREATE CONNECTION external_api_conn TYPE HTTP
  OPTIONS (host 'https://api.example.com', port '443', base_path '/',
           bearer_token secret('<secret-scope>', '<secret-key>'));
GRANT USE CONNECTION ON CONNECTION external_api_conn TO `agents-privileged`;
```

## Which layer enforces what

P marks the primary enforcer, the layer that must hold. S marks a secondary layer that narrows the
damage or records it. A dash means that layer does not help.

| Threat | Harness | Omnigent | Gateway | Network | Data |
|---|---|---|---|---|---|
| Agent reads a credential from disk or the environment | P (sandbox read rules; the credential is not on the host at all, see [credential broker](patterns/credential-broker.md)) | S (deny-by-default environment for spawned CLIs) | - | - | - |
| Shell sends data to an arbitrary host (`curl`, `nc`, tunnels) | P (sandbox network allowlist, no unsandboxed escape) | S | - | P on serverless (egress control) | - |
| Web fetch carries data out in a URL | S (the hook marks the session so later writes ask) | S | - | - | - |
| Steered write to other people (chat, mail, docs, PR approval) | P (managed ask rules) | P (`slack_policy`, `gmail_policy`, `github_policy`) | S (usage record) | - | - |
| Push to a default branch, force push, mass delete | P (permissions, hooks) | P (`github_policy`, `block_working_dir_changes`) | - | - | - |
| User or agent adds an unreviewed MCP server, plugin, or skill | P (managed MCP allowlist, strict marketplaces) | S (`block_skills`, `allow_only_tools`) | P (only registered MCP services and skills) | - | - |
| Agent reads data the user should not see | - | - | S (passes the user's identity) | - | P (row filters, column masks, grants) |
| Runaway spend or a tool-call loop | - | P (`cost_budget`, `max_tool_calls_per_session`) | P (rate limits, budgets) | - | - |
| Malicious or typosquatted package | S (guard against registry overrides) | S (install-source policy) | - | P (only your package proxy reachable) | - |
| Agent weakens its own controls | P (root-owned managed settings, bypass mode disabled) | P (policy changes always ask) | - | - | - |
| Call to a private system (database, internal API) | - | - | - | P (Private Network Gateway plus egress policy) | P (`USE CONNECTION`) |

## Choose your setup

| Setup | Harness layer | Omnigent | Gateway | Network | What it does not stop |
|---|---|---|---|---|---|
| **Developer laptop** | Managed settings delivered by MDM. Without MDM there is no machine-level enforcement | Optional: self-hosted, or managed with the laptop as host | `ug` with the workspace pinned in managed config, see [ug/managed-workspace.md](ug/managed-workspace.md) | Harness sandbox allowlist only. Serverless egress control and Private Network Gateway do not apply | The machine owner can run an ungoverned agent with a personal key |
| **Managed sandbox host** (your image, one per user) | Root-owned managed settings baked into the image, agent runs as an unprivileged user, a credential broker holds the sign-in | Managed or self-hosted, with the host registered | All model and MCP traffic through a local broker to the gateway | Sandbox allowlist reaching only the gateway and the broker | Web fetch exfiltration; anything the broker's path allowlist permits |
| **Databricks Sandbox through managed Omnigent** | Harness defaults on the managed host | Managed: built-in and CEL policies | Built in. [You cannot bring your own model keys](https://docs.databricks.com/aws/en/omnigent/) on a Sandbox host | Serverless egress control: confirm it covers this compute type in your cloud's documentation before relying on it | Controls the managed host does not expose to you |

## In this section

| Doc | Read it for |
|---|---|
| [threat-model.md](threat-model.md) | Assets, threats, the control for each, and how to prove it holds |
| [controls.md](controls.md) | The control catalog with mechanism, verification, and honest state, including the gaps |
| [patterns/credential-broker.md](patterns/credential-broker.md) | Keep every token outside the agent's reach |
| [patterns/managed-settings.md](patterns/managed-settings.md) | Claude Code and Codex admin settings the user cannot relax, generated from one source |
| [patterns/fail-closed-hook.md](patterns/fail-closed-hook.md) | A hook that asks when anything goes wrong, and stays under the harness timeout |
| [patterns/write-rules-as-data.md](patterns/write-rules-as-data.md) | Strictest wins, approval bound to what was reviewed, no blind retries |
| [patterns/outside-content-hold.md](patterns/outside-content-hold.md) | Hold the next write after the session reads text someone else wrote |
| [patterns/guard-parsing.md](patterns/guard-parsing.md) | The shell forms that slip past prefix rules, and how to normalize them |
| [patterns/kill-switch.md](patterns/kill-switch.md) | Stop every host from a reviewed pull request |
| [patterns/ci-identity-and-supply-chain.md](patterns/ci-identity-and-supply-chain.md) | Secretless CI, pinned inputs, attested artifacts |
| [patterns/upgrade-compat.md](patterns/upgrade-compat.md) | Upgrade the harness CLI without silently losing a control |
| [patterns/testing-guards.md](patterns/testing-guards.md) | Bypass classes, gate probes, and which tests block a release |
| [learnings.md](learnings.md) | What broke, what we reversed, and the rule each one taught |
| [ug/quickstart.md](ug/quickstart.md) | Run a coding agent through Unity Gateway |
| [ug/managed-workspace.md](ug/managed-workspace.md) | Pin every developer's agent to one gateway workspace |
| [omnigent-demo/](omnigent-demo/) | Runnable Omnigent policies with a pytest suite that asserts each verdict |

## Compile policy into native enforcement

When you govern several harnesses, write the policy intent once and render it into each harness's
own enforcement point. Do not route every call through a home-built engine. Custom code fills only
the gaps a harness cannot enforce, and the launcher reports which of the three states each control
is in before the session starts:

```text
workspace writes      enforced (native sandbox)
shell policy          enforced (native rules + supplemental hook)
file-edit approval    enforced (native permissions)
network allowlist     enforced (native sandbox)
web fetch egress      not covered (session marked; later writes ask)
```

| Control | Codex CLI | Claude Code | Omnigent |
|---|---|---|---|
| Filesystem and network isolation | Native sandbox, modes locked in `requirements.toml` | Native Bash sandbox; file tools run outside it, so they need permissions or hooks | `enforce_sandbox` (bubblewrap on Linux, Seatbelt on macOS) |
| Human approval | Approval policy, granular rules | Permission ask rules | ASK verdict |
| Admin enforcement | `requirements.toml` (enforced, not defaults) | Managed settings, root-owned or MDM-delivered | Server-wide policies |
| Lifecycle interception | Supported events only; do not assume parity with Claude Code | PreToolUse, PostToolUse, prompt and subagent hooks | Tool-call policies; a DENY or ASK on the start probe is logged and ignored |

A control that cannot be installed on the harness in front of you is reported as missing, and a
required one stops the launch. Never present a protection as active because a config key exists.
Prove it with the behavior tests in [patterns/testing-guards.md](patterns/testing-guards.md).

# Pattern: Managed Settings the User Cannot Relax

## Why

User settings are suggestions. A user, or an agent with write access to the home directory, can
change them. Claude Code and Codex both read an **admin layer** that outranks user and project
config. Put every control you rely on there, deliver it root-owned or through MDM, and generate it
from one source so harnesses do not drift apart.

## The pattern

**Claude Code** `managed-settings.json` (on Linux `/etc/claude-code/`, on macOS
`/Library/Application Support/ClaudeCode/`; see [managed settings](https://code.claude.com/docs/en/managed-settings)):

```json
{
  "env": {
    "ANTHROPIC_BASE_URL": "http://127.0.0.1:8765/ai-gateway/anthropic",
    "ANTHROPIC_AUTH_TOKEN": "via-broker",
    "PIP_INDEX_URL": "https://<your-package-proxy>/pypi/simple",
    "npm_config_registry": "https://<your-package-proxy>/npm/",
    "NODE_USE_ENV_PROXY": "1"
  },
  "allowManagedMcpServersOnly": true,
  "allowedMcpServers": [],
  "strictKnownMarketplaces": [{"source": "github", "repo": "<org>/<reviewed-marketplace>"}],
  "sandbox": {
    "enabled": true,
    "failIfUnavailable": true,
    "allowUnsandboxedCommands": false,
    "network": {
      "allowedDomains": ["<your-workspace-host>", "127.0.0.2:8767"],
      "allowManagedDomainsOnly": true,
      "strictAllowlist": true
    }
  },
  "permissions": {
    "ask": ["mcp__chat__send_message", "mcp__repo__create_pull_request"]
  }
}
```

**Codex** `requirements.toml`, whose values are enforced rather than defaults (see
[Codex security](https://developers.openai.com/codex/security/)):

```toml
allowed_sandbox_modes = ["read-only", "workspace-write"]
allowed_approval_policies = [{ granular = { sandbox_approval = false, rules = true,
  skill_approval = true, request_permissions = false, mcp_elicitations = true } }]
allowed_approvals_reviewers = ["user"]

[mcp_servers.repo.identity.url]
match = "exact"
value = "http://127.0.0.1:8765/mcp/repo"
```

| Key | What it closes |
|---|---|
| `failIfUnavailable` | A host where the sandbox cannot start runs nothing, instead of running unsandboxed |
| `allowUnsandboxedCommands: false` | The model asking to "retry outside the sandbox" |
| `allowManagedDomainsOnly`, `strictAllowlist` | User or project settings adding domains |
| `allowManagedMcpServersOnly` | User-added MCP servers |
| `strictKnownMarketplaces` | Plugins from anywhere but one reviewed marketplace |
| `permissions.ask` on write tools | Ask rules outrank allow rules, so a saved "always allow" cannot skip a write |
| Codex `sandbox_approval = false` | Codex offering to run a command outside its sandbox |
| Codex MCP `identity.url` exact match | A server registered under a trusted name but pointing elsewhere |
| `NODE_USE_ENV_PROXY=1` | Recent Node ignoring `HTTPS_PROXY`, so package installs fail inside the sandbox |

## One source, generated configs, drift test

Keep one inventory file (servers, tools, write classes) and generate every harness file from it.
Commit the generated files. A unit test regenerates into a temporary directory and fails if the
output differs from what is committed. Adding a tool server is then one edit, and Claude Code and
Codex can never disagree about which tools ask.

## Traps

- **Nested sandboxes.** bubblewrap inside a microVM may not be able to mount a fresh `/proc`.
  Claude Code's `enableWeakerNestedSandbox` exists for that case. Know that you are trading
  isolation for the ability to run at all, and record the trade.
- **Disabling plugin hooks can break the orchestrator.** A blanket "no plugin hooks" setting also
  drops hooks your orchestrator relies on, which can break approvals. Restrict the marketplace
  instead.
- **Login shells run user-writable code.** Run setup commands inside the sandbox with
  `bash --noprofile --norc -c`. Otherwise an agent-planted line in `.bashrc` runs during setup.
- **Paths move between versions.** Confirm each harness's managed-file path on the exact build
  you deploy. The Windows paths differ by harness and version.
- **Root-owned on a host is not MDM on a laptop.** On a laptop without MDM, the user can delete
  user-level enforcement. Say so in your status table.

## Proof

- A gate probe on the built image. Positive rows: your servers load. Negative rows: a user-added
  server does not load, bypass mode is unavailable, an unsandboxed command is refused.
- A **baseline run** with the admin files removed, in which every control row must fail. If a row
  still passes without the admin file, it is not testing the admin file.

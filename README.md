# Applied AI Governance

Field-tested patterns for the three places AI governance breaks in practice:

- **Whose identity reaches the data** when an agent, an app or a proxy sits in between.
- **How outside users get in** with their own identity provider and no platform account.
- **How to run coding agents you don't trust** on real systems without slowing people down.

Each pattern has the same shape: the decision, the pattern that works, the traps, how to prove it holds, and what to do when it fails. The examples use Databricks (Unity Catalog, Unity Gateway, Omnigent, Databricks Apps), and the principles carry over to any platform.

[Rendered site and decks](https://bhavink.github.io/applied-ai-governance/)

## Areas

| Area | The question | Start with |
|---|---|---|
| [Identity for AI](identity/) | Which identity reaches the data, and how do you prove it? | [identity/README.md](identity/README.md), then [apps and proxies](identity/apps-and-proxies.md), [workload identity](identity/workload-identity.md) and [proving who called](identity/proving-who-called.md) |
| [External users](identity/external-users/) | How do partners and customers use your AI tools with their own sign-in and still get row-level enforcement? | [identity/external-users/README.md](identity/external-users/README.md), with the runnable SQL and exchange script alongside |
| [Agent runtime](agent-runtime/) | How do you let Claude Code or Codex work on real data when one poisoned input can steer them? | [agent-runtime/README.md](agent-runtime/README.md), then the [threat model](agent-runtime/threat-model.md), [controls](agent-runtime/controls.md), [patterns](agent-runtime/patterns/) and [learnings](agent-runtime/learnings.md) |

[PRINCIPLES.md](PRINCIPLES.md) lists the rules that cut across all three, each paired with a check you can run.

## Run something

| What | Where |
|---|---|
| Point Claude Code or Codex at Unity Gateway | [agent-runtime/ug/quickstart.md](agent-runtime/ug/quickstart.md) |
| Pin every developer to one gateway workspace | [agent-runtime/ug/managed-workspace.md](agent-runtime/ug/managed-workspace.md) |
| Omnigent policies with a verdict test suite | [agent-runtime/omnigent-demo/](agent-runtime/omnigent-demo/) |
| External-user row filter, entitlement table and validation | [identity/external-users/](identity/external-users/) |

## Traps people hit first

| Symptom | Cause | Go to |
|---|---|---|
| A custom MCP server or downstream app sees the service principal, not the user | A second proxy replaced the user's token | [Apps and proxies](identity/apps-and-proxies.md) |
| 403 with "required scopes" | The OAuth app integration is missing a scope. Unity Catalog grants never get a chance to run | [Apps and proxies](identity/apps-and-proxies.md) |
| A row filter using `current_user()` returns nothing for a federated user | `current_user()` is the shared service principal. Use `current_oauth_custom_identity_claim()` | [External users](identity/external-users/README.md) |
| The audit log shows the service principal for every external user's query | That is expected. The human is in the claim and the app audit, joined on request ID and time | [Proving who called](identity/proving-who-called.md) |
| The agent reads a web page, then posts to a shared channel | Outside content steered it, and nothing held the write | [Outside-content hold](agent-runtime/patterns/outside-content-hold.md) |
| The guard blocked `.env`, but `cat .en'v'` worked | The check matched text, not what the shell actually runs | [Guard parsing](agent-runtime/patterns/guard-parsing.md) |
| People click "approve" without reading | Every write asked, so the prompts stopped meaning anything | [Write rules as data](agent-runtime/patterns/write-rules-as-data.md) |

## Primary sources

- [Databricks authentication](https://docs.databricks.com/aws/en/dev-tools/auth/) and [OAuth token federation](https://docs.databricks.com/aws/en/dev-tools/auth/oauth-federation)
- [Unity Catalog access control](https://docs.databricks.com/aws/en/data-governance/unity-catalog/access-control) and [row filters and column masks](https://docs.databricks.com/aws/en/data-governance/unity-catalog/filters-and-masks/)
- [Unity Gateway AI governance guide](https://docs.databricks.com/aws/en/ai-gateway/ai-governance)
- [Omnigent](https://github.com/omnigent-ai/omnigent) and [Omnigent on Databricks](https://docs.databricks.com/aws/en/omnigent/)
- [Serverless egress control](https://docs.databricks.com/aws/en/security/network/serverless-network-security/network-policies) and [Private Network Gateway](https://www.databricks.com/blog/introducing-private-network-gateway)
- [Claude Code settings](https://code.claude.com/docs/en/settings) and [sandboxing](https://code.claude.com/docs/en/sandboxing); [Codex security](https://developers.openai.com/codex/security/)
- [RFC 8693 OAuth 2.0 Token Exchange](https://www.rfc-editor.org/rfc/rfc8693)

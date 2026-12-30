# Apps, Proxies, and Agent Surfaces

Identity is easy to establish and easy to lose. It gets lost in the middle: a reverse proxy that
swaps a token, an SDK that silently picks up the app's credentials, a second app hop, a chat
surface that runs as the bot's author. This page covers every middle hop that has broken
per-user access in practice.

## The decision

| Your path | Pattern | Identity at the data |
|---|---|---|
| Browser to one Databricks App to data | Forward `X-Forwarded-Access-Token` with user authorization scopes | The human |
| Browser to App A to App B (for example an MCP server) to data | `X-Forwarded-Email` from B's proxy plus B's SP with an explicit filter, or `authorization: disabled` on a B that only apps call | B's SP, with the human in app audit; or the human |
| Coding agent or MCP client to a Databricks App | U2M (PKCE) to the app, `authorization: enabled` | The human |
| External SPA, users have workspace accounts | Databricks PKCE through a small backend, forward the user's token | The human |
| Agent calling an external SaaS | Unity Catalog HTTP connection, per-user OAuth or shared bearer, gated by `USE CONNECTION` | The human or a shared account at the SaaS |
| Teams, Copilot Studio, Microsoft 365 Copilot | Per-user Entra sign-in, exchanged per user | The human |

## The Apps proxy

Every Databricks App sits behind a reverse proxy that authenticates the user, strips the incoming
`Authorization` header, and injects identity headers.

| Header | Trust | Use |
|---|---|---|
| `X-Forwarded-Email` | Set by the platform; the calling client cannot forge it while the proxy is enabled | Who is calling, for audit and explicit filters |
| `X-Forwarded-User` | Same provenance | `{user_id}@{workspace_id}` composite |
| `X-Forwarded-Access-Token` | Medium | Carries data scopes (`sql`, `genie`, ...) only when user authorization scopes are configured; otherwise a minimal identity token |
| `X-Request-Id` | Per request | Correlation across logs |

Empty `X-Forwarded-Email` means no verified identity. Treat it as a refusal, never as an
anonymous trusted caller.

### Reading the token without losing it

| Runtime | Read the user token with | Trap |
|---|---|---|
| Streamlit | `st.context.headers.get("x-forwarded-access-token")` | `request.headers` is the Flask pattern and does not exist here |
| Flask, Dash, FastAPI, Express | The `x-forwarded-access-token` header (Express lowercases names) | `X-Forwarded-Host` can arrive without `https://`; normalize it |
| Agent code inside a Model Serving endpoint | `ModelServingUserCredentials()` | Inside a Databricks App it does not see the request context and you get the app SP. Fail fast: |

```python
w = WorkspaceClient(credentials_strategy=ModelServingUserCredentials())
if "@" not in (who := w.current_user.me().user_name):
    raise RuntimeError(f"expected a human, got {who}; in an App read X-Forwarded-Access-Token")
```

**Do not pass the user token through `WorkspaceClient()` defaults.** In an App the environment
holds the app SP's credentials, and the SDK will use them. Call the Statement Execution, Genie,
or serving API with a plain HTTP client and `Authorization: Bearer <user token>`, or construct
the client with the token explicitly.

**Use pure ASGI middleware for caller context.** Starlette's `BaseHTTPMiddleware` runs the
handler in a separate task, so a `ContextVar` set before `call_next()` is gone when the tool
runs. Call `await self.app(scope, receive, send)` directly from your own middleware class, and
wrap `mcp.streamable_http_app()` rather than calling `mcp.run()` so the middleware attaches.

## The two-proxy problem

When App A calls App B, B's proxy validates the incoming request and replaces the user token
with B's own service principal token. B's SQL then runs as B's SP; row filters see the SP; the
audit log shows the SP. Nothing errors.

| Option | How | Cost |
|---|---|---|
| Header identity plus M2M | B reads `X-Forwarded-Email` (set from the validated caller), queries with its own SP, and applies `WHERE owner = <caller>` explicitly | B, not Unity Catalog, enforces per-user scope; record it in app audit |
| `authorization: disabled` on B | B's proxy passes headers through, so A's forwarded token reaches B | B must only be reachable from apps; it still requires a valid Databricks token |
| Two deployments of B | Same code: one `disabled` for app callers, one `enabled` for browsers and external clients | Two SPs; grant both |

A single deployment cannot serve app-to-app and external-client traffic with one
`authorization` setting. External MCP clients need `enabled`, because the proxy is what
validates their token and sets `X-Forwarded-Email`.

The explicit-filter pattern (escape the value; never interpolate unvalidated input into SQL):

```python
caller = _request_caller.get("")            # set by ASGI middleware from x-forwarded-email
if not caller:
    return {"error": "no verified caller"}  # fail closed
rows = run_sql(WorkspaceClient(),           # M2M: the app's SP
    "SELECT id, stage, amount FROM main.sales.records WHERE owner_email = :caller",
    params={"caller": caller})
```

## Scopes that bite

The full list is in the [workspace scope reference](https://docs.databricks.com/api/workspace/api/scopes)
and [account scope reference](https://docs.databricks.com/api/account/api/scopes). These are the
ones that cause incidents:

| Symptom | Cause | Fix |
|---|---|---|
| OBO SQL fails or runs as the SP | `sql` was added to the integration by CLI only; the issued token's `scope` claim does not include it | Configure the scope through the user authorization consent flow (account console or the app's User authorization settings), then have users re-authorize |
| Genie returns 403 "required scopes" | Token has `dashboards.genie` but not `genie` (the console picker can hide `genie`, notably on Azure) | Add both `genie` and `dashboards.genie` |
| External MCP over a UC connection returns 403 `required scopes: unity-catalog` even though the caller has `USE CONNECTION` | The connection proxy checks the `unity-catalog` scope before the privilege | Add `unity-catalog` |
| An exchanged SP token is rejected by an App with 401 | The Apps proxy accepts exchanged tokens only with `all-apis` | Use `all-apis` for that hop, keep the token server-side, enforce least privilege at the tool and Unity Catalog layers |
| New scope added, still 403 | Existing refresh tokens keep their original scopes | Users re-authorize; an admin can pre-consent |
| App cannot start after a workspace scope restriction | The workspace "Restrict OAuth scopes for apps" list no longer includes a scope the app requests | Audit each app's scopes before tightening the list |
| `all-apis` granted, a feature still 403s | `all-apis` is not a strict superset; some features check their own scope | Add the specific scope as well |

Add the full scope set on first deploy. Missing scopes fail one feature at a time, each as a
separate 403.

## External SPA, users already in the workspace

The app is outside Databricks; the users are Databricks users; you want `current_user()` to be
the human.

1. The SPA redirects to `https://<workspace-host>/oidc/v1/authorize` with a PKCE challenge and
   the public client ID of an app integration (no secret).
2. Databricks delegates to the workspace IdP; SSO users see nothing.
3. A small backend (the browser cannot call the token endpoint because of CORS) exchanges the
   code and verifier at `/oidc/v1/token`. It returns only the access token to the browser and
   keeps or discards the refresh token server-side.
4. The backend calls the MCP App with `Authorization: Bearer <user token>` for the proxy and the
   same token in a custom header (commonly `X-Databricks-Token`) for the server's downstream
   SQL and Genie calls.

App integration token TTL is configurable from 5 to 1440 minutes. Never ship a service principal
secret or a refresh token to the browser.

## Agents calling external services

A Unity Catalog HTTP connection holds the external credential so the agent never does. Access is
`USE CONNECTION`, evaluated as the caller, revocable instantly.

| Connection auth | Identity at the SaaS | Revoke by |
|---|---|---|
| OAuth per user (U2M) | Each user's own account; Databricks stores and refreshes their token | `REVOKE USE CONNECTION`, or the user revokes at the SaaS |
| Shared bearer token or M2M | One service account for everyone | `REVOKE USE CONNECTION` is the only per-user control |

Facts that matter: revoking `USE CONNECTION` does not delete stored per-user tokens, it makes
them unusable; a connection owner has implicit `USE CONNECTION` that does not appear in
`SHOW GRANTS`, so check ownership when reviewing who can call a tool. See
[Unity Catalog HTTP connections](https://docs.databricks.com/aws/en/query-federation/http).

## Which identity each service honors

| Service | Identity at execution | Group checks evaluate |
|---|---|---|
| Genie via Conversation API with a user token | The human | Use `current_user()` or account groups; `is_member()` can see the service context |
| AI/BI dashboard, run as viewer or as owner | Viewer, or owner | Same as the executing identity |
| Agent on Model Serving with OBO | The human, forwarded to sub-agents | As above |
| SQL warehouse with an SP token | The SP | The SP's groups |
| Custom MCP on Apps | SP, or the human with OBO SQL | Depends on the token used |
| Vector Search, Foundation Model API from app code | Usually the app SP | n/a |

### Confused deputy: one SP per capability boundary

A confused deputy is a trusted SP tricked into using its authority for an untrusted caller. The
defense is isolation by capability, not by application: the read-only front end, the tool
server that writes approvals, and the external-client deployment each get their own SP with
non-overlapping grants. No tool SP sits in an admin group (admins bypass row filters and masks).
Verify with `SHOW GRANTS TO` each SP.

## Microsoft Teams and Copilot

| Path | Identity | Notes |
|---|---|---|
| Native Genie app in Teams | Per user, Entra sign-in | Turnkey. No PrivateLink, automatic warehouse choice, text answers only ([docs](https://docs.databricks.com/aws/en/integrations/msft-teams)) |
| Native Genie on Microsoft 365 Copilot | Per user, same Entra sign-in | ([docs](https://docs.databricks.com/aws/en/integrations/msft-m365-copilot)) |
| Custom agent on Azure Bot Service | Per user | Bot gets an Entra token, exchanges it at `/oidc/v1/token` **without `client_id`** ([reference](https://learn.microsoft.com/en-us/azure/databricks/generative-ai/agent-framework/teams-agent)) |
| Copilot Studio MCP connector, "End user credentials" | Per user | |
| Copilot Studio MCP connector, "Maker credentials" | Everyone runs as the maker | Shared by design; never describe it as per-user |

Two checks, both required: the caller used a per-user path, and Unity Catalog evaluated the end
user's grants. Embedded author credentials can provide warehouse compute while data permissions
are still evaluated as the end user; do not infer data access from the warehouse setting. The
federation policy's subject claim must match what your tenant's token actually carries
(`preferred_username`, `upn`, or `oid`).

### One user, two identity systems

When Databricks users sign in through one IdP (say Okta) and Microsoft 365 through Entra, a
shared agent endpoint does not prove the two identities are the same person. The design
preserves personal access only if every person already exists as a Databricks user, the Entra
identity maps to that user by a stable value present in both systems, and each data source is
called as that person (Databricks as the user; Microsoft 365 as the user or through a connector
that applies the user's access). Federation maps a signed identity to an existing user; it does
not create users or discover that two accounts belong to one person.

## How to prove it holds

The two-user test, through every entry point (app, MCP client, Teams, Copilot):

| | Databricks access | Second system access |
|---|---|---|
| User A | Record A only | Document A only |
| User B | Record B only | Document B only |

Ask both users: a Databricks-only question, a second-system question, a combined question, and a
request for the other user's data. Pass only if neither user ever sees the other's data, and
`system.access.audit` shows the human where you expected one. Repeat after signing out, after
changing a permission, and after disabling a user: that catches token reuse and cached answers.

Quick identity probe from inside any hop:

```python
requests.post(f"{host}/api/2.0/sql/statements",
    headers={"Authorization": f"Bearer {token}"},
    json={"warehouse_id": wh, "statement": "SELECT current_user()", "wait_timeout": "10s"},
).json()["result"]["data_array"][0][0]
```

## When it fails

1. Log, at each hop, which header the identity came from and the value of `current_user()`.
2. The first hop where it changes is the bug. Usually it is a second proxy, an SDK default, or
   `ModelServingUserCredentials()` in the wrong runtime.
3. 403 with "required scopes": scope problem, fix in user authorization and re-consent.
   403 or empty results without that text: Unity Catalog grant or filter problem.

## Public references

- [Databricks Apps authorization](https://docs.databricks.com/aws/en/dev-tools/databricks-apps/auth)
- [OAuth U2M](https://docs.databricks.com/aws/en/dev-tools/auth/oauth-u2m)
- [Agent authentication](https://docs.databricks.com/aws/en/generative-ai/agent-framework/agent-authentication)
- [Unity Catalog HTTP connections](https://docs.databricks.com/aws/en/query-federation/http)

# Identity for AI, from First Principles

When an agent answers a question from governed data, one question decides whether governance held:
**which identity reached the data?** Not the identity that signed in, not the identity on the
dashboard, but the one the SQL engine saw when it applied the row filter. Every failure in this
area is that question answered wrong without anyone noticing.

| Doc | Use it when |
|---|---|
| This page | You need the mental model, the decision table, IdP specifics, or the traps |
| [External-user authorization](external-users/README.md) | People without platform accounts sign in with their own IdP |
| [Workload identity](workload-identity.md) | A job, pipeline, CI run, or cloud workload calls with no human present |
| [Apps and proxies](apps-and-proxies.md) | Identity has to survive an app, a proxy, a tool server, Teams, or Copilot |
| [Proving who called](proving-who-called.md) | You must reconstruct, for an auditor, which human caused which query |

## What an IdP actually asserts

An identity provider does one job: it signs a statement about a subject. Everything downstream
trusts that statement only as far as five fields allow.

| Claim | Meaning | Why it matters to an agent |
|---|---|---|
| `iss` | Who signed the token | The trust anchor. A federation policy trusts one exact issuer string. |
| `sub` | Who the token is about | The identity key. Must be stable and unique, or two people collapse into one. |
| `aud` | Who the token is for | The receiving service must check it. A token for service A replayed at service B is the classic agent bug. |
| `exp`, `iat`, `nbf` | When it is valid | Agents run long. A token that expires mid-task fails; one that never expires leaks. |
| Groups, roles, custom claims | Attributes about the subject | Useful for routing, dangerous as authorization. Lists get truncated, are often mutable, and are readable by anyone holding the token. |

The receiver validates the signature against the issuer's published keys (the JWKS at the
issuer's `/.well-known/openid-configuration`). No JWKS, no federation: an IdP that signs with a
shared secret (HS256) cannot be trusted by a third party. See [OpenID Connect Core](https://openid.net/specs/openid-connect-core-1_0.html).

## The four grants that matter

OAuth has many grant types. Four cover every AI case.

| Grant | Standard | Who is in the token | Use for |
|---|---|---|---|
| Authorization code with PKCE (U2M) | [RFC 6749](https://www.rfc-editor.org/rfc/rfc6749), [RFC 7636](https://www.rfc-editor.org/rfc/rfc7636) | The human, after a browser sign-in | CLIs, IDEs, coding agents, MCP clients, SPAs |
| Client credentials (M2M) | RFC 6749 | A service principal | Jobs, pipelines, shared reference data |
| Token exchange | [RFC 8693](https://www.rfc-editor.org/rfc/rfc8693) | Whoever the exchange maps the subject token to | Federation from an external IdP, on-behalf-of across a trust boundary |
| Workload identity federation | RFC 8693 with a platform-issued JWT | A service principal, with no stored secret | GitHub Actions, GKE, Cloud Run, Azure managed identity |

"OBO" is not a grant. It is the outcome where a downstream call carries the human's identity,
achieved by forwarding the human's token or by exchanging it.

RFC 8693 can express delegation: an `actor_token` and an `act` claim record that an agent acts
for a user. The Databricks exchanges in this repo take only a subject token, so the resulting
token represents the subject and the acting agent is not in it. Record the actor yourself
(see [Proving who called](proving-who-called.md)).

## How Databricks maps them

| Mechanism | Grant underneath | Identity Unity Catalog sees | SQL function that returns it |
|---|---|---|---|
| `databricks auth login`, IDE, `ug` sign-in | U2M | The human | `current_user()` = email |
| Databricks Apps proxy, `X-Forwarded-Access-Token` | U2M at the proxy, forwarded | The human, if user authorization scopes are configured | `current_user()` = email |
| Agent serving endpoint with OBO | Forwarded user token | The human, propagated to sub-agents | `current_user()` = email |
| Service principal client credentials | M2M | The SP | `current_user()` = application ID (UUID) |
| Account federation policy, exchange **without** `client_id` | RFC 8693 | The existing Databricks user whose username matches the subject claim | `current_user()` = email |
| SP federation policy, exchange **with** `client_id` | RFC 8693 | The SP | `current_user()` = application ID |
| SP exchange with a custom identity claim | RFC 8693 + `custom_claim` | The shared SP, plus an immutable external subject | `current_oauth_custom_identity_claim()` |

The `client_id` parameter on the exchange is the switch between "this token is the user" and
"this token is the service principal". It is the single most consequential parameter in this
area. See [Databricks OAuth token federation](https://docs.databricks.com/aws/en/dev-tools/auth/oauth-federation)
and [OAuth custom identity claims](https://docs.databricks.com/aws/en/dev-tools/auth/oauth-custom-identity-claims).

Two layers decide every request, and neither substitutes for the other:

| Layer | Question | Granularity | Failure looks like |
|---|---|---|---|
| OAuth scope | May this token call this API? | Per product area (`sql`, `genie`, `unity-catalog`) | HTTP 403 "required scopes" before any data is touched |
| Unity Catalog | May this identity see this object, row, column? | Per object, row, column, connection | Fewer rows, `NULL` columns, `PERMISSION_DENIED` |

A token with `sql` scope and no `SELECT` grant succeeds and returns nothing. A token with the
grant and no scope never reaches the API. Scopes are the ceiling; grants are the decision.

## What changes when an agent is the caller

A human calling an API is one hop. An agent is a chain: user, client, agent runtime, tool server,
model gateway, warehouse. Each hop is a place the identity can be replaced.

```mermaid
sequenceDiagram
    actor User as Human user
    participant IdP as Identity provider
    participant Client as Agent client
    participant Agent as Agent runtime
    participant Tool as Tool server (MCP)
    participant UC as Unity Catalog
    User->>IdP: sign in (password, MFA, device policy)
    IdP-->>Client: ID token: iss, sub, aud = client
    Client->>Agent: user token, aud = agent platform
    Agent->>Tool: token for the tool, aud = tool server
    Note over Agent,Tool: same user, narrower audience and scope per hop
    Tool->>UC: SQL as the user, or as the tool's SP plus caller claim
    UC-->>Tool: rows after row filters and column masks
    Tool-->>Agent: tool result (untrusted content)
    Agent-->>User: answer built only from rows this identity may see
```

Rules for the chain:

1. **Audience narrows at every hop.** A token minted for the agent platform must not be
   forwarded unchanged to an arbitrary tool. The MCP authorization spec forbids token
   passthrough and requires tokens bound to the MCP server's resource identifier
   ([MCP authorization](https://modelcontextprotocol.io/specification/2025-06-18/basic/authorization)).
2. **Scope narrows, never widens.** A sub-agent gets at most what the parent had.
3. **Name the hop where identity changes.** If a hop switches from user to service principal,
   that is a design decision, written down, with the human recorded in the application audit.
   If you cannot name the hop, you have the two-proxy problem
   ([Apps and proxies](apps-and-proxies.md#the-two-proxy-problem)).
4. **The data platform decides, not the agent.** The agent cannot be the authorization engine;
   prompt injection can steer it. Row filters and connection grants evaluated as the real
   identity are the only decisions an injected agent cannot talk its way past.
5. **Audit shows the executing identity.** If a service principal ran the SQL, the platform
   audit says so. The human appears only if you put them there.

## Decision table

| Caller | Grant | Identity that reaches the data | Where per-user access is enforced |
|---|---|---|---|
| Human in a CLI, IDE, notebook, coding agent | U2M (PKCE) | The human | Row filters on `current_user()` |
| Human in a Databricks App | Proxy U2M, forwarded token | The human (with user authorization scopes) | Row filters on `current_user()` |
| Human in an external app, has a workspace account | U2M against Databricks, or account federation without `client_id` | The human | Row filters on `current_user()` |
| Human in Teams, Copilot, or another Microsoft surface | Entra token, exchanged per user | The human | Row filters on `current_user()` ([details](apps-and-proxies.md#microsoft-teams-and-copilot)) |
| External person, no workspace account | Exchange with `client_id` and `custom_claim` | Shared SP plus external subject | Row filter on `current_oauth_custom_identity_claim()` ([golden path](external-users/README.md)) |
| Agent acting for a user through a second app | Depends on the hop | Often the second app's SP | Explicit filter on the proxy-verified caller, plus app audit |
| Job, pipeline, CI, cloud workload | M2M or workload federation | The SP | SP grants via a purpose-scoped group |
| Agent acting for itself (scheduled, no human) | M2M | The SP | SP grants; no per-user filter applies |

## IdP integration matrix

The exchange into Databricks is the same POST everywhere. What differs is how each IdP fills the
fields the federation policy matches on.

| | Entra ID | Okta | Google | Generic OIDC (Auth0, Keycloak) |
|---|---|---|---|---|
| Issuer form | `https://login.microsoftonline.com/<tenant-id>/v2.0` for v2 tokens; `https://sts.windows.net/<tenant-id>/` for v1 | `https://<org>.okta.com/oauth2/<auth-server-id>` (custom authorization server) | `https://accounts.google.com` | Auth0: `https://<tenant>.auth0.com/` (trailing slash is part of it). Keycloak: `https://<host>/realms/<realm>` |
| Stable subject | `oid` (object ID, stable across apps in the tenant). `sub` is pairwise per application. `upn` and `preferred_username` can change | User ID (`00u...`). Access tokens from a custom server put the login in `sub` and the ID in `uid` by default | `sub` = numeric account or service-account ID. Never the email | `sub`. Auth0 prefixes the connection (`auth0\|...`); Keycloak uses a UUID |
| Groups | `groups` claim; a JWT carries at most 200 groups, beyond that you get an overage pointer (`_claim_names`, `_claim_sources`) and no groups | Groups claim configured on the authorization server, with a filter | Not in Google ID tokens | Auth0 via an Action; Keycloak via a group mapper |
| Custom claims | Optional claims, app roles, claims mapping policy | Custom claims on the authorization server | Not available for Google-issued tokens | Auth0 Actions (namespace your claim names); Keycloak protocol mappers |
| Audience | `api://<app-id>`, or the app ID, depending on how the scope is exposed | Whatever the custom authorization server declares | The audience you request when minting the ID token | Auth0 API identifier; Keycloak audience mapper |
| Gotchas | The token version follows the API app's `requestedAccessTokenVersion`, which changes the issuer string. Use app roles instead of groups past 200 | The org authorization server cannot carry a custom audience, so federation needs a custom one | Subject is numeric; a policy configured with the email never matches | Issuer must match byte for byte, including the trailing slash |

Sources: [Entra access token claims, including groups overage](https://learn.microsoft.com/en-us/entra/identity-platform/access-token-claims-reference),
[Okta authorization servers](https://developer.okta.com/docs/concepts/auth-servers/),
[Google ID tokens](https://cloud.google.com/docs/authentication/token-types#id),
[Auth0 custom claims](https://auth0.com/docs/secure/tokens/json-web-tokens/create-custom-claims).

Design rules that hold across IdPs:

- **Match on the immutable ID, never the email.** Emails get renamed, reassigned, and reused
  after someone leaves.
- **Do not authorize on group claims from the token.** Truncation (Entra overage) and staleness
  make them a routing hint at best. Sync groups with SCIM, or keep entitlements in a governed
  table keyed on the subject.
- **Decode a real token before writing a policy.** Copy `iss`, `aud`, and the subject claim from
  a token your IdP actually issued, in the environment that will call.

## How to prove it holds

Run these through the real production path, not the SQL editor (which carries your own
identity):

```sql
SELECT current_user()                        AS executing_identity,
       session_user()                        AS session_identity,
       is_account_group_member('<group>')    AS in_group,
       current_oauth_custom_identity_claim() AS external_subject;  -- NULL unless the token carries one
```

```bash
# Decode a token's claims locally; never paste production tokens into web decoders
cut -d. -f2 <<<"$TOKEN" | tr '_-' '/+' | base64 -d 2>/dev/null | jq '{iss, sub, aud, scope, exp}'
```

The test that catches almost every mistake: **two users, different entitlements, same question,
every entry point.** If user A ever sees user B's rows, or the audit log shows a service principal
where you expected a human, the chain is broken at a hop you can now find.

## Traps

| Symptom | Cause | Fix |
|---|---|---|
| Row filter returns everything, or nothing, for every user | The query ran as a service principal | Find the hop that switched identity; run `SELECT current_user()` there |
| Per-user exchange returns an SP token | `client_id` was included | Omit `client_id` for account federation (user tokens); include it only to select an SP |
| SP exchange fails with `TOKEN_INVALID` | `client_id` was omitted, or the subject does not match | Include the SP application ID; match the subject exactly |
| `400 invalid_grant` on exchange | `aud` in the token differs from the policy audience | Decode the token; copy `aud` verbatim into the policy |
| Federation works for some Entra users only | Policy matches `upn`, but some tokens carry `preferred_username`, or the issuer is v1 vs v2 | Pin the token version; match a claim every token carries |
| 403 "required scopes" | The token lacks a product scope | Add the scope through user authorization consent, then re-authorize ([details](apps-and-proxies.md#scopes-that-bite)) |
| `is_member()` false for a user who is in the group | It checks workspace-level groups, or the service context under Genie OBO | Use `is_account_group_member()` or an entitlement table keyed on `current_user()` |
| Federation policy just created, exchange still fails | Propagation delay | Wait a minute or two before retesting |
| Audit shows only service principals | M2M on the data path | Use OBO SQL where possible; otherwise write the application audit record ([how](proving-who-called.md)) |
| Partner sees another partner's rows | Authorization keyed on a mutable or shared claim (email, group, role SP) | Immutable subject in a custom identity claim plus an entitlement table ([golden path](external-users/README.md)) |

## What to do when it fails

1. Get the token the failing hop received and decode it: `iss`, `sub`, `aud`, `scope`, `exp`.
2. Run `SELECT current_user(), current_oauth_custom_identity_claim()` with that exact token.
3. If the identity is wrong, walk the chain backward to the first hop where it changed.
4. If the identity is right but the result is wrong, the problem is the Unity Catalog policy,
   not identity. Test the filter function directly with that identity.
5. Check `system.access.audit` for the request; the executing identity there is ground truth.

## Public references

- [Databricks authentication overview](https://docs.databricks.com/aws/en/dev-tools/auth/)
- [OAuth U2M](https://docs.databricks.com/aws/en/dev-tools/auth/oauth-u2m) and [OAuth M2M](https://docs.databricks.com/aws/en/dev-tools/auth/oauth-m2m)
- [OAuth token federation](https://docs.databricks.com/aws/en/dev-tools/auth/oauth-federation)
- [Agent authentication](https://docs.databricks.com/aws/en/generative-ai/agent-framework/agent-authentication)
- [Row filters and column masks](https://docs.databricks.com/aws/en/data-governance/unity-catalog/filters-and-masks/)
- [RFC 8693 OAuth 2.0 Token Exchange](https://www.rfc-editor.org/rfc/rfc8693)

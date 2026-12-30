# External Users: Their IdP, Your Data, Per-Person Enforcement

Partners, customers, auditors and franchisees sign in with their own identity provider. They
have no account on your data platform and never will. They still need to ask Genie, run
governed SQL and call your agents, and each person must see only their own rows. This folder
is the pattern that does that with one service principal, one OAuth claim and one Unity
Catalog row filter, plus the SQL, the token script and a proof test.

| File | What it is |
|---|---|
| [authorization.sql](authorization.sql) | Entitlement table, fail-closed row filter, persona column mask, grants |
| [oauth-exchange.sh](oauth-exchange.sh) | Mints the shared-SP token carrying one person's subject |
| [validation.sql](validation.sql) | The queries and the expected result for every case |
| [proof-test.sh](proof-test.sh) | Runs the cases through the production token path and fails on any mismatch |

## The decision

| Option | What happens | Why not |
|---|---|---|
| Provision every external person (SCIM, per-user token exchange) | `current_user()` is the person | You now run a directory of other companies' staff: joiners, leavers, guest UPNs, licence and policy-count limits. Right only when they are already your users. |
| One service principal per role | `current_user()` is a role SP; filters use group membership | Collapses everyone in a role into one identity, so "my accounts" is impossible, role changes need IdP and SP changes, and the SP count grows with every persona |
| App passes the user ID as a SQL parameter | App builds the predicate | Enforcement lives in app code; one missed `WHERE`, one prompt-injected tool call, or one new tool and the data is open |
| **Shared SP + OAuth custom identity claim** | `current_user()` is the SP; `current_oauth_custom_identity_claim()` is the person; UC decides | Chosen: per-person rows, no provisioning, access changes are data updates, every SQL surface inherits it |

The claim identifies the person. It does not carry permissions. Entitlements stay in a
governed table, so granting, changing or revoking access never touches token-minting code.

Use something else when:

- **The person is already a user in your Databricks account.** Use OBO or U2M and
  `current_user()`; see [Apps and proxies](../apps-and-proxies.md).
- **The caller is a job, pipeline or service with no person behind it.** Use the service
  principal's own grants; see [Workload identity](../workload-identity.md).
- **You only need to embed a dashboard for external viewers.** AI/BI
  [external embedding](https://docs.databricks.com/aws/en/ai-bi/admin/embed) scopes by
  parameter, not by this claim.

## How it works

Two legs, never conflated. The person's token proves who they are **to your backend**. The
backend's own identity gets the Databricks token. The person's IdP token never reaches
Databricks.

```mermaid
sequenceDiagram
    actor Person as External person
    participant IdP as Their IdP
    participant BE as Your backend
    participant TOK as Databricks /oidc/v1/token
    participant WH as SQL warehouse or Genie
    participant UC as Unity Catalog row filter

    Person->>IdP: Sign in (authorization code + PKCE)
    IdP-->>BE: ID or access token for your app
    BE->>BE: Validate iss, aud, exp, signature; derive subject = idp-key|sub
    BE->>TOK: Workload JWT or SP secret, client_id = shared SP, custom_claim = subject
    TOK-->>BE: SP access token carrying custom.claim = subject
    BE->>WH: SQL or Genie question with that token
    WH->>UC: Evaluate filter with current_oauth_custom_identity_claim()
    UC-->>WH: Only rows entitled to this subject, masked columns per persona
    WH-->>BE: Governed result
    BE-->>Person: Answer
```

| Leg | Who authenticates | To whom | Fails how |
|---|---|---|---|
| 1. Sign-in | The person | Your backend | Loud: your app rejects the token |
| 2. Mint | Your backend, as the shared SP | Databricks | Loud: `400` or `401` from the token endpoint |
| 3. Enforce | Unity Catalog, on every query | The data | Silent: fewer rows, `NULL` columns |

Leg 3 is silent by design: a person never learns that rows they cannot see exist. It is also
why a broken setup looks like "no data" rather than an error, so test it deliberately.

## Build it

### 1. Choose the subject

The subject is the join key between a person and their entitlements. It must be immutable,
opaque, and unique across every IdP you trust. Prefix it with an issuer key you control:
`<idp-key>|<subject>`, for example `acme-entra|<tid>|<oid>`. Two IdPs can issue the same
`sub`. A prefix makes that collision impossible.

| IdP | Use | Do not use | Why |
|---|---|---|---|
| Microsoft Entra ID | `tid` + `oid` | `upn`, `email`, `preferred_username` | UPN and email change on rename and look like `user_corp.com#EXT#@host.onmicrosoft.com` for B2B guests. `oid` is stable per tenant. `sub` is pairwise per app, so it changes if you re-register the app |
| Okta | ID token `sub`, or access token `uid` | Access token `sub` | In Okta access tokens `sub` is the user's login (often an email). The immutable user ID is `uid` |
| Auth0 | `sub` (`<connection>\|<id>`) | `email` | `sub` is stable per connection. Account linking can change which identity is primary, so link before go-live |
| Google | `sub` | `email` | Email can change; `sub` never does |
| Any OIDC IdP | `iss` + `sub` | Anything editable by the user or an admin | OIDC guarantees `sub` is unique and never reassigned only within one issuer |

The claim is 1 to 1,000 printable ASCII characters. Tabs, newlines, non-ASCII and
whitespace-only values are rejected with `400 invalid_request`. Anyone holding the token can
decode it, so keep it opaque: no email, roles, permissions or secrets.
([custom identity claims](https://docs.databricks.com/aws/en/dev-tools/auth/oauth-custom-identity-claims))

### 2. Validate the person's token in your backend

The claim is only as trustworthy as this step. Databricks does not see or check the person's
token. It trusts whatever subject your backend puts in `custom_claim`.

- Verify the signature against the IdP JWKS. Cache keys by `kid`, re-fetch on an unknown
  `kid`, and fail closed if the fetch fails. Accept only the algorithms you expect (RS256 or
  ES256). Reject `none` and HS256.
- Check `iss` exactly. For Entra multi-tenant apps, `iss` embeds the tenant ID: validate it
  against an allowlist of partner tenant IDs, not against "any tenant".
- Check `aud` is **your app's** client ID, not some other audience. Check `exp`, `nbf`, and the
  `nonce` on ID tokens.
- Derive the subject from the validated token only. Never from a header, query string, request
  body or a value the model produced.

### 3. Create the shared service principal and its sign-in

Create one service principal per external-facing workload and add it to the workspace. Then
choose how the backend authenticates as it:

| Method | Setup | Use when |
|---|---|---|
| Workload identity federation (preferred) | A federation policy on the SP trusts your backend's own JWT: `issuer`, `audiences`, `subject` | The backend can get a JWT for itself: an IdP client-credentials app, a cloud workload token, CI OIDC |
| OAuth secret | An SP OAuth secret in your secret store | Nothing better exists. Rotate it on a schedule |

The federation policy subject is the **backend's** identity, never a person's. The policy
lives on the SP, so this path does not use any of the account-wide federation policy slots.
([federation policies](https://docs.databricks.com/aws/en/dev-tools/auth/oauth-federation-policy))

Build the policy from a decoded real token. Never type the values from memory:

| IdP | `iss` trap | `sub` trap in a client-credentials token |
|---|---|---|
| Auth0 | Trailing slash: `https://<tenant>.auth0.com/` | `<client-id>@clients` |
| Okta | Includes the authorization server: `https://<org>.okta.com/oauth2/<server-id>`. The org server does not issue custom-audience tokens | The client ID, no suffix |
| Entra ID | v1 `https://sts.windows.net/<tid>/` vs v2 `https://login.microsoftonline.com/<tid>/v2.0`, set by `accessTokenAcceptedVersion` | The service principal (enterprise application) object ID, not the client ID. Scope must end in `/.default` |

### 4. Deploy the policy

Run [authorization.sql](authorization.sql) as the governance owner. It creates:

- **`external_user_entitlements`**: `(external_subject, resource_id, persona, enabled,
  valid_from, valid_until, ...)`. This is the authority. A persona is a row value, not a
  service principal or a group.
- **`can_read_external_resource`**: the row filter. It returns `TRUE` only if an enabled,
  in-window entitlement matches the claim and the row's `resource_id`.
- **`mask_margin_external`**: a column mask showing the sensitive value only to `finance` or
  `admin` personas on that resource, and `NULL` otherwise.
- **Grants**: `SELECT` on the protected table and `CAN USE` on the warehouse for the SP.
  Nothing on the entitlement table.

Filter and mask bodies run with the **definer's** rights. User-context functions, including
the claim, evaluate as the invoker. So the SP reads its own rows through the filter but can
never read the mapping.
([manually apply filters](https://docs.databricks.com/aws/en/data-governance/unity-catalog/filters-and-masks/manually-apply))

Personas widen by function, not seniority:

| Persona | Rows | Sensitive columns | Typical holder |
|---|---|---|---|
| `viewer` | Entitled resources | Masked | Partner rep, customer user |
| `finance` | Entitled resources | Visible | External auditor, partner finance |
| `admin` | Entitled resources | Visible | Partner platform owner |

A person with several roles gets one row per resource with the persona you decide. Resolve
multi-group people once, in the provisioning job that writes the table, not in the filter.

Across many tables, put the governance column (`resource_id`, `tenant_id`, `account_id`) on
every protected fact table at ingestion and keep it `NOT NULL`. A filter that joins to
another table to find the governance value is slow and easy to get wrong. When dozens of
tables share the rule, move it to an
[ABAC policy](https://docs.databricks.com/aws/en/data-governance/unity-catalog/abac) on a
governed tag. Databricks recommends ABAC for consistency across many tables, and evaluates it
more efficiently than per-table functions.

### 5. Mint per person, call, discard

```bash
EXTERNAL_SUBJECT="acme-okta|00u1a2b3c4" \
DATABRICKS_HOST="https://<workspace-host>" \
DATABRICKS_SP_APPLICATION_ID="<shared-sp-application-id>" \
WORKLOAD_JWT="$(<get the backend's own JWT>)" \
./oauth-exchange.sh | jq -r .access_token
```

| Surface | How the token is used | Notes |
|---|---|---|
| SQL Statement Execution API | `Authorization: Bearer <token>` | Default scope `sql` |
| JDBC | `AuthMech=11;Auth_Flow=0;Auth_AccessToken=<token>` | Token passthrough, so the driver does no exchange of its own |
| Genie Agents API | Bearer token | Add the Genie scopes: `SCOPE="sql genie dashboards.genie"`. Share the space with the SP (`CAN RUN`). Genie writes the SQL; the filter still decides the rows |
| Workspace SQL editor | Not supported | Has no claim, always returns `NULL`. Never use it as proof |

Verify a token carries the claim: decode it (`custom.claim` in the payload), or call
`GET /api/2.0/tokens/introspect` and look for `oauth_custom_claim`.

## Token lifecycle at scale

| Rule | Why |
|---|---|
| One token per person. Cache key = subject, never session or tenant | The claim is the person. A token reused for someone else is an access breach, not a cache miss |
| Cache in memory only, TTL a few minutes short of `exp` | Exchanged tokens cannot be refreshed. Re-mint instead. A persistent token store is a credential store |
| Mint from a fresh workload JWT | Federated tokens copy the subject token's `exp` verbatim. A JWT with 30 seconds left yields a token with 30 seconds left, which fails mid-poll on long Genie or SQL calls |
| Re-exchanging cannot change the claim | A token that already carries a claim keeps it. To switch person, mint from the workload credential, never from a previous person's token |
| Retry `429` and `5xx` with backoff and jitter. Never retry `400`, `401`, `403` | Those are configuration errors. Retrying hides them and burns the token endpoint's rate limit |
| Budget the token endpoint and Genie | The token endpoint is rate limited per account, and Genie has per-workspace query limits. Caching per subject keeps you under the first. A client-side limiter with a retry hint handles the second ([Genie API](https://docs.databricks.com/aws/en/genie/conversation-api)) |

## Prove it holds

Never accept "it worked when I tried it". Run [proof-test.sh](proof-test.sh) on every change
to the filter, the mapping job, the token code or the IdP setup, through the same token path
production uses.

On a demo workspace, [demo-seed.sql](demo-seed.sql) creates the table and the two subjects
used below.

```bash
WAREHOUSE_ID=<id> SUBJECT_A="acme|alice" EXPECT_A="acct-001,acct-002" \
SUBJECT_B="globex|bob" EXPECT_B="acct-900" ./proof-test.sh
```

| Case | Token | Expected | Proves |
|---|---|---|---|
| A | Subject A | Only A's resources; margins only where A is `finance` or `admin` | The filter keys on the claim |
| B | Subject B | Only B's resources, none of A's | Two people on one SP are separated |
| No claim | No `custom_claim` | Claim `NULL`, zero rows | Fail closed on a missing claim |
| Unknown | A subject with no entitlement | Zero rows | Fail closed on an unmapped person |
| Mapping | Any | Direct `SELECT` on the entitlement table is denied | The SP cannot read or enumerate entitlements |
| Revoked | A, after `enabled = FALSE` | Zero rows on the next query, no redeploy | Revocation is immediate data |
| Expired | A, after `valid_until` passes | Zero rows | Time-boxed access works |
| Bypass | Governance owner review | No view, copy, share or unfiltered table reachable by the SP | Nothing routes around the filter |

Case B is the one that matters most. A single-user test cannot tell a working filter from
one that returns everything for anyone with any entitlement.

## Audit: tie the SP back to the person

Platform audit and query history record the **shared service principal**. They do not
document the claim as an audited field, so do not rely on them to name the person. Your
backend writes one application audit row per call, before the SQL runs:

| Field | Source |
|---|---|
| `external_subject` | The validated subject you put in `custom_claim` |
| `sp_application_id` | The shared SP |
| `request_id` | Your correlation ID, also tagged on the MLflow trace |
| `statement_id` | Statement Execution API response |
| `policy_version` | Version of `authorization.sql` and the mapping job |
| `decision` | Allowed, denied or failed closed |

Then one join answers "what did this person run, and what did the platform execute":

```sql
SELECT a.external_subject, a.request_id, q.statement_id, q.executed_as,
       q.execution_status, q.start_time, q.statement_text
FROM   governance.audit.external_requests a
JOIN   system.query.history q
  ON   q.statement_id = a.statement_id
WHERE  a.external_subject = 'acme|alice'
  AND  q.start_time >= current_date() - INTERVAL 30 DAYS;
```

`statement_text` shows `<REDACTED>` unless the reader is an account admin or in the
`databricks_pii_access` group, which is the right default for an audit that names people.
Genie-issued statements carry the space ID in `query_source`.
([query history](https://docs.databricks.com/aws/en/admin/system-tables/query-history))

Rules: a missing subject, statement ID or audit write fails the request rather than logging a
warning. Never log the person's IdP token or the Databricks token. Hash the subject in
analytics exports that do not need it. The full platform-plus-app model is in
[Proving who called](../proving-who-called.md).

## Hardening checklist

- [ ] Subject is issuer-prefixed, immutable and opaque. No email or UPN anywhere in the key.
- [ ] The person's token is validated (signature, `iss` allowlist, `aud` = your app, `exp`,
      `nonce`) before a subject is derived. The subject never comes from request input.
- [ ] Backend authenticates by workload identity federation. If a secret is unavoidable, it
      lives in a secret store with a rotation date.
- [ ] Shared SP has `SELECT` on the protected tables and `CAN USE` on one warehouse. No
      entitlement-table access, no admin entitlements, no unfiltered copies or views.
- [ ] Filter predicates are plain equality and `EXISTS`. No `IS NULL OR`, `coalesce`, `<=>`,
      `IS NOT FALSE` or `IS NOT TRUE` on the claim.
- [ ] The claim is compared as a value only. Never used in `IDENTIFIER`,
      `EXECUTE IMMEDIATE`, regex, `LIKE` patterns or SQL text.
- [ ] Function parameters never share a name with a column of a table queried inside the
      function (see Traps).
- [ ] The entitlement table has no row filter or mask of its own.
- [ ] Token cache keyed by subject, in memory, TTL short of `exp`. Never shared across
      people.
- [ ] Application audit row written per call and joinable to query history by
      `statement_id`.
- [ ] `proof-test.sh` runs in CI or the release checklist, with two non-overlapping subjects.

## Traps

| Symptom | Cause | Fix |
|---|---|---|
| Anyone with any enabled entitlement sees every row | The function parameter has the same name as a column in the entitlement table. Inside the subquery the bare name resolves to the column, so `e.resource_id = resource_id` compares the column with itself ([name resolution](https://docs.databricks.com/aws/en/sql/language-manual/sql-ref-name-resolution)) | Give parameters distinct names (`row_resource_id`) and qualify them with the function name. Case B of the proof test catches it |
| `current_user()` returns a UUID, not a person | Expected: the shared SP is the workload identity | Use `current_oauth_custom_identity_claim()` for the person. Do not "fix" it by provisioning users |
| Everything works in the SQL editor test, nothing in the app (or the reverse) | The editor has no custom-claim token, so the claim is always `NULL` | Test only through the production token path |
| Zero rows for everyone | Claim not minted (missing `custom_claim`), subject format differs from the mapping (prefix, case, whitespace), or the mapping job has not run | Decode the token, compare it byte for byte with `external_subject`, check the job |
| Zero rows for one person after an IdP change | Subject was built from email or UPN, which changed, or the app was re-registered in Entra and the pairwise `sub` changed | Key on `tid`+`oid` or the IdP's immutable ID. Migrate the mapping rows |
| Person sees another person's data | The token cache was keyed by session, tenant or SP instead of subject, or one token was reused across requests for different people | Key the cache on subject. Add a test that mints A and B back to back on one worker |
| A "fix" opened the table to tokens with no claim | Someone added `IS NULL OR`, `coalesce(claim, ...)` or `<=>` to stop an error or a blank result | Revert. The no-claim case must return zero rows |
| Filter works, but internal analysts lost access | A table has one row filter. The external filter replaced the internal one | Combine both boundaries in one function (`is_account_group_member(...) OR EXISTS(...)`) and keep the SP out of internal groups |
| `CREATE` or `ALTER ... SET ROW FILTER` fails on the mapping lookup | The entitlement table itself has a filter or mask | Keep the mapping table unfiltered and lock it down with grants |
| Token works for minutes, then `401` mid-request | The workload JWT was near expiry when exchanged, so `exp` was copied | Mint from a fresh workload JWT before long operations |
| Exchange returns a token without the claim | `custom_claim` dropped by a proxy, form encoding, or a helper SDK that does not pass extra fields | Call the token endpoint directly, or confirm with introspection |
| Partner tenant users can sign in to your app from a tenant you never approved | Entra multi-tenant app validated against "any tenant" | Validate `iss` and `tid` against an allowlist |
| Guest accounts break provisioning or matching | B2B guest UPNs differ from email (`#EXT#`) | Do not invite external people as guests for this pattern. Authenticate them in their own tenant and key on `tid`+`oid` |

## When it fails

| Error | Where | Check, in this order |
|---|---|---|
| `400 invalid_request` | Token endpoint | Claim length, characters, whitespace-only; form field name is `custom_claim` |
| `400 invalid_grant` | Token endpoint | `aud` in the workload JWT exactly equals the policy audience. Decode it |
| `401` | Token endpoint | Policy exists on this SP; `iss` exact (trailing slash, version path); `sub` exact (`@clients`, object ID vs client ID); JWT not expired; `client_id` is the SP's application ID |
| `403` on SQL | Warehouse | SP has `CAN USE` on the warehouse and `USE CATALOG`, `USE SCHEMA`, `SELECT` on the table |
| `403` with "required scopes" | API | Token minted with the wrong `scope`; Genie needs `genie` and `dashboards.genie` in addition to `sql` |
| `PERMISSION_DENIED` on Genie | Genie space | Space shared with the SP (`CAN RUN`) |
| Zero rows, no error | Filter | Run Q1 in [validation.sql](validation.sql) with the same token: is the claim what the mapping expects? Then check the entitlement row: `enabled`, `valid_from`, `valid_until`, `resource_id` |
| Wrong rows, no error | Filter | Run the proof test with two subjects. If both see the same rows, check parameter naming first |

## References

- [Filter data per end user with OAuth custom identity claims](https://docs.databricks.com/aws/en/dev-tools/auth/oauth-custom-identity-claims)
- [current_oauth_custom_identity_claim](https://learn.microsoft.com/en-us/azure/databricks/sql/language-manual/functions/current_oauth_custom_identity_claim)
- [Configure a federation policy](https://docs.databricks.com/aws/en/dev-tools/auth/oauth-federation-policy)
- [Authenticate with an identity provider token](https://docs.databricks.com/aws/en/dev-tools/auth/oauth-federation-exchange)
- [Row filters and column masks](https://docs.databricks.com/aws/en/data-governance/unity-catalog/filters-and-masks/)
- [ABAC policies](https://docs.databricks.com/aws/en/data-governance/unity-catalog/abac)
- [Genie Conversation API](https://docs.databricks.com/aws/en/genie/conversation-api)
- [RFC 8693: OAuth 2.0 Token Exchange](https://www.rfc-editor.org/rfc/rfc8693)
- [OpenID Connect Core: subject identifier](https://openid.net/specs/openid-connect-core-1_0.html#SubjectIDTypes)

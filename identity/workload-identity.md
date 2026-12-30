# Workload Identity

Pipelines, CI jobs, schedulers, and agents running unattended need an identity with no human
behind it. The decision is not whether to use a service principal; it is how to keep that service
principal narrow, secretless where possible, and attributable.

## The decision

| Situation | Use | Why |
|---|---|---|
| The workload can obtain a signed OIDC token from its platform (GitHub Actions, GKE, Cloud Run, Azure managed identity, Kubernetes) | Workload identity federation | No secret to store, rotate, or leak |
| No platform-issued token exists | Client credentials with a secret in a key vault | The only option; plan rotation |
| The result must differ per human | Not M2M at all | Use OBO or external-user federation ([identity model](README.md#decision-table)) |
| One workload needs different privilege sets per task | One SP per task, or `assume_group` | A token should carry only the role the call needs |

## The pattern that works

**One service principal per job, one purpose-named group, grants on the group.**

```sql
GRANT USE CATALOG ON CATALOG prod             TO `pipeline-readers`;
GRANT USE SCHEMA  ON SCHEMA  prod.bronze      TO `pipeline-readers`;
GRANT SELECT      ON TABLE   prod.bronze.raw  TO `pipeline-readers`;
-- then add the pipeline's SP to `pipeline-readers`; never grant to the SP directly
```

| Why this shape | Effect |
|---|---|
| Group holds the privileges | Removing the SP from the group is a complete, instant cutoff |
| Secret rotation is independent of access | Rotating never changes what the SP can do |
| Blue-green or a second runner | One group add, identical privileges |
| One SP per job | The audit log names the job; one compromise reaches one job's grants |
| Group named for the function (`pipeline-readers`, `release-publisher`) | Access reviews read like a description of the system |

Keep scopes narrow too. Every Databricks scope except `query-history` permits writes, so the
scope set is a second fence behind grants, not a read-only switch. Request `sql` for a SQL-only
job rather than `all-apis`.

### Client credentials, when you must

```bash
curl -s -X POST "https://<workspace-host>/oidc/v1/token" \
  -d grant_type=client_credentials \
  -d client_id="<sp-application-id>" \
  -d client_secret="$SP_SECRET" \
  -d scope=sql
```

- Tokens last one hour. Cache and refresh before expiry; do not mint per call.
- Account APIs (managing SPs, groups, workspaces) use `https://accounts.cloud.databricks.com/oidc/accounts/<account-id>/v1/token`
  (Azure: `accounts.azuredatabricks.net`). Same scopes; the endpoint sets the audience.
- `WorkspaceClient()` with `DATABRICKS_CLIENT_ID`, `DATABRICKS_CLIENT_SECRET`, and
  `DATABRICKS_HOST` in the environment does this for you. Inside Databricks Apps these are
  injected; never put them in `app.yaml`.
- An SP holds at most 5 active OAuth secrets, each valid up to 730 days. Delete stale secrets
  before rotation hits the quota:

```bash
databricks api get    /api/2.0/accounts/<account-id>/servicePrincipals/<sp-id>/credentials/secrets
databricks api delete /api/2.0/accounts/<account-id>/servicePrincipals/<sp-id>/credentials/secrets/<secret-id>
```

### One token, one role: `assume_group`

A workspace-level client-credentials request can add `assume_group=<group-name>`. The token then
carries only that group's membership. The SP needs the `Assume` permission on the group; account
tokens do not support it.

### Workload identity federation

The workload presents a JWT its platform signed; Databricks matches it against a federation
policy on an account-level service principal and returns a Databricks token for that SP.

```bash
curl -s -X POST "https://<workspace-host>/oidc/v1/token" \
  -d grant_type=urn:ietf:params:oauth:grant-type:token-exchange \
  -d subject_token="$PLATFORM_JWT" \
  -d subject_token_type=urn:ietf:params:oauth:token-type:jwt \
  -d client_id="<sp-application-id>" \
  -d scope=all-apis
```

`client_id` is required here: it selects the SP whose policy should match. Omitting it is what
the per-user account federation path does, which is a different trust model
([identity model](README.md#how-databricks-maps-them)).

| Source | Issuer | Subject to pin | Audience | How the workload gets the JWT |
|---|---|---|---|---|
| GitHub Actions | `https://token.actions.githubusercontent.com` | `repo:<org>/<repo>:environment:<env>` (or the org's custom subject template) | Set when requesting the token; must equal the policy audience | `permissions: id-token: write`, then the Actions OIDC request |
| Google Cloud (GKE, Cloud Run, GCE, Functions, Composer) | `https://accounts.google.com` | The service account's numeric unique ID | The Databricks workspace URL | Metadata server ID token; GKE needs the KSA-to-GSA binding |
| Azure managed identity or Entra app | `https://login.microsoftonline.com/<tenant-id>/v2.0` | `oid` of the identity | `api://<app-id>/.default` or the exposed app ID | IMDS or MSAL client credentials |
| Kubernetes service account | The cluster's OIDC issuer URL | `system:serviceaccount:<namespace>:<name>` | A projected-token audience you choose | Projected service account token volume |

Verify the supported sources and field names against
[Databricks workload identity federation](https://docs.databricks.com/aws/en/dev-tools/auth/oauth-federation)
before rollout; the Databricks CLI and SDKs also ship built-in auth types for common CI providers.

**Pin the subject to the narrowest thing that should run as this SP.** For CI, that is a
protected deployment environment with required reviewers, not the repository. A subject of
`repo:<org>/<repo>:*` lets any branch, any workflow, and any pull request that can run Actions
sign in as your release principal. A subject pinned to `environment:release`, where the
environment only accepts tags from the default branch, means only the reviewed release job can.
Give each privileged job its own environment, its own SP, and its own policy, and set
`permissions: {}` at the workflow top level so only that job can request an ID token.

## Traps

| Symptom | Cause | Fix |
|---|---|---|
| `TOKEN_INVALID: Ensure a valid federation policy has been configured` | `client_id` missing, or subject mismatch | Include the SP application ID; copy the subject from a real token |
| Google policy never matches | Policy uses the service account email | Use the numeric unique ID: `gcloud iam service-accounts describe <sa> --format='value(uniqueId)'` |
| GitHub policy never matches | The org customized its subject template (for example to include repository IDs) | Decode a token from a real run and copy `sub` verbatim |
| Policy cannot be created | SP is workspace-local | Create the SP at the account level, then assign it to the workspace |
| Works locally, fails in CI | Audience differs between the two token requests | Request the same audience in both; it must equal the policy |
| Exchange succeeds, API returns 403 | Federation authenticates; it does not authorize | Add the SP to the right group or grant the endpoint permission (`CAN_QUERY`, `CAN_USE`) |
| Every job can act as every other job | One SP shared across jobs | One SP and one policy per job |
| Cutting off a compromised job requires editing grants | Privileges granted to the SP directly | Grant to a group; revoke membership |
| First call after creating the policy fails | Propagation delay | Wait a minute or two |

## How to prove it holds

Three checks from a laptop prove the Databricks side before any code changes (Google example;
swap the first step for your platform):

```bash
JWT=$(gcloud auth print-identity-token --impersonate-service-account="$GSA" --audiences="$WS")
TOKEN=$(curl -s -X POST "$WS/oidc/v1/token" \
  -d grant_type=urn:ietf:params:oauth:grant-type:token-exchange \
  -d subject_token="$JWT" -d subject_token_type=urn:ietf:params:oauth:token-type:jwt \
  -d client_id="$SP_ID" -d scope=all-apis | jq -r .access_token)
curl -s "$WS/api/2.0/preview/scim/v2/Me" -H "Authorization: Bearer $TOKEN" | jq '{userName, displayName}'
```

1. A JWT comes back: the platform side works.
2. A Databricks token comes back: the policy matches.
3. `Me` returns the SP: the identity is the one you meant.

Then prove narrowness, which is the part teams skip:

```sql
SHOW GRANTS TO `<sp-application-id>`;          -- should be empty: privileges live on groups
SHOW GRANTS TO `pipeline-readers`;              -- should be exactly what the job needs

SELECT event_time, action_name, request_params
FROM system.access.audit
WHERE user_identity.email = '<sp-application-id>'
  AND event_date >= current_date() - 7
ORDER BY event_time DESC;                        -- every action this SP took
```

For CI, also prove the negative: run the token request from a branch or workflow that should not
be trusted and confirm the exchange fails.

## When it fails

1. Decode the platform JWT: compare `iss`, `sub`, `aud` with the policy character for character.
2. Confirm `client_id` is the Databricks SP application ID, not the cloud identity's client ID.
3. Confirm the SP is account-level and assigned to the workspace.
4. If the exchange works and the API fails, it is a permission problem, not a federation problem.

## Public references

- [OAuth M2M](https://docs.databricks.com/aws/en/dev-tools/auth/oauth-m2m)
- [OAuth token federation](https://docs.databricks.com/aws/en/dev-tools/auth/oauth-federation)
- [GitHub Actions OIDC](https://docs.github.com/en/actions/security-for-github-actions/security-hardening-your-deployments/about-security-hardening-with-openid-connect)
- [Google Workload Identity for GKE](https://cloud.google.com/kubernetes-engine/docs/how-to/workload-identity)
- [Audit log system table](https://docs.databricks.com/aws/en/admin/system-tables/audit-logs)

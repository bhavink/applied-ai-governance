# Proving Who Called

An auditor asks: on March 3, which person caused this query against this table, through which
agent and tool? If the query ran as a service principal, the platform audit log answers "the
service principal". The human is recorded only if you designed for it. This page is that design.

## The decision

Pick the strongest attribution your path allows, in this order:

| Rank | Approach | Precision | When it is available |
|---|---|---|---|
| 1 | The human executes the SQL (OBO) | Exact; `system.access.audit` records the human | Native users with user authorization scopes, Genie, OBO agents |
| 2 | Shared SP with a custom identity claim, joined on `statement_id` | Exact; the application record names the external subject | External users ([golden path](external-users/README.md)) |
| 3 | SP executes, application audit joined on `request_id` or `statement_id` | Exact, if you propagate the ID | Tool servers, multi-app chains |
| 4 | SP executes, joined on SP and time window | Approximate; two users on the same SP within the window can be confused | Last resort |

If you are on rank 4 for anything regulated, the fix is to move up the table, not to tune the
window.

## Three planes, one chain of custody

| Plane | Source | Knows | Does not know |
|---|---|---|---|
| Data plane | `system.access.audit`, `system.query.history` | Executing identity, statement, tables, time | The human behind an SP |
| Application plane | Your audit table | Human (proxy-verified or claim), tool, arguments, decision | What the engine actually did |
| Trace plane | MLflow traces | Prompt, tool spans, model calls, latency, tokens | Ground-truth identity (tags are convention) |

The chain of custody is `human -> agent -> tool -> statement -> data`. Each arrow needs a shared
key, or the chain breaks.

## The pattern that works

### 1. Write one application audit record per tool call

```sql
CREATE TABLE governance.audit.tool_invocations (
  request_id        STRING    NOT NULL,  -- generated at the agent entry point, propagated everywhere
  caller            STRING    NOT NULL,  -- X-Forwarded-Email, or the validated external subject
  caller_kind       STRING    NOT NULL,  -- native_user | external_subject | workload
  executing_sp      STRING,              -- application ID of the SP that ran SQL, if any
  app_name          STRING    NOT NULL,
  tool_name         STRING    NOT NULL,
  tool_args_hash    STRING,              -- SHA-256 of canonical arguments
  tool_args_safe    STRING,              -- redacted arguments; never secrets, tokens, or raw PII
  statement_id      STRING,              -- from the Statement Execution API response
  trace_id          STRING,              -- MLflow trace
  policy_version    STRING,              -- entitlement or policy deployment version
  decision          STRING    NOT NULL,  -- allowed | denied | failed_closed | error
  event_time        TIMESTAMP NOT NULL,
  duration_ms       BIGINT
) TBLPROPERTIES ('delta.enableChangeDataFeed' = 'true');
```

Write it from a decorator so no tool can forget, and so the record is written before the tool
returns:

```python
def audited(tool):
    @functools.wraps(tool)
    def wrapper(**kwargs):
        rec = start_record(tool.__name__, caller=current_caller(), request_id=current_request_id(), args=kwargs)
        try:
            result = tool(**kwargs)
            rec.finish("allowed", statement_id=last_statement_id())
            return result
        except PermissionError:
            rec.finish("denied"); raise
        except Exception as e:
            rec.finish("error", error=type(e).__name__); raise
    return wrapper
```

Decide the failure policy deliberately. For external users and regulated data, a missing caller,
missing claim, missing `request_id`, or failed audit write is a failed request, not a warning.
For low-risk internal tools, a failed audit write can be swallowed and alerted on. Never log the
IdP token or the Databricks token.

### 2. Propagate one ID through every hop

- Generate `request_id` at the agent entry point.
- Pass it to tools as context (an ASGI `ContextVar`, see [Apps and proxies](apps-and-proxies.md#reading-the-token-without-losing-it)).
- Tag the MLflow trace with it.
- Put it in a SQL comment so it lands in the statement text the platform records:
  `/* request_id=<uuid> */ SELECT ...`.
- Store the `statement_id` the Statement Execution API returns.

MLflow tracing does not propagate W3C trace context across services. Multi-service agents emit
separate traces; the shared `request_id` tag is what stitches them.

### 3. Tag traces with identity, automatically

```python
@mlflow.trace(span_type="TOOL")
def lookup_customer(customer_id: str) -> dict:
    mlflow.update_current_trace(tags={
        "request_id": current_request_id(),
        "caller": current_caller(),
        "caller_kind": "native_user",
        "auth_pattern": "M2M",
    })
    ...
```

Trace tags are a convention, not a control: anything the agent process can write, it can write
wrong. Use traces for the story and the application table plus the platform log for the evidence.

## The correlation query

Precise join first, window fallback second:

```sql
WITH app AS (
  SELECT * FROM governance.audit.tool_invocations
  WHERE event_time > current_timestamp() - INTERVAL 1 DAY
)
SELECT a.caller, a.caller_kind, a.tool_name, a.decision,
       q.executed_by       AS executing_identity,
       q.statement_text,
       a.trace_id,
       CASE WHEN q.statement_id IS NOT NULL THEN 'exact' ELSE 'window' END AS match_kind
FROM app a
LEFT JOIN system.query.history q
  ON q.statement_id = a.statement_id
  OR (a.statement_id IS NULL
      AND q.executed_by = a.executing_sp
      AND q.start_time BETWEEN a.event_time - INTERVAL 2 SECONDS AND a.event_time + INTERVAL 30 SECONDS)
ORDER BY a.event_time DESC;
```

For non-SQL actions (Unity Catalog changes, connection use, app lifecycle), join to
`system.access.audit` on `user_identity.email = executing_sp` and the time window, filtered by
`service_name`. For external users, the application record is the only place the person
appears; the platform records the shared SP by design.

## Identity in the platform audit, by path

| Path | `system.access.audit` identity |
|---|---|
| Genie with a user token | Human email |
| SQL with an OBO token carrying `sql` | Human email |
| SQL with an SP token (M2M, tool server, chained apps) | SP application ID |
| Agent serving endpoint with OBO | Human email |
| External user through the shared SP | SP application ID; the subject is in your record |
| External MCP over a UC connection | Caller at the Databricks proxy; the external action is in the SaaS's own audit, and only per-user OAuth ties it to a person |

## Traps

| Symptom | Cause | Fix |
|---|---|---|
| Audit shows only SPs for a user-facing app | M2M on the data path | Move to OBO SQL, or write the application record |
| Two users attributed to one query | Window join on a shared SP | Propagate `statement_id` or `request_id` |
| New endpoint or app missing from system tables | System tables lag; new entities can take hours to appear, recent rows 15 to 60 minutes | Do not alert on absence in the first hours |
| Trace dashboard minutes behind | Trace archival to Delta syncs on an interval | Store traces in Unity Catalog tables directly, or use the experiment UI for live debugging |
| Cannot list everyone who can call a tool | Connection ownership grants implicit `USE CONNECTION` and is absent from `SHOW GRANTS` | Review grants and owners |
| Audit table writes fail silently | Tool SP lacks `MODIFY` on the audit table | Grant `MODIFY` on that one table only; keep it separate from business data |
| Trace says the caller was an admin | The agent wrote the tag | Treat trace tags as unverified; reconcile against the application record |

## How to prove it holds

1. Make two calls as two different users through the real entry point.
2. Run the correlation query. Each row must show the right human and `match_kind = 'exact'`.
3. Make a call that should be denied. A row with `decision = 'denied'` must exist.
4. Break the identity on purpose (drop the forwarded header, remove the claim). The request must
   fail and leave a `failed_closed` row, not succeed anonymously.

Alerts worth having over the application table: calls with an empty or unknown caller, a sudden
rise in `denied` for one caller, write tools invoked outside working hours, and any row with no
matching platform statement after an hour.

## When it fails

1. Start from the platform record (the statement and its executing identity). That is ground truth.
2. Find the application record by `statement_id`; if none, by `request_id` in the statement text.
3. If neither exists, the tool is not decorated or the ID is not propagated. Fix that before
   anything else; without it the question cannot be answered.

## Public references

- [Audit log system table](https://docs.databricks.com/aws/en/admin/system-tables/audit-logs)
- [Query history system table](https://docs.databricks.com/aws/en/admin/system-tables/query-history)
- [MLflow tracing on Databricks](https://docs.databricks.com/aws/en/mlflow3/genai/tracing/)
- [Store MLflow traces in Unity Catalog](https://learn.microsoft.com/en-us/azure/databricks/mlflow3/genai/tracing/trace-unity-catalog)

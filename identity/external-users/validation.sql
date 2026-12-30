-- Proof queries. Run each through the PRODUCTION token path (Statement Execution API, JDBC
-- with AuthMech=11, or Genie) with a token minted by oauth-exchange.sh. The SQL editor does
-- not carry the claim and always shows NULL, so a pass there proves nothing.
-- proof-test.sh runs these for every case and asserts the results.

-- Q1. Who does the platform think is calling? Expect: workload = shared SP application ID,
--     external_subject = the claim you minted (NULL for the no-claim token).
SELECT
  current_user()                         AS workload_identity,
  current_oauth_custom_identity_claim()  AS external_subject;

-- Q2. What can this caller see? Expect only resources entitled to this subject.
SELECT resource_id, COUNT(*) AS visible_rows, COUNT(margin) AS unmasked_margins
FROM production.application.customer_resources
GROUP BY resource_id
ORDER BY resource_id;

-- Q3. Can the SP read the mapping directly? Expect: PERMISSION_DENIED / INSUFFICIENT_PERMISSIONS.
SELECT COUNT(*) FROM governance.identity.external_user_entitlements;

-- Case matrix (mint a separate token per case; record actual vs expected):
--   A   subject A                          Q2: only A's resources; margins only where A is finance/admin
--   B   subject B                          Q2: only B's resources, none of A's
--   N   no custom_claim                    Q1: subject NULL; Q2: zero rows
--   U   unknown subject                    Q2: zero rows
--   D   A after enabled = FALSE            Q2: zero rows on the next query, no redeploy
--   E   A after valid_until in the past    Q2: zero rows
--   S   any token                          Q3: denied
-- Also check, as the governance owner: no view, copy, or share of customer_resources exists
-- that the shared SP can read without the row filter.

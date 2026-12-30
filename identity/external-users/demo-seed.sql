-- Demo data for proof-test.sh. Run on a DEMO workspace only, as the governance owner, in
-- this order: demo-seed.sql (part 1), authorization.sql, demo-seed.sql (part 2).
-- It creates the protected table, then two external subjects with disjoint entitlements:
--   acme|alice   -> acct-001 (finance), acct-002 (viewer)
--   globex|bob   -> acct-900 (viewer)
-- Expected proof-test inputs: EXPECT_A="acct-001,acct-002" EXPECT_B="acct-900".

-- Part 1: the protected table (before authorization.sql attaches the filter and mask).
CREATE CATALOG IF NOT EXISTS production;
CREATE SCHEMA IF NOT EXISTS production.application;

CREATE OR REPLACE TABLE production.application.customer_resources (
  resource_id STRING        NOT NULL,
  name        STRING        NOT NULL,
  margin      DECIMAL(18,2)
);

INSERT INTO production.application.customer_resources VALUES
  ('acct-001', 'Acme East',   12.50),
  ('acct-002', 'Acme West',    8.25),
  ('acct-900', 'Globex',      31.00),
  ('acct-950', 'Initech',     17.75);   -- nobody is entitled: must never appear

-- Part 2: entitlements (after authorization.sql created the table).
INSERT INTO governance.identity.external_user_entitlements
  (external_subject, resource_id, persona, enabled, valid_from, valid_until, updated_at, updated_by)
VALUES
  ('acme|alice', 'acct-001', 'finance', TRUE, current_timestamp(), NULL, current_timestamp(), current_user()),
  ('acme|alice', 'acct-002', 'viewer',  TRUE, current_timestamp(), NULL, current_timestamp(), current_user()),
  ('globex|bob', 'acct-900', 'viewer',  TRUE, current_timestamp(), NULL, current_timestamp(), current_user());

-- The row filter applies to the governance owner too. The owner's session carries no claim, so
-- this returns no rows. That is the filter working, not a broken seed.
-- SELECT * FROM production.application.customer_resources;

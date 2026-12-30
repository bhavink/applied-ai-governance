-- External-user authorization: shared service principal + OAuth custom identity claim.
-- Replace every <placeholder> and object name before running. Run as the governance owner,
-- never as the shared service principal. Requires Unity Catalog and Databricks Runtime 19+
-- (or a current SQL warehouse) on the compute that reads the protected table.

CREATE SCHEMA IF NOT EXISTS governance.identity;

-- 1. Entitlements: one row per (external subject, resource, persona). This is the only place
--    access is decided. Revoking is an UPDATE here; nothing is redeployed.
--    Do NOT attach a row filter or column mask to this table: a filter function cannot read a
--    table that has its own active filter or mask.
CREATE TABLE IF NOT EXISTS governance.identity.external_user_entitlements (
  external_subject STRING    NOT NULL COMMENT 'Opaque, immutable, issuer-namespaced subject, e.g. <idp-key>|<sub>',
  resource_id      STRING    NOT NULL COMMENT 'Governance value present on protected rows (account, tenant, region)',
  persona          STRING    NOT NULL COMMENT 'What the person may see on that resource: viewer | finance | admin',
  enabled          BOOLEAN   NOT NULL COMMENT 'Revocation switch evaluated at query time',
  valid_from       TIMESTAMP NOT NULL,
  valid_until      TIMESTAMP          COMMENT 'NULL = no end date',
  updated_at       TIMESTAMP NOT NULL,
  updated_by       STRING    NOT NULL,
  CONSTRAINT external_user_entitlements_pk PRIMARY KEY (external_subject, resource_id) RELY
)
COMMENT 'Authoritative external-user entitlement mapping';

ALTER TABLE governance.identity.external_user_entitlements
  ADD CONSTRAINT persona_known CHECK (persona IN ('viewer', 'finance', 'admin'));

-- 2. Row filter. The parameter is deliberately NOT named like a column of the entitlement
--    table: inside the subquery an unqualified name resolves to the table column first, so a
--    parameter called resource_id would turn the predicate into
--    entitlement.resource_id = entitlement.resource_id (always true) and grant every row to
--    anyone with any enabled entitlement. Qualify with the function name to be explicit.
--
--    Fail closed: current_oauth_custom_identity_claim() is NULL when the token carries no
--    claim, and NULL = x is never TRUE. Do not add IS NULL OR, coalesce, <=>, IS NOT FALSE.
CREATE OR REPLACE FUNCTION governance.identity.can_read_external_resource(row_resource_id STRING)
RETURNS BOOLEAN
COMMENT 'Fail-closed external-user row filter'
RETURN EXISTS (
  SELECT 1
  FROM governance.identity.external_user_entitlements e
  WHERE e.external_subject = current_oauth_custom_identity_claim()
    AND e.resource_id      = can_read_external_resource.row_resource_id
    AND e.enabled          = TRUE
    AND e.valid_from      <= current_timestamp()
    AND (e.valid_until IS NULL OR current_timestamp() < e.valid_until)
);

-- Same table also read by internal (native) users? A table has one row filter, so combine
-- both boundaries in one function and keep the shared service principal OUT of the internal
-- group. A token with no claim still matches neither branch.
--
-- CREATE OR REPLACE FUNCTION governance.identity.can_read_resource(row_resource_id STRING)
-- RETURNS BOOLEAN
-- RETURN is_account_group_member('<internal-readers-group>')
--     OR EXISTS (SELECT 1 FROM governance.identity.external_user_entitlements e
--                WHERE e.external_subject = current_oauth_custom_identity_claim()
--                  AND e.resource_id = can_read_resource.row_resource_id
--                  AND e.enabled = TRUE
--                  AND e.valid_from <= current_timestamp()
--                  AND (e.valid_until IS NULL OR current_timestamp() < e.valid_until));

ALTER TABLE production.application.customer_resources
  SET ROW FILTER governance.identity.can_read_external_resource ON (resource_id);

-- 3. Column mask: everyone who passes the row filter sees the row; only finance or admin
--    personas on that resource see the sensitive value. The first parameter and the return
--    type must match the column type (DECIMAL(18,2) here).
CREATE OR REPLACE FUNCTION governance.identity.mask_margin_external(
  margin DECIMAL(18,2), row_resource_id STRING)
RETURNS DECIMAL(18,2)
COMMENT 'Fail-closed external-user column mask'
RETURN CASE
  WHEN EXISTS (
    SELECT 1
    FROM governance.identity.external_user_entitlements e
    WHERE e.external_subject = current_oauth_custom_identity_claim()
      AND e.resource_id      = mask_margin_external.row_resource_id
      AND e.persona IN ('finance', 'admin')
      AND e.enabled          = TRUE
      AND e.valid_from      <= current_timestamp()
      AND (e.valid_until IS NULL OR current_timestamp() < e.valid_until)
  ) THEN margin
  ELSE NULL
END;

ALTER TABLE production.application.customer_resources
  ALTER COLUMN margin SET MASK governance.identity.mask_margin_external USING COLUMNS (resource_id);

-- 4. Grants for the shared service principal: the protected table, the warehouse, nothing else.
--    No grant on the entitlement table: filter and mask bodies run with the definer's
--    rights (only user-context functions such as the claim run as the invoker), so the SP
--    never needs to read the mapping itself. No unfiltered copy, no view over a raw source.
GRANT USE CATALOG ON CATALOG production TO `<shared-sp-application-id>`;
GRANT USE SCHEMA ON SCHEMA production.application TO `<shared-sp-application-id>`;
GRANT SELECT ON TABLE production.application.customer_resources TO `<shared-sp-application-id>`;
-- Warehouse: grant CAN USE on <warehouse-id> to the service principal in the workspace UI or
-- the Permissions API. For Genie, also CAN RUN on the Genie space.

-- 5. Revocation is data, not a deploy.
-- UPDATE governance.identity.external_user_entitlements
--   SET enabled = FALSE, updated_at = current_timestamp(), updated_by = current_user()
--   WHERE external_subject = '<idp-key>|<sub>';

#!/usr/bin/env bash
# Two-user proof test for the external-user pattern, through the production token path.
# Mints a token per case with oauth-exchange.sh, runs the validation queries through the SQL
# Statement Execution API, and fails on the first result that does not match.
#
# Needs: curl, jq, the oauth-exchange.sh environment (DATABRICKS_HOST,
# DATABRICKS_SP_APPLICATION_ID, and WORKLOAD_JWT or DATABRICKS_SP_CLIENT_SECRET), plus:
#   WAREHOUSE_ID
#   SUBJECT_A, EXPECT_A   subject A and its entitled resource_ids, comma-separated, sorted
#   SUBJECT_B, EXPECT_B   same for subject B (must not overlap A for a meaningful test)
#   TABLE                 default production.application.customer_resources
#   ENTITLEMENTS          default governance.identity.external_user_entitlements
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
: "${WAREHOUSE_ID:?}" "${SUBJECT_A:?}" "${EXPECT_A:?}" "${SUBJECT_B:?}" "${EXPECT_B:?}"
TABLE="${TABLE:-production.application.customer_resources}"
ENTITLEMENTS="${ENTITLEMENTS:-governance.identity.external_user_entitlements}"

mint() {  # $1 subject, $2 NO_CLAIM flag
  EXTERNAL_SUBJECT="$1" NO_CLAIM="${2:-0}" "$here/oauth-exchange.sh" | jq -er .access_token
}

sql() {  # $1 token, $2 statement -> prints "STATE<TAB>rows-as-csv"
  curl --silent --show-error --request POST \
    --url "${DATABRICKS_HOST}/api/2.0/sql/statements" \
    --header "Authorization: Bearer $1" --header "Content-Type: application/json" \
    --data "$(jq -n --arg w "$WAREHOUSE_ID" --arg s "$2" \
               '{warehouse_id:$w, statement:$s, wait_timeout:"50s", on_wait_timeout:"CANCEL"}')" |
  jq -r '[.status.state, ((.result.data_array // []) | map(join(":")) | join(","))] | @tsv'
}

fail=0
T=$'\t'
check() {  # $1 case, $2 expected, $3 actual
  if [[ "$2" == "$3" ]]; then echo "PASS  $1"; else echo "FAIL  $1: expected [$2] got [$3]"; fail=1; fi
}

visible="SELECT array_join(array_sort(collect_set(resource_id)), ',') FROM ${TABLE}"
whoami="SELECT current_oauth_custom_identity_claim()"

tok_a="$(mint "$SUBJECT_A")"
tok_b="$(mint "$SUBJECT_B")"
tok_n="$(mint "unused" 1)"
tok_u="$(mint "proof-test|unknown-$(date +%s)")"

check "A claim reaches SQL"       "SUCCEEDED${T}${SUBJECT_A}" "$(sql "$tok_a" "$whoami")"
check "A sees only its resources" "SUCCEEDED${T}${EXPECT_A}"  "$(sql "$tok_a" "$visible")"
check "B sees only its resources" "SUCCEEDED${T}${EXPECT_B}"  "$(sql "$tok_b" "$visible")"
check "No claim is NULL"          "SUCCEEDED${T}"             "$(sql "$tok_n" "$whoami")"
check "No claim sees nothing"     "SUCCEEDED${T}"             "$(sql "$tok_n" "$visible")"
check "Unknown sees nothing"      "SUCCEEDED${T}"             "$(sql "$tok_u" "$visible")"
state="$(sql "$tok_a" "SELECT COUNT(*) FROM ${ENTITLEMENTS}" | cut -f1)"
check "SP cannot read mapping"    "FAILED" "$state"

echo
echo "Manual: disable A's entitlement (enabled = FALSE), rerun, and confirm A sees nothing."
exit "$fail"

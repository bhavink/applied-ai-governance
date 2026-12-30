#!/usr/bin/env bash
# Mint a Databricks OAuth token for the shared service principal, carrying one external
# person's immutable subject as the OAuth custom identity claim.
#
# The token authenticates the BACKEND (the shared SP), never the person. The person's own IdP
# token is validated by your backend and never sent to Databricks. Two ways to authenticate
# the backend, pick one:
#
#   Workload identity federation (no Databricks secret; preferred)
#     WORKLOAD_JWT   a JWT for the backend itself (for example an IdP client-credentials
#                    token, or a cloud workload token) whose iss/aud/sub match the federation
#                    policy on the shared service principal
#   OAuth secret
#     DATABRICKS_SP_CLIENT_SECRET
#
# Required: DATABRICKS_HOST (https://<workspace-host>, no trailing slash),
#           DATABRICKS_SP_APPLICATION_ID, EXTERNAL_SUBJECT (from the VALIDATED person token,
#           never from request input). Optional: SCOPE (default sql).
#
# Prints the token response JSON on stdout. Never log it: anyone holding the token can act
# as the SP and decode the claim.
set -euo pipefail
export LC_ALL=C   # the printable-ASCII range check below is only exact in the C locale

: "${DATABRICKS_HOST:?Set DATABRICKS_HOST to https://<workspace-host>}"
: "${DATABRICKS_SP_APPLICATION_ID:?Set DATABRICKS_SP_APPLICATION_ID}"
: "${EXTERNAL_SUBJECT:?Set EXTERNAL_SUBJECT to the immutable external subject}"
SCOPE="${SCOPE:-sql}"
# NO_CLAIM=1 mints a token WITHOUT the claim. Only for the fail-closed proof test.
NO_CLAIM="${NO_CLAIM:-0}"

# Same rules the token endpoint applies (it returns 400 invalid_request otherwise): 1-1000
# printable ASCII characters, not whitespace-only. Checking here gives a clearer error.
if (( ${#EXTERNAL_SUBJECT} > 1000 )); then
  echo "EXTERNAL_SUBJECT is longer than 1000 characters" >&2; exit 1
fi
if [[ -z "${EXTERNAL_SUBJECT//[[:space:]]/}" ]]; then
  echo "EXTERNAL_SUBJECT is empty or whitespace only" >&2; exit 1
fi
if [[ "$EXTERNAL_SUBJECT" == *[!\ -~]* ]]; then
  echo "EXTERNAL_SUBJECT must be printable ASCII (no tabs, newlines, non-ASCII)" >&2; exit 1
fi

common=(--fail-with-body --silent --show-error --request POST
        --url "${DATABRICKS_HOST}/oidc/v1/token"
        --header "Content-Type: application/x-www-form-urlencoded"
        --data-urlencode "scope=${SCOPE}")
[[ "$NO_CLAIM" == 1 ]] || common+=(--data-urlencode "custom_claim=${EXTERNAL_SUBJECT}")

if [[ -n "${WORKLOAD_JWT:-}" ]]; then
  curl "${common[@]}" \
    --data-urlencode "grant_type=urn:ietf:params:oauth:grant-type:token-exchange" \
    --data-urlencode "client_id=${DATABRICKS_SP_APPLICATION_ID}" \
    --data-urlencode "subject_token=${WORKLOAD_JWT}" \
    --data-urlencode "subject_token_type=urn:ietf:params:oauth:token-type:jwt"
elif [[ -n "${DATABRICKS_SP_CLIENT_SECRET:-}" ]]; then
  # The secret goes in a curl config on stdin so it never appears in the process list.
  secret="${DATABRICKS_SP_CLIENT_SECRET//\\/\\\\}"; secret="${secret//\"/\\\"}"
  printf 'user = "%s:%s"\n' "$DATABRICKS_SP_APPLICATION_ID" "$secret" |
    curl "${common[@]}" --config - \
      --data-urlencode "grant_type=client_credentials"
else
  echo "Set WORKLOAD_JWT (federation) or DATABRICKS_SP_CLIENT_SECRET" >&2; exit 1
fi

#!/bin/bash
# Reads one secret from Google Secret Manager using this job's GitHub OIDC identity.
# No stored credentials: the job's identity token is exchanged for a short-lived access token.
# Usage: fetch-gcp-secret.sh <workload-identity-provider> <secret-version-resource> <output-file>
set -euo pipefail

PROVIDER="$1" SECRET="$2" OUT="$3"
AUDIENCE="//iam.googleapis.com/$PROVIDER"
field() { /usr/bin/python3 -c 'import json,sys; print(json.load(sys.stdin)[sys.argv[1]])' "$1"; }

ID_TOKEN="$(curl -sS --fail-with-body -H "Authorization: Bearer $ACTIONS_ID_TOKEN_REQUEST_TOKEN" \
  --get --data-urlencode "audience=$AUDIENCE" "$ACTIONS_ID_TOKEN_REQUEST_URL" | field value)"
echo "::add-mask::$ID_TOKEN"

ACCESS_TOKEN="$(curl -sS --fail-with-body https://sts.googleapis.com/v1/token \
  --data-urlencode "audience=$AUDIENCE" \
  --data-urlencode "grant_type=urn:ietf:params:oauth:grant-type:token-exchange" \
  --data-urlencode "requested_token_type=urn:ietf:params:oauth:token-type:access_token" \
  --data-urlencode "scope=https://www.googleapis.com/auth/cloud-platform" \
  --data-urlencode "subject_token_type=urn:ietf:params:oauth:token-type:jwt" \
  --data-urlencode "subject_token=$ID_TOKEN" | field access_token)"
echo "::add-mask::$ACCESS_TOKEN"

umask 077
curl -sS --fail-with-body -H "Authorization: Bearer $ACCESS_TOKEN" \
  "https://secretmanager.googleapis.com/v1/$SECRET:access" \
  | /usr/bin/python3 -c 'import base64,json,sys; sys.stdout.buffer.write(base64.b64decode(json.load(sys.stdin)["payload"]["data"]))' > "$OUT"

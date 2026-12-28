#!/usr/bin/env bash
# Creates a Turnstile widget without writing credentials or the response to disk.

set +x
set -uo pipefail

need_arg() {
  if [[ -z "${2-}" || "$2" == --* ]]; then
    echo "widget-create: missing value for $1" >&2
    exit 2
  fi
}

# Prints the error code of the first API error, or 0 when there is none.
ERROR_CODE_JQ='
  if type == "object" then (.errors // []) else [] end
  | if type == "array" and length > 0 and (.[0] | type) == "object"
    then (.[0] | if has("code") then .code else 0 end)
    else 0 end
'

MODE="managed"
ACCOUNT_ID=""
NAME=""
DOMAINS=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --account-id)
      need_arg "$1" "${2-}"
      ACCOUNT_ID="$2"; shift 2
      ;;
    --name)
      need_arg "$1" "${2-}"
      NAME="$2"; shift 2
      ;;
    --domains)
      need_arg "$1" "${2-}"
      DOMAINS="$2"; shift 2
      ;;
    --mode)
      need_arg "$1" "${2-}"
      MODE="$2"; shift 2
      ;;
    *)
      echo "widget-create: unknown arg $1" >&2; exit 2
      ;;
  esac
done

: "${CLOUDFLARE_API_TOKEN:?CLOUDFLARE_API_TOKEN must be set}"
API_TOKEN="$CLOUDFLARE_API_TOKEN"
unset CLOUDFLARE_API_TOKEN
[[ -n "$ACCOUNT_ID" ]] || {
  echo "widget-create: --account-id required" >&2; exit 2
}
[[ -n "$NAME" ]] || {
  echo "widget-create: --name required" >&2; exit 2
}
[[ -n "$DOMAINS" ]] || {
  echo "widget-create: --domains required" >&2; exit 2
}
[[ "$API_TOKEN" =~ ^[A-Za-z0-9_-]+$ ]] || {
  echo "widget-create: CLOUDFLARE_API_TOKEN has an invalid format" >&2
  exit 1
}
case "$MODE" in
  managed | invisible | non-interactive) ;;
  *)
    echo "widget-create: unsupported mode" >&2; exit 2
    ;;
esac

for command_name in curl jq; do
  command -v "$command_name" >/dev/null 2>&1 || {
    echo "widget-create: $command_name is required" >&2
    exit 1
  }
done

BODY_JSON="$(jq -cn --arg name "$NAME" --arg domains "$DOMAINS" --arg mode "$MODE" '
  {
    name: $name,
    domains: ($domains | split(",") | map(gsub("^\\s+|\\s+$"; "")) | map(select(length > 0))),
    mode: $mode
  }
')"
if ! jq -e '.domains | length > 0' <<<"$BODY_JSON" >/dev/null; then
  echo "widget-create: --domains must include at least one domain" >&2
  exit 2
fi
ACCOUNT_ENCODED="$(jq -rn --arg v "$ACCOUNT_ID" '$v|@uri')"

if ! API_RESPONSE="$(
  printf 'header = "Authorization: Bearer %s"\n' "$API_TOKEN" |
    curl --disable --config - --silent --show-error --write-out $'\n%{http_code}' -X POST \
      "https://api.cloudflare.com/client/v4/accounts/$ACCOUNT_ENCODED/challenges/widgets" \
      -H "Content-Type: application/json" \
      --data "$BODY_JSON"
)"; then
  echo "widget-create: Cloudflare API request failed" >&2
  echo '{"status":"error","code":0,"message":"Cloudflare API request failed"}'
  exit 1
fi
unset BODY_JSON
unset API_TOKEN

HTTP_CODE="${API_RESPONSE##*$'\n'}"
RESPONSE_BODY="${API_RESPONSE%$'\n'*}"
unset API_RESPONSE

# Prints the one JSON value in the body, or nothing when the body is not JSON.
DATA="$(printf '%s' "$RESPONSE_BODY" |
  jq -cs 'if length == 1 then .[0] else error("expected one JSON value") end' 2>/dev/null)" || DATA=""
unset RESPONSE_BODY
if [[ -z "$DATA" ]]; then
  echo "widget-create: non-JSON response (HTTP $HTTP_CODE)" >&2
  echo '{"status":"error","code":0,"message":"Cloudflare API returned an invalid response"}'
  exit 1
fi

if ! printf '%s' "$DATA" | jq -e '(type == "object") and (.success == true)' >/dev/null; then
  code="$(printf '%s' "$DATA" | jq -c "$ERROR_CODE_JQ")"
  echo "widget-create: request failed (HTTP $HTTP_CODE, code=$code)" >&2
  jq -cn --argjson code "$code" '{status: "error", code: $code, message: "Cloudflare API request failed"}'
  exit 1
fi

# \A and \z anchor the whole string, so a trailing newline does not match.
CREDENTIALS="$(printf '%s' "$DATA" | jq -c '
  (if (.result | type) == "object" then .result else {} end) as $result
  | select(
      (($result.sitekey | type) == "string") and ($result.sitekey | test("\\A\\S{1,256}\\z")) and
      (($result.secret | type) == "string") and ($result.secret | test("\\A\\S{1,1024}\\z"))
    )
  | {status: "ok", sitekey: $result.sitekey, secret: $result.secret}
')"
unset DATA
if [[ -z "$CREDENTIALS" ]]; then
  echo "widget-create: API returned invalid widget credentials" >&2
  echo '{"status":"error","code":0,"message":"Cloudflare API returned invalid widget credentials"}'
  exit 1
fi
printf '%s\n' "$CREDENTIALS"
unset CREDENTIALS

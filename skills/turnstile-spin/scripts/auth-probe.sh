#!/usr/bin/env bash
# Probes Cloudflare API auth state for the Turnstile Spin agent.
#
# Reads:
#   $CLOUDFLARE_API_TOKEN  (required)
#   $CLOUDFLARE_ACCOUNT_ID (optional; if set, must be one of the token's accounts)
#
# Requires: bash, curl, jq, realpath. Optional: a user-approved WRANGLER_BIN for account enumeration.
#
# Outputs JSON to stdout, always exits 0. The agent reads `status`:
#   "ok"                ; selected account passed the Turnstile Edit-scope probe
#   "missing_token"     ; no token set, jq unavailable, or account enumeration failed
#   "missing_scope"     ; token lacks Account.Turnstile:Edit on the selected account
#   "multiple_accounts" ; token covers >1 accounts and $CLOUDFLARE_ACCOUNT_ID is unset
#   "account_mismatch"  ; $CLOUDFLARE_ACCOUNT_ID is set but is not in the token's accounts list
#   "network_failure"   ; the Edit-scope probe could not reach the Cloudflare API
#   "upstream_failure"  ; the Edit-scope probe returned an unexpected upstream response
#
# Account enumeration uses `WRANGLER_BIN whoami --json` only when WRANGLER_BIN is
# an approved canonical absolute path outside PROJECT_ROOT and WRANGLER_VERSION
# matches it exactly. Otherwise the caller must supply $CLOUDFLARE_ACCOUNT_ID.
#
# Human-readable diagnostics go to stderr.

set +x
set -uo pipefail

emit() {
  echo "$1"
  exit 0
}

path_resolution_failed() {
  echo "auth-probe: could not resolve $1 with realpath." >&2
  emit '{"status":"missing_token","reason":"path_resolution_failed"}'
}

# Prints the first x.y.z number that stands alone, as \b\d+\.\d+\.\d+\b matches it.
extract_version() {
  if [[ "$1" =~ (^|[^0-9A-Za-z_])([0-9]+\.[0-9]+\.[0-9]+)([^0-9A-Za-z_]|$) ]]; then
    printf '%s\n' "${BASH_REMATCH[2]}"
  fi
}

# Prints a HTTP status code as a number, or 0 when curl printed no number.
http_number() {
  if [[ "$1" =~ ^[0-9]+$ ]]; then
    printf '%d\n' "$((10#$1))"
  else
    printf '0\n'
  fi
}

if ! command -v jq >/dev/null 2>&1; then
  echo "auth-probe: jq is required but not found in PATH." >&2
  emit '{"status":"missing_token","reason":"jq_not_available"}'
fi

token="${CLOUDFLARE_API_TOKEN:-}"
unset CLOUDFLARE_API_TOKEN
declared_account="${CLOUDFLARE_ACCOUNT_ID:-}"

if [ -z "$token" ]; then
  echo "auth-probe: \$CLOUDFLARE_API_TOKEN is not set." >&2
  emit '{"status":"missing_token","reason":"no_env_var"}'
fi
if [[ ! "$token" =~ ^[A-Za-z0-9_-]+$ ]]; then
  echo "auth-probe: CLOUDFLARE_API_TOKEN has an invalid format." >&2
  emit '{"status":"missing_token","reason":"invalid_token_format"}'
fi

accounts_json="[]"
account_count=0

if [ -n "${WRANGLER_BIN:-}" ]; then
  if [[ "$WRANGLER_BIN" != /* || ! -x "$WRANGLER_BIN" ]]; then
    echo "auth-probe: WRANGLER_BIN must be an executable absolute path." >&2
    emit '{"status":"missing_token","reason":"invalid_wrangler_path"}'
  fi

  wrangler_bin="$(realpath -- "$WRANGLER_BIN" 2>/dev/null)" || path_resolution_failed WRANGLER_BIN
  if [ "$wrangler_bin" != "$WRANGLER_BIN" ]; then
    echo "auth-probe: WRANGLER_BIN must be canonical, without symlinks." >&2
    emit '{"status":"missing_token","reason":"noncanonical_wrangler_path"}'
  fi
  if [ -n "${PROJECT_ROOT:-}" ]; then
    project_root="$(realpath -- "$PROJECT_ROOT" 2>/dev/null)" || path_resolution_failed PROJECT_ROOT
    if [[ "$wrangler_bin" == "$project_root" || "$wrangler_bin" == "$project_root/"* ]]; then
      echo "auth-probe: WRANGLER_BIN must be outside PROJECT_ROOT." >&2
      emit '{"status":"missing_token","reason":"project_local_wrangler"}'
    fi
  fi
  if [ -z "${WRANGLER_VERSION:-}" ]; then
    echo "auth-probe: WRANGLER_VERSION is required with WRANGLER_BIN." >&2
    emit '{"status":"missing_token","reason":"missing_wrangler_version"}'
  fi

  actual_version="$(extract_version "$("$wrangler_bin" --version 2>/dev/null)")"
  if [ "$actual_version" != "$WRANGLER_VERSION" ]; then
    echo "auth-probe: WRANGLER_BIN version does not match WRANGLER_VERSION." >&2
    emit '{"status":"missing_token","reason":"wrangler_version_mismatch"}'
  fi

  whoami_json=$(CLOUDFLARE_API_TOKEN="$token" "$wrangler_bin" whoami --json 2>/dev/null || true)
  if [ -n "$whoami_json" ] && [ "$(printf '%s' "$whoami_json" | head -c 1)" = "{" ]; then
    accounts_json=$(printf '%s' "$whoami_json" |
      jq -cs 'if length == 1 and (.[0].accounts | type) == "array" then .[0].accounts else [] end' 2>/dev/null || echo "[]")
    account_count=$(jq 'length' <<<"$accounts_json")
  fi
fi

if [ "$account_count" = "0" ] && [ -n "$declared_account" ]; then
  # No wrangler, but user gave us an account. Trust it and skip enumeration.
  accounts_json=$(jq -cn --arg id "$declared_account" '[{id: $id}]')
  account_count=1
fi

if [ "$account_count" = "0" ]; then
  echo "auth-probe: could not enumerate accounts. Export CLOUDFLARE_ACCOUNT_ID or provide an approved WRANGLER_BIN and WRANGLER_VERSION." >&2
  emit '{"status":"missing_token","reason":"no_accounts"}'
fi

if [ -n "$declared_account" ]; then
  if ! jq -e --arg target "$declared_account" 'any(.[]; type == "object" and .id == $target)' \
    <<<"$accounts_json" >/dev/null; then
    echo "auth-probe: \$CLOUDFLARE_ACCOUNT_ID ($declared_account) is not one of the token's accounts." >&2
    emit "$(jq -cn --arg declared "$declared_account" --argjson accounts "$accounts_json" \
      '{status: "account_mismatch", declared: $declared, accounts: $accounts}')"
  fi
  account_id="$declared_account"
elif [ "$account_count" = "1" ]; then
  account_id=$(jq -r '.[0] | if type == "object" then (.id // empty) else empty end' <<<"$accounts_json")
  if [ -z "$account_id" ]; then
    echo "auth-probe: accounts list had one entry but no id field." >&2
    emit '{"status":"missing_token","reason":"malformed_accounts"}'
  fi
else
  echo "auth-probe: token covers $account_count accounts; ask the user to pick one, then export \$CLOUDFLARE_ACCOUNT_ID and re-run." >&2
  emit "$(jq -cn --argjson accounts "$accounts_json" '{status: "multiple_accounts", accounts: $accounts}')"
fi

# Edit-scope probe. A GET /challenges/widgets would authorize a Read-only
# token; to verify Edit specifically, POST with an intentionally invalid
# payload and interpret the response:
#   401 or 403                                  → token lacks Edit
#   200 with success:false, errors[0].code=10000 → token lacks Edit
#   400/422 or 200 with validation error codes  → Edit scope OK
#
# The API rejects the empty-name/empty-domains payload with 400 today, so
# no widget is created. If validation ever loosens and the probe accidentally
# creates one, we detect the returned sitekey and DELETE it as a safety net
# so the probe stays side-effect-free.
account_enc="$(jq -rn --arg v "$account_id" '$v|@uri')"

if ! probe_response="$(
  printf 'header = "Authorization: Bearer %s"\n' "$token" |
    curl --disable --config - --silent --show-error --write-out $'\n%{http_code}' -X POST \
      "https://api.cloudflare.com/client/v4/accounts/$account_enc/challenges/widgets" \
      -H "Content-Type: application/json" \
      --data '{"name":"","domains":[]}'
)"; then
  echo "auth-probe: network failure probing Edit scope on account $account_id." >&2
  emit "$(jq -cn --arg account_id "$account_id" '{status: "network_failure", account_id: $account_id}')"
fi

edit_code="${probe_response##*$'\n'}"
probe_body="${probe_response%$'\n'*}"

# Prints "verdict|sitekey". The sitekey is set only when the probe created a widget.
probe_output=$(printf '%s' "$probe_body" | jq -Rrs --arg http_code "$edit_code" '
  def body:
    if . == "" then {} else (try fromjson catch null) end;
  def first_code:
    (.errors // []) as $errors
    | if ($errors | type) == "array" and ($errors | length) > 0 and ($errors[0] | type) == "object"
      then ($errors[0] | if has("code") then .code else 0 end)
      else 0 end;
  def verdict:
    if $http_code == "401" or $http_code == "403" then "missing_scope"
    elif $http_code == "200" and .success == false and first_code == 10000 then "missing_scope"
    elif $http_code == "400" or $http_code == "422" or $http_code == "200" then "scope_ok"
    else "unexpected_\($http_code)" end;
  def created_sitekey:
    if .success == true and ((.result | type) == "object")
      and ((.result.sitekey | type) == "string") and (.result.sitekey != "")
    then .result.sitekey else "" end;
  body as $data
  | if ($data | type) != "object" then "unknown|"
    else "\($data | verdict)|\($data | created_sitekey)" end
')
unset probe_body probe_response
verdict="${probe_output%%|*}"
created_sitekey="${probe_output#*|}"

# If the probe unexpectedly created a widget (API validation loosened),
# DELETE it so the probe stays side-effect-free.
if [ -n "$created_sitekey" ]; then
  echo "auth-probe: probe unexpectedly created widget $created_sitekey; cleaning up..." >&2
  sk_enc="$(jq -rn --arg v "$created_sitekey" '$v|@uri')"
  cleanup_code=$(
    printf 'header = "Authorization: Bearer %s"\n' "$token" |
      curl --disable --config - --silent --show-error --output /dev/null --write-out "%{http_code}" -X DELETE \
        "https://api.cloudflare.com/client/v4/accounts/$account_enc/challenges/widgets/$sk_enc" || echo "000"
  )
  case "$cleanup_code" in
    2*) echo "auth-probe: cleanup DELETE for widget $created_sitekey succeeded (HTTP $cleanup_code)." >&2 ;;
    *) echo "auth-probe: cleanup DELETE for widget $created_sitekey FAILED (HTTP $cleanup_code). Please remove it from the Turnstile dashboard manually." >&2 ;;
  esac
fi

case "$verdict" in
  scope_ok)
    emit "$(jq -cn --arg account_id "$account_id" --argjson accounts "$accounts_json" \
      '{status: "ok", account_id: $account_id, accounts: $accounts}')"
    ;;
  missing_scope)
    echo "auth-probe: token cannot write /challenges/widgets on account $account_id (HTTP $edit_code). Missing Account.Turnstile:Edit." >&2
    emit "$(jq -cn --arg account_id "$account_id" --argjson http_code "$(http_number "$edit_code")" \
      '{status: "missing_scope", account_id: $account_id, http_code: $http_code}')"
    ;;
  *)
    echo "auth-probe: unexpected response probing Edit scope on account $account_id (HTTP $edit_code)." >&2
    emit "$(jq -cn --arg account_id "$account_id" --argjson http_code "$(http_number "$edit_code")" \
      '{status: "upstream_failure", account_id: $account_id, http_code: $http_code}')"
    ;;
esac

#!/usr/bin/env bats

load helpers

SCRIPT="$BATS_TEST_DIRNAME/../scripts/auth-probe.sh"
TOKEN="fake_token_123"

setup() {
  install_curl_stub
  export CLOUDFLARE_API_TOKEN="$TOKEN" CLOUDFLARE_ACCOUNT_ID=acct_123
  unset WRANGLER_BIN WRANGLER_VERSION PROJECT_ROOT
}

@test "reports ok when the Edit-scope probe is rejected by validation" {
  export STUB_CURL_HTTP=400 STUB_CURL_BODY='{"success":false,"errors":[{"code":1000}]}'

  run bash "$SCRIPT"

  [ "$status" -eq 0 ]
  jq -e '.status == "ok" and .account_id == "acct_123"' <<<"$(last_line)" >/dev/null
  assert_not_in_curl_argv "$TOKEN"
}

@test "reports missing_scope when the probe returns 403" {
  export STUB_CURL_HTTP=403 STUB_CURL_BODY='{"success":false,"errors":[]}'

  run bash "$SCRIPT"

  [ "$status" -eq 0 ]
  jq -e '.status == "missing_scope" and .http_code == 403' <<<"$(last_line)" >/dev/null
  assert_not_in_curl_argv "$TOKEN"
}

@test "reports network_failure when curl cannot reach the API" {
  export STUB_CURL_EXIT=6

  run bash "$SCRIPT"

  [ "$status" -eq 0 ]
  jq -e '.status == "network_failure"' <<<"$(last_line)" >/dev/null
  assert_not_in_curl_argv "$TOKEN"
}

@test "reports upstream_failure for a 200 response that is not JSON" {
  export STUB_CURL_HTTP=200 STUB_CURL_BODY='<html>not json</html>'

  run bash "$SCRIPT"

  [ "$status" -eq 0 ]
  jq -e '.status == "upstream_failure" and .http_code == 200' <<<"$(last_line)" >/dev/null
}

@test "rejects a token with invalid characters before calling the API" {
  export CLOUDFLARE_API_TOKEN='bad token!'

  run bash "$SCRIPT"

  [ "$status" -eq 0 ]
  jq -e '.status == "missing_token" and .reason == "invalid_token_format"' <<<"$(last_line)" >/dev/null
  [ ! -e "$CURL_ARGV_LOG" ]
}

# Writes a wrangler stub that logs each call and lists the accounts in STUB_ACCOUNTS.
install_wrangler_stub() {
  mkdir -p "$1"
  WRANGLER_BIN="$(cd "$1" && pwd -P)/wrangler"
  WRANGLER_LOG="$BATS_TEST_TMPDIR/wrangler.log"
  cat >"$WRANGLER_BIN" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*${CLOUDFLARE_API_TOKEN:+ token-present}" >>"$WRANGLER_LOG"
if [[ "$1" == --version ]]; then
  echo 'wrangler 4.110.0 (latest)'
else
  printf '{"accounts":%s}%s\n' "$STUB_ACCOUNTS" "${STUB_TRAILER:-}"
fi
EOF
  chmod +x "$WRANGLER_BIN"
  export WRANGLER_BIN WRANGLER_LOG WRANGLER_VERSION=4.110.0
}

@test "never runs a wrangler inside the project" {
  install_wrangler_stub "$BATS_TEST_TMPDIR/project/bin"
  export PROJECT_ROOT="$BATS_TEST_TMPDIR/project"

  run bash "$SCRIPT"

  jq -e '.reason == "project_local_wrangler"' <<<"$(last_line)" >/dev/null
  [ ! -e "$WRANGLER_LOG" ]
}

@test "does not pass the token to a wrangler of another version" {
  install_wrangler_stub "$BATS_TEST_TMPDIR/tools"
  export WRANGLER_VERSION=4.109.0

  run bash "$SCRIPT"

  jq -e '.reason == "wrangler_version_mismatch"' <<<"$(last_line)" >/dev/null
  [ "$(cat "$WRANGLER_LOG")" = "--version" ]
}

@test "asks for a choice when wrangler lists several accounts" {
  install_wrangler_stub "$BATS_TEST_TMPDIR/tools"
  export STUB_ACCOUNTS='[{"id":"a"},{"id":"b"}]'
  export PROJECT_ROOT="$BATS_TEST_TMPDIR/other-project"
  mkdir "$PROJECT_ROOT"
  unset CLOUDFLARE_ACCOUNT_ID

  run bash "$SCRIPT"

  jq -e '.status == "multiple_accounts" and (.accounts | map(.id)) == ["a", "b"]' <<<"$(last_line)" >/dev/null
  [ ! -e "$CURL_ARGV_LOG" ]
}

@test "rejects a declared account that wrangler does not list" {
  install_wrangler_stub "$BATS_TEST_TMPDIR/tools"
  export STUB_ACCOUNTS='[{"id":"other"}]'

  run bash "$SCRIPT"

  jq -e '.status == "account_mismatch" and .declared == "acct_123"' <<<"$(last_line)" >/dev/null
  [ ! -e "$CURL_ARGV_LOG" ]
}

@test "deletes a widget that the probe created by accident" {
  export STUB_CURL_HTTP=200 STUB_CURL_BODY='{"success":true,"result":{"sitekey":"site/key"}}'

  run bash "$SCRIPT"

  jq -e '.status == "ok"' <<<"$(last_line)" >/dev/null
  rg -q -- '-X DELETE .*/accounts/acct_123/challenges/widgets/site%2Fkey$' "$CURL_ARGV_LOG"
}

@test "never runs wrangler when realpath cannot verify its path" {
  install_wrangler_stub "$BATS_TEST_TMPDIR/tools"
  printf '#!/usr/bin/env bash\nexit 127\n' >"$BATS_TEST_TMPDIR/stub-bin/realpath"
  chmod +x "$BATS_TEST_TMPDIR/stub-bin/realpath"

  run bash "$SCRIPT"

  jq -e '.reason == "path_resolution_failed"' <<<"$(last_line)" >/dev/null
  [ ! -e "$WRANGLER_LOG" ]
}

@test "falls back to the declared account when whoami prints extra text" {
  install_wrangler_stub "$BATS_TEST_TMPDIR/tools"
  export STUB_ACCOUNTS='[{"id":"a"}]' STUB_TRAILER=' warning'
  export STUB_CURL_HTTP=400 STUB_CURL_BODY='{"success":false}'

  run bash "$SCRIPT"

  jq -e '.status == "ok" and .accounts == [{"id":"acct_123"}]' <<<"$(last_line)" >/dev/null
}

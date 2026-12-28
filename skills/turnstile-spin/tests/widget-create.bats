#!/usr/bin/env bats

load helpers

SCRIPT="$BATS_TEST_DIRNAME/../scripts/widget-create.sh"
TOKEN="fake_token_123"

setup() {
  install_curl_stub
  export CLOUDFLARE_API_TOKEN="$TOKEN"
}

create_widget() {
  run bash "$SCRIPT" --account-id acct_123 --name Test --domains example.com
}

@test "prints the sitekey and secret when the API creates the widget" {
  export STUB_CURL_HTTP=200 STUB_CURL_BODY='{"success":true,"result":{"sitekey":"0x4AAAsite","secret":"0x4AAAsecret"}}'

  create_widget

  [ "$status" -eq 0 ]
  jq -e '.status == "ok" and .sitekey == "0x4AAAsite" and .secret == "0x4AAAsecret"' <<<"$(last_line)" >/dev/null
  assert_not_in_curl_argv "$TOKEN"
  rg -Fq '/accounts/acct_123/challenges/widgets' "$CURL_ARGV_LOG"
  rg -Fq '{"name":"Test","domains":["example.com"],"mode":"managed"}' "$CURL_ARGV_LOG"
}

@test "reports the API error code when the API returns 403" {
  export STUB_CURL_HTTP=403 STUB_CURL_BODY='{"success":false,"errors":[{"code":10000,"message":"Authentication error"}]}'

  create_widget

  [ "$status" -eq 1 ]
  jq -e '. == {"status":"error","code":10000,"message":"Cloudflare API request failed"}' <<<"$(last_line)" >/dev/null
  assert_not_in_curl_argv "$TOKEN"
}

@test "reports a request failure when curl cannot reach the API" {
  export STUB_CURL_EXIT=6

  create_widget

  [ "$status" -eq 1 ]
  jq -e '. == {"status":"error","code":0,"message":"Cloudflare API request failed"}' <<<"$(last_line)" >/dev/null
  assert_not_in_curl_argv "$TOKEN"
}

@test "reports an invalid response when the body is not JSON" {
  export STUB_CURL_HTTP=200 STUB_CURL_BODY='<html>not json</html>'

  create_widget

  [ "$status" -eq 1 ]
  jq -e '. == {"status":"error","code":0,"message":"Cloudflare API returned an invalid response"}' <<<"$(last_line)" >/dev/null
}

@test "rejects a secret that contains whitespace" {
  export STUB_CURL_HTTP=200 STUB_CURL_BODY='{"success":true,"result":{"sitekey":"0x4AAAsite","secret":"0x4 AAAsecret"}}'

  create_widget

  [ "$status" -eq 1 ]
  jq -e '. == {"status":"error","code":0,"message":"Cloudflare API returned invalid widget credentials"}' <<<"$(last_line)" >/dev/null
}

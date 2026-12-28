# Shared helpers for Turnstile Spin script tests. Loaded with `load helpers`.

# Installs a curl stub first on PATH. It records its argv, drains stdin (the
# --config header), then prints STUB_CURL_BODY and STUB_CURL_HTTP the way
# `--write-out $'\n%{http_code}'` does, or exits with STUB_CURL_EXIT.
install_curl_stub() {
  local stub_bin="$BATS_TEST_TMPDIR/stub-bin"
  mkdir -p "$stub_bin"
  cat >"$stub_bin/curl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$CURL_ARGV_LOG"
cat >/dev/null
if [[ -n "${STUB_CURL_EXIT:-}" ]]; then
  exit "$STUB_CURL_EXIT"
fi
printf '%s\n%s' "$STUB_CURL_BODY" "$STUB_CURL_HTTP"
EOF
  chmod +x "$stub_bin/curl"
  CURL_ARGV_LOG="$BATS_TEST_TMPDIR/curl-argv.log"
  export PATH="$stub_bin:$PATH" CURL_ARGV_LOG
}

# Prints the last line of $output, which holds the JSON result after any stderr.
last_line() {
  printf '%s\n' "$output" | tail -n 1
}

# Fails when the secret appears in the recorded curl argv.
assert_not_in_curl_argv() {
  [ -s "$CURL_ARGV_LOG" ]
  # Only exit 1 means "no match"; other codes are search errors.
  local rc=0
  rg -Fq -- "$1" "$CURL_ARGV_LOG" || rc=$?
  [ "$rc" -eq 1 ]
}

#!/usr/bin/env bats

SCRIPT="$BATS_TEST_DIRNAME/../build_env/sync_pi_claude_auth.sh"
FAR_FUTURE_MS=4102444800000

setup() {
	TEST_ROOT="$BATS_TEST_TMPDIR/sync-pi"
	STUB_BIN="$TEST_ROOT/bin"
	AGENT_DIR="$TEST_ROOT/agent"
	AUTH="$AGENT_DIR/auth.json"
	export STUB_KEYCHAIN_JSON="$TEST_ROOT/keychain.json"
	mkdir -p "$STUB_BIN" "$AGENT_DIR" "$TEST_ROOT/home"
	cat >"$STUB_BIN/security" <<'EOF'
#!/usr/bin/env bash
cat "$STUB_KEYCHAIN_JSON"
EOF
	chmod +x "$STUB_BIN/security"
	export PATH="$STUB_BIN:$PATH"
	export HOME="$TEST_ROOT/home" PI_CODING_AGENT_DIR="$AGENT_DIR"
}

# Writes a fake Claude Code keychain item whose refresh token expires at $1 (ms).
write_keychain() {
	cat >"$STUB_KEYCHAIN_JSON" <<EOF
{"claudeAiOauth":{"accessToken":"fake-access","refreshToken":"fake-refresh","expiresAt":$FAR_FUTURE_MS,"refreshTokenExpiresAt":$1,"scopes":["user:inference"],"subscriptionType":"max"}}
EOF
}

file_mode() {
	stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"
}

@test "merges the Anthropic entry, keeps other providers, and writes mode 0600" {
	printf '%s\n' '{"openai":{"type":"api_key","key":"fake-openai-key"}}' >"$AUTH"
	chmod 644 "$AUTH"
	write_keychain "$FAR_FUTURE_MS"

	run bash "$SCRIPT"

	[ "$status" -eq 0 ]
	jq -e --argjson expires "$FAR_FUTURE_MS" '
		.openai.key == "fake-openai-key"
		and .anthropic.type == "oauth"
		and .anthropic.access == "fake-access"
		and .anthropic.refresh == "fake-refresh"
		and .anthropic.expires == $expires
		and .anthropic.scopes == ["user:inference"]
		and .anthropic.subscriptionType == "max"
	' "$AUTH" >/dev/null
	[ "$(file_mode "$AUTH")" = 600 ]
}

@test "expired refresh token leaves auth.json unchanged" {
	printf '%s\n' '{"openai":{"type":"api_key","key":"fake-openai-key"}}' >"$AUTH"
	cp "$AUTH" "$TEST_ROOT/before.json"
	write_keychain 1000

	run bash "$SCRIPT"

	[ "$status" -eq 1 ]
	cmp -s "$AUTH" "$TEST_ROOT/before.json"
}

@test "invalid existing auth.json fails and stays unchanged" {
	printf '%s\n' '{not json' >"$AUTH"
	cp "$AUTH" "$TEST_ROOT/before.json"
	write_keychain "$FAR_FUTURE_MS"

	run bash "$SCRIPT"

	[ "$status" -ne 0 ]
	cmp -s "$AUTH" "$TEST_ROOT/before.json"
}

@test "writes through a symlinked auth.json without replacing the link" {
	printf '%s\n' '{}' >"$TEST_ROOT/real-auth.json"
	ln -s "$TEST_ROOT/real-auth.json" "$AUTH"
	write_keychain "$FAR_FUTURE_MS"

	run bash "$SCRIPT"

	[ "$status" -eq 0 ]
	[ -L "$AUTH" ]
	jq -e '.anthropic.access == "fake-access"' "$TEST_ROOT/real-auth.json" >/dev/null
}

@test "reports the remaining lifetime of the access token in hours" {
	local now_ms=$(($(date +%s) * 1000))
	FAR_FUTURE_MS=$((now_ms + 10 * 3600 * 1000))
	write_keychain "$((FAR_FUTURE_MS + 86400000))"

	run bash "$SCRIPT"

	[ "$status" -eq 0 ]
	[[ "$output" == *"expires in 10.0h (subscription=max)"* ]]
}

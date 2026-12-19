#!/usr/bin/env bats

setup() {
	TEST_ROOT="$BATS_TEST_TMPDIR/firecrawl-cli"
	BIN="$TEST_ROOT/bin"
	mkdir -p "$BIN"
	HOME="$TEST_ROOT/home"
	mkdir -p "$HOME"
	PATH="$BIN:/usr/bin:/bin"
	export HOME PATH
	unset FIRECRAWL_ENV_ID FIRECRAWL_OP_ACCOUNT DEVIN_OP_ACCOUNT OP_ACCOUNT
	DEVIN_API_KEY="synthetic-devin-parent"
	OPEN_ROUTER_API_KEY="synthetic-router-parent"
	OPEN_ROUTER_MANAGEMENT_KEY="synthetic-management-parent"
	FIRECRAWL_API_KEY="parent-secret-synthetic"
	export DEVIN_API_KEY OPEN_ROUTER_API_KEY OPEN_ROUTER_MANAGEMENT_KEY FIRECRAWL_API_KEY
	SCRIPT="$BATS_TEST_DIRNAME/../scripts/run.sh"
	OP_ARGS="$TEST_ROOT/op-args"
	FIRECRAWL_ARGS="$TEST_ROOT/firecrawl-args"
	export OP_ARGS FIRECRAWL_ARGS

	cat >"$BIN/firecrawl" <<'EOF'
#!/bin/bash
if [[ -n ${FIRECRAWL_ENV_ID:-} ]]; then
	[[ $FIRECRAWL_API_KEY == synthetic-op-key ]] || exit 93
fi
printf '%s\n' "$@" >"$FIRECRAWL_ARGS"
printf 'firecrawl stdout\n'
printf 'firecrawl stderr\n' >&2
exit "${FIRECRAWL_STATUS:-0}"
EOF
	cat >"$BIN/op" <<'EOF'
#!/bin/bash
printf '%s\n' "$@" >"$OP_ARGS"
[[ -z "${FIRECRAWL_API_KEY+x}${DEVIN_API_KEY+x}${OPEN_ROUTER_API_KEY+x}${OPEN_ROUTER_MANAGEMENT_KEY+x}" ]] || exit 91
[[ "${OP_STATUS:-0}" == 0 ]] || exit "$OP_STATUS"
while [[ "$#" -gt 0 && "$1" != -- ]]; do shift; done
[[ "$#" -gt 0 ]] || exit 92
shift
export FIRECRAWL_API_KEY=synthetic-op-key
exec "$@"
EOF
	chmod +x "$BIN/firecrawl" "$BIN/op"
}

@test "missing environment id preserves direct firecrawl invocation even with a tool account" {
	unset FIRECRAWL_ENV_ID
	FIRECRAWL_OP_ACCOUNT='synthetic-firecrawl-account'
	export FIRECRAWL_OP_ACCOUNT

	run "$SCRIPT" 'arg with spaces' --value 'synthetic-value'

	[ "$status" -eq 0 ]
	[ "$output" = $'firecrawl stdout\nfirecrawl stderr' ]
	[ "$(cat "$FIRECRAWL_ARGS")" = $'arg with spaces\n--value\nsynthetic-value' ]
	[ ! -e "$OP_ARGS" ]
}

@test "empty environment id preserves direct firecrawl invocation and exit status" {
	FIRECRAWL_ENV_ID=''
	FIRECRAWL_STATUS=23
	export FIRECRAWL_ENV_ID FIRECRAWL_STATUS

	run "$SCRIPT" 'arg with spaces'

	[ "$status" -eq 23 ]
	[ "$(cat "$FIRECRAWL_ARGS")" = 'arg with spaces' ]
	[ ! -e "$OP_ARGS" ]
}

@test "configured environment runs op with one id, ignores empty and other-tool accounts, and drops legacy keys" {
	FIRECRAWL_ENV_ID='firecrawl_env-1'
	FIRECRAWL_OP_ACCOUNT=''
	DEVIN_OP_ACCOUNT='synthetic-devin-account'
	export FIRECRAWL_ENV_ID FIRECRAWL_OP_ACCOUNT DEVIN_OP_ACCOUNT

	run "$SCRIPT" 'arg with spaces' --value 'synthetic-value'

	[ "$status" -eq 0 ]
	[ "$(cat "$OP_ARGS")" = $'run\n--environment\nfirecrawl_env-1\n--\nfirecrawl\narg with spaces\n--value\nsynthetic-value' ]
	[ "$(cat "$FIRECRAWL_ARGS")" = $'arg with spaces\n--value\nsynthetic-value' ]
	[[ "$output" != *'parent-secret-synthetic'* ]]
	[[ "$output" != *'synthetic-op-key'* ]]
}

@test "invalid environment id is rejected without exposing its value or invoking commands" {
	FIRECRAWL_ENV_ID='firecrawl_env,synthetic-secret'
	export FIRECRAWL_ENV_ID

	run "$SCRIPT" 'arg with spaces'

	[ "$status" -ne 0 ]
	[[ "$output" != *'firecrawl_env,synthetic-secret'* ]]
	[ ! -e "$OP_ARGS" ]
	[ ! -e "$FIRECRAWL_ARGS" ]
}

@test "tool-specific account is passed once before the command separator and overrides parent OP_ACCOUNT" {
	FIRECRAWL_ENV_ID='firecrawl_env-1'
	FIRECRAWL_OP_ACCOUNT='synthetic-firecrawl-account'
	OP_ACCOUNT='synthetic-parent-account'
	export FIRECRAWL_ENV_ID FIRECRAWL_OP_ACCOUNT OP_ACCOUNT

	run "$SCRIPT" 'arg with spaces'

	[ "$status" -eq 0 ]
	[ "$(cat "$OP_ARGS")" = $'run\n--environment\nfirecrawl_env-1\n--account=synthetic-firecrawl-account\n--\nfirecrawl\narg with spaces' ]
	[ "$(cat "$FIRECRAWL_ARGS")" = 'arg with spaces' ]
}

@test "op failure is returned without falling back to firecrawl" {
	FIRECRAWL_ENV_ID='firecrawl_env-1'
	OP_STATUS=37
	export FIRECRAWL_ENV_ID OP_STATUS

	run "$SCRIPT" 'arg with spaces'

	[ "$status" -eq 37 ]
	[ ! -e "$FIRECRAWL_ARGS" ]
}

@test "search subcommand is rejected before op or firecrawl runs" {
	FIRECRAWL_ENV_ID='firecrawl_env-1'
	export FIRECRAWL_ENV_ID

	run "$SCRIPT" search 'query'

	[ "$status" -eq 2 ]
	[[ "$output" == *'Firecrawl search is disabled'* ]]
	[ ! -e "$FIRECRAWL_ARGS" ]
	[ ! -e "$OP_ARGS" ]
}

@test "search-feedback subcommand is rejected without invoking firecrawl" {
	run "$SCRIPT" search-feedback 'synthetic-id'

	[ "$status" -eq 2 ]
	[[ "$output" == *'Firecrawl search is disabled'* ]]
	[ ! -e "$FIRECRAWL_ARGS" ]
}

@test "search after a global option value is still rejected" {
	run "$SCRIPT" --api-key synthetic-key search 'q'

	[ "$status" -eq 2 ]
	[ ! -e "$FIRECRAWL_ARGS" ]
}

@test "map with --search on a known site is not rejected" {
	run "$SCRIPT" map 'https://example.com' --search 'search'

	[ "$status" -eq 0 ]
	[ "$(cat "$FIRECRAWL_ARGS")" = $'map\nhttps://example.com\n--search\nsearch' ]
}

#!/usr/bin/env bats
# shellcheck disable=SC2030,SC2031

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd -P)"
RUNNER="$REPO_ROOT/skills/terminal-browser/scripts/run_browser.sh"

setup() {
	TEST_ROOT="$BATS_TEST_TMPDIR/run-browser"
	mkdir -p "$TEST_ROOT/bin" "$TEST_ROOT/agent" "$TEST_ROOT/work" "$TEST_ROOT/home" "$TEST_ROOT/runs"
	PATH="$TEST_ROOT/bin:$PATH"
	export PATH HOME="$TEST_ROOT/home"
	unset PI_PROVIDER PI_MODEL
	export BROWSER_RUNS_DIR="$TEST_ROOT/runs"
	export MODEL_RESOLVER="$REPO_ROOT/pi/agent/resolve-model.sh"
	export MODEL_ROLES_FILE="$REPO_ROOT/pi/agent/model-roles.json"
	export PI_BROWSER_BIN="$TEST_ROOT/bin/pi"
	export PI_CODING_AGENT_DIR="$TEST_ROOT/agent"
	export FAKE_PI_ARGS="$TEST_ROOT/args.json" FAKE_PI_ENV="$TEST_ROOT/env.json"
	export FAKE_BROWSER_LS="$TEST_ROOT/ls.json"
	RUN_KEY=123-456
	RUN_ORIGIN=http://localhost:3000
	RUN_ROLE=browser.default
	OUT_DIR="$TEST_ROOT/shots/new"
	PROMPT="$TEST_ROOT/work/task.md"
	printf '%s\n' 'Check the login page.' >"$PROMPT"
	printf '%s\n' '{"type":"api_key"}' >"$TEST_ROOT/agent/auth.json"
	printf '%s\n' '{"providers":{}}' >"$TEST_ROOT/agent/models-store.json"
	mkdir -p "$TEST_ROOT/agent/extensions" "$TEST_ROOT/agent/git/github.com/earendil-works/pi-claude-code"
	: >"$TEST_ROOT/agent/extensions/openai-latest.ts"
	: >"$TEST_ROOT/agent/extensions/claude-latest.ts"
	write_ls "$RUN_KEY" http://localhost:3000/dashboard
	write_fake_terminal_browser
	write_fake_pi
	cd "$TEST_ROOT/work" || exit 1
}

write_ls() {
	local key=$1 url=$2
	jq -n --arg key "$key" --arg url "$url" \
		'{browsers: [{key: $key, tabs: [{active: true, url: $url}, {active: false, url: "https://other.example/"}]}]}' >"$FAKE_BROWSER_LS"
}

write_fake_terminal_browser() {
	cat >"$TEST_ROOT/bin/terminal-browser" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
[[ "${1:-}" == ls ]] || exit 1
cat "${FAKE_BROWSER_LS:?}"
EOF
	chmod +x "$TEST_ROOT/bin/terminal-browser"
}

write_fake_pi() {
	cat >"$PI_BROWSER_BIN" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
printf '%s\n' "$@" | jq -R . | jq -s . >"${FAKE_PI_ARGS:?}"
config="${PI_CODING_AGENT_DIR:?}"
auth_link=false
[[ -L "$config/auth.json" ]] && auth_link=true
jq -n \
	--arg config "$config" \
	--arg offline "${PI_OFFLINE:-}" \
	--arg skip "${PI_SKIP_VERSION_CHECK:-}" \
	--arg telemetry "${PI_TELEMETRY:-}" \
	--arg usage_credits "${PI_CLAUDE_CODE_ALLOW_USAGE_CREDITS:-}" \
	--arg browser_key "${BROWSER_DELEGATE_KEY:-}" \
	--arg browser_origin "${BROWSER_DELEGATE_ORIGIN:-}" \
	--arg browser_out "${BROWSER_DELEGATE_OUT:-}" \
	--arg browser_max "${BROWSER_DELEGATE_MAX_ACTIONS:-}" \
	--argjson auth_link "$auth_link" \
	'{config: $config, pi_offline: $offline, pi_skip_version_check: $skip, pi_telemetry: $telemetry,
		usage_credits: $usage_credits, browser_key: $browser_key, browser_origin: $browser_origin,
		browser_out: $browser_out, browser_max: $browser_max, auth_link: $auth_link}' >"${FAKE_PI_ENV:?}"
printf '%s\n' \
	'{"type":"message_start","message":{"role":"assistant"}}' \
	'{"type":"message_end","message":{"role":"assistant","stopReason":"stop","content":[{"type":"text","text":"done"}],"usage":{"input":3,"output":2,"cacheRead":0,"cacheWrite":0,"cost":{"total":0.001}}}}' \
	'{"type":"agent_settled","aborted":false}'
exit "${FAKE_PI_EXIT:-0}"
EOF
	chmod +x "$PI_BROWSER_BIN"
}

run_runner() {
	run "$RUNNER" --key "$RUN_KEY" --origin "$RUN_ORIGIN" --prompt "$PROMPT" --out "$OUT_DIR" --role "$RUN_ROLE" "$@"
}

@test "refuses a non-loopback origin before launching Pi" {
	RUN_ORIGIN=https://example.com
	write_ls "$RUN_KEY" https://example.com/
	run_runner
	[ "$status" -ne 0 ]
	[[ "$output" == *loopback* ]]
	[ ! -e "$FAKE_PI_ARGS" ]
}

@test "refuses an unknown browser key before launching Pi" {
	RUN_KEY=999-1
	run_runner
	[ "$status" -ne 0 ]
	[ ! -e "$FAKE_PI_ARGS" ]
}

@test "refuses an active tab that only shares the origin as a prefix" {
	write_ls "$RUN_KEY" http://localhost:30001/
	run_runner
	[ "$status" -ne 0 ]
	[ ! -e "$FAKE_PI_ARGS" ]
}

@test "checks the active tab, not an inactive tab on the origin" {
	jq -n --arg key "$RUN_KEY" --arg origin "$RUN_ORIGIN" \
		'{browsers: [{key: $key, tabs: [{active: false, url: $origin}, {active: true, url: "https://other.example/"}]}]}' >"$FAKE_BROWSER_LS"
	run_runner
	[ "$status" -ne 0 ]
	[ ! -e "$FAKE_PI_ARGS" ]
}

@test "accepts an origin written with its default port" {
	RUN_ORIGIN=http://localhost:80
	write_ls "$RUN_KEY" http://localhost/
	run_runner
	[ "$status" -eq 0 ]
	[ "$(jq -r .browser_origin "$FAKE_PI_ENV")" = http://localhost ]
}

@test "keeps the permissions of an existing directory reached through the output path" {
	chmod 755 "$TEST_ROOT/work"
	OUT_DIR="$TEST_ROOT/work/new/.."
	run_runner
	[ "$status" -eq 0 ]
	[[ "$(ls -ld "$TEST_ROOT/work")" == drwxr-xr-x* ]]
}

@test "refuses a role outside browser.* and a non-positive action limit" {
	RUN_ROLE=impl.default
	run_runner
	[ "$status" -ne 0 ]
	RUN_ROLE=browser.default
	run_runner --max-actions 0
	[ "$status" -ne 0 ]
	[ ! -e "$FAKE_PI_ARGS" ]
}

@test "refuses an empty prompt or a missing output directory option" {
	: >"$PROMPT"
	run_runner
	[ "$status" -ne 0 ]
	printf '%s\n' 'Check the login page.' >"$PROMPT"
	run "$RUNNER" --key "$RUN_KEY" --origin "$RUN_ORIGIN" --prompt "$PROMPT" --role "$RUN_ROLE"
	[ "$status" -ne 0 ]
	[ ! -e "$FAKE_PI_ARGS" ]
}

@test "launches Pi with the browser extension and no built-in tools" {
	run_runner
	[ "$status" -eq 0 ]
	jq -e --arg ext "$REPO_ROOT/pi/agent/browser/browser-tool.ts" '
		(index("--no-builtin-tools") != null) and (index("--no-extensions") != null)
		and (index("--tools") == null) and ([range(length - 1) as $i | select(.[$i] == "-e" and .[$i + 1] == $ext)] | length == 1)
		and ([range(length - 1) as $i | select(.[$i] == "--model" and .[$i + 1] == "openai/gpt-terra-latest:medium")] | length == 1)
	' "$FAKE_PI_ARGS" >/dev/null
	jq -e --arg out "$OUT_DIR" '.browser_key == "123-456" and .browser_origin == "http://localhost:3000"
		and .browser_out == $out and .browser_max == "60" and .pi_offline == "1"
		and .pi_skip_version_check == "1" and .pi_telemetry == "0" and .auth_link == true' "$FAKE_PI_ENV" >/dev/null
	[ -d "$OUT_DIR" ]
}

@test "keeps the real auth.json and removes the isolated config after the run" {
	run_runner
	[ "$status" -eq 0 ]
	[ -f "$TEST_ROOT/agent/auth.json" ] && [ ! -L "$TEST_ROOT/agent/auth.json" ]
	[ "$(cat "$TEST_ROOT/agent/auth.json")" = '{"type":"api_key"}' ]
	config=$(jq -r .config "$FAKE_PI_ENV")
	[ ! -e "$config" ]
}

@test "propagates a Pi failure and still removes the isolated config" {
	export FAKE_PI_EXIT=1
	run_runner
	[ "$status" -ne 0 ]
	[ -f "$TEST_ROOT/agent/auth.json" ]
	[ ! -e "$(jq -r .config "$FAKE_PI_ENV")" ]
}

@test "passes Claude Code settings to browser.claude" {
	RUN_ROLE=browser.claude
	run_runner
	[ "$status" -eq 0 ]
	agent_dir=$(cd "$TEST_ROOT/agent" && pwd -P)
	jq -e --arg ext "$agent_dir/git/github.com/earendil-works/pi-claude-code" \
		'index($ext) != null' "$FAKE_PI_ARGS" >/dev/null
	[ "$(jq -r .usage_credits "$FAKE_PI_ENV")" = 0 ]
}

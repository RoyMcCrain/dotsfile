#!/usr/bin/env bats
# shellcheck disable=SC2030,SC2031

resolve_test_path() {
	local path="$1"
	local dir base
	dir=$(cd "$(dirname "$path")" && pwd -P)
	base=$(basename "$path")
	printf '%s/%s\n' "$dir" "$base"
}

setup() {
	TEST_ROOT="$BATS_TEST_TMPDIR/run-pi-review"
	mkdir -p "$TEST_ROOT"
	PROMPT="$TEST_ROOT/prompt.md"
	PATCH="$TEST_ROOT/changes.patch"
	PLAN="$TEST_ROOT/plan.md"
	ARGS_LOG="$TEST_ROOT/args.json"
	ENV_LOG="$TEST_ROOT/env.json"
	CHILD_PID="$TEST_ROOT/child.pid"
	ATTEMPT_LOG="$TEST_ROOT/attempts.log"
	EVENTS_LOG="$TEST_ROOT/review.events.jsonl"

	printf '%s\n' 'Review this patch' >"$PROMPT"
	printf '%s\n' 'diff --git a/a b/a' >"$PATCH"
	printf '%s\n' 'Expected behavior' >"$PLAN"

	PROMPT=$(resolve_test_path "$PROMPT")
	PATCH=$(resolve_test_path "$PATCH")
	PLAN=$(resolve_test_path "$PLAN")

	RUNNER="$BATS_TEST_DIRNAME/../scripts/run_pi_review.sh"
	FAKE_PI="$TEST_ROOT/fake_pi.sh"
	cat >"$FAKE_PI" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail

attempt=1
if [[ -n "${FAKE_PI_ATTEMPT_LOG:-}" ]]; then
	if [[ -f "$FAKE_PI_ATTEMPT_LOG" ]]; then
		attempt=$(($(wc -l <"$FAKE_PI_ATTEMPT_LOG") + 1))
	fi
	printf '%s\n' "$attempt" >>"$FAKE_PI_ATTEMPT_LOG"
fi

	printf '%s\n' "$@" | jq -R . | jq -s . >"$FAKE_PI_ARGS"

json_mode=0
for ((i = 1; i <= $#; i++)); do
	next=$((i + 1))
	if [[ "${!i}" == "--mode" && $next -le $# && "${!next}" == "json" ]]; then
		json_mode=1
	fi
done

config="$PI_CODING_AGENT_DIR"
retry_enabled=$(jq '.retry.enabled' "$config/settings.json")
models_store=$(cat "$config/models-store.json" 2>/dev/null || true)
printf '%s\n' '{}' >"$config/models-store.json"
jq -n \
	--arg config "$config" \
	--arg models_store "$models_store" \
	--arg skip_update "${PI_SKIP_VERSION_CHECK:-}" \
	--argjson retry_enabled "$retry_enabled" \
	--argjson attempt "$attempt" \
	'{config:$config, models_store:$models_store, cwd:env.PWD, skip_update:$skip_update, retry_enabled:$retry_enabled, attempt:$attempt, ld_dyld_present:(env | has("LD_DYLD_PATH")), ld_library_path_present:(env | has("LD_LIBRARY_PATH")), dyld_disable_dock_present:(env | has("DYLD_DISABLE_DOCK")), unrelated_canary_present:(env | has("PARALLEL_REVIEW_UNRELATED_CANARY")), dotenv_canary_present:(env | has("DOTSFILE_DOTENV_CANARY"))}' \
	>"$FAKE_PI_ENV"

should_sleep=0
if [[ -n "${FAKE_PI_SLEEP:-}" ]]; then
	if [[ -z "${FAKE_PI_SLEEP_ATTEMPTS:-}" ]]; then
		should_sleep=1
	elif [[ ",${FAKE_PI_SLEEP_ATTEMPTS}," == *",${attempt},"* ]]; then
		should_sleep=1
	fi
fi
if ((should_sleep)); then
	sleep 60 &
	child=$!
	printf '%s\n' "$child" >"$FAKE_PI_CHILD_PID"
	if [[ -n "${FAKE_PI_SIGNAL_PARENT:-}" ]]; then
		kill "-$FAKE_PI_SIGNAL_PARENT" "$PPID"
	fi
	sleep 60
fi

exit_code="${FAKE_PI_EXIT:-0}"
if [[ -n "${FAKE_PI_EXIT_SEQUENCE:-}" ]]; then
	IFS=',' read -ra exits <<<"$FAKE_PI_EXIT_SEQUENCE"
	idx=$((attempt - 1))
	if ((idx < ${#exits[@]})); then
		exit_code="${exits[$idx]}"
	fi
fi

flush_json_stdout() {
	if command -v perl >/dev/null 2>&1; then
		perl -e 'select((select(STDOUT), $| = 1)[0])' 2>/dev/null || true
	fi
}

json_emit() {
	if command -v perl >/dev/null 2>&1; then
		perl -e '$|=1; print $ARGV[0], "\n"' "$1"
	else
		printf '%s\n' "$1"
		flush_json_stdout
	fi
}

if ((json_mode == 1)); then
	stop_reason="${FAKE_PI_JSON_STOP_REASON:-stop}"
	final_text="${FAKE_PI_JSON_TEXT:-review complete}"
	json_emit '{"type":"message_start","message":{"role":"assistant"}}'
	json_emit '{"type":"message_update","assistantMessageEvent":{"type":"thinking_delta","delta":"SECRET-thought"}}'
	if [[ -n "${FAKE_PI_JSON_DELAY:-}" ]]; then
		sleep "$FAKE_PI_JSON_DELAY"
	fi
	json_emit '{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"partial "}}'
	json_emit "{\"type\":\"message_end\",\"message\":{\"role\":\"assistant\",\"stopReason\":\"${stop_reason}\",\"usage\":{\"input\":1,\"output\":2,\"extraLeak\":\"drop\"},\"content\":[{\"type\":\"text\",\"text\":\"${final_text}\"}]}}"
	if [[ -n "${FAKE_PI_JSON_TAIL_SLEEP:-}" ]]; then
		sleep "$FAKE_PI_JSON_TAIL_SLEEP" &
		child=$!
		printf '%s\n' "$child" >"$FAKE_PI_CHILD_PID"
		sleep "$FAKE_PI_JSON_TAIL_SLEEP"
	fi
	exit "$exit_code"
fi

printf '%s\n' 'review complete'
exit "$exit_code"
EOF
	chmod +x "$FAKE_PI" "$RUNNER"
}

runner_command() {
	local timeout=5
	local retry_timeout=''
	local model="provider/model:medium"
	local attempts=1
	local events_log=''
	local -a inputs=()

	if (($# >= 2)); then
		timeout=$1
		model=$2
		shift 2
	fi
	while (($# > 0)); do
		case "$1" in
		--attempts)
			shift
			attempts=$1
			;;
		--retry-timeout)
			shift
			retry_timeout=$1
			;;
		--events-log)
			shift
			events_log=$1
			;;
		*)
			inputs+=("$1")
			;;
		esac
		shift
	done
	if ((${#inputs[@]} == 0)); then
		inputs=("$PATCH")
	fi

	local -a cmd=("$RUNNER" --model "$model" --prompt "$PROMPT")
	local input
	for input in "${inputs[@]}"; do
		cmd+=(--input "$input")
	done
	cmd+=(--timeout "$timeout" --attempts "$attempts" --cwd "$TEST_ROOT")
	if [[ -n "$retry_timeout" ]]; then
		cmd+=(--retry-timeout "$retry_timeout")
	fi
	if [[ -n "$events_log" ]]; then
		cmd+=(--events-log "$events_log")
	fi
	printf '%s\0' "${cmd[@]}"
}

apply_runner_env() {
	export PI_REVIEW_BIN="$FAKE_PI"
	export FAKE_PI_ARGS="$ARGS_LOG"
	export FAKE_PI_ENV="$ENV_LOG"
	export FAKE_PI_CHILD_PID="$CHILD_PID"
	export FAKE_PI_ATTEMPT_LOG="$ATTEMPT_LOG"
	unset FAKE_PI_SLEEP FAKE_PI_SLEEP_ATTEMPTS FAKE_PI_EXIT FAKE_PI_EXIT_SEQUENCE FAKE_PI_SIGNAL_PARENT FAKE_PI_JSON_STOP_REASON FAKE_PI_JSON_TEXT FAKE_PI_JSON_DELAY FAKE_PI_JSON_TAIL_SLEEP MODEL_RESOLVER
	rm -f "$ATTEMPT_LOG" "$EVENTS_LOG"
}

file_mode_octal() {
	local path="$1"
	local perms
	if perms=$(stat -f '%OLp' "$path" 2>/dev/null); then
		printf '%s\n' "$perms"
		return 0
	fi
	stat -c '%a' "$path"
}

run_runner() {
	local timeout=5
	local model="provider/model:medium"
	local -a inputs=()

	if (($# >= 2)); then
		timeout=$1
		model=$2
		shift 2
	fi
	inputs=("$@")
	if ((${#inputs[@]} == 0)); then
		inputs=("$PATCH")
	fi

	apply_runner_env

	local -a cmd=()
	while IFS= read -r -d '' token; do
		cmd+=("$token")
	done < <(runner_command "$timeout" "$model" "${inputs[@]}")

	run "${cmd[@]}"
}

assert_process_gone() {
	local pid="$1"
	sleep 0.1
	if kill -0 "$pid" 2>/dev/null; then
		fail "process $pid still running"
	fi
}

assert_tools_absent() {
	if jq -e 'index("--tools")' "$ARGS_LOG" >/dev/null 2>&1; then
		fail "--tools should not be present"
	fi
}

assert_bash_major_at_least() {
	local label="$1"
	local major="$2"
	[[ "$major" =~ ^[0-9]+$ ]] || fail "$label returned an invalid Bash major version: $major"
	((major >= 5)) || fail "$label requires Bash 5 or newer, got major version: $major"
}

assert_runner_bash_runtime() {
	assert_bash_major_at_least "bats shell" "${BASH_VERSINFO[0]}"

	local env_bash_major
	# shellcheck disable=SC2016 # Expanded by the child Bash.
	env_bash_major=$(env bash -c 'printf "%s" "${BASH_VERSINFO[0]}"')
	assert_bash_major_at_least "env bash" "$env_bash_major"
}

write_large_safe_utf8_patch() {
	local path="$1"
	local i

	{
		printf '%s\n' 'diff --git a/src/components/Form.tsx b/src/components/Form.tsx'
		printf '%s\n' '--- a/src/components/Form.tsx'
		printf '%s\n' '+++ b/src/components/Form.tsx'
		for ((i = 1; i <= 500; i++)); do
			printf '%s\n' "+// 行${i}: Textarea — locationId=\$locationId /* 日本語コメント */"
		done
	} >"$path"
}

assert_runner_signal() {
	local signal=$1
	local expected_status=$2

	apply_runner_env
	export FAKE_PI_SLEEP=1
	export FAKE_PI_SIGNAL_PARENT="$signal"

	local -a cmd=()
	while IFS= read -r -d '' token; do
		cmd+=("$token")
	done < <(runner_command 10 provider/model:medium)

	run "${cmd[@]}"
	[ "$status" -eq "$expected_status" ]
	[ -f "$CHILD_PID" ]
	assert_process_gone "$(cat "$CHILD_PID")"
}

@test "builds isolated read-only command" {
	run_runner
	[ "$status" -eq 0 ]

	jq -e 'index("--no-session")' "$ARGS_LOG" >/dev/null
	jq -e 'index("--no-skills")' "$ARGS_LOG" >/dev/null
	jq -e 'index("--no-prompt-templates")' "$ARGS_LOG" >/dev/null
	jq -e 'index("--no-context-files")' "$ARGS_LOG" >/dev/null
	jq -e 'index("--no-approve")' "$ARGS_LOG" >/dev/null
	jq -e 'index("--no-extensions")' "$ARGS_LOG" >/dev/null
	jq -e 'index("--no-tools")' "$ARGS_LOG" >/dev/null
	assert_tools_absent

	local rule_arg rule_path
	rule_arg=$(jq -r '.[index("--append-system-prompt") + 1]' "$ARGS_LOG")
	rule_path=$(realpath "$rule_arg")
	[ "$rule_path" = "$(realpath "$BATS_TEST_DIRNAME/../../../agents/rules/japanese-writing.md")" ]
	[ -r "$rule_path" ]

	model=$(jq -r '.[index("--model") + 1]' "$ARGS_LOG")
	[ "$model" = "provider/model:medium" ]
	jq -e --arg patch "@$PATCH" 'index($patch)' "$ARGS_LOG" >/dev/null
	jq -e --arg prompt "@$PROMPT" 'index($prompt)' "$ARGS_LOG" >/dev/null

	jq -e '.skip_update == "1"' "$ENV_LOG" >/dev/null
	jq -e '.retry_enabled == false' "$ENV_LOG" >/dev/null
}

@test "child reads a private copy of the discovered model catalog" {
	local store="$TEST_ROOT/agent/models-store.json" catalog='{"claude-code":{"models":[]}}'
	mkdir -p "$TEST_ROOT/agent"
	printf '%s\n' "$catalog" >"$store"
	export PI_CODING_AGENT_DIR="$TEST_ROOT/agent"
	run_runner
	[ "$status" -eq 0 ]
	jq -e --arg catalog "$catalog" '.models_store == $catalog' "$ENV_LOG" >/dev/null
	# The fake Pi rewrites its catalog; the source must not change.
	[ "$(cat "$store")" = "$catalog" ]
}

@test "multiple inputs stay toolless" {
	run_runner 5 provider/model:medium "$PATCH" "$PLAN"
	[ "$status" -eq 0 ]

	jq -e 'index("--no-tools")' "$ARGS_LOG" >/dev/null
	assert_tools_absent
	jq -e --arg patch "@$PATCH" 'index($patch)' "$ARGS_LOG" >/dev/null
	jq -e --arg plan "@$PLAN" 'index($plan)' "$ARGS_LOG" >/dev/null
}

write_fake_catalog() {
	RESOLVER_DIR="$TEST_ROOT/agent"
	mkdir -p "$RESOLVER_DIR"
	cat >"$RESOLVER_DIR/model-roles.json" <<'EOF'
{
  "enabledModels": ["provider/from-role:high"],
  "roles": {
    "review.test": { "pi": "provider/from-role:high", "label": "Test Model" }
  }
}
EOF
	cp "$BATS_TEST_DIRNAME/../../../pi/agent/resolve-model.sh" "$RESOLVER_DIR/resolve-model.sh"
	chmod +x "$RESOLVER_DIR/resolve-model.sh"
}

write_fake_catalog_with_impl_cursor() {
	RESOLVER_DIR="$TEST_ROOT/agent"
	mkdir -p "$RESOLVER_DIR"
	cat >"$RESOLVER_DIR/model-roles.json" <<'EOF'
{
  "enabledModels": [],
  "roles": {
    "impl.cursor": { "cursor": "composer-2.5-fast", "label": "Composer Fast" },
    "review.test": { "pi": "provider/from-role:high", "label": "Test Model" }
  }
}
EOF
	cp "$BATS_TEST_DIRNAME/../../../pi/agent/resolve-model.sh" "$RESOLVER_DIR/resolve-model.sh"
	chmod +x "$RESOLVER_DIR/resolve-model.sh"
}

@test "--role resolves the model id from the catalog" {
	write_fake_catalog
	apply_runner_env
	export MODEL_RESOLVER="$RESOLVER_DIR/resolve-model.sh"

	run "$RUNNER" --role review.test --prompt "$PROMPT" --input "$PATCH" \
		--timeout 5 --cwd "$TEST_ROOT"
	[ "$status" -eq 0 ]

	model=$(jq -r '.[index("--model") + 1]' "$ARGS_LOG")
	[ "$model" = "provider/from-role:high" ]
}

@test "--role rejects cursor-only roles" {
	write_fake_catalog_with_impl_cursor
	apply_runner_env
	export MODEL_RESOLVER="$RESOLVER_DIR/resolve-model.sh"

	run "$RUNNER" --role impl.cursor --prompt "$PROMPT" --input "$PATCH" \
		--timeout 5 --cwd "$TEST_ROOT"
	[ "$status" -ne 0 ]
	[[ "$output" == *has\ no\ model\ id* ]]
	[ ! -f "$ARGS_LOG" ]
}

@test "--role rejects an unknown role" {
	write_fake_catalog
	apply_runner_env
	export MODEL_RESOLVER="$RESOLVER_DIR/resolve-model.sh"

	run "$RUNNER" --role review.missing --prompt "$PROMPT" --input "$PATCH" \
		--timeout 5 --cwd "$TEST_ROOT"
	[ "$status" -ne 0 ]
	[[ "$output" == *unknown\ model\ role* ]]
}

@test "--role and --model are mutually exclusive" {
	write_fake_catalog
	apply_runner_env
	export MODEL_RESOLVER="$RESOLVER_DIR/resolve-model.sh"

	run "$RUNNER" --role review.test --model provider/model:medium \
		--prompt "$PROMPT" --input "$PATCH" --timeout 5 --cwd "$TEST_ROOT"
	[ "$status" -ne 0 ]
	[[ "$output" == *mutually\ exclusive* ]]
}

@test "propagates exit status" {
	apply_runner_env
	export FAKE_PI_EXIT=7

	local -a cmd=()
	while IFS= read -r -d '' token; do
		cmd+=("$token")
	done < <(runner_command)

	run "${cmd[@]}"
	[ "$status" -eq 7 ]
}

@test "normal completion cancels watchdog immediately" {
	local started=$SECONDS

	run_runner 5 provider/model:medium

	[ "$status" -eq 0 ]
	[ "$((SECONDS - started))" -lt 3 ]
	[[ "$output" != *Terminated* ]]
}

@test "timeout kills process group" {
	apply_runner_env
	export FAKE_PI_SLEEP=1

	local -a cmd=()
	while IFS= read -r -d '' token; do
		cmd+=("$token")
	done < <(runner_command 1 provider/model:medium)

	run "${cmd[@]}"
	[ "$status" -eq 124 ]
	[[ "$output" == *timed\ out* ]]
	[ -f "$CHILD_PID" ]
	assert_process_gone "$(cat "$CHILD_PID")"
}

@test "decimal timeout is accepted and returns 124" {
	apply_runner_env
	export FAKE_PI_SLEEP=1

	local -a cmd=()
	while IFS= read -r -d '' token; do
		cmd+=("$token")
	done < <(runner_command 1.2 provider/model:medium)

	run "${cmd[@]}"
	[ "$status" -eq 124 ]
	[[ "$output" == *timed\ out* ]]
	[ -f "$CHILD_PID" ]
	assert_process_gone "$(cat "$CHILD_PID")"
}

@test "invalid timeout is cleanly rejected" {
	apply_runner_env
	local -a bad_values=(0 -1 abc "")
	local value
	for value in "${bad_values[@]}"; do
		run "$RUNNER" --model provider/model:medium --prompt "$PROMPT" --input "$PATCH" --timeout "$value" --cwd "$TEST_ROOT"
		[ "$status" -ne 0 ]
		[[ "$output" == *timeout\ must\ be\ greater\ than\ zero* ]]
	done
}

@test "paths containing spaces preserve one argument boundary" {
	SPACE_PATCH="$TEST_ROOT/my patch.patch"
	printf '%s\n' 'diff --git a/a b/a' >"$SPACE_PATCH"
	SPACE_PATCH=$(resolve_test_path "$SPACE_PATCH")

	run_runner 5 provider/model:medium "$SPACE_PATCH"
	[ "$status" -eq 0 ]
	jq -e --arg patch "@$SPACE_PATCH" 'index($patch)' "$ARGS_LOG" >/dev/null
}

@test "sigterm kills process group" {
	assert_runner_signal TERM 143
}

@test "sighup kills process group" {
	assert_runner_signal HUP 129
}

@test "sigint kills process group" {
	assert_runner_signal INT 130
}

@test "rejects secret input path" {
	SECRET="$TEST_ROOT/.env.local"
	printf '%s\n' 'SECRET=value' >"$SECRET"

	run_runner 5 provider/model:medium "$SECRET"
	[ "$status" -ne 0 ]
	[[ "$output" == *secret\ input\ path* ]]
}

@test "rejects symlink to secret input path" {
	SECRET="$TEST_ROOT/.env"
	SAFE_LINK="$TEST_ROOT/.env.example"
	printf '%s\n' 'SECRET=value' >"$SECRET"
	ln -s .env "$SAFE_LINK"

	run_runner 5 provider/model:medium "$SAFE_LINK"
	[ "$status" -ne 0 ]
	[[ "$output" == *secret\ input\ path* ]]
}

@test "accepts env example family patch paths" {
	printf '%s\n' 'diff --git a/.env.example.local b/.env.example.local' '--- a/.env.example.local' '+++ b/.env.example.local' \
		'diff --git a/config/.ENV.EXAMPLE.BAK b/config/.ENV.EXAMPLE.BAK' '--- a/config/.ENV.EXAMPLE.BAK' '+++ b/config/.ENV.EXAMPLE.BAK' >"$PATCH"

	run_runner
	[ "$status" -eq 0 ]
}

@test "accepts a direct env example input file" {
	EXAMPLE="$TEST_ROOT/.env.example.local"
	printf '%s\n' 'EXAMPLE_VALUE=replace-me' >"$EXAMPLE"

	run_runner 5 provider/model:medium "$EXAMPLE"
	[ "$status" -eq 0 ]
}

@test "rejects env example suffixes and secret parents in patch" {
	for path in '.env.example.local/.env.example.bak' '.env.example-secret' '.env.examples.local' '.env.example.pem' '.env.example/file.ts' 'secrets/.env.example.local'; do
		printf 'diff --git a/%s b/%s\n--- a/%s\n+++ b/%s\n' "$path" "$path" "$path" "$path" >"$PATCH"

		run_runner
		[ "$status" -ne 0 ]
		[[ "$output" == *secret\ path\ in\ patch* ]]
	done
}

@test "rejects secret path inside patch" {
	printf '%s\n' 'diff --git a/.env b/.env' '--- a/.env' '+++ b/.env' >"$PATCH"

	run_runner
	[ "$status" -ne 0 ]
	[[ "$output" == *secret\ path\ in\ patch* ]]
	[ ! -f "$ATTEMPT_LOG" ]
}

@test "accepts large safe utf-8 patch without per-line process substitution" {
	LARGE_PATCH="$TEST_ROOT/large-safe.patch"
	write_large_safe_utf8_patch "$LARGE_PATCH"
	LARGE_PATCH=$(resolve_test_path "$LARGE_PATCH")

	run_runner 5 provider/model:medium "$LARGE_PATCH"
	[ "$status" -eq 0 ]
	[ "$(wc -l <"$ATTEMPT_LOG" | tr -d ' ')" -eq 1 ]
}

@test "rejects invalid diff --git header with too few tokens" {
	printf '%s\n' 'diff --git a/only' >"$PATCH"

	run_runner
	[ "$status" -ne 0 ]
	[[ "$output" == *invalid\ diff\ header* ]]
	[ ! -f "$ATTEMPT_LOG" ]
}

@test "runner resolves bash 5 or newer" {
	assert_runner_bash_runtime
}

@test "rejects private key marker in prompt" {
	printf '%s\n' '-----BEGIN PRIVATE KEY-----' >"$PROMPT"

	run_runner
	[ "$status" -ne 0 ]
	[[ "$output" == *private\ key\ marker* ]]
	[ ! -f "$ATTEMPT_LOG" ]
}

@test "rejects actual private key header" {
	printf '%s\n' '+-----BEGIN PRIVATE KEY-----' '+secret' >"$PATCH"

	run_runner
	[ "$status" -ne 0 ]
	[[ "$output" == *private\ key\ marker* ]]
}

@test "rejects encrypted private key header" {
	printf '%s\n' '+-----BEGIN ENCRYPTED PRIVATE KEY-----' '+secret' >"$PATCH"

	run_runner
	[ "$status" -ne 0 ]
	[[ "$output" == *private\ key\ marker* ]]
}

@test "allows private key marker as code string" {
	printf '%s\n' '+    "-----BEGIN PRIVATE KEY-----",' >"$PATCH"

	run_runner
	[ "$status" -eq 0 ]
}

@test "rejects private key marker in non-patch txt input with diff prefix" {
	CHANGES="$TEST_ROOT/changes.txt"
	printf '%s\n' '+-----BEGIN PRIVATE KEY-----' '+secret' >"$CHANGES"
	CHANGES=$(resolve_test_path "$CHANGES")

	run_runner 5 provider/model:medium "$CHANGES"
	[ "$status" -ne 0 ]
	[[ "$output" == *private\ key\ marker* ]]
	[ ! -f "$ATTEMPT_LOG" ]
}

@test "rejects private key marker in md input with deleted diff prefix" {
	NOTES="$TEST_ROOT/notes.md"
	printf '%s\n' '------BEGIN ENCRYPTED PRIVATE KEY-----' >"$NOTES"
	NOTES=$(resolve_test_path "$NOTES")

	run_runner 5 provider/model:medium "$NOTES"
	[ "$status" -ne 0 ]
	[[ "$output" == *private\ key\ marker* ]]
	[ ! -f "$ATTEMPT_LOG" ]
}

@test "rejects private key marker in extensionless input with space prefix" {
	CHANGES="$TEST_ROOT/changes"
	printf '%s\n' ' -----BEGIN RSA PRIVATE KEY-----' >"$CHANGES"
	CHANGES=$(resolve_test_path "$CHANGES")

	run_runner 5 provider/model:medium "$CHANGES"
	[ "$status" -ne 0 ]
	[[ "$output" == *private\ key\ marker* ]]
	[ ! -f "$ATTEMPT_LOG" ]
}

@test "allows private key marker as code string in txt input" {
	CHANGES="$TEST_ROOT/changes.txt"
	printf '%s\n' '+    "-----BEGIN PRIVATE KEY-----",' >"$CHANGES"
	CHANGES=$(resolve_test_path "$CHANGES")

	run_runner 5 provider/model:medium "$CHANGES"
	[ "$status" -eq 0 ]
}

@test "does not parse plan as diff" {
	printf '%s\n' '--- .env is excluded' >"$PLAN"

	run_runner 5 provider/model:medium "$PATCH" "$PLAN"
	[ "$status" -eq 0 ]
}

@test "--attempts 2 retries a normal nonzero exit and succeeds if the second attempt succeeds" {
	apply_runner_env
	export FAKE_PI_EXIT_SEQUENCE="7,0"

	local -a cmd=()
	while IFS= read -r -d '' token; do
		cmd+=("$token")
	done < <(runner_command 5 provider/model:medium --attempts 2)

	run "${cmd[@]}"
	[ "$status" -eq 0 ]
	[ "$(wc -l <"$ATTEMPT_LOG" | tr -d ' ')" -eq 2 ]
}

@test "--attempts 2 retries a timeout (124) exactly once" {
	apply_runner_env
	export FAKE_PI_SLEEP=1
	export FAKE_PI_SLEEP_ATTEMPTS=1

	local -a cmd=()
	while IFS= read -r -d '' token; do
		cmd+=("$token")
	done < <(runner_command 1 provider/model:medium --attempts 2)

	run "${cmd[@]}"
	[ "$status" -eq 0 ]
	[ "$(wc -l <"$ATTEMPT_LOG" | tr -d ' ')" -eq 2 ]
}

@test "success on first attempt runs only once even with --attempts 2" {
	apply_runner_env

	local -a cmd=()
	while IFS= read -r -d '' token; do
		cmd+=("$token")
	done < <(runner_command 5 provider/model:medium --attempts 2)

	run "${cmd[@]}"
	[ "$status" -eq 0 ]
	[ "$(wc -l <"$ATTEMPT_LOG" | tr -d ' ')" -eq 1 ]
}

@test "invalid attempts are rejected cleanly" {
	apply_runner_env
	local -a bad_values=(0 -1 abc "")
	local value
	for value in "${bad_values[@]}"; do
		run "$RUNNER" --model provider/model:medium --prompt "$PROMPT" --input "$PATCH" \
			--timeout 5 --attempts "$value" --cwd "$TEST_ROOT"
		[ "$status" -ne 0 ]
		[[ "$output" == *attempts\ must\ be\ a\ positive\ integer* ]]
	done
}

@test "--retry-timeout uses distinct budget on attempt 2" {
	apply_runner_env
	export FAKE_PI_EXIT_SEQUENCE="7,0"
	export FAKE_PI_SLEEP=1
	export FAKE_PI_SLEEP_ATTEMPTS=2

	local -a cmd=()
	while IFS= read -r -d '' token; do
		cmd+=("$token")
	done < <(runner_command 1 provider/model:medium --attempts 2 --retry-timeout 3)

	run "${cmd[@]}"
	[ "$status" -eq 124 ]
	[ "$(wc -l <"$ATTEMPT_LOG" | tr -d ' ')" -eq 2 ]
	[[ "$output" == *timed\ out\ after\ 3s* ]]
}

@test "omitting --retry-timeout keeps initial timeout on retries" {
	apply_runner_env
	export FAKE_PI_SLEEP=1
	export FAKE_PI_SLEEP_ATTEMPTS=1,2

	local -a cmd=()
	while IFS= read -r -d '' token; do
		cmd+=("$token")
	done < <(runner_command 1 provider/model:medium --attempts 2)

	run "${cmd[@]}"
	[ "$status" -eq 124 ]
	[ "$(wc -l <"$ATTEMPT_LOG" | tr -d ' ')" -eq 2 ]
	[[ "$output" == *timed\ out\ after\ 1s* ]]
	[[ "$output" != *timed\ out\ after\ 3s* ]]
}

@test "rejects unquoted spaced binary diff --git path ending in secret .env" {
	{
		printf '%s\n' 'diff --git a/safe one two/.env b/safe one two/.env'
		printf '%s\n' 'new file mode 100644'
		printf '%s\n' 'index 0000000000..f00f0a13c2'
		printf '%s\n' 'Binary files /dev/null and b/safe one two/.env differ'
	} >"$PATCH"

	run_runner
	[ "$status" -ne 0 ]
	[[ "$output" == *secret\ path\ in\ patch* ]]
	[ ! -f "$ATTEMPT_LOG" ]
}

@test "accepts unquoted spaced binary diff --git path without secret component" {
	{
		printf '%s\n' 'diff --git a/safe one two/readme.txt b/safe one two/readme.txt'
		printf '%s\n' 'new file mode 100644'
		printf '%s\n' 'index 0000000000..f00f0a13c2'
		printf '%s\n' 'Binary files /dev/null and b/safe one two/readme.txt differ'
	} >"$PATCH"

	run_runner
	[ "$status" -eq 0 ]
	[ "$(wc -l <"$ATTEMPT_LOG" | tr -d ' ')" -eq 1 ]
}

@test "accepts hunk body line that looks like --- metadata" {
	{
		printf '%s\n' 'diff --git a/query.sql b/query.sql'
		printf '%s\n' '--- a/query.sql'
		printf '%s\n' '+++ b/query.sql'
		printf '%s\n' '@@ -1 +1 @@'
		printf '%s\n' '--- .env is documented here'
		printf '%s\n' '+SELECT 1;'
	} >"$PATCH"

	run_runner
	[ "$status" -eq 0 ]
	[ "$(wc -l <"$ATTEMPT_LOG" | tr -d ' ')" -eq 1 ]
}

@test "without --events-log keeps text mode and omits --mode json" {
	run_runner
	[ "$status" -eq 0 ]
	jq -e 'index("--mode") | not' "$ARGS_LOG" >/dev/null
}

@test "--events-log writes metadata-only events and preserves stdout text" {
	mkdir -p "$TEST_ROOT/logs"
	EVENTS_LOG="$TEST_ROOT/logs/review events.jsonl"
	EVENTS_LOG=$(resolve_test_path "$EVENTS_LOG")
	apply_runner_env

	local -a cmd=()
	while IFS= read -r -d '' token; do
		cmd+=("$token")
	done < <(runner_command 5 provider/model:medium --events-log "$EVENTS_LOG")

	run "${cmd[@]}"
	[ "$status" -eq 0 ]
	[[ "$output" == *review\ complete* ]]
	jq -e 'index("--mode")' "$ARGS_LOG" >/dev/null
	jq -e '.[index("--mode") + 1] == "json"' "$ARGS_LOG" >/dev/null
	[ -f "$EVENTS_LOG" ]
	rg -q 'thinking_started' "$EVENTS_LOG"
	rg -q 'attempt_start' "$EVENTS_LOG"
	rg -q 'attempt_exit' "$EVENTS_LOG"
	run rg -q 'SECRET-thought' "$EVENTS_LOG"
	[ "$status" -eq 1 ]
	run rg -q 'review complete' "$EVENTS_LOG"
	[ "$status" -eq 1 ]
}

@test "--events-log creates mode 600 file" {
	mkdir -p "$TEST_ROOT/logs"
	EVENTS_LOG="$TEST_ROOT/logs/mode.events.jsonl"
	apply_runner_env

	local -a cmd=()
	while IFS= read -r -d '' token; do
		cmd+=("$token")
	done < <(runner_command 5 provider/model:medium --events-log "$EVENTS_LOG")

	run "${cmd[@]}"
	[ "$status" -eq 0 ]
	perms=$(file_mode_octal "$EVENTS_LOG")
	[ "$perms" = "600" ]
}

@test "--events-log rejects pre-existing output file before fake pi runs" {
	apply_runner_env
	EVENTS_LOG="$TEST_ROOT/logs/exists.events.jsonl"
	mkdir -p "$TEST_ROOT/logs"
	printf '%s\n' '{}' >"$EVENTS_LOG"

	run "$RUNNER" --model provider/model:medium --prompt "$PROMPT" --input "$PATCH" \
		--timeout 5 --cwd "$TEST_ROOT" --events-log "$EVENTS_LOG"
	[ "$status" -ne 0 ]
	[[ "$output" == *already\ exists* ]]
	[ ! -f "$ARGS_LOG" ]
}

@test "--events-log rejects dangling symlink output before fake pi runs" {
	apply_runner_env
	EVENTS_LOG="$TEST_ROOT/logs/link.events.jsonl"
	mkdir -p "$TEST_ROOT/logs"
	ln -s /no/such/events.jsonl "$EVENTS_LOG"

	run "$RUNNER" --model provider/model:medium --prompt "$PROMPT" --input "$PATCH" \
		--timeout 5 --cwd "$TEST_ROOT" --events-log "$EVENTS_LOG"
	[ "$status" -ne 0 ]
	[[ "$output" == *already\ exists* ]]
	[ ! -f "$ARGS_LOG" ]
}

@test "--events-log rejects secret-shaped output path" {
	mkdir -p "$TEST_ROOT/logs"
	EVENTS_LOG="$TEST_ROOT/logs/.env.events.jsonl"
	apply_runner_env

	run "$RUNNER" --model provider/model:medium --prompt "$PROMPT" --input "$PATCH" \
		--timeout 5 --cwd "$TEST_ROOT" --events-log "$EVENTS_LOG"
	[ "$status" -ne 0 ]
	[[ "$output" == *secret\ events\ log* ]]
	[ ! -f "$ARGS_LOG" ]
}

@test "--events-log records progress before timeout" {
	mkdir -p "$TEST_ROOT/logs"
	EVENTS_LOG="$TEST_ROOT/logs/timeout.events.jsonl"
	apply_runner_env
	export FAKE_PI_JSON_DELAY=5

	local -a cmd=()
	while IFS= read -r -d '' token; do
		cmd+=("$token")
	done < <(runner_command 2 provider/model:medium --events-log "$EVENTS_LOG")

	run "${cmd[@]}"
	[ "$status" -eq 124 ]
	rg -q 'assistant_stream_start' "$EVENTS_LOG"
	rg -q '"attempt":1' "$EVENTS_LOG"
	rg -q 'attempt_start' "$EVENTS_LOG"
	rg -q '"exitCode":124' "$EVENTS_LOG"
}

@test "--events-log appends attempt 1 and 2 with attempt_exit records" {
	mkdir -p "$TEST_ROOT/logs"
	EVENTS_LOG="$TEST_ROOT/logs/retry.events.jsonl"
	apply_runner_env
	export FAKE_PI_EXIT_SEQUENCE="7,0"

	local -a cmd=()
	while IFS= read -r -d '' token; do
		cmd+=("$token")
	done < <(runner_command 5 provider/model:medium --attempts 2 --events-log "$EVENTS_LOG")

	run "${cmd[@]}"
	[ "$status" -eq 0 ]
	[ "$(rg -c 'attempt_exit' "$EVENTS_LOG")" -eq 2 ]
	[ "$(rg -c 'attempt_start' "$EVENTS_LOG")" -eq 2 ]
	[ "$(rg -c '"attempt":1' "$EVENTS_LOG")" -ge 1 ]
	[ "$(rg -c '"attempt":2' "$EVENTS_LOG")" -ge 1 ]
}

@test "--events-log fails on provider error stopReason despite exit 0" {
	mkdir -p "$TEST_ROOT/logs"
	EVENTS_LOG="$TEST_ROOT/logs/error.events.jsonl"
	apply_runner_env
	export FAKE_PI_JSON_STOP_REASON=error

	local -a cmd=()
	while IFS= read -r -d '' token; do
		cmd+=("$token")
	done < <(runner_command 5 provider/model:medium --events-log "$EVENTS_LOG")

	run "${cmd[@]}"
	[ "$status" -ne 0 ]
	[[ "$output" == *assistant\ response\ failed* ]]
}

@test "--events-log timeout kills Bun helper process group" {
	mkdir -p "$TEST_ROOT/logs"
	EVENTS_LOG="$TEST_ROOT/logs/kill.events.jsonl"
	apply_runner_env
	export FAKE_PI_JSON_TAIL_SLEEP=60

	local -a cmd=()
	while IFS= read -r -d '' token; do
		cmd+=("$token")
	done < <(runner_command 1 provider/model:medium --events-log "$EVENTS_LOG")

	run "${cmd[@]}"
	[ "$status" -eq 124 ]
	[ -f "$CHILD_PID" ]
	assert_process_gone "$(cat "$CHILD_PID")"
}

@test "--events-log malformed JSONL fails visibly" {
	mkdir -p "$TEST_ROOT/logs"
	EVENTS_LOG="$TEST_ROOT/logs/bad.events.jsonl"
	apply_runner_env
	export FAKE_PI_JSON_TEXT='review complete'
	cat >"$FAKE_PI" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
json_mode=0
for ((i = 1; i <= $#; i++)); do
	next=$((i + 1))
	if [[ "${!i}" == "--mode" && $next -le $# && "${!next}" == "json" ]]; then
		json_mode=1
	fi
done
if ((json_mode == 1)); then
	printf '%s\n' 'not-json'
	exit 0
fi
printf '%s\n' 'review complete'
exit 0
EOF
	chmod +x "$FAKE_PI"

	local -a cmd=()
	while IFS= read -r -d '' token; do
		cmd+=("$token")
	done < <(runner_command 5 provider/model:medium --events-log "$EVENTS_LOG")

	run "${cmd[@]}"
	[ "$status" -ne 0 ]
	[[ "$output" == *malformed\ event\ line* ]]
}

@test "--events-log rejects explicitly empty path" {
	apply_runner_env
	run "$RUNNER" --model provider/model:medium --prompt "$PROMPT" --input "$PATCH" \
		--timeout 5 --cwd "$TEST_ROOT" --events-log ""
	[ "$status" -ne 0 ]
	[[ "$output" == *empty\ events\ log* ]]
	[ ! -f "$ARGS_LOG" ]
}

@test "--events-log keeps mode 600 when timeout happens before helper emits pi_event" {
	mkdir -p "$TEST_ROOT/logs"
	EVENTS_LOG="$TEST_ROOT/logs/immediate-timeout.events.jsonl"
	apply_runner_env
	export FAKE_PI_SLEEP=1

	run "$RUNNER" --model provider/model:medium --prompt "$PROMPT" --input "$PATCH" \
		--timeout 1 --cwd "$TEST_ROOT" --events-log "$EVENTS_LOG"
	[ "$status" -eq 124 ]
	[ -f "$EVENTS_LOG" ]
	perms=$(file_mode_octal "$EVENTS_LOG")
	[ "$perms" = "600" ]
	rg -q 'attempt_start' "$EVENTS_LOG"
	run rg -q 'pi_event' "$EVENTS_LOG"
	[ "$status" -eq 1 ]
}

@test "--events-log retry attempts differ in pi_event timestamps" {
	mkdir -p "$TEST_ROOT/logs"
	EVENTS_LOG="$TEST_ROOT/logs/differ.events.jsonl"
	apply_runner_env
	export FAKE_PI_EXIT_SEQUENCE="7,0"
	export FAKE_PI_JSON_TEXT='attempt marker'

	local -a cmd=()
	while IFS= read -r -d '' token; do
		cmd+=("$token")
	done < <(runner_command 5 provider/model:medium --attempts 2 --events-log "$EVENTS_LOG")

	run "${cmd[@]}"
	[ "$status" -eq 0 ]
	attempt1=$(rg '"attempt":1' "$EVENTS_LOG" | head -n 1)
	attempt2=$(rg '"attempt":2' "$EVENTS_LOG" | head -n 1)
	[ "$attempt1" != "$attempt2" ]
}

@test "--events-log preserves multiple stdout text blocks" {
	mkdir -p "$TEST_ROOT/logs"
	EVENTS_LOG="$TEST_ROOT/logs/multi.events.jsonl"
	apply_runner_env
	export FAKE_PI_JSON_TEXT='ignored'
	cat >"$FAKE_PI" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
json_mode=0
for ((i = 1; i <= $#; i++)); do
	next=$((i + 1))
	if [[ "${!i}" == "--mode" && $next -le $# && "${!next}" == "json" ]]; then
		json_mode=1
	fi
done
if ((json_mode == 1)); then
	printf '%s\n' '{"type":"message_start","message":{"role":"assistant"}}'
	printf '%s\n' '{"type":"message_end","message":{"role":"assistant","stopReason":"stop","usage":{"input":1,"output":1},"content":[{"type":"text","text":"block-a"},{"type":"text","text":"block-b"}]}}'
	exit 0
fi
printf '%s\n' 'review complete'
exit 0
EOF
	chmod +x "$FAKE_PI"

	local -a cmd=()
	while IFS= read -r -d '' token; do
		cmd+=("$token")
	done < <(runner_command 5 provider/model:medium --events-log "$EVENTS_LOG")

	run "${cmd[@]}"
	[ "$status" -eq 0 ]
	[[ "$output" == *block-a* ]]
	[[ "$output" == *block-b* ]]
}

@test "invalid retry-timeout is cleanly rejected" {
	apply_runner_env
	local -a bad_values=(0 -1 abc "")
	local value
	for value in "${bad_values[@]}"; do
		run "$RUNNER" --model provider/model:medium --prompt "$PROMPT" --input "$PATCH" \
			--timeout 5 --retry-timeout "$value" --cwd "$TEST_ROOT"
		[ "$status" -ne 0 ]
		[[ "$output" == *retry\ timeout\ must\ be\ greater\ than\ zero* ]]
		[ ! -f "$ARGS_LOG" ]
	done
}

@test "--events-log succeeds with LD_DYLD_PATH in parent and omits it from Pi child env" {
	mkdir -p "$TEST_ROOT/logs"
	EVENTS_LOG="$TEST_ROOT/logs/ld.events.jsonl"
	apply_runner_env
	export LD_DYLD_PATH="/tmp/parallel-review-ld-dyld-canary-not-in-output"
	export LD_LIBRARY_PATH="/tmp/parallel-review-ld-library-canary-not-in-output"
	export DYLD_DISABLE_DOCK=1
	export PARALLEL_REVIEW_UNRELATED_CANARY="keep-me-in-child"

	local -a cmd=()
	while IFS= read -r -d '' token; do
		cmd+=("$token")
	done < <(runner_command 5 provider/model:medium --events-log "$EVENTS_LOG")

	run "${cmd[@]}"
	local runner_output="$output"
	[ "$status" -eq 0 ]
	[[ -n "${LD_DYLD_PATH:-}" ]]
	[[ -n "${LD_LIBRARY_PATH:-}" ]]
	[[ "${DYLD_DISABLE_DOCK:-}" == "1" ]]
	jq -e '.ld_dyld_present == false and .ld_library_path_present == false and .dyld_disable_dock_present == false and .unrelated_canary_present == true' "$ENV_LOG" >/dev/null
	unset LD_DYLD_PATH LD_LIBRARY_PATH DYLD_DISABLE_DOCK
	run rg -q 'parallel-review-ld-dyld-canary' "$EVENTS_LOG"
	[ "$status" -eq 1 ]
	run rg -q 'parallel-review-ld-dyld-canary' <<<"$runner_output"
	[ "$status" -eq 1 ]
	run rg -q 'parallel-review-ld-library-canary' <<<"$runner_output"
	[ "$status" -eq 1 ]
}

@test "review runner isolates cwd Bun config while preserving the requested cwd" {
	printf '%s\n' 'DOTSFILE_DOTENV_CANARY=from-project-dotenv' >"$TEST_ROOT/.env"
	cat >"$TEST_ROOT/bunfig.toml" <<EOF
preload = ["./preload.js"]
EOF
	cat >"$TEST_ROOT/preload.js" <<'EOF'
await Bun.write(process.env.BUN_PRELOAD_MARKER, "loaded");
EOF
	export BUN_PRELOAD_MARKER="$TEST_ROOT/preload-marker"
	apply_runner_env
	run "$RUNNER" --model provider/model:medium --prompt "$PROMPT" --input "$PATCH" --timeout 5 --cwd "$TEST_ROOT" --events-log "$EVENTS_LOG"
	[ "$status" -eq 0 ]
	[ ! -e "$BUN_PRELOAD_MARKER" ]
	jq -e --arg cwd "$(cd "$TEST_ROOT" && pwd -P)" '.dotenv_canary_present == false and .skip_update == "1" and .cwd == $cwd' "$ENV_LOG" >/dev/null
	unset BUN_PRELOAD_MARKER
}

@test "non-events runner does not strip LD_DYLD_PATH from Pi child env" {
	apply_runner_env
	export LD_DYLD_PATH="/tmp/parallel-review-ld-dyld-non-events-canary"
	export LD_LIBRARY_PATH="/tmp/parallel-review-ld-library-non-events-canary"

	run "$RUNNER" --model provider/model:medium --prompt "$PROMPT" --input "$PATCH" \
		--timeout 5 --cwd "$TEST_ROOT"
	[ "$status" -eq 0 ]
	jq -e '.ld_dyld_present == true and .ld_library_path_present == true' "$ENV_LOG" >/dev/null
}

@test "claude-code models load only the pi-claude-code extension" {
	local ext="$TEST_ROOT/pi-claude-code"
	mkdir -p "$ext"
	export PI_CLAUDE_CODE_EXTENSION="$ext"
	# No claude-latest.ts exists: pinned models must not require or load it.
	export PI_CODING_AGENT_DIR="$TEST_ROOT/pi-agent-empty"
	mkdir -p "$PI_CODING_AGENT_DIR"
	run_runner 5 claude-code/claude-opus-5-5:high
	[ "$status" -eq 0 ]

	jq -e 'index("--no-extensions")' "$ARGS_LOG" >/dev/null
	jq -e --arg ext "$ext" '.[index("-e") + 1] == $ext' "$ARGS_LOG" >/dev/null
	jq -e '([.[] | select(. == "-e")] | length) == 1' "$ARGS_LOG" >/dev/null
	assert_tools_absent
}

@test "OpenAI Astra and Sol reviews explicitly load only OpenAI context extension" {
	local agent="$TEST_ROOT/pi-agent"
	local ext="$agent/extensions/openai-context.ts"
	mkdir -p "$(dirname "$ext")"
	: >"$ext"
	export PI_CODING_AGENT_DIR="$agent"
	for model in openai/gpt-6.2-astra-healthcare:max openai/gpt-99.1-sol-snapshot:high; do
		run_runner 5 "$model"
		[ "$status" -eq 0 ]

		jq -e 'index("--no-extensions") and index("--no-tools")' "$ARGS_LOG" >/dev/null
		jq -e '.[index("-e") + 1] | endswith("/extensions/openai-context.ts")' "$ARGS_LOG" >/dev/null
		jq -e '([.[] | select(. == "-e")] | length) == 1' "$ARGS_LOG" >/dev/null
		assert_tools_absent
	done
}

@test "non-target OpenAI models do not load OpenAI context extension" {
	local agent="$TEST_ROOT/pi-agent"
	mkdir -p "$agent/extensions"
	: >"$agent/extensions/openai-context.ts"
	export PI_CODING_AGENT_DIR="$agent"
	run_runner 5 openai/gpt-6.1-luna:high
	[ "$status" -eq 0 ]

	if jq -e 'index("-e")' "$ARGS_LOG" >/dev/null; then
		fail "-e should not be present"
	fi
}

@test "claude-code model defaults to the extension installed in the Pi agent dir" {
	local agent="$TEST_ROOT/pi-agent"
	local ext="$agent/git/github.com/earendil-works/pi-claude-code"
	mkdir -p "$ext"
	ext=$(cd "$ext" && pwd -P)
	unset PI_CLAUDE_CODE_EXTENSION
	export PI_CODING_AGENT_DIR="$agent"
	run_runner 5 claude-code/claude-opus-5-5:high
	[ "$status" -eq 0 ]

	jq -e --arg ext "$ext" '.[index("-e") + 1] == $ext' "$ARGS_LOG" >/dev/null
}

@test "openai latest model loads context and latest extensions and stops when latest is missing" {
	local agent="$TEST_ROOT/pi-agent"
	mkdir -p "$agent/extensions"
	: >"$agent/extensions/openai-context.ts"
	export PI_CODING_AGENT_DIR="$agent"
	run_runner 5 openai/gpt-astra-latest:max
	[ "$status" -ne 0 ]
	[[ "$output" == *"openai-latest extension not found"* ]]
	[ ! -f "$ARGS_LOG" ]

	: >"$agent/extensions/openai-latest.ts"
	run_runner 5 openai/gpt-astra-latest:max
	[ "$status" -eq 0 ]
	jq -e '. as $a | [to_entries[] | select(.value == "-e") | $a[.key + 1] | split("/")[-1]] == ["openai-context.ts", "openai-latest.ts"]' "$ARGS_LOG" >/dev/null
}

@test "claude-code latest models also load the claude-latest extension" {
	local agent="$TEST_ROOT/pi-agent"
	local ext="$TEST_ROOT/pi-claude-code"
	mkdir -p "$ext" "$agent/extensions"
	: >"$agent/extensions/claude-latest.ts"
	export PI_CLAUDE_CODE_EXTENSION="$ext" PI_CODING_AGENT_DIR="$agent"
	run_runner 5 claude-code/claude-fable-latest:max
	[ "$status" -eq 0 ]

	jq -e 'index("--no-extensions") and index("--no-tools")' "$ARGS_LOG" >/dev/null
	jq -e '([.[] | select(. == "-e")] | length) == 2' "$ARGS_LOG" >/dev/null
	jq -e --arg ext "$ext" '. as $a | [to_entries[] | select(.value == "-e") | $a[.key + 1]] | .[0] == $ext and (.[1] | endswith("/extensions/claude-latest.ts"))' "$ARGS_LOG" >/dev/null
}

@test "claude-code latest model fails when claude-latest extension is missing" {
	local agent="$TEST_ROOT/pi-agent"
	local ext="$TEST_ROOT/pi-claude-code"
	mkdir -p "$ext" "$agent"
	export PI_CLAUDE_CODE_EXTENSION="$ext" PI_CODING_AGENT_DIR="$agent"
	run_runner 5 claude-code/claude-opus-latest:high
	[ "$status" -ne 0 ]
	[[ "$output" == *"claude-latest extension not found"* ]]
	[ ! -f "$ARGS_LOG" ]
}

@test "claude-code model fails before side effects and keeps the pinned recovery path" {
	export PI_CLAUDE_CODE_EXTENSION="$TEST_ROOT/missing-extension"
	apply_runner_env
	local -a cmd=()
	while IFS= read -r -d '' token; do
		cmd+=("$token")
	done < <(runner_command 5 claude-code/claude-opus-5-5:high --events-log "$EVENTS_LOG")

	run "${cmd[@]}"
	[ "$status" -ne 0 ]
	[[ "$output" == *"pi-claude-code extension not found"* ]]
	[[ "$output" == *"pi update --extensions"* ]]
	[[ "$output" != *"pi install"* ]]
	[ ! -f "$ARGS_LOG" ]
	[ ! -e "$EVENTS_LOG" ]
}

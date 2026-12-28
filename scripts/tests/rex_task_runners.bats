#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
	ROOT=$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd -P)
	TMP="$BATS_TEST_TMPDIR/runners"
	mkdir -p "$TMP/agent/extensions" "$TMP/ext" "$TMP/runs" "$TMP/work"
	export PATH="$TMP:$PATH" REX_CALL="$TMP/call" PI_REX_TASK_TABS=1 REX_BLOCK=block:test
	export WORKER_OUT="$TMP/worker.out" WORKER_ERR="$TMP/worker.err"
	export PI_IMPL_BIN="$TMP/fake-pi" PI_REVIEW_BIN="$TMP/fake-pi"
	export PI_CODING_AGENT_DIR="$TMP/agent" PI_CLAUDE_CODE_EXTENSION="$TMP/ext" IMPL_RUNS_DIR="$TMP/runs"
	export PROMPT="$TMP/work/prompt.md" PATCH="$TMP/work/changes.patch"
	printf '%s\n' 'Implement the task.' >"$PROMPT"
	printf '%s\n' 'diff --git a/a b/a' >"$PATCH"
	cat >"$TMP/rex" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$3" >>"$REX_CALL"
printf '%s\n' "${REX_TASK_LOG-unset}" >>"$REX_CALL.env"
exit 42
SH
	cat >"$TMP/resolver" <<'SH'
#!/usr/bin/env bash
if [[ -z "${RESOLVED_MODEL:-}" ]]; then
	echo resolver-reached >&2
	exit 1
fi
printf '%s\n' "$RESOLVED_MODEL"
SH
	cat >"$TMP/fake-pi" <<'SH'
#!/usr/bin/env bash
if [[ " $* " == *" --mode json "* ]]; then
	printf '%s\n' '{"type":"message_start","message":{"role":"assistant"}}'
	printf '%s\n' '{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"partial "}}'
	printf '%s\n' '{"type":"message_end","message":{"role":"assistant","stopReason":"stop","content":[{"type":"text","text":"final answer"}]}}'
	printf '%s\n' '{"type":"agent_settled","aborted":false}'
	exit 0
fi
printf '%s\n' 'final answer'
printf '%s\n' 'diag-line' >&2
SH
	chmod +x "$TMP/rex" "$TMP/resolver" "$TMP/fake-pi"
	export MODEL_RESOLVER="$TMP/resolver"
	touch "$TMP/agent/extensions/openai-latest.ts"
}

# Fake rex that starts the worker like `rex window new` and returns before the job runs.
rex_starts_worker() {
	cat >"$TMP/rex" <<'SH'
#!/usr/bin/env bash
if [[ " $* " == *' window rename '* ]]; then
	printf '%s\n' "$REX_BLOCK" "${@: -1}" >"$REX_CALL.rename"
	exit "${RENAME_STATUS:-0}"
fi
# Reject recursion even if the runner's dispatch guard regresses.
[[ ! -e "$REX_CALL" ]] || exit 43
printf '%s\n' "$3" >"$REX_CALL"
printf '%s\n' "${REX_TASK_LOG-unset}" >"$REX_CALL.env"
while [[ $# -gt 0 && "$1" != -- ]]; do shift; done
shift
REX_BLOCK=block:child nohup "$@" >"$WORKER_OUT" 2>"$WORKER_ERR" </dev/null &
exit 0
SH
	chmod +x "$TMP/rex"
}

assert_dispatch() {
	local label=$1
	shift
	run env -u BATS_TEST_TMPDIR "$@"
	[ "$status" -eq 42 ]
	[ "$(<"$REX_CALL")" = "$label" ]
}

assert_no_dispatch() {
	run "$@"
	[ ! -e "$REX_CALL" ]
	[ "$status" -eq 1 ]
	[[ "$output" == *resolver-reached* || "$output" == *"prompt not found: $TMP/nonexistent"* ]]
}

# Keeps the trailing newline, which command substitution would strip.
worker_out() {
	cat "$WORKER_OUT"
	printf x
}

@test "implementation runs in its tab with Pi progress and keeps final text on stdout" {
	rex_starts_worker
	run --separate-stderr env -u BATS_TEST_TMPDIR RESOLVED_MODEL=openai/gpt-luna-latest:high \
		"$ROOT/skills/impl/scripts/run_impl.sh" --role impl.luna --prompt "$PROMPT" --cwd "$TMP/work"
	[ "$status" -eq 0 ]
	[ "$(<"$REX_CALL")" = '実装｜impl' ]
	[ "$(<"$REX_CALL.rename")" = $'block:child\nluna｜実装' ]
	[ "$(cat "$REX_CALL.env")" = events ]
	[ "$output" = 'final answer' ]
	[[ "$(cat "$WORKER_OUT")" == *$'\r\x1b[2K応答開始\n'* ]]
	[[ "$(worker_out)" == *$'\r\x1b[2K│ final answer\n'* ]]
	[[ "$(cat "$WORKER_OUT")" != *partial* ]]
	[[ "$stderr" == *'run log directory'* ]]
}

@test "implementation succeeds when its tab cannot be renamed" {
	rex_starts_worker
	run --separate-stderr env -u BATS_TEST_TMPDIR RENAME_STATUS=1 RESOLVED_MODEL=provider/model:high \
		"$ROOT/skills/impl/scripts/run_impl.sh" --role impl.luna --prompt "$PROMPT" --cwd "$TMP/work"
	[ "$status" -eq 0 ]
	[ -e "$REX_CALL.rename" ]
	[ "$output" = 'final answer' ]
}

@test "Claude review runs in its tab in plain mode and keeps stderr on the parent" {
	rex_starts_worker
	run --separate-stderr env -u BATS_TEST_TMPDIR RESOLVED_MODEL=claude-code/claude-sonnet-5-5:high \
		"$ROOT/skills/parallel-review/scripts/run_pi_review.sh" --role review.claude --prompt "$PROMPT" --input "$PATCH" --cwd "$TMP/work"
	[ "$status" -eq 0 ]
	[ "$(<"$REX_CALL")" = 'sonnet-5-5｜レビュー' ]
	[ "$(cat "$REX_CALL.env")" = plain ]
	[ "$output" = 'final answer' ]
	[ "$stderr" = 'diag-line' ]
	[[ "$(worker_out)" == *$'\r\x1b[2Kfinal answer\n'* ]]
	[[ "$(cat "$WORKER_OUT")" == *diag-line* ]]
}

@test "Codex review with an events log shows attempt-prefixed Pi progress in its tab" {
	rex_starts_worker
	run --separate-stderr env -u BATS_TEST_TMPDIR \
		"$ROOT/skills/parallel-review/scripts/run_pi_review.sh" --model openai/gpt-6-astra:high --prompt "$PROMPT" --input "$PATCH" --cwd "$TMP/work" --events-log "$TMP/work/run.events.jsonl"
	[ "$status" -eq 0 ]
	[ "$(<"$REX_CALL")" = '6-astra｜レビュー' ]
	[ "$(cat "$REX_CALL.env")" = events ]
	[ "$output" = 'final answer' ]
	[[ "$(cat "$WORKER_OUT")" == *$'\r\x1b[2K試行1: 応答開始\n'* ]]
	[[ "$(worker_out)" == *$'\r\x1b[2K試行1: │ final answer\n'* ]]
	[[ "$(cat "$WORKER_OUT")" != *partial* ]]
}

@test "Grok web search dispatches its tab label" {
	assert_dispatch 'Web検索｜Grok' "$ROOT/skills/cross-research/scripts/grok-x-search.sh" --mode web --query test --output "$TMP/out"
}

@test "agy URL search dispatches its tab label" {
	assert_dispatch 'Web検索｜agy' "$ROOT/skills/cross-research/scripts/agy-url-search.sh" --query test --output "$TMP/out"
}

@test "Web search dispatch does not opt into tab logging" {
	assert_dispatch 'Web検索｜agy' "$ROOT/skills/cross-research/scripts/agy-url-search.sh" --query test --output "$TMP/out"
	[ "$(cat "$REX_CALL.env")" = unset ]
}

@test "disabled task tabs do not dispatch" {
	export PI_REX_TASK_TABS=0
	assert_no_dispatch env -u BATS_TEST_TMPDIR "$ROOT/skills/parallel-review/scripts/run_pi_review.sh" --role review.claude --prompt "$TMP/nonexistent" --input "$TMP/nonexistent"
	run env -u BATS_TEST_TMPDIR "$ROOT/skills/parallel-review/scripts/run_pi_review.sh" --model openai/test --prompt "$TMP/nonexistent" --input "$TMP/nonexistent"
	[ "$status" -eq 1 ]
	[ ! -e "$REX_CALL" ]
	assert_no_dispatch env -u BATS_TEST_TMPDIR "$ROOT/skills/impl/scripts/run_impl.sh" --prompt "$TMP/nonexistent"
	assert_no_dispatch env -u BATS_TEST_TMPDIR "$ROOT/skills/cross-research/scripts/agy-url-search.sh" --query test --output "$TMP/out"
	assert_no_dispatch env -u BATS_TEST_TMPDIR "$ROOT/skills/cross-research/scripts/grok-x-search.sh" --mode web --query test --output "$TMP/out"
}

@test "missing block does not dispatch" {
	unset REX_BLOCK
	assert_no_dispatch env -u BATS_TEST_TMPDIR "$ROOT/skills/cross-research/scripts/agy-url-search.sh" --query test --output "$TMP/out"
}

@test "Bats runs never dispatch" {
	assert_no_dispatch "$ROOT/skills/cross-research/scripts/agy-url-search.sh" --query test --output "$TMP/out"
}

@test "Grok non-web mode does not dispatch" {
	assert_no_dispatch env -u BATS_TEST_TMPDIR "$ROOT/skills/cross-research/scripts/grok-x-search.sh" --mode x --query test --output "$TMP/out"
}

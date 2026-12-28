#!/usr/bin/env bats

setup() {
	ROOT=$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd -P)
	TMP="$BATS_TEST_TMPDIR/runners"
	mkdir -p "$TMP"
	export PATH="$TMP:$PATH" REX_CALL="$TMP/call" PI_REX_TASK_TABS=1 REX_BLOCK=block:test
	cat >"$TMP/rex" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$REX_CALL"
exit 42
SH
	chmod +x "$TMP/rex"
	export MODEL_RESOLVER="$TMP/resolver"
	printf '%s\n' '#!/usr/bin/env bash' 'echo resolver-reached >&2' 'exit 1' >"$MODEL_RESOLVER"
	chmod +x "$MODEL_RESOLVER"
}

assert_dispatch() {
	local label=$1
	shift
	run env -u BATS_TEST_TMPDIR "$@"
	[ "$status" -eq 42 ]
	[[ "$(cat "$REX_CALL")" == *"$label"* ]]
}

assert_no_dispatch() {
	run "$@"
	[ ! -e "$REX_CALL" ]
	[ "$status" -eq 1 ]
	[[ "$output" == *resolver-reached* || "$output" == *"prompt not found: $TMP/nonexistent"* ]]
}

@test "implementation dispatches its tab label" {
	assert_dispatch '実装｜impl' "$ROOT/skills/impl/scripts/run_impl.sh" --prompt "$TMP/nonexistent"
}

@test "Grok web search dispatches its tab label" {
	assert_dispatch 'Web検索｜Grok' "$ROOT/skills/cross-research/scripts/grok-x-search.sh" --mode web --query test --output "$TMP/out"
}

@test "agy URL search dispatches its tab label" {
	assert_dispatch 'Web検索｜agy' "$ROOT/skills/cross-research/scripts/agy-url-search.sh" --query test --output "$TMP/out"
}

@test "Claude review dispatches its tab label" {
	printf '%s\n' '#!/usr/bin/env bash' 'echo claude-code/test' >"$MODEL_RESOLVER"
	assert_dispatch 'レビュー｜Claude' "$ROOT/skills/parallel-review/scripts/run_pi_review.sh" --role review.claude --prompt "$TMP/nonexistent" --input "$TMP/nonexistent"
}

@test "Codex review dispatches its tab label" {
	assert_dispatch 'レビュー｜Codex' "$ROOT/skills/parallel-review/scripts/run_pi_review.sh" --model openai/test --prompt "$TMP/nonexistent" --input "$TMP/nonexistent"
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

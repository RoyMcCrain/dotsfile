#!/usr/bin/env bats

setup() {
	TEST_ROOT="$BATS_TEST_TMPDIR/agy-url-search"
	mkdir -p "$TEST_ROOT/out"
	SCRIPT="$BATS_TEST_DIRNAME/../scripts/agy-url-search.sh"
	OUTPUT_PATH="$TEST_ROOT/out/response.json"
	FAKE_RESOLVER_DIR="$TEST_ROOT/agent"
	mkdir -p "$FAKE_RESOLVER_DIR"
	cat >"$FAKE_RESOLVER_DIR/model-roles.json" <<'EOF'
{
  "roles": {
    "research.agy": {
      "agy": "fake-light-model"
    }
  }
}
EOF
	cp "$BATS_TEST_DIRNAME/../../../pi/agent/resolve-model.sh" "$FAKE_RESOLVER_DIR/resolve-model.sh"
	chmod +x "$FAKE_RESOLVER_DIR/resolve-model.sh"

	FAKE_AGY="$TEST_ROOT/fake-agy.sh"
	cat >"$FAKE_AGY" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
printf '%s\n' "$@" >"$FAKE_AGY_ARGS"
printf '%s' "${FAKE_AGY_RESPONSE:-}"
exit "${FAKE_AGY_EXIT:-0}"
EOF
	chmod +x "$FAKE_AGY"

	FAKE_AX="$TEST_ROOT/fake-ax.sh"
	cat >"$FAKE_AX" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
printf '%s\n' "$*" >>"$FAKE_AX_ARGS"
[[ "${FAKE_AX_FAIL_URL:-}" != "$1" ]] || exit 1
case "$1" in
	*redirect-one*) final="${FAKE_AX_REDIRECT_ONE:-https://example.com/a}" ;;
	*redirect-two*) final="${FAKE_AX_REDIRECT_TWO:-https://example.com/b}" ;;
	*) final="${FAKE_AX_EFFECTIVE:-https://example.com/resolved}" ;;
esac
jq -n --arg url "$final" '{status: 200, ok: true, url: $url, redirected: true}'
EOF
	chmod +x "$FAKE_AX"

	export MODEL_RESOLVER="$FAKE_RESOLVER_DIR/resolve-model.sh"
	export AGY_BIN="$FAKE_AGY"
	export AX_BIN="$FAKE_AX"
	export FAKE_AGY_ARGS="$TEST_ROOT/agy-args.txt"
	export FAKE_AX_ARGS="$TEST_ROOT/ax-args.txt"
	rm -f "$OUTPUT_PATH" "$FAKE_AX_ARGS"
}

run_search() {
	run "$SCRIPT" --query "test query" --output "$OUTPUT_PATH"
}

@test "keeps cleaned direct URLs in order without invoking ax" {
	export FAKE_AGY_RESPONSE='Sources: https://example.com/a., https://example.com/b; https://example.com/a.'
	run_search
	[ "$status" -eq 0 ]
	[ "$(printf '%s\n' "$output")" = $'https://example.com/a\nhttps://example.com/b' ]
	jq -e '.candidates == ["https://example.com/a", "https://example.com/b"] and .model == "fake-light-model" and .query == "test query"' "$OUTPUT_PATH" >/dev/null
	rg -Fx -- '--model' "$FAKE_AGY_ARGS"
	rg -Fx -- 'fake-light-model' "$FAKE_AGY_ARGS"
	[ ! -e "$FAKE_AX_ARGS" ]
}

@test "resolves grounding redirects and deduplicates resolved URLs" {
	export FAKE_AGY_RESPONSE=$'- https://example.com/a\n- https://vertexaisearch.cloud.google.com/grounding-api-redirect/redirect-one\n- https://vertexaisearch.cloud.google.com/grounding-api-redirect/redirect-two'
	export FAKE_AX_REDIRECT_ONE='https://example.com/a'
	export FAKE_AX_REDIRECT_TWO='https://example.com/b'
	run_search
	[ "$status" -eq 0 ]
	[ "$(printf '%s\n' "$output")" = $'https://example.com/a\nhttps://example.com/b' ]
	[ "$(wc -l <"$FAKE_AX_ARGS")" -eq 2 ]
}

@test "drops unresolved redirects and counts them, failing without usable candidates" {
	export FAKE_AGY_RESPONSE='https://vertexaisearch.cloud.google.com/grounding-api-redirect/redirect-one'
	export FAKE_AX_FAIL_URL="$FAKE_AGY_RESPONSE"
	run_search
	[ "$status" -ne 0 ]
	[ ! -e "$OUTPUT_PATH" ]

	export FAKE_AX_EFFECTIVE='https://vertexaisearch.cloud.google.com/grounding-api-redirect/still-pending'
	export FAKE_AGY_RESPONSE="https://example.com/kept $FAKE_AX_FAIL_URL https://vertexaisearch.cloud.google.com/grounding-api-redirect/loop"
	run_search
	[ "$status" -eq 0 ]
	jq -e '.unresolved == 2 and .candidates == ["https://example.com/kept"]' "$OUTPUT_PATH" >/dev/null
}

@test "SEARCH_UNAVAILABLE fails without writing output" {
	export FAKE_AGY_RESPONSE='  SEARCH_UNAVAILABLE  '
	run_search
	[ "$status" -ne 0 ]
	[ ! -e "$OUTPUT_PATH" ]
}

@test "agy failure returns nonzero without writing output" {
	export FAKE_AGY_RESPONSE='https://example.com/a'
	export FAKE_AGY_EXIT=9
	run_search
	[ "$status" -ne 0 ]
	[ ! -e "$OUTPUT_PATH" ]
}

@test "preserves balanced parentheses and strips unmatched trailing punctuation" {
	export FAKE_AGY_RESPONSE='- [Guide](https://example.com/page_(2025)/guide) and (see https://example.com/x).'
	run_search
	[ "$status" -eq 0 ]
	[ "$(printf '%s\n' "$output")" = $'https://example.com/page_(2025)/guide\nhttps://example.com/x' ]
	jq -e '.candidates == ["https://example.com/page_(2025)/guide", "https://example.com/x"]' "$OUTPUT_PATH" >/dev/null
}

@test "host-less URL candidates fail without writing output" {
	export FAKE_AGY_RESPONSE='See https://... for details'
	run_search
	[ "$status" -ne 0 ]
	[ ! -e "$OUTPUT_PATH" ]
}

@test "output directory is rejected before invoking agy" {
	run "$SCRIPT" --query "test query" --output "$TEST_ROOT/out"
	[ "$status" -ne 0 ]
	[ ! -e "$FAKE_AGY_ARGS" ]
	[ -z "$(ls -A "$TEST_ROOT/out")" ]
}

@test "role without agy field fails before invoking agy" {
	jq 'del(.roles["research.agy"].agy)' "$FAKE_RESOLVER_DIR/model-roles.json" >"$TEST_ROOT/catalog.json"
	mv "$TEST_ROOT/catalog.json" "$FAKE_RESOLVER_DIR/model-roles.json"
	run_search
	[ "$status" -ne 0 ]
	[ ! -e "$FAKE_AGY_ARGS" ]
	[ ! -e "$OUTPUT_PATH" ]
}

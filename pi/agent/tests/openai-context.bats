#!/usr/bin/env bats

setup() {
	PI_BIN="$(command -v pi || true)"
	if [[ -z "$PI_BIN" ]]; then
		skip "pi is not installed"
	fi
	TEST_AGENT_DIR="$BATS_TEST_TMPDIR/agent"
	mkdir -p "$TEST_AGENT_DIR"
}

@test "cached future OpenAI Astra and Sol models and variants use 500K without changing Luna" {
	jq -n '{openai: {lastModified: 9999999999999, models: [
	  "gpt-99.4-astra", "gpt-99.4-astra-healthcare", "gpt-99.4-luna",
	  "gpt-99.4-sol", "gpt-99.4-sol-2025-01-01"
	] | map({id: ., name: ., type: "chat", api: "openai-responses", provider: "openai",
	  baseUrl: "https://api.openai.com/v1", reasoning: true, input: ["text"],
	  cost: {input: 0, output: 0, cacheRead: 0, cacheWrite: 0}, contextWindow: 272000, maxTokens: 64000})}}' \
		>"$TEST_AGENT_DIR/models-store.json"

	run env OPENAI_API_KEY=fixture "$PI_BIN" --offline --agent-dir "$TEST_AGENT_DIR" --no-extensions \
		-e "$BATS_TEST_DIRNAME/../extensions/openai-context.ts" --list-models gpt-99.4

	[ "$status" -eq 0 ]
	[ "$(awk '$1 == "openai" {print $2, $3, $4}' <<<"$output" | LC_ALL=C sort)" = 'gpt-99.4-astra 500K 64K
gpt-99.4-astra-healthcare 500K 64K
gpt-99.4-luna 272K 64K
gpt-99.4-sol 500K 64K
gpt-99.4-sol-2025-01-01 500K 64K' ]
}

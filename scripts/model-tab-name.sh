#!/usr/bin/env bash
# Short model name for Rex tab labels: openai/gpt-luna-latest:high -> luna
model_tab_name() {
	local name=${1##*/}
	name=${name%%:*}
	name=${name#gpt-}
	name=${name#claude-}
	printf '%s\n' "${name%-latest}"
}

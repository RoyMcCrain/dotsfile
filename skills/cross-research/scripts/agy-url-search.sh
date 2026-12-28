#!/usr/bin/env bash
set -euo pipefail

die() {
	printf '%s\n' "$1" >&2
	exit 1
}

usage() {
	cat <<'EOF'
Usage: agy-url-search.sh --query TEXT --output PATH
EOF
}

is_valid_url() {
	[[ "$1" =~ ^https?://[A-Za-z0-9] ]]
}

resolve_role() {
	local role="$1"
	local resolver="${MODEL_RESOLVER:-${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}/resolve-model.sh}"
	resolver="${resolver/#\~/$HOME}"
	[[ -x "$resolver" ]] || die "model resolver not found: $resolver"
	"$resolver" --field agy "$role"
}

parse_args() {
	query=''
	output=''
	while (($# > 0)); do
		case "$1" in
		--query | --output)
			local option="$1"
			shift
			[[ $# -gt 0 && -n "$1" ]] || {
				usage >&2
				exit 1
			}
			if [[ "$option" == --query ]]; then
				query=$1
			else
				output=$1
			fi
			;;
		-h | --help)
			usage
			exit 0
			;;
		*)
			usage >&2
			exit 1
			;;
		esac
		shift
	done
	[[ -n "$query" ]] || die "missing required argument: --query"
	[[ -n "$output" ]] || die "missing required argument: --output"
	[[ -d "$(dirname "$output")" ]] || die "output parent directory does not exist"
	[[ ! -d "$output" ]] || die "output path is a directory"
}

main() {
	parse_args "$@"
	if [[ "${PI_REX_TASK_TABS:-0}" == 1 && -n "${REX_BLOCK:-}" && -z "${BATS_TEST_TMPDIR:-}" ]] && command -v bun >/dev/null 2>&1 && command -v rex >/dev/null 2>&1; then
		local script_dir helper
		script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
		helper=$(cd "$script_dir/../../../scripts" && pwd -P)/rex_task_tab.ts
		exec bun --config=/dev/null --no-env-file --no-install run "$helper" --label 'Web検索｜agy' -- "$BASH" "$script_dir/agy-url-search.sh" "$@"
	fi

	local model timeout prompt response trimmed temp_file='' url effective
	model=$(resolve_role research.agy) || die "failed to resolve research.agy model"
	[[ -n "$model" ]] || die "research.agy resolved to empty model id"
	[[ "$model" =~ ^[A-Za-z0-9._-]+$ ]] || die "invalid agy model id"
	timeout="${AGY_SEARCH_TIMEOUT:-180}"
	[[ "$timeout" =~ ^[0-9]+$ ]] || die "AGY_SEARCH_TIMEOUT must be an integer"
	prompt="You are a URL-candidate finder. Use your Web search tool (at most 3 searches) and return candidate source URLs for the question below. Output only a Markdown list, one line per candidate: \"- <URL> — <page title or one-line reason>\". Copy each URL exactly as the search tool returned it, including vertexaisearch.cloud.google.com redirect links; never invent, guess, or rewrite a URL. Prefer official first-party sources. Do not answer the question itself and do not modify any files. If Web search is unavailable, answer only SEARCH_UNAVAILABLE. Question: $query"
	if ! response=$("${AGY_BIN:-agy}" --model "$model" --print-timeout "${timeout}s" -p "$prompt"); then
		die "agy search failed"
	fi
	trimmed="$(printf '%s' "$response" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
	[[ "$trimmed" != SEARCH_UNAVAILABLE ]] || die "agy Web search unavailable"

	local -a extracted=() candidates=() final=()
	local remaining="$response" match
	local url_pattern='https?://[^][:space:]<>'
	url_pattern+='"'
	url_pattern+="'"
	url_pattern+='`]+'
	while [[ "$remaining" =~ $url_pattern ]]; do
		match="${BASH_REMATCH[0]}"
		remaining="${remaining#*"$match"}"
		while :; do
			case "$match" in
			*. | *, | *\; | *:) match="${match%?}" ;;
			*\))
				local opening closing
				opening="$(printf '%s' "$match" | tr -cd '(' | wc -c)"
				closing="$(printf '%s' "$match" | tr -cd ')' | wc -c)"
				if ((closing > opening)); then
					match="${match%?}"
				else
					break
				fi
				;;
			*) break ;;
			esac
		done
		if is_valid_url "$match"; then
			local duplicate=0 previous
			for previous in "${extracted[@]}"; do
				if [[ "$previous" == "$match" ]]; then
					duplicate=1
					break
				fi
			done
			if ((duplicate == 0)); then
				extracted+=("$match")
				((${#extracted[@]} < 15)) || break
			fi
		fi
	done
	local unresolved=0
	for url in "${extracted[@]}"; do
		if [[ "$url" == https://vertexaisearch.cloud.google.com/grounding-api-redirect/* ]]; then
			if ! effective=$("${AX_BIN:-ax}" "$url" -I -m 15 2>/dev/null | jq -er '.url // empty') || [[ "$effective" == https://vertexaisearch.cloud.google.com/* ]] || ! is_valid_url "$effective"; then
				((unresolved += 1))
				continue
			fi
			candidates+=("$effective")
		elif is_valid_url "$url"; then
			candidates+=("$url")
		fi
	done
	for url in "${candidates[@]}"; do
		local seen=0 existing
		for existing in "${final[@]}"; do
			if [[ "$existing" == "$url" ]]; then
				seen=1
				break
			fi
		done
		((seen == 0)) && final+=("$url")
	done
	((${#final[@]} > 0)) || die "agy search returned no usable URLs"

	temp_file=$(mktemp "$(dirname "$output")/.agy-url-search.XXXXXX")
	trap '[[ -z "${temp_file:-}" ]] || rm -f -- "$temp_file"' EXIT
	jq -n \
		--arg query "$query" \
		--arg model "$model" \
		--arg raw_response "$response" \
		--argjson unresolved "$unresolved" \
		'{query: $query, model: $model, candidates: $ARGS.positional, unresolved: $unresolved, raw_response: $raw_response}' \
		--args -- "${final[@]}" >"$temp_file"
	mv -- "$temp_file" "$output"
	trap - EXIT
	printf '%s\n' "${final[@]}"
}

main "$@"

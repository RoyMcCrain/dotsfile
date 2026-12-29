#!/usr/bin/env bash
# Query xAI Grok with the web_search or x_search tool; save raw JSON and print a normalized summary.
set -euo pipefail

readonly TIMEOUT_SECONDS=300

die() {
	printf '%s\n' "$1" >&2
	exit 1
}

usage() {
	cat <<'EOF'
Usage: grok-x-search.sh [--mode web|x] --query TEXT --output PATH
  --mode MODE  Search mode: web or x (default: x)
EOF
}

resolve_role() {
	local role="$1"
	local resolver="${MODEL_RESOLVER:-${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}/resolve-model.sh}"
	resolver="${resolver/#\~/$HOME}"
	[[ -x "$resolver" ]] || die "model resolver not found: $resolver"
	"$resolver" "$role"
}

get_bearer_token() {
	if [[ -n "${XAI_API_KEY:-}" ]]; then
		printf '%s' "$XAI_API_KEY"
		return 0
	fi

	local pi_bin="${PI_BIN:-pi}"
	local token
	if ! token=$("$pi_bin" auth print-bearer-token --provider xai 2>/dev/null); then
		die "failed to obtain xAI bearer token"
	fi
	[[ -n "$token" ]] || die "empty xAI bearer token"
	printf '%s' "$token"
}

parse_args() {
	mode='x'
	query=''
	output=''
	while (($# > 0)); do
		case "$1" in
		--mode)
			shift
			[[ $# -gt 0 && -n "$1" ]] || die "missing value for --mode (expected web or x)"
			mode=$1
			[[ "$mode" == web || "$mode" == x ]] || die "invalid --mode: $mode (expected web or x)"
			;;
		--query)
			shift
			[[ $# -gt 0 ]] || {
				usage >&2
				exit 1
			}
			query=$1
			;;
		--output)
			shift
			[[ $# -gt 0 ]] || {
				usage >&2
				exit 1
			}
			output=$1
			;;
		-h | --help)
			usage
			exit 0
			;;
		*)
			die "unknown argument: $1"
			;;
		esac
		shift
	done

	[[ -n "$query" ]] || die "missing required argument: --query"
	[[ -n "$output" ]] || die "missing required argument: --output"
}

# curl, not ax: the bearer token goes in via `--config -` (stdin) so it never
# appears in process argv. ax only accepts headers as `-H` arguments.
fetch_response() {
	local token="$1"
	local payload="$2"
	local output_path="$3"
	local curl_bin="${CURL_BIN:-curl}"
	local url="${XAI_RESPONSES_URL:-https://api.x.ai/v1/responses}"
	local http_code curl_status=0

	mkdir -p "$(dirname "$output_path")"

	http_code=$(
		"$curl_bin" -sS --max-time "$TIMEOUT_SECONDS" -w '%{http_code}' -o "$output_path" --config - -d "$payload" <<EOF
header = "Authorization: Bearer ${token}"
header = "Content-Type: application/json"
url = "${url}"
request = POST
EOF
	) || curl_status=$?

	# curl exits with 28 when --max-time is reached.
	((curl_status != 28)) || die "xAI search timed out after ${TIMEOUT_SECONDS} seconds"
	((curl_status == 0)) || die "curl transport failed"

	printf '%s' "$http_code"
}

validate_response() {
	local output_path="$1"
	local http_code="$2"

	if [[ ! "$http_code" =~ ^2[0-9]{2}$ ]]; then
		die "xAI responses API returned HTTP ${http_code}"
	fi

	if ! jq -e . "$output_path" >/dev/null 2>&1; then
		die "xAI responses API returned malformed JSON"
	fi

	if jq -e 'has("error") and .error != null' "$output_path" >/dev/null 2>&1; then
		die "xAI responses API returned an error"
	fi
}

print_normalized() {
	local output_path="$1"
	jq -r '
		. as $root
		| [$root.output[]?.content[]? | select(.type == "output_text") | .text]
		| join("\n") as $text
		| (
			[
				($root.output[]?.content[]?.annotations[]? | select(.type == "url_citation") | .url),
				($root.citations[]? // empty)
			]
			| map(select(. != null and . != ""))
			| unique
		) as $cites
		| if ($text | length) > 0 then $text else empty end,
		(if ($cites | length) > 0 then "Citations:" else empty end),
		$cites[]
	' "$output_path"
}

main() {
	parse_args "$@"
	if [[ "$mode" == web && "${PI_REX_TASK_TABS:-0}" == 1 && -n "${REX_BLOCK:-}" && -z "${BATS_TEST_TMPDIR:-}" ]] && command -v bun >/dev/null 2>&1 && command -v rex >/dev/null 2>&1; then
		local script_dir helper
		script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
		helper=$(cd "$script_dir/../../../scripts" && pwd -P)/rex_task_tab.ts
		exec bun --config=/dev/null --no-env-file --no-install run "$helper" --label 'Web検索｜Grok' -- "$BASH" "$script_dir/grok-x-search.sh" "$@"
	fi

	local resolved api_model token payload http_code search_prompt search_tool
	resolved=$(resolve_role research.xai) || exit 1
	[[ -n "$resolved" ]] || die "research.xai resolved to empty model id"
	[[ "$resolved" == xai/* ]] || die "research.xai must resolve to xai/* model, got: $resolved"
	api_model="${resolved#xai/}"

	token=$(get_bearer_token)
	if [[ "$mode" == web ]]; then
		search_prompt='Search the Web, prioritizing official first-party sources. Provide source URLs and distinguish verified facts from inference; do not treat uncited claims or rumors as established facts.'
		search_tool='web_search'
	else
		search_prompt='Search X for relevant first-party announcements and public discussion. Distinguish official posts from general reactions and cite the X posts used.'
		search_tool='x_search'
	fi
	payload=$(jq -n \
		--arg model "$api_model" \
		--arg query "$query" \
		--arg prompt "$search_prompt" \
		--arg tool "$search_tool" \
		'{
			model: $model,
			input: ($prompt + "\n\nResearch question:\n" + $query),
			tools: [{type: $tool}]
		}')

	http_code=$(fetch_response "$token" "$payload" "$output")
	validate_response "$output" "$http_code"
	print_normalized "$output"
}

main "$@"

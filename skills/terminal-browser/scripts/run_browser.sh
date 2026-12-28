#!/usr/bin/env bash
# Run one isolated Pi headless browser check on a loopback origin through terminal-browser.
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$(realpath "${BASH_SOURCE[0]}")")" && pwd -P)
SKILL_DIR=$(cd "$SCRIPT_DIR/.." && pwd -P)
REPO_DIR=$(cd "$SCRIPT_DIR/../../.." && pwd -P)
readonly SCRIPT_DIR SKILL_DIR REPO_DIR
readonly SYSTEM_PROMPT="$SKILL_DIR/references/browser-agent.md"
readonly EXTENSION="$REPO_DIR/pi/agent/browser/browser-tool.ts"
readonly EVENTS_HELPER="$REPO_DIR/skills/impl/scripts/run_impl_events.ts"
readonly JAPANESE_RULES="$REPO_DIR/agents/rules/japanese-writing.md"
readonly KEY_PATTERN='^[0-9]+-[0-9]+$'
readonly ROLE_PATTERN='^browser\.[a-z]+$'
readonly ORIGIN_PATTERN='^https?://(localhost|127\.0\.0\.1|\[::1\]|[A-Za-z0-9-]+\.localhost)(:[0-9]{1,5})?$'
readonly ACTIONS_PATTERN='^[1-9][0-9]{0,3}$'
readonly INSTRUCTION='Execute the task steps with the browser tool only.'

key=''
origin=''
prompt=''
out_dir=''
role='browser.default'
max_actions='60'
invocation_pwd=$PWD
temp_config_dir=''
runs_root=''
provider_args=()

die() {
	printf '%s\n' "$1" >&2
	exit "${2:-1}"
}

usage() {
	cat >&2 <<'EOF'
Usage: run_browser.sh --key KEY --origin ORIGIN --prompt PATH --out DIR [--role ROLE] [--max-actions N]

Runs one isolated Pi headless browser check on a loopback origin through terminal-browser.
Default role is browser.default (a browser.* role), and the default action limit is 60.
EOF
	exit 1
}

set_option() {
	case "$1" in
	--key) key=$2 ;;
	--origin) origin=$2 ;;
	--prompt) prompt=$2 ;;
	--out) out_dir=$2 ;;
	--role) role=$2 ;;
	--max-actions) max_actions=$2 ;;
	esac
}

parse_args() {
	while (($# > 0)); do
		case "$1" in
		--key | --origin | --prompt | --out | --role | --max-actions)
			(($# >= 2)) || usage
			set_option "$1" "$2"
			shift
			;;
		-h | --help) usage ;;
		*) die "unknown argument: $1" ;;
		esac
		shift
	done
}

require_tools() {
	local tool
	for tool in bun jq terminal-browser; do
		command -v "$tool" >/dev/null 2>&1 || die "$tool is required"
	done
	[[ -f "$EVENTS_HELPER" ]] || die "events helper not found: $EVENTS_HELPER"
}

validate_inputs() {
	[[ "$key" =~ $KEY_PATTERN ]] || die "invalid browser key (expected N-N): $key"
	[[ "$origin" =~ $ORIGIN_PATTERN ]] || die "origin must be a loopback http(s) origin without a path, such as http://localhost:3000"
	# Browsers report origins without the default port and in lowercase.
	origin=$(bun --config=/dev/null --no-env-file -e 'console.log(new URL(process.argv[1]).origin)' "$origin") ||
		die "invalid origin"
	[[ "$role" =~ $ROLE_PATTERN ]] || die "role must be a browser.* role: $role"
	[[ "$max_actions" =~ $ACTIONS_PATTERN ]] || die "--max-actions must be an integer from 1 to 9999: $max_actions"
}

absolute_path() {
	case "$1" in
	/*) printf '%s\n' "$1" ;;
	*) printf '%s/%s\n' "$invocation_pwd" "$1" ;;
	esac
}

# Accepts the active tab on the origin itself, or a path, query, or fragment after it.
is_on_origin() {
	case "$1" in
	"$origin" | "$origin"/* | "$origin"[?#]*) return 0 ;;
	*) return 1 ;;
	esac
}

verify_browser() {
	local json urls url
	json=$(terminal-browser ls --all --json) || die "failed to list terminal-browser browsers"
	urls=$(jq -r --arg key "$key" \
		'.browsers[] | select(.key == $key) | .tabs[] | select(.active) | .url' <<<"$json") ||
		die "failed to read terminal-browser browsers"
	[[ -n "$urls" ]] || die "browser key not found or has no active tab: $key"
	while IFS= read -r url; do
		is_on_origin "$url" || die "active tab is outside the allowed origin $origin; use goto with a path on it"
	done <<<"$urls"
}

read_prompt() {
	prompt=$(realpath "$(absolute_path "$prompt")") || die "prompt not found"
	[[ -f "$prompt" && -r "$prompt" && -s "$prompt" ]] || die "prompt is missing, unreadable, or empty: $prompt"
}

resolve_model() {
	local resolver resolved
	resolver=$(absolute_path "${MODEL_RESOLVER:-${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}/resolve-model.sh}")
	[[ -x "$resolver" ]] || die "model resolver not found: $resolver"
	resolved=$("$resolver" --field pi "$role") || die "failed to resolve role: $role"
	[[ -n "$resolved" && "$resolved" != *[[:space:]]* ]] || die "invalid model for role $role: $resolved"
	printf '%s\n' "$resolved"
}

resolve_pi_bin() {
	local bin=${PI_BROWSER_BIN:-pi}
	command -v "$bin" >/dev/null 2>&1 || die "pi binary not found or not executable: $bin"
	printf '%s\n' "$bin"
}

source_agent_dir() {
	local dir
	dir=$(absolute_path "${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}")
	[[ -d "$dir" ]] || die "agent config directory not found: $dir"
	(cd "$dir" && pwd -P)
}

prepare_out_dir() {
	out_dir=$(absolute_path "$out_dir")
	(umask 077 && mkdir -p -- "$out_dir") || die "failed to create output directory: $out_dir"
}

prepare_runs_root() {
	local root
	root=$(absolute_path "${BROWSER_RUNS_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/browser-delegate/runs}")
	mkdir -p -- "$root" || die "failed to create runs directory: $root"
	printf '%s\n' "$root"
}

# shellcheck disable=SC2329 # Invoked by the EXIT trap.
cleanup_temp_config() {
	[[ -n "$temp_config_dir" && -d "$temp_config_dir" ]] || return 0
	# rm removes symlinks themselves, so the real auth.json and models.json stay intact.
	rm -f -- "$temp_config_dir/settings.json" "$temp_config_dir/auth.json" \
		"$temp_config_dir/models.json" "$temp_config_dir/models-store.json" || true
	rmdir -- "$temp_config_dir" 2>/dev/null || printf '%s\n' "run_browser.sh: warning: could not remove temp config directory: $temp_config_dir" >&2
}

link_if_present() {
	if [[ -f "$1" ]]; then
		ln -s "$1" "$2"
	fi
}

create_temp_config() {
	local source=$1
	temp_config_dir=$(mktemp -d "${TMPDIR:-/tmp}/pi-browser-config-XXXXXX")
	temp_config_dir=$(cd "$temp_config_dir" && pwd -P)
	chmod 700 "$temp_config_dir"
	trap cleanup_temp_config EXIT
	cat >"$temp_config_dir/settings.json" <<'EOF'
{"defaultProjectTrust":"never","enableInstallTelemetry":false}
EOF
	link_if_present "$source/auth.json" "$temp_config_dir/auth.json"
	link_if_present "$source/models.json" "$temp_config_dir/models.json"
	# The offline child cannot discover models, so *-latest needs this catalog. Copy it because Pi may rewrite it.
	if [[ -f "$source/models-store.json" ]]; then
		cp -- "$source/models-store.json" "$temp_config_dir/models-store.json"
	fi
}

add_extension_file() {
	[[ -f "$1" ]] || die "extension not found: $1"
	provider_args+=(-e "$1")
}

add_provider_extensions() {
	local model=$1 agent_dir=$2 claude_dir
	if [[ "$model" == claude-code/* ]]; then
		claude_dir=$(absolute_path "${PI_CLAUDE_CODE_EXTENSION:-$agent_dir/git/github.com/earendil-works/pi-claude-code}")
		[[ -d "$claude_dir" ]] || die "pi-claude-code extension not found: $claude_dir (run: pi update --extensions)"
		provider_args+=(-e "$claude_dir")
		if [[ "$model" =~ ^claude-code/claude-[a-z]+-latest(:[^:]+)?$ ]]; then
			add_extension_file "$agent_dir/extensions/claude-latest.ts"
		fi
		export PI_CLAUDE_CODE_ALLOW_USAGE_CREDITS=0
	elif [[ "$model" =~ ^openai/gpt-[a-z]+-latest(:[^:]+)?$ ]]; then
		add_extension_file "$agent_dir/extensions/openai-latest.ts"
	fi
}

run_pi() {
	local model=$1 pi_bin=$2 status=0
	local -a pi_command
	export PI_CODING_AGENT_DIR="$temp_config_dir" PI_OFFLINE=1 PI_SKIP_VERSION_CHECK=1 PI_TELEMETRY=0
	export BROWSER_DELEGATE_KEY="$key" BROWSER_DELEGATE_ORIGIN="$origin"
	export BROWSER_DELEGATE_OUT="$out_dir" BROWSER_DELEGATE_MAX_ACTIONS="$max_actions"
	pi_command=("$pi_bin" -p --mode json --model "$model" --system-prompt "$SYSTEM_PROMPT"
		--append-system-prompt "$JAPANESE_RULES"
		--no-session --no-skills --no-prompt-templates --no-context-files --no-extensions --no-mcp --no-approve
		--no-builtin-tools -e "$EXTENSION" ${provider_args[@]+"${provider_args[@]}"} "@$prompt" "$INSTRUCTION")
	set +e
	bun --config=/dev/null --no-env-file --no-install run "$EVENTS_HELPER" \
		--runs-root "$runs_root" \
		--role "$role" \
		--model "$model" \
		--prompt-path "$prompt" \
		--system-prompt-path "$SYSTEM_PROMPT" \
		--repository-path "$PWD" \
		-- "${pi_command[@]}"
	status=$?
	set -e
	exit "$status"
}

main() {
	local agent_dir model pi_bin
	parse_args "$@"
	[[ -n "$key" && -n "$origin" && -n "$prompt" && -n "$out_dir" ]] || usage
	require_tools
	validate_inputs
	read_prompt
	verify_browser
	agent_dir=$(source_agent_dir)
	model=$(resolve_model)
	pi_bin=$(resolve_pi_bin)
	add_provider_extensions "$model" "$agent_dir"
	prepare_out_dir
	runs_root=$(prepare_runs_root)
	create_temp_config "$agent_dir"
	run_pi "$model" "$pi_bin"
}

main "$@"

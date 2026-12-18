#!/bin/bash
# 危険なコマンドをブロック

input=$(cat)
tool_name=$(printf '%s' "$input" | jq -r '.tool_name // "Bash"')
command=$(printf '%s' "$input" | jq -r '.tool_input.command // ""')
hook_cwd=$(printf '%s' "$input" | jq -r '.cwd // ""')
file_path=$(printf '%s' "$input" | jq -r '.tool_input.file_path // ""')
search_path=$(printf '%s' "$input" | jq -r '.tool_input.path // ""')
search_pattern=$(printf '%s' "$input" | jq -r '.tool_input.pattern // ""')
search_glob=$(printf '%s' "$input" | jq -r '.tool_input.glob // ""')
block_msg='{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"mainへのpushはClaude内では実行禁止です。手動で実行してください。"}}'

# jj git push: 引数なし or -b main を拒否
if printf '%s' "$command" | rg -q 'jj git push.*-b\s+main|jj git push\s*(;|&&|\||$)'; then
	echo "$block_msg"
	exit 0
fi

# git push: 引数なし or main指定を拒否
if printf '%s' "$command" | rg -q 'git push\s+\S+\s+main|git push\s*(;|&&|\||$)'; then
	echo "$block_msg"
	exit 0
fi

secret_block_msg='{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"秘密ファイルの読み取りは禁止です。値は1Password等で管理されています。"}}'
# A sample exemption applies only to the final path component. Env-like parents and
# private-key suffixes remain protected.
resolve_existing_path() {
	local path="$1" expanded resolved
	expanded="$path"
	# shellcheck disable=SC2016,SC2088 # 展開前の literal な home 表記を判定する
	case "$expanded" in
	'~') expanded="$HOME" ;;
	'~/'*) expanded="$HOME/${expanded:2}" ;;
	'$HOME') expanded="$HOME" ;;
	'$HOME/'*) expanded="$HOME/${expanded:6}" ;;
	'${HOME}') expanded="$HOME" ;;
	'${HOME}/'*) expanded="$HOME/${expanded:8}" ;;
	esac
	if [[ "$expanded" != /* ]]; then
		if [[ -n "$hook_cwd" ]]; then
			expanded="$hook_cwd/$expanded"
		else
			expanded="./$expanded"
		fi
	fi
	if [[ -e "$expanded" || -L "$expanded" ]] && command -v realpath >/dev/null 2>&1; then
		resolved=$(realpath "$expanded" 2>/dev/null) || resolved=""
		if [[ -n "$resolved" ]]; then
			printf '%s' "$resolved"
			return 0
		fi
	fi
	printf '%s' "$path"
}

normalize_path_components() {
	local input="$1" part
	local -a parts=() normalized_parts=()
	IFS='/' read -r -a parts <<<"$input"
	for part in "${parts[@]}"; do
		case "$part" in
		"" | .) ;;
		..)
			if ((${#normalized_parts[@]})); then unset 'normalized_parts[${#normalized_parts[@]}-1]'; fi
			;;
		*) normalized_parts+=("$part") ;;
		esac
	done
	if ((${#normalized_parts[@]})); then printf '/%s' "${normalized_parts[@]}"; fi
}

inspect_secret_path() {
	local path="$1" lower basename parents
	lower=$(printf '%s' "$path" | tr '[:upper:]' '[:lower:]')
	lower="${lower//\\/}"
	lower=$(normalize_path_components "$lower")
	basename="${lower##*/}"
	parents=""
	if [[ "$lower" == */* ]]; then parents="${lower%/*}"; fi
	if printf '%s' "$lower" | rg -q '(^|/)\.pi/agent/auth\.json|(^|/)\.ssh(/|$)|(^|/)\.config/gh(/|$)|(^|/)etc/samba/creds-nas'; then
		return 0
	fi
	if [[ "$basename" == .env.example || "$basename" == .env.example.* ]]; then
		if [[ "$basename" == *.pem || "$basename" == *.key || "$basename" == *.p12 || "$basename" == *.pfx ]]; then
			return 0
		fi
		if printf '%s' "$parents" | rg -q '(^|/)(\.env[^/]*|\.envrc|credentials[^/]*|secrets[^/]*)(/|$)'; then return 0; fi
		return 1
	fi
	printf '%s' "$lower" | rg -q '(^|/)(\.env[^/]*|\.envrc|credentials[^/]*|secrets[^/]*)(/|$)|\.(pem|key|p12|pfx)(/|$|[*?])'
}

protected_secret_path() {
	local path="$1" resolved_path
	if [[ -z "$path" ]]; then return 1; fi
	if [[ "$path" == *$'\n'* || "$path" == *$'\r'* ]]; then return 0; fi
	if inspect_secret_path "$path"; then return 0; fi
	resolved_path=$(resolve_existing_path "$path")
	if [[ "$resolved_path" == *$'\n'* || "$resolved_path" == *$'\r'* ]]; then return 0; fi
	if [[ "$resolved_path" != "$path" ]] && inspect_secret_path "$resolved_path"; then return 0; fi
	return 1
}

if [[ "$tool_name" == Read ]]; then
	if protected_secret_path "$file_path"; then
		echo "$secret_block_msg"
		exit 0
	fi
elif [[ "$tool_name" == Grep ]]; then
	for target in "$search_path" "$search_glob"; do
		if [[ -n "$target" ]] && protected_secret_path "$target"; then
			echo "$secret_block_msg"
			exit 0
		fi
	done
elif [[ "$tool_name" == Glob ]]; then
	for target in "$search_path" "$search_pattern"; do
		if [[ -n "$target" ]] && protected_secret_path "$target"; then
			echo "$secret_block_msg"
			exit 0
		fi
	done
elif [[ "$tool_name" == Bash ]]; then
	while IFS= read -r token; do
		if [[ "$token" == --*=* ]]; then token="${token#*=}"; fi
		if [[ "$token" == *=* ]] && protected_secret_path "${token#*=}"; then
			echo "$secret_block_msg"
			exit 0
		fi
		if protected_secret_path "$token"; then
			echo "$secret_block_msg"
			exit 0
		fi
	done < <(printf '%s' "$command" | rg -o '[^[:space:]"\x27;&|<>]+' || true)
fi

# 出力なし = 許可
exit 0

#!/bin/bash
# 危険なコマンドをブロック

shopt -s nocasematch

input=$(cat)
tool_name=$(printf '%s' "$input" | jq -r '.tool_name // "Bash"')
command=$(printf '%s' "$input" | jq -r '.tool_input.command // ""')
file_path=$(printf '%s' "$input" | jq -r '.tool_input.file_path // ""')
search_path=$(printf '%s' "$input" | jq -r '.tool_input.path // ""')
search_pattern=$(printf '%s' "$input" | jq -r '.tool_input.pattern // ""')
search_glob=$(printf '%s' "$input" | jq -r '.tool_input.glob // ""')
hook_cwd=$(printf '%s' "$input" | jq -r '.cwd // ""')
secret_block_msg='{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"秘密ファイルの読み取りは禁止です。値は1Password等で管理されています。"}}'
# 相対パスは Claude 側の cwd を基準に解決する。cwd へ入れない場合は fail-closed にする
if [[ -n "$hook_cwd" && -d "$hook_cwd" ]]; then
	if ! cd -- "$hook_cwd" 2>/dev/null; then
		echo "$secret_block_msg"
		exit 0
	fi
fi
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

# POSIX ERE。[[ =~ ]] で使う。大文字小文字は nocasematch で区別しない
FIXED_SECRET_RE='(^|/)\.pi/agent/auth\.json|(^|/)\.ssh(/|$)|(^|/)\.config/gh(/|$)|(^|/)etc/samba/creds-nas'
GENERIC_SECRET_RE='(^|/)(\.env[^/]*|\.envrc|credentials[^/]*|secrets[^/]*)(/|$)|\.(pem|key|p12|pfx)(/|$|[*?])'
ENV_PARENT_RE='(^|/)(\.env[^/]*|\.envrc|credentials[^/]*|secrets[^/]*)(/|$)'
READER_RE='(^|[^A-Za-z0-9_./-])(cat|head|tail|less|more|grep|rg|sed|awk|jq|diff|od|xxd|strings|base64|bat|nl|tac)([^A-Za-z0-9_]|$)'

deny_secret() {
	echo "$secret_block_msg"
	exit 0
}

# home 表記を展開し、結果を REPLY に入れる
expand_home() {
	REPLY="$1"
	# shellcheck disable=SC2016,SC2088 # 展開前の literal な home 表記を判定する
	case "$1" in
	'~') REPLY="$HOME" ;;
	'~/'*) REPLY="$HOME/${1:2}" ;;
	'$HOME') REPLY="$HOME" ;;
	'$HOME/'*) REPLY="$HOME/${1:6}" ;;
	'${HOME}') REPLY="$HOME" ;;
	'${HOME}/'*) REPLY="$HOME/${1:8}" ;;
	esac
}

# 「.」と「..」を解決して REPLY に入れる
normalize_path_components() {
	local part
	local -a parts=() normalized=()
	IFS='/' read -r -a parts <<<"$1"
	for part in "${parts[@]}"; do
		case "$part" in
		"" | .) ;;
		..)
			if ((${#normalized[@]})); then unset 'normalized[${#normalized[@]}-1]'; fi
			;;
		*) normalized+=("$part") ;;
		esac
	done
	REPLY=""
	for part in "${normalized[@]}"; do REPLY+="/$part"; done
}

# 文字列だけで判定する。$1 は正規化済みパス
is_fixed_secret_path() {
	[[ "$1" =~ $FIXED_SECRET_RE ]]
}

is_generic_secret_path() {
	local path="$1" basename parents=""
	basename="${path##*/}"
	if [[ "$path" == */* ]]; then parents="${path%/*}"; fi
	# A sample exemption applies only to the final path component. Env-like parents and
	# private-key suffixes remain protected.
	if [[ "$basename" == .env.example || "$basename" == .env.example.* ]]; then
		if [[ "$basename" == *.pem || "$basename" == *.key || "$basename" == *.p12 || "$basename" == *.pfx ]]; then
			return 0
		fi
		[[ "$parents" =~ $ENV_PARENT_RE ]]
		return
	fi
	[[ "$path" =~ $GENERIC_SECRET_RE ]]
}

# 1 つの形式のパス ($1) を判定する。$2 が all なら汎用名も判定し、fixed なら固定の場所のみ判定する
check_path_form() {
	normalize_path_components "${1//\\/}"
	if is_fixed_secret_path "$REPLY"; then return 0; fi
	[[ "$2" == all ]] && is_generic_secret_path "$REPLY"
}

# 存在するパスの realpath を REPLY に入れる。失敗時は空
resolve_real_path() {
	REPLY=$(realpath -- "$1" 2>/dev/null) || REPLY=""
}

# 生のパス ($1) が秘密ファイルか判定する。未解決の形式と realpath の両方を見る
# $2: all (固定と汎用) / fixed (固定の場所のみ)
path_is_secret() {
	local raw="$1" mode="$2" expanded
	if [[ -z "$raw" ]]; then return 1; fi
	expand_home "$raw"
	expanded="$REPLY"
	if [[ "$expanded" == *$'\n'* || "$expanded" == *$'\r'* ]]; then return 0; fi
	if check_path_form "$expanded" "$mode"; then return 0; fi
	if [[ -e "$expanded" || -L "$expanded" ]]; then
		resolve_real_path "$expanded"
		if [[ "$REPLY" == *$'\n'* || "$REPLY" == *$'\r'* ]]; then return 0; fi
		if [[ -n "$REPLY" ]] && check_path_form "$REPLY" "$mode"; then return 0; fi
	fi
	return 1
}

# Bash のトークン ($1) を判定する。汎用名は読み取りコマンド、スラッシュ、存在のいずれかがあるときだけ見る
bash_token_is_secret() {
	local token="$1" mode=fixed
	expand_home "$token"
	if [[ "$HAS_READER" == 1 || "$REPLY" == */* || -e "$REPLY" || -L "$REPLY" ]]; then mode=all; fi
	path_is_secret "$token" "$mode"
}

# Grep/Glob の検索パス ($1) と相対パターン ($2) を判定する
check_search() {
	local path="$1" name="$2"
	if path_is_secret "$path" all || path_is_secret "$name" all; then deny_secret; fi
	if [[ -n "$path" && -n "$name" && "$name" != /* ]] && path_is_secret "$path/$name" all; then deny_secret; fi
}

# クォートを考慮して shell token に分割する。完全な shell parser ではないが、
# 空白を含む quoted filename は 1 つの token として保持する。
tokenize_command() {
	local input="$1" ch token="" quote="" token_seen=0 escaped=0 i
	for ((i = 0; i < ${#input}; i++)); do
		ch="${input:i:1}"
		if ((escaped)); then
			token+="$ch"
			token_seen=1
			escaped=0
			continue
		fi
		if [[ "$quote" == single ]]; then
			if [[ "$ch" == "'" ]]; then
				quote=""
			else
				token+="$ch"
				token_seen=1
			fi
			continue
		fi
		if [[ "$ch" == "\\" ]]; then
			escaped=1
			continue
		fi
		if [[ "$quote" == double ]]; then
			if [[ "$ch" == '"' ]]; then
				quote=""
			else
				token+="$ch"
				token_seen=1
			fi
			continue
		fi
		case "$ch" in
		"'")
			quote=single
			token_seen=1
			;;
		'"')
			quote=double
			token_seen=1
			;;
		[[:space:]] | ';' | '&' | '|' | '<' | '>')
			if ((token_seen)); then printf '%s\n' "$token"; fi
			token=""
			token_seen=0
			;;
		*)
			token+="$ch"
			token_seen=1
			;;
		esac
	done
	if ((token_seen)); then printf '%s\n' "$token"; fi
}

# token 内に残った引用符付き文字列を取り出す。python/node などのコード内にある
# 相対パス (".env" など) を shell token とは別に検査するため。
quoted_segments() {
	local input="$1" ch quote="" segment="" active=0 escaped=0 i
	for ((i = 0; i < ${#input}; i++)); do
		ch="${input:i:1}"
		if ((escaped)); then
			if ((active)); then segment+="$ch"; fi
			escaped=0
			continue
		fi
		if ((active)); then
			if [[ "$ch" == "$quote" ]]; then
				printf '%s\n' "$segment"
				segment=""
				active=0
			elif [[ "$ch" == "\\" ]]; then
				escaped=1
			else
				segment+="$ch"
			fi
			continue
		fi
		case "$ch" in
		"'")
			quote="$ch"
			active=1
			;;
		'"')
			quote="$ch"
			active=1
			;;
		esac
	done
}

# 静的な文字列照合によるベストエフォートの判定。次は検出できない:
# ワイルドカードで保護対象名になるパス (*.p?m, **/.e*)、保護対象の親ディレクトリの検索、
# cd 後の相対パス、実行時に組み立てるパス
if [[ "$tool_name" == Read ]]; then
	if path_is_secret "$file_path" all; then deny_secret; fi
elif [[ "$tool_name" == Grep ]]; then
	check_search "$search_path" "$search_glob"
elif [[ "$tool_name" == Glob ]]; then
	check_search "$search_path" "$search_pattern"
elif [[ "$tool_name" == Bash ]]; then
	HAS_READER=0
	if [[ "$command" =~ $READER_RE ]]; then HAS_READER=1; fi
	while IFS= read -r token; do
		if [[ "$token" == --*=* ]]; then token="${token#*=}"; fi
		if [[ "$token" == *=* ]] && bash_token_is_secret "${token#*=}"; then deny_secret; fi
		if bash_token_is_secret "$token"; then deny_secret; fi
		while IFS= read -r embedded; do
			if bash_token_is_secret "$embedded"; then deny_secret; fi
		done < <(quoted_segments "$token")
	done < <(tokenize_command "$command")
fi

# 出力なし = 許可
exit 0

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

# クォートを考慮して shell token に分割し、token 内の引用符付き文字列も取り出す。
# 完全な shell parser ではないが、awk で処理して長いコマンドでも timeout しないようにする。
# 出力は T/E の種別1文字 + 値 + US(0x1f)。US を含むコマンドは誤判定を避けるため拒否する。
scan_separator=$'\037'
scan_command() {
	printf '%s' "$command" | awk '
function emit_token(    j, ch2, embedded_quote, segment, active, embedded_escaped) {
	printf "T%s%s", token, sep
	embedded_quote = ""
	segment = ""
	active = 0
	embedded_escaped = 0
	for (j = 1; j <= length(token); j++) {
		ch2 = substr(token, j, 1)
		if (embedded_escaped) {
			if (active) segment = segment ch2
			embedded_escaped = 0
			continue
		}
		if (active) {
			if (ch2 == embedded_quote) {
				printf "E%s%s", segment, sep
				segment = ""
				active = 0
			} else if (ch2 == "\\") {
				embedded_escaped = 1
			} else {
				segment = segment ch2
			}
			continue
		}
		if (ch2 == sq || ch2 == dq) {
			embedded_quote = ch2
			active = 1
		}
	}
	token = ""
	token_seen = 0
}
BEGIN {
	RS = sprintf("%c", 31)
	sep = sprintf("%c", 31)
	sq = sprintf("%c", 39)
	dq = sprintf("%c", 34)
}
{
	input = $0
	token = ""
	quote = ""
	token_seen = 0
	escaped = 0
	for (i = 1; i <= length(input); i++) {
		ch = substr(input, i, 1)
		if (escaped) {
			token = token ch
			token_seen = 1
			escaped = 0
			continue
		}
		if (quote == "single") {
			if (ch == sq) {
				quote = ""
			} else {
				token = token ch
				token_seen = 1
			}
			continue
		}
		if (ch == "\\") {
			escaped = 1
			continue
		}
		if (quote == "double") {
			if (ch == dq) {
				quote = ""
			} else {
				token = token ch
				token_seen = 1
			}
			continue
		}
		if (ch == sq) {
			quote = "single"
			token_seen = 1
			continue
		}
		if (ch == dq) {
			quote = "double"
			token_seen = 1
			continue
		}
		if (ch ~ "[[:space:];&|<>]") {
			if (token_seen) emit_token()
			continue
		}
		token = token ch
		token_seen = 1
	}
	if (token_seen) emit_token()
}'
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
	if [[ "$command" == *"$scan_separator"* ]]; then deny_secret; fi
	while IFS= read -r -d "$scan_separator" item; do
		kind="${item:0:1}"
		value="${item:1}"
		if [[ "$kind" == T ]]; then
			token="$value"
			if [[ "$token" == --*=* ]]; then token="${token#*=}"; fi
			if [[ "$token" == *=* ]] && bash_token_is_secret "${token#*=}"; then deny_secret; fi
			if bash_token_is_secret "$token"; then deny_secret; fi
		elif [[ "$kind" == E ]]; then
			if bash_token_is_secret "$value"; then deny_secret; fi
		fi
	done < <(scan_command)
fi

# 出力なし = 許可
exit 0

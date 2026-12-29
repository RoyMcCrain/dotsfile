#!/usr/bin/env bash
# Sync Claude Code Keychain OAuth tokens into ~/.pi/agent/auth.json
# so Pi's built-in Anthropic (Claude Pro/Max) provider is configured.
set -euo pipefail

AUTH_PATH="${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}/auth.json"
KEYCHAIN_SERVICE="${CLAUDE_CODE_KEYCHAIN_SERVICE:-Claude Code-credentials}"
TEMP_AUTH=""

cleanup() {
	if [[ -n "$TEMP_AUTH" ]]; then
		rm -f "$TEMP_AUTH"
	fi
}
trap cleanup EXIT

# Prints the single JSON value in the Keychain item, or nothing when it is not JSON.
keychain_json() {
	printf '%s' "$raw" | jq -cs 'if length == 1 then .[0] else error("expected one JSON value") end' 2>/dev/null
}

# Prints the auth.json path to write. A symlink resolves to its target.
resolve_auth_path() {
	if [[ -L "$AUTH_PATH" ]]; then
		realpath "$AUTH_PATH" 2>/dev/null || return 1
	else
		printf '%s\n' "$AUTH_PATH"
	fi
}

if ! command -v security >/dev/null 2>&1; then
	echo "macOS Keychain (security) is required" >&2
	exit 1
fi
if ! command -v jq >/dev/null 2>&1; then
	echo "jq is required" >&2
	exit 1
fi

raw="$(security find-generic-password -w -s "$KEYCHAIN_SERVICE" 2>/dev/null || true)"
if [[ -z "$raw" ]]; then
	echo "Claude Code Keychain item not found ($KEYCHAIN_SERVICE)." >&2
	echo "Log in with Claude Code, or in pi: /login  →  Anthropic (Claude Pro/Max)" >&2
	exit 1
fi

mkdir -p "$(dirname "$AUTH_PATH")"
umask 077

keychain="$(keychain_json)" || keychain=""
if [[ -z "$keychain" ]]; then
	echo "Claude Code credentials are not valid JSON." >&2
	exit 1
fi

oauth="$(printf '%s' "$keychain" | jq -c 'if type == "object" then .claudeAiOauth else null end | select(type == "object")')" || oauth=""
if [[ -z "$oauth" ]]; then
	echo "Claude Code credentials have no claudeAiOauth entry." >&2
	echo "Log in with Claude Code, or in pi: /login  →  Anthropic (Claude Pro/Max)" >&2
	exit 1
fi

if ! printf '%s' "$oauth" | jq -e '
	(.accessToken | type == "string" and . != "") and (.refreshToken | type == "string" and . != "")
' >/dev/null; then
	echo "Claude Code OAuth tokens are missing or cleared." >&2
	echo "Re-login with Claude Code, or in pi: /login  →  Anthropic (Claude Pro/Max)" >&2
	exit 1
fi

now_ms=$(($(date +%s) * 1000))
if printf '%s' "$oauth" | jq -e --argjson now "$now_ms" '
	.refreshTokenExpiresAt | type == "number" and . <= $now
' >/dev/null; then
	echo "Claude Code refresh token is expired." >&2
	echo "Re-login with Claude Code, or in pi: /login  →  Anthropic (Claude Pro/Max)" >&2
	exit 1
fi

# Tokens stay on stdin. The default expiry is 24 hours from now.
entry="$(printf '%s' "$oauth" | jq -c --argjson now "$now_ms" '
	{
		type: "oauth",
		access: .accessToken,
		refresh: .refreshToken,
		expires: (if (.expiresAt | type) == "number" then (.expiresAt | floor) else $now + 86400000 end)
	}
	+ (if (.scopes | type) == "array" then {scopes: .scopes} else {} end)
	+ (if (.subscriptionType | type) == "string" and .subscriptionType != "" then {subscriptionType: .subscriptionType} else {} end)
')"

if ! AUTH_DEST="$(resolve_auth_path)"; then
	echo "Cannot resolve the auth.json symlink: $AUTH_PATH" >&2
	exit 1
fi

# shellcheck disable=SC2016 # $entry is a jq variable.
merge_filter='if length == 1 and (.[0] | type) == "object" then .[0] + {anthropic: $entry[0]} else error("not an object") end'
if [[ -e "$AUTH_DEST" ]]; then
	existing="$(<"$AUTH_DEST")"
else
	existing='{}'
fi
# Both inputs hold tokens, so pass them through descriptors, not arguments.
if ! merged="$(printf '%s' "$existing" | jq -cs --slurpfile entry <(printf '%s' "$entry") "$merge_filter" 2>/dev/null)"; then
	echo "Existing auth.json is not a JSON object; leaving it unchanged: $AUTH_PATH" >&2
	exit 1
fi

TEMP_AUTH="$(mktemp "$(dirname "$AUTH_DEST")/.auth.json.XXXXXX")"
printf '%s' "$merged" | jq . >"$TEMP_AUTH"
chmod 600 "$TEMP_AUTH"
mv -f "$TEMP_AUTH" "$AUTH_DEST"
TEMP_AUTH=""

expires="$(printf '%s' "$entry" | jq -r '.expires')"
subscription="$(printf '%s' "$entry" | jq -r '.subscriptionType // "?"')"
expires_in_ms=$((expires - now_ms))
age_h="$(jq -rn --argjson d "$expires_in_ms" '$d / 3600000')"
echo "Synced Claude Pro/Max OAuth credentials into $AUTH_PATH"
LC_ALL=C printf 'access token expires in %.1fh (subscription=%s)\n' "$age_h" "$subscription"
if ((expires_in_ms < 0)); then
	echo "Note: access token is expired; Pi will refresh it on first use."
fi

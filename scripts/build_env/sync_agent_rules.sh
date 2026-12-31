#!/usr/bin/env bash
# Generate Pi and Codex global AGENTS.md from the shared rules plus each agent's base, and link the shared rules for Antigravity and neutral agent paths.
set -euo pipefail

BASE_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)
RULES_DIR="$BASE_DIR/agents/rules"
RULE_NAMES=(language japanese-writing testing principles typescript required-tools vcs)
PI_BASE="$BASE_DIR/pi/agent/AGENTS.md"
CODEX_BASE="$BASE_DIR/codex/AGENTS.md"
OUT_DIR="$HOME/.agents/generated"
# Optional rules for this machine only, kept outside the repository.
LOCAL_RULE="$HOME/.agents/rules/local.md"
RULE_HEADER=$'---\ntrigger: always_on\n---\n\n'

fail() {
	printf '%s\n' "$*" >&2
	exit 1
}

# The sentinel prevents command substitution from stripping trailing newlines.
load() {
	content=$({ cat -- "$1" && printf x; }) || fail "unreadable input: $1"
	content=${content%x}
	[[ $content == *$'\n' ]] || content+=$'\n'
}

# Set content to the body of shared rule $1 without its header.
load_rule() {
	load "$1"
	[[ $content == "$RULE_HEADER"* ]] || fail "missing rule header: $1"
	content=${content#"$RULE_HEADER"}
	[[ $content == *[![:space:]]* ]] || fail "empty rule body: $1"
}

# Set content to the text of agent base $1 and fail when it has no text.
load_base() {
	load "$1"
	[[ $content == *[![:space:]]* ]] || fail "empty input: $1"
}

shared=''
for name in "${RULE_NAMES[@]}"; do
	load_rule "$RULES_DIR/$name.md"
	shared+="$content"$'\n'
done
if [[ -e $LOCAL_RULE ]]; then
	load_rule "$LOCAL_RULE"
	shared+="$content"$'\n'
fi

load_base "$PI_BASE"
pi_out="$shared$content"
load_base "$CODEX_BASE"
codex_out="$shared$content"

umask 077
mkdir -p -- "$OUT_DIR"
pi_tmp=$(mktemp "$OUT_DIR/.tmp.XXXXXX")
codex_tmp=$(mktemp "$OUT_DIR/.tmp.XXXXXX")
trap 'rm -f -- "$pi_tmp" "$codex_tmp"' EXIT
printf '%s' "$pi_out" >"$pi_tmp"
printf '%s' "$codex_out" >"$codex_tmp"
# mv replaces a symlink at the output path without following it.
mv -f -- "$pi_tmp" "$OUT_DIR/pi-AGENTS.md"
mv -f -- "$codex_tmp" "$OUT_DIR/codex-AGENTS.md"

# Create a link from $2 to $1 only when nothing, including a dangling link, exists at $2.
link_rule() {
	if [[ ! -e $2 && ! -L $2 ]]; then
		mkdir -p -- "$(dirname -- "$2")"
		ln -s -- "$1" "$2"
	fi
}

for name in "${RULE_NAMES[@]}"; do
	link_rule "$RULES_DIR/$name.md" "$HOME/.gemini/config/rules/$name.md"
	link_rule "$RULES_DIR/$name.md" "$HOME/.agents/rules/$name.md"
done
if [[ -e $LOCAL_RULE ]]; then
	link_rule "$LOCAL_RULE" "$HOME/.gemini/config/rules/local.md"
	# setup.sh links ~/.claude/rules to the repository; .gitignore keeps this link out.
	if [[ -d $HOME/.claude/rules ]]; then
		link_rule "$LOCAL_RULE" "$HOME/.claude/rules/local.md"
	fi
fi
printf '%s\n' "generated: $OUT_DIR/pi-AGENTS.md, $OUT_DIR/codex-AGENTS.md" >&2

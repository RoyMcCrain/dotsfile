#!/usr/bin/env bash
# Canonical, idempotent dotfiles setup. Safe to run before installing the full Devbox config.
set -euo pipefail

BASE_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)

say() { printf '%s\n' "$*"; }

link_managed() {
	local source=$1 destination=$2 parent backup
	[[ -e "$source" || -L "$source" ]] || {
		say "skip (missing source): $source"
		return 0
	}
	parent=$(dirname "$destination")
	mkdir -p "$parent"
	if [[ -L "$destination" ]]; then
		[[ $(readlink "$destination") == "$source" ]] && return 0
		rm -- "$destination"
	elif [[ -e "$destination" ]]; then
		if [[ $destination == "$HOME/.agents/skills/"* ]]; then
			backup="$HOME/.agents/skill-backups/$(basename "$destination").backup-$(date +%Y%m%d%H%M%S)"
		else
			backup="${destination}.backup-$(date +%Y%m%d%H%M%S)"
		fi
		[[ ! -e "$backup" && ! -L "$backup" ]] || {
			say "refusing to overwrite backup: $backup" >&2
			return 1
		}
		mv -- "$destination" "$backup"
		say "backed up existing data: $destination -> $backup"
	fi
	ln -s -- "$source" "$destination"
}

# Other tools add hooks to the same file, so replace only the hooks this repository owns.
setup_codex_hooks() {
	local source="$BASE_DIR/codex/hooks.json" target="$HOME/.codex/hooks.json" current merged staged
	[[ -f "$source" ]] || return 0
	if [[ ! -s "$target" ]]; then
		# A fresh machine may not have jq yet.
		rm -f -- "$target"
		cp -- "$source" "$target"
		return 0
	fi
	current=$(cat "$target")
	if ! merged=$(jq --slurpfile repo "$source" '
		def owned: (.command // "") | startswith("\"$HOME\"/.codex/hooks/");
		(.hooks // {} | map_values(map(.hooks |= map(select(owned | not))) | map(select(.hooks != [])))) as $others
		| .hooks = reduce ($others | to_entries[]) as $event ($repo[0].hooks; .[$event.key] += $event.value)
		| .hooks |= map_values(select(. != []))
	' <<<"$current") || [[ -z "$merged" ]]; then
		say "warning: could not update Codex hooks: $target" >&2
		return 0
	fi
	staged=$(mktemp "$target.XXXXXX")
	printf '%s\n' "$merged" >"$staged"
	mv -f -- "$staged" "$target"
}

link_shared_skills() {
	local name source effective_source native_source root
	mkdir -p "$HOME/.agents/skills" "$HOME/.agents/skill-backups" "$HOME/.codex/skills"
	while IFS= read -r source; do
		name=$(basename "$source")
		native_source="$BASE_DIR/codex/skills/$name"
		effective_source=$source
		[[ -f "$native_source/SKILL.md" ]] && effective_source=$native_source
		link_managed "$effective_source" "$HOME/.agents/skills/$name"
		# A real directory is explicitly user-owned and opts out of Codex delivery.
		if [[ ! -d "$HOME/.codex/skills/$name" || -L "$HOME/.codex/skills/$name" ]]; then
			link_managed "$effective_source" "$HOME/.codex/skills/$name"
		fi
	done <<<"$shared_skill_inventory_text"
	for name in cursor fugu large-diff-review cursor-review crm-postmortem \
		grok-review fugu-review muse-review add-key sync-key firecrawl-search devin-wiki \
		cmux cmux-architecture cmux-backend cmux-browser cmux-custom-sidebar \
		cmux-customization cmux-debugging cmux-dev-workflow cmux-diagnostics cmux-ghostty \
		cmux-keyboard-shortcuts cmux-localization cmux-markdown cmux-release cmux-settings \
		cmux-shared-behavior cmux-socket-policy cmux-task-name cmux-testing cmux-workspace; do
		# Retired names should not remove foreign links or real user data.
		for root in "$HOME/.agents/skills" "$HOME/.codex/skills"; do
			[[ -L "$root/$name" && $(readlink "$root/$name") == "$BASE_DIR/skills/$name" ]] && rm -- "$root/$name"
		done
	done
	# Hunk is no longer installed; retire only the link that setup used to create.
	local hunk="$HOME/.local/share/devbox/global/default/.devbox/nix/profile/default/share/hunk/skills/hunk-review"
	local hunk_link="$HOME/.agents/skills/hunk-review"
	if [[ -L "$hunk_link" && $(readlink "$hunk_link") == "$hunk" ]]; then rm -- "$hunk_link"; fi
}

say "Setting up dotfiles from $BASE_DIR"
# Fish, Zsh and shared editor/VCS configuration.
for item in config.fish abbreviations.fish fzf.fish; do link_managed "$BASE_DIR/fish/$item" "$HOME/.config/fish/$item"; done
link_managed "$BASE_DIR/fish/functions" "$HOME/.config/fish/functions"
link_managed "$BASE_DIR/fish/completions" "$HOME/.config/fish/completions"
for item in nvim gitconfig bash_profile zprofile; do
	if [[ $item == nvim ]]; then
		link_managed "$BASE_DIR/$item" "$HOME/.config/nvim"
	else link_managed "$BASE_DIR/$item" "$HOME/.$item"; fi
done
link_managed "$BASE_DIR/gitignore" "$HOME/.config/git/ignore"
if [[ $(uname -s) == Darwin ]]; then
	brew_xdg=${XDG_CONFIG_HOME:-${HOMEBREW_XDG_CONFIG_HOME:-}}
	brew_dir="$HOME/.homebrew"
	[[ -z "$brew_xdg" ]] || brew_dir="$brew_xdg/homebrew"
	link_managed "$BASE_DIR/brew/brew.env" "$brew_dir/brew.env"
fi

# Opt in only on Macs/WSL prepared for 1Password signing. Never silently disable it on key loss.
signing_key="$HOME/.ssh/1password-github.pub"
signers="$HOME/.ssh/1password-allowed-signers"
signing_suffix=""
[[ $(uname -s) == Darwin ]] && signing_suffix=".1password"
[[ $(uname -r) == *microsoft* ]] && signing_suffix=".1password-wsl"
if [[ -n $signing_suffix && -f $signing_key && -s $signing_key && -f $signers && -s $signers ]]; then
	link_managed "$BASE_DIR/gitconfig$signing_suffix" "$HOME/.config/git/1password-signing.inc"
	link_managed "$BASE_DIR/jjconfig$signing_suffix.toml" "$HOME/.config/jj/conf.d/1password-signing.toml"
fi
# WSL の署名設定が参照する。鍵が未準備でも無害なので WSL では常に配置する
[[ $signing_suffix != .1password-wsl ]] || link_managed "$BASE_DIR/scripts/wsl/1password-ssh-sign" "$HOME/.local/bin/1password-ssh-sign"

mkdir -p "$HOME/.local/bin"
link_managed "$BASE_DIR/scripts/obsidian/obsidian-local" "$HOME/.local/bin/obsidian-local"
link_managed "$BASE_DIR/skills/terminal-browser/scripts/op-credentials.mjs" "$HOME/.local/bin/agent-browser-plugin-1password"
link_managed "$BASE_DIR/skills/terminal-browser/agent-browser.json" "$HOME/.agent-browser/config.json"
mkdir -p "$HOME/.local/state/terminal-browser"
# スキルは skills/terminal-browser で管理する。初回起動時に版番号入りのリンクが ~/.claude/skills（このリポジトリ）へ作られるのを防ぐ
printf 'no\n' >"$HOME/.local/state/terminal-browser/skills-choice"
# Only retire the exact obsolete repository-owned oss-dev link, even when dangling. Keep foreign and user files.
oss_dev_link="$HOME/.local/bin/oss-dev"
if [[ -L "$oss_dev_link" && $(readlink "$oss_dev_link") == "$BASE_DIR/scripts/oss-dev.sh" ]]; then rm -- "$oss_dev_link"; fi

# Devbox config symlink plus real flake copies (Nix pure evaluation rejects symlinked flake files).
devbox_dir="$HOME/.local/share/devbox/global/default"
mkdir -p "$devbox_dir"
link_managed "$BASE_DIR/devbox/devbox.json" "$devbox_dir/devbox.json"
runtime_dir="$devbox_dir/runtime-packages"
if [[ -L "$runtime_dir" ]]; then
	say "refusing symlink runtime packages directory: $runtime_dir" >&2
	exit 1
fi
mkdir -p "$runtime_dir"
for item in flake.nix flake.lock versions.json; do
	[[ ! -L "$runtime_dir/$item" ]] || {
		say "refusing symlink runtime package file: $runtime_dir/$item" >&2
		exit 1
	}
	cp "$BASE_DIR/devbox/runtime-packages/$item" "$runtime_dir/$item"
done

# Retire only the links that setup used to create.
for spec in \
	"$BASE_DIR/cmux:$HOME/.config/cmux" \
	"$BASE_DIR/ghostty:$HOME/.config/ghostty" \
	"$BASE_DIR/scripts/ai-commit.sh:$HOME/.local/bin/ai-commit"; do
	if [[ -L "${spec#*:}" && $(readlink "${spec#*:}") == "${spec%%:*}" ]]; then rm -- "${spec#*:}"; fi
done

for spec in \
	"$BASE_DIR/jjconfig.toml:$HOME/.config/jj/config.toml" \
	"$BASE_DIR/rex:$HOME/.config/rex" \
	"$BASE_DIR/ssh/config:$HOME/.ssh/config"; do
	link_managed "${spec%%:*}" "${spec#*:}"
done
if [[ $(uname -r 2>/dev/null || true) == *microsoft* ]]; then
	link_managed "$BASE_DIR/scripts/wsl/1password-ssh-agent.service" "$HOME/.config/systemd/user/1password-ssh-agent.service"
	if ! systemctl --user daemon-reload; then
		say 'warning: systemd user daemon-reload failed; start manually with: systemctl --user daemon-reload && systemctl --user enable --now 1password-ssh-agent.service' >&2
	elif ! systemctl --user enable --now 1password-ssh-agent.service; then
		say 'warning: unable to enable/start the WSL bridge; retry manually with: systemctl --user enable --now 1password-ssh-agent.service' >&2
	fi
	# WinGet は op.exe を PATH に通さない。Desktop 連携(生体認証)は Windows 版でしか動かないためリンクする
	for op_exe in "${WIN_USERS_DIR:-/mnt/c/Users}"/*/AppData/Local/Microsoft/WinGet/Packages/AgileBits.1Password.CLI_*/op.exe; do
		[[ -f "$op_exe" ]] && link_managed "$op_exe" "$HOME/.local/bin/op.exe"
		break
	done
	link_managed "$BASE_DIR/scripts/wsl/op" "$HOME/.local/bin/op"
	link_managed "$BASE_DIR/skills/wsl-browser/scripts/wsl-browser.mjs" "$HOME/.local/bin/wsl-browser"
	# gh は GNOME Keyring を解除してから実 gh を呼ぶ。他者の gh リンクとファイルは上書きしない
	wsl_gh="$HOME/.local/share/dotsfile/wsl-bin/gh"
	if [[ -L "$wsl_gh" && $(readlink "$wsl_gh") != "$BASE_DIR/scripts/wsl/gh" ]] || [[ -e "$wsl_gh" && ! -L "$wsl_gh" ]]; then
		say "skip (foreign gh is kept): $wsl_gh" >&2
	else
		link_managed "$BASE_DIR/scripts/wsl/gh" "$wsl_gh"
	fi
fi

for item in settings.json statusline.sh; do link_managed "$BASE_DIR/claude/$item" "$HOME/.claude/$item"; done
for item in agents commands hooks rules skills sandbox; do link_managed "$BASE_DIR/claude/$item" "$HOME/.claude/$item"; done
bash "$BASE_DIR/scripts/build_env/sync_agent_rules.sh"
if [[ -f "$BASE_DIR/claude/mcp-servers.json" ]] && command -v jq >/dev/null && command -v claude >/dev/null; then
	while IFS= read -r name; do
		claude mcp remove -s user "$name" >/dev/null 2>&1 || true
		claude mcp add-json -s user "$name" "$(jq -c --arg name "$name" '.[$name]' "$BASE_DIR/claude/mcp-servers.json")" >/dev/null 2>&1 || say "failed MCP registration: $name"
	done < <(jq -r 'keys[]' "$BASE_DIR/claude/mcp-servers.json")
fi

# Only retire the exact obsolete repository-owned AGY agent link. Keep CLI research support.
agy_agent="$HOME/.gemini/config/agents/patch-reviewer/agent.md"
if [[ -L "$agy_agent" && $(readlink "$agy_agent") == "$BASE_DIR/antigravity/agents/patch-reviewer/agent.md" ]]; then rm -- "$agy_agent"; fi
for item in AGENTS.md instructions.md; do link_managed "$BASE_DIR/antigravity/$item" "$HOME/.gemini/antigravity-cli/$item"; done
link_managed "$BASE_DIR/antigravity/skills/context-loader" "$HOME/.gemini/antigravity-cli/skills/context-loader"

pi_models_link="$HOME/.pi/agent/models.json"
if [[ -L "$pi_models_link" && ! -e "$pi_models_link" && $(readlink "$pi_models_link") == "$BASE_DIR/pi/agent/models.json" ]]; then rm -- "$pi_models_link"; fi
for item in APPEND_SYSTEM.md settings.json mcp.json model-roles.json resolve-model.sh extensions lib; do
	link_managed "$BASE_DIR/pi/agent/$item" "$HOME/.pi/agent/$item"
done
link_managed "$HOME/.agents/generated/pi-AGENTS.md" "$HOME/.pi/agent/AGENTS.md"
# Read and validate the authoritative inventory once before distributing shared skills.
shared_skill_inventory_text=$(bash "$BASE_DIR/scripts/build_env/list_shared_agent_skills.sh" "$BASE_DIR")
[[ -n "$shared_skill_inventory_text" ]] || {
	say 'shared skill inventory is empty' >&2
	exit 1
}
mkdir -p "$HOME/.codex/skills"
for item in instructions.md hooks; do link_managed "$BASE_DIR/codex/$item" "$HOME/.codex/$item"; done
setup_codex_hooks
link_managed "$HOME/.agents/generated/codex-AGENTS.md" "$HOME/.codex/AGENTS.md"
bash "$BASE_DIR/scripts/build_env/setup_codex_config.sh" "$BASE_DIR"
link_managed "$BASE_DIR/codex/fugu.json" "$HOME/.codex/fugu.json"
if [[ ! -e "$HOME/.codex/fugu.config.toml" && ! -L "$HOME/.codex/fugu.config.toml" ]]; then cp "$BASE_DIR/codex/fugu.config.toml.example" "$HOME/.codex/fugu.config.toml"; fi
link_shared_skills
# Codex-only skills are intentionally absent from the shared Pi inventory.
for source in "$BASE_DIR"/codex/skills/*; do
	[[ -f "$source/SKILL.md" ]] || continue
	destination="$HOME/.codex/skills/$(basename "$source")"
	[[ -d "$destination" && ! -L "$destination" ]] && continue
	link_managed "$source" "$destination"
done
# Retire only pre-existing links exactly targeting this repository's legacy shared jj skill.
for destination in "$HOME/.agents/skills/jj" "$HOME/.codex/skills/jj"; do
	if [[ -L "$destination" && $(readlink "$destination") == "$BASE_DIR/skills/jj" ]]; then rm -- "$destination"; fi
done
# Retire only links exactly targeting this repository's removed mcp-delegate skill.
for destination in "$HOME/.agents/skills/mcp-delegate" "$HOME/.codex/skills/mcp-delegate"; do
	if [[ -L "$destination" && $(readlink "$destination") == "$BASE_DIR/codex/skills/mcp-delegate" ]]; then rm -- "$destination"; fi
done

# Repository-local hook configuration; no package installation or Devbox activation here.
git -C "$BASE_DIR" config --local core.hooksPath .githooks
say 'Dotfiles setup completed.'

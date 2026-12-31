#!/usr/bin/env bats

RULE_NAMES=(language japanese-writing testing principles typescript required-tools vcs)

setup() {
	TEST_ROOT="$BATS_TEST_TMPDIR/setup-fixture"
	REPO="$TEST_ROOT/repo"
	HOME_FIXTURE="$TEST_ROOT/home"
	BIN="$TEST_ROOT/bin"
	mkdir -p "$REPO/scripts/build_env" "$REPO/scripts/obsidian" "$REPO/scripts" "$REPO/skills" "$REPO/codex/skills" "$REPO/devbox/runtime-packages" "$REPO/codex" "$REPO/pi/agent" "$HOME_FIXTURE" "$BIN"
	cp "$BATS_TEST_DIRNAME/../build_env/setup.sh" "$REPO/scripts/build_env/"
	cp "$BATS_TEST_DIRNAME/../build_env/sync_runtime_packages.sh" "$REPO/scripts/build_env/"
	cp "$BATS_TEST_DIRNAME/../obsidian/obsidian-local" "$REPO/scripts/obsidian/"
	cp "$BATS_TEST_DIRNAME/../build_env/setup_codex_config.sh" "$REPO/scripts/build_env/"
	cp "$BATS_TEST_DIRNAME/../build_env/list_shared_agent_skills.sh" "$REPO/scripts/build_env/"
	cp "$BATS_TEST_DIRNAME/../build_env/sync_agent_rules.sh" "$REPO/scripts/build_env/"
	cat >"$REPO/pi/agent/resolve-model.sh" <<'EOF'
#!/usr/bin/env bash
printf 'synthetic-model\n'
EOF
	cp "$BATS_TEST_DIRNAME/../../scripts/build_env/setup_fish.sh" "$REPO/scripts/build_env/"
	cp "$BATS_TEST_DIRNAME/../../scripts/build_env/create_symlink.sh" "$REPO/scripts/build_env/"
	mkdir -p "$REPO/fish"
	printf 'synthetic fish config\n' >"$REPO/fish/config.fish"
	for name in jj-workspace sample; do
		mkdir -p "$REPO/skills/$name"
		printf 'synthetic %s\n' "$name" >"$REPO/skills/$name/SKILL.md"
	done
	for name in codex-review context-loader; do
		mkdir -p "$REPO/codex/skills/$name"
		printf 'native %s\n' "$name" >"$REPO/codex/skills/$name/SKILL.md"
	done
	printf 'synthetic config\n' >"$REPO/codex/config.toml.example"
	printf 'synthetic fugu\n' >"$REPO/codex/fugu.config.toml.example"
	printf '{"synthetic":true}\n' >"$REPO/devbox/devbox.json"
	printf 'synthetic flake\n' >"$REPO/devbox/runtime-packages/flake.nix"
	printf '{"synthetic":true}\n' >"$REPO/devbox/runtime-packages/flake.lock"
	printf '{"synthetic":"versions"}\n' >"$REPO/devbox/runtime-packages/versions.json"
	mkdir -p "$REPO/pi/agent"
	printf '{"synthetic":true}\n' >"$REPO/pi/agent/model-roles.json"
	mkdir -p "$REPO/claude/commands" "$REPO/antigravity/skills/context-loader" "$REPO/codex/hooks" "$REPO/codex/skills" "$REPO/pi/agent/extensions" "$REPO/pi/agent/lib"
	mkdir -p "$REPO/claude/rules" "$REPO/agents/rules"
	for name in "${RULE_NAMES[@]}"; do
		printf -- '---\ntrigger: always_on\n---\n\nsynthetic %s rule\n' "$name" >"$REPO/agents/rules/$name.md"
		ln -s "../../agents/rules/$name.md" "$REPO/claude/rules/$name.md"
	done
	mkdir -p "$REPO/skills/terminal-browser/scripts"
	printf '#!/usr/bin/env node\n' >"$REPO/skills/terminal-browser/scripts/op-credentials.mjs"
	printf '{"plugins":[]}\n' >"$REPO/skills/terminal-browser/agent-browser.json"
	printf 'synthetic terminal-browser\n' >"$REPO/skills/terminal-browser/SKILL.md"
	printf 'synthetic pi base\n' >"$REPO/pi/agent/AGENTS.md"
	printf 'synthetic codex base\n' >"$REPO/codex/AGENTS.md"
	printf '{"mcpServers":{}}\n' >"$REPO/claude/mcp-servers.json"
	cat >"$BIN/git" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
	cat >"$BIN/npm" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
	cat >"$BIN/node" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
	cat >"$BIN/claude" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
	cat >"$BIN/systemctl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$HOME/systemctl.log"
if [[ ${SYSTEMCTL_FAIL:-} == "$*" ]]; then exit 1; fi
exit 0
EOF
	mkdir -p "$REPO/scripts/wsl"
	printf '[Unit]\nDescription=synthetic WSL bridge\n' >"$REPO/scripts/wsl/1password-ssh-agent.service"
	chmod +x "$BIN"/*
	# Devbox の jq は下の固定 PATH にない。jq なしのテストが上書きするのでリンクにしない。
	if command -v jq >/dev/null; then install -m 755 "$(command -v jq)" "$BIN/jq"; fi
	PATH="$BIN:/usr/bin:/bin"
	export PATH
}

run_setup() { env -i HOME="$HOME_FIXTURE" PATH="$PATH" bash "$REPO/scripts/build_env/setup.sh"; }
run_sync() { env -i HOME="$HOME_FIXTURE" PATH="$PATH" bash "$REPO/scripts/build_env/sync_agent_rules.sh"; }

# Print the expected generated AGENTS.md for base name $1 using the synthetic fixture rules.
expected_agents() {
	local base=$1 name
	for name in "${RULE_NAMES[@]}"; do printf 'synthetic %s rule\n\n' "$name"; done
	printf 'synthetic %s base\n' "$base"
}

prepare_brew() {
	stub_kernel "$1"
	mkdir -p "$REPO/brew"
	cp "$BATS_TEST_DIRNAME/../../brew/brew.env" "$REPO/brew/brew.env"
}

@test 'macOS setup installs Homebrew cask policy at the default path' {
	prepare_brew Darwin

	run_setup

	[ "$(readlink "$HOME_FIXTURE/.homebrew/brew.env")" = "$(realpath "$REPO")/brew/brew.env" ]
	printf '%s\n' 'HOMEBREW_FORBIDDEN_TAPS=homebrew/core' 'HOMEBREW_DISABLE_LOAD_FORMULA=1' |
		cmp - "$HOME_FIXTURE/.homebrew/brew.env"
}

@test 'macOS setup installs Homebrew cask policy under custom XDG config home' {
	prepare_brew Darwin
	custom_xdg="$HOME_FIXTURE/custom-config"
	brew_xdg="$HOME_FIXTURE/brew-config"

	env -i HOME="$HOME_FIXTURE" PATH="$PATH" XDG_CONFIG_HOME="$custom_xdg" HOMEBREW_XDG_CONFIG_HOME="$brew_xdg" bash "$REPO/scripts/build_env/setup.sh"

	[ "$(readlink "$custom_xdg/homebrew/brew.env")" = "$(realpath "$REPO")/brew/brew.env" ]
	[ ! -e "$brew_xdg/homebrew/brew.env" ]
	[ ! -e "$HOME_FIXTURE/.homebrew/brew.env" ]

	env -i HOME="$HOME_FIXTURE" PATH="$PATH" HOMEBREW_XDG_CONFIG_HOME="$brew_xdg" bash "$REPO/scripts/build_env/setup.sh"
	[ "$(readlink "$brew_xdg/homebrew/brew.env")" = "$(realpath "$REPO")/brew/brew.env" ]
}

@test 'Linux setup does not install Homebrew cask policy' {
	prepare_brew Linux

	run_setup

	[ ! -e "$HOME_FIXTURE/.homebrew/brew.env" ]
}

@test 'fresh setup delivers Codex native overrides to Pi and Codex and preserves user-owned Codex dirs' {
	mkdir -p "$HOME_FIXTURE/.codex/skills/codex-review" "$HOME_FIXTURE/.codex/skills/sample" "$HOME_FIXTURE/.agents/skills"
	printf 'user data\n' >"$HOME_FIXTURE/.codex/skills/codex-review/data"
	printf 'ordinary user data\n' >"$HOME_FIXTURE/.codex/skills/sample/data"
	ln -s "$TEST_ROOT/old-sample" "$HOME_FIXTURE/.agents/skills/sample"
	printf 'user fugu config\n' >"$HOME_FIXTURE/.codex/fugu.config.toml"
	mkdir -p "$REPO/nvim"
	run_setup
	[ "$(readlink "$HOME_FIXTURE/.agents/skills/codex-review")" = "$(realpath "$REPO")/codex/skills/codex-review" ]
	[ "$(readlink "$HOME_FIXTURE/.local/bin/obsidian-local")" = "$(realpath "$REPO")/scripts/obsidian/obsidian-local" ]
	[ -x "$HOME_FIXTURE/.local/bin/obsidian-local" ]
	[ "$(readlink "$HOME_FIXTURE/.codex/skills/context-loader")" = "$(realpath "$REPO")/codex/skills/context-loader" ]
	[ ! -e "$HOME_FIXTURE/.agents/skills/context-loader" ]
	[ "$(readlink "$HOME_FIXTURE/.agents/skills/sample")" = "$(realpath "$REPO")/skills/sample" ]
	[ "$(readlink "$HOME_FIXTURE/.config/nvim")" = "$(realpath "$REPO")/nvim" ]
	[ "$(cat "$HOME_FIXTURE/.codex/fugu.config.toml")" = 'user fugu config' ]
	[ -f "$HOME_FIXTURE/.codex/skills/codex-review/data" ]
	[ "$(cat "$HOME_FIXTURE/.codex/skills/codex-review/data")" = 'user data' ]
	[ -d "$HOME_FIXTURE/.codex/skills/sample" ]
	[ ! -L "$HOME_FIXTURE/.codex/skills/sample" ]
	[ "$(cat "$HOME_FIXTURE/.codex/skills/sample/data")" = 'ordinary user data' ]
}

@test 'setup links terminal-browser plugin and config and opts out of skill linking' {
	run_setup
	[ "$(readlink "$HOME_FIXTURE/.local/bin/agent-browser-plugin-1password")" = "$(realpath "$REPO")/skills/terminal-browser/scripts/op-credentials.mjs" ]
	[ "$(readlink "$HOME_FIXTURE/.agent-browser/config.json")" = "$(realpath "$REPO")/skills/terminal-browser/agent-browser.json" ]
	[ "$(cat "$HOME_FIXTURE/.local/state/terminal-browser/skills-choice")" = no ]
}

@test 'shared rule generation writes all seven rules once in order without YAML headers' {
	local expected="$TEST_ROOT/expected"

	run_setup

	expected_agents pi >"$expected"
	cmp -s "$expected" "$HOME_FIXTURE/.agents/generated/pi-AGENTS.md"
	expected_agents codex >"$expected"
	cmp -s "$expected" "$HOME_FIXTURE/.agents/generated/codex-AGENTS.md"
	[ "$(readlink "$HOME_FIXTURE/.pi/agent/AGENTS.md")" = "$HOME_FIXTURE/.agents/generated/pi-AGENTS.md" ]
	[ "$(readlink "$HOME_FIXTURE/.codex/AGENTS.md")" = "$HOME_FIXTURE/.agents/generated/codex-AGENTS.md" ]
}

@test 'setup links all seven shared rules to Claude, Antigravity and neutral agent paths' {
	local shared name

	run_setup

	for name in "${RULE_NAMES[@]}"; do
		shared="$(realpath "$REPO")/agents/rules/$name.md"
		[ "$(realpath "$HOME_FIXTURE/.claude/rules/$name.md")" = "$shared" ]
		[ "$(readlink "$HOME_FIXTURE/.gemini/config/rules/$name.md")" = "$shared" ]
		[ "$(readlink "$HOME_FIXTURE/.agents/rules/$name.md")" = "$shared" ]
	done
	[ ! -e "$HOME_FIXTURE/.cursor" ]
	[ ! -e "$HOME_FIXTURE/.copilot" ]
}

@test 'sync script refreshes generated AGENTS after a shared rule change from another directory' {
	run_setup
	printf -- '---\ntrigger: always_on\n---\n\nupdated testing rule\n' >"$REPO/agents/rules/testing.md"
	local expected="$TEST_ROOT/expected"
	for name in "${RULE_NAMES[@]}"; do
		if [[ $name == testing ]]; then printf 'updated testing rule\n\n'; else printf 'synthetic %s rule\n\n' "$name"; fi
	done >"$expected"
	printf 'synthetic pi base\n' >>"$expected"

	(cd "$TEST_ROOT" && run_sync && run_sync)

	cmp -s "$expected" "$HOME_FIXTURE/.agents/generated/pi-AGENTS.md"
}

@test 'sync script adds the untracked local rule to every agent' {
	run_sync
	mkdir -p "$HOME_FIXTURE/.claude/rules"
	printf -- '---\ntrigger: always_on\n---\n\nsynthetic private rule\n' >"$HOME_FIXTURE/.agents/rules/local.md"

	run run_sync

	[ "$status" -eq 0 ]
	for file in .agents/generated/pi-AGENTS.md .agents/generated/codex-AGENTS.md .claude/rules/local.md .gemini/config/rules/local.md; do
		[ "$(grep -c 'synthetic private rule' "$HOME_FIXTURE/$file")" -eq 1 ]
	done
}

@test 'sync script keeps generated files when an agent base is empty' {
	run_setup
	local expected="$TEST_ROOT/expected"
	expected_agents pi >"$expected"
	: >"$REPO/codex/AGENTS.md"

	run run_sync

	[ "$status" -ne 0 ]
	cmp -s "$expected" "$HOME_FIXTURE/.agents/generated/pi-AGENTS.md"
}

@test 'sync script keeps generated files when a shared rule is missing' {
	run_setup
	local expected="$TEST_ROOT/expected"
	expected_agents pi >"$expected"
	rm -- "$REPO/agents/rules/vcs.md"

	run run_sync

	[ "$status" -ne 0 ]
	cmp -s "$expected" "$HOME_FIXTURE/.agents/generated/pi-AGENTS.md"
}

@test 'sync script keeps both generated files when a shared rule has only a header' {
	run_setup
	local expected_pi="$TEST_ROOT/expected-pi" expected_codex="$TEST_ROOT/expected-codex"
	expected_agents pi >"$expected_pi"
	expected_agents codex >"$expected_codex"
	printf -- '---\ntrigger: always_on\n---\n\n \t\n' >"$REPO/agents/rules/testing.md"
	printf -- '---\ntrigger: always_on\n---\n\nchanged language rule\n' >"$REPO/agents/rules/language.md"

	run run_sync

	[ "$status" -ne 0 ]
	cmp -s "$expected_pi" "$HOME_FIXTURE/.agents/generated/pi-AGENTS.md"
	cmp -s "$expected_codex" "$HOME_FIXTURE/.agents/generated/codex-AGENTS.md"
}

@test 'sync script keeps foreign rule links and dangling links and fills missing ones' {
	mkdir -p "$HOME_FIXTURE/.gemini/config/rules" "$HOME_FIXTURE/.agents/rules"
	ln -s "$TEST_ROOT/missing-rule" "$HOME_FIXTURE/.gemini/config/rules/japanese-writing.md"
	printf 'owned rule\n' >"$HOME_FIXTURE/.agents/rules/testing.md"

	run_setup

	[ "$(readlink "$HOME_FIXTURE/.gemini/config/rules/japanese-writing.md")" = "$TEST_ROOT/missing-rule" ]
	[ "$(cat "$HOME_FIXTURE/.agents/rules/testing.md")" = 'owned rule' ]
	[ -L "$HOME_FIXTURE/.agents/rules/vcs.md" ]
}

@test 'setup retires only dangling Pi models link targeting this repository' {
	local config="$HOME_FIXTURE/.pi/agent/models.json"
	mkdir -p "$HOME_FIXTURE/.pi/agent"
	ln -s "$(realpath "$REPO")/pi/agent/models.json" "$config"
	run_setup
	[ ! -L "$config" ]

	ln -s "$TEST_ROOT/other/models.json" "$config"
	run_setup
	[ "$(readlink "$config")" = "$TEST_ROOT/other/models.json" ]
}

@test 'backup collision preserves both existing backup and local skill data' {
	local timestamp=20300102030405 backup
	backup="$HOME_FIXTURE/.agents/skill-backups/sample.backup-$timestamp"
	mkdir -p "$HOME_FIXTURE/.agents/skills" "$HOME_FIXTURE/.agents/skill-backups"
	printf 'local skill data\n' >"$HOME_FIXTURE/.agents/skills/sample"
	printf 'existing backup data\n' >"$backup"
	cat >"$BIN/date" <<EOF
#!/usr/bin/env bash
printf '%s\\n' '$timestamp'
EOF
	chmod +x "$BIN/date"

	run run_setup

	[ "$status" -ne 0 ]
	[[ "$output" == *"refusing to overwrite backup"* ]]
	[ "$(<"$HOME_FIXTURE/.agents/skills/sample")" = 'local skill data' ]
	[ "$(cat "$backup")" = 'existing backup data' ]
	[ ! -L "$HOME_FIXTURE/.agents/skills/sample" ]
}

@test 'real shared skill data is backed up outside discovery and repeated setup is idempotent' {
	mkdir -p "$HOME_FIXTURE/.agents/skills/sample"
	printf 'old sample skill\n' >"$HOME_FIXTURE/.agents/skills/sample/SKILL.md"
	printf 'sample user data\n' >"$HOME_FIXTURE/.agents/skills/sample/user-data"
	run_setup
	backup_root="$HOME_FIXTURE/.agents/skill-backups"
	shopt -s nullglob
	sample_backups=("$backup_root"/sample.backup-*)
	[ "${#sample_backups[@]}" -eq 1 ]
	[ "$(cat "${sample_backups[0]}/SKILL.md")" = 'old sample skill' ]
	[ "$(cat "${sample_backups[0]}/user-data")" = 'sample user data' ]
	agent_skill_backups=("$HOME_FIXTURE/.agents/skills"/sample.backup-*)
	[ "${#agent_skill_backups[@]}" -eq 0 ]
	[ -L "$HOME_FIXTURE/.agents/skills/sample" ]
	[ "$(readlink "$HOME_FIXTURE/.agents/skills/sample")" = "$(realpath "$REPO")/skills/sample" ]
	[ "$(readlink "$HOME_FIXTURE/.codex/skills/sample")" = "$(realpath "$REPO")/skills/sample" ]
	run_setup
	sample_backups=("$backup_root"/sample.backup-*)
	[ "${#sample_backups[@]}" -eq 1 ]
}

@test 'WSL optional service failures do not stop skill delivery; healthy service still succeeds' {
	cat >"$BIN/uname" <<'EOF'
#!/usr/bin/env bash
printf 'Linux synthetic-microsoft\n'
EOF
	chmod +x "$BIN/uname"
	for failure in '--user daemon-reload' '--user enable --now 1password-ssh-agent.service' ''; do
		rm -rf "$HOME_FIXTURE"
		mkdir -p "$HOME_FIXTURE"
		run env -i HOME="$HOME_FIXTURE" PATH="$PATH" SYSTEMCTL_FAIL="$failure" bash "$REPO/scripts/build_env/setup.sh"
		[ "$status" -eq 0 ]
		[[ "$output" == *'Dotfiles setup completed.'* ]]
		[ -L "$HOME_FIXTURE/.agents/skills/sample" ]
		[ -L "$HOME_FIXTURE/.codex/skills/codex-review" ]
		systemctl_calls=$(cat "$HOME_FIXTURE/systemctl.log")
		[[ $systemctl_calls == *'--user daemon-reload'* ]]
		if [[ $failure == '--user daemon-reload' ]]; then
			[[ $output == *'warning: systemd user daemon-reload failed'* ]]
			[[ $systemctl_calls != *'--user enable --now 1password-ssh-agent.service'* ]]
		elif [[ $failure == '--user enable --now 1password-ssh-agent.service' ]]; then
			[[ $output == *'warning: unable to enable/start the WSL bridge'* ]]
			[[ $systemctl_calls == *'--user enable --now 1password-ssh-agent.service'* ]]
		else
			[[ $output != *'warning:'* ]]
			[[ $systemctl_calls == *'--user enable --now 1password-ssh-agent.service'* ]]
		fi
	done
}

@test 'only WSL exposes the shared wsl-browser command' {
	mkdir -p "$REPO/skills/wsl-browser/scripts"
	printf 'browser\n' >"$REPO/skills/wsl-browser/SKILL.md"
	printf '#!/usr/bin/env node\n' >"$REPO/skills/wsl-browser/scripts/wsl-browser.mjs"
	stub_kernel Linux 6.6.0
	run_setup
	[ ! -L "$HOME_FIXTURE/.local/bin/wsl-browser" ]
	stub_kernel Linux 6.6.0-microsoft-standard-WSL2
	run_setup
	[ "$(realpath "$HOME_FIXTURE/.local/bin/wsl-browser")" = "$(realpath "$REPO")/skills/wsl-browser/scripts/wsl-browser.mjs" ]
}

@test 'WSL links WinGet op.exe into ~/.local/bin for 1Password Desktop integration' {
	cat >"$BIN/uname" <<'EOF'
#!/usr/bin/env bash
printf 'Linux synthetic-microsoft\n'
EOF
	chmod +x "$BIN/uname"
	op_exe="$TEST_ROOT/Users/win/AppData/Local/Microsoft/WinGet/Packages/AgileBits.1Password.CLI_Microsoft.Winget.Source_8wekyb3d8bbwe/op.exe"
	mkdir -p "$(dirname "$op_exe")"
	printf 'synthetic op.exe\n' >"$op_exe"
	mkdir -p "$REPO/scripts/wsl"
	printf '#!/usr/bin/env bash\n' >"$REPO/scripts/wsl/op"
	run env -i HOME="$HOME_FIXTURE" PATH="$PATH" WIN_USERS_DIR="$TEST_ROOT/Users" bash "$REPO/scripts/build_env/setup.sh"
	[ "$status" -eq 0 ]
	[ "$(readlink "$HOME_FIXTURE/.local/bin/op.exe")" = "$op_exe" ]
	[ "$(readlink "$HOME_FIXTURE/.local/bin/op")" = "$(realpath "$REPO")/scripts/wsl/op" ]
}

@test 'WSL links the gh keyring wrapper and keeps foreign gh links and files' {
	stub_kernel Linux 6.6.0-microsoft-standard-WSL2
	mkdir -p "$REPO/scripts/wsl"
	printf '#!/usr/bin/env bash\n' >"$REPO/scripts/wsl/op"
	printf '#!/usr/bin/env bash\n' >"$REPO/scripts/wsl/gh"
	run run_setup
	[ "$status" -eq 0 ]
	[ "$(readlink "$HOME_FIXTURE/.local/share/dotsfile/wsl-bin/gh")" = "$(realpath "$REPO")/scripts/wsl/gh" ]

	rm -- "$HOME_FIXTURE/.local/share/dotsfile/wsl-bin/gh"
	ln -s /usr/bin/gh "$HOME_FIXTURE/.local/share/dotsfile/wsl-bin/gh"
	run run_setup
	[ "$status" -eq 0 ]
	[ "$(readlink "$HOME_FIXTURE/.local/share/dotsfile/wsl-bin/gh")" = /usr/bin/gh ]

	rm -- "$HOME_FIXTURE/.local/share/dotsfile/wsl-bin/gh"
	printf 'foreign gh\n' >"$HOME_FIXTURE/.local/share/dotsfile/wsl-bin/gh"
	run run_setup
	[ "$status" -eq 0 ]
	[ ! -L "$HOME_FIXTURE/.local/share/dotsfile/wsl-bin/gh" ]
	[ "$(<"$HOME_FIXTURE/.local/share/dotsfile/wsl-bin/gh")" = 'foreign gh' ]
}

@test 'retired exact repository links are removed from both skill roots only' {
	mkdir -p "$HOME_FIXTURE/.agents/skills" "$HOME_FIXTURE/.codex/skills" "$HOME_FIXTURE/.config" "$TEST_ROOT/foreign"
	for name in cursor fugu large-diff-review cursor-review crm-postmortem grok-review fugu-review muse-review add-key sync-key firecrawl-search devin-wiki cmux cmux-browser; do
		[[ $name == large-diff-review ]] || ln -s "$(realpath "$REPO")/skills/$name" "$HOME_FIXTURE/.agents/skills/$name"
		[[ $name == cursor-review ]] || ln -s "$(realpath "$REPO")/skills/$name" "$HOME_FIXTURE/.codex/skills/$name"
	done
	rm "$HOME_FIXTURE/.agents/skills/cursor" "$HOME_FIXTURE/.codex/skills/fugu"
	ln -s "$TEST_ROOT/foreign" "$HOME_FIXTURE/.agents/skills/cursor"
	ln -s "$TEST_ROOT/foreign" "$HOME_FIXTURE/.codex/skills/fugu"
	mkdir -p "$HOME_FIXTURE/.local/bin"
	ln -s "$(realpath "$REPO")/cmux" "$HOME_FIXTURE/.config/cmux"
	ln -s "$(realpath "$REPO")/ghostty" "$HOME_FIXTURE/.config/ghostty"
	ln -s "$(realpath "$REPO")/scripts/ai-commit.sh" "$HOME_FIXTURE/.local/bin/ai-commit"
	mkdir -p "$HOME_FIXTURE/.agents/skills/large-diff-review" "$HOME_FIXTURE/.codex/skills/cursor-review"
	printf 'agent data\n' >"$HOME_FIXTURE/.agents/skills/large-diff-review/data"
	printf 'codex data\n' >"$HOME_FIXTURE/.codex/skills/cursor-review/data"
	run_setup
	for name in cursor fugu large-diff-review cursor-review crm-postmortem; do
		[ ! -L "$HOME_FIXTURE/.agents/skills/$name" ] || [[ $(readlink "$HOME_FIXTURE/.agents/skills/$name") == "$TEST_ROOT/foreign" ]]
		[ ! -L "$HOME_FIXTURE/.codex/skills/$name" ] || [[ $(readlink "$HOME_FIXTURE/.codex/skills/$name") == "$TEST_ROOT/foreign" ]]
	done
	[ "$(readlink "$HOME_FIXTURE/.agents/skills/cursor")" = "$TEST_ROOT/foreign" ]
	[ "$(readlink "$HOME_FIXTURE/.codex/skills/fugu")" = "$TEST_ROOT/foreign" ]
	[ "$(cat "$HOME_FIXTURE/.agents/skills/large-diff-review/data")" = 'agent data' ]
	[ "$(cat "$HOME_FIXTURE/.codex/skills/cursor-review/data")" = 'codex data' ]
	[ ! -e "$HOME_FIXTURE/.config/cmux" ]
	[ ! -L "$HOME_FIXTURE/.config/cmux" ]
	[ ! -L "$HOME_FIXTURE/.config/ghostty" ]
	[ ! -L "$HOME_FIXTURE/.local/bin/ai-commit" ]
	for name in grok-review fugu-review muse-review add-key sync-key firecrawl-search devin-wiki cmux cmux-browser; do
		[ ! -e "$HOME_FIXTURE/.agents/skills/$name" ]
		[ ! -L "$HOME_FIXTURE/.agents/skills/$name" ]
		[ ! -e "$HOME_FIXTURE/.codex/skills/$name" ]
		[ ! -L "$HOME_FIXTURE/.codex/skills/$name" ]
	done
}

@test 'setup removes its dangling oss-dev link' {
	mkdir -p "$HOME_FIXTURE/.local/bin"
	ln -s "$(realpath "$REPO")/scripts/oss-dev.sh" "$HOME_FIXTURE/.local/bin/oss-dev"
	run_setup
	[ ! -e "$HOME_FIXTURE/.local/bin/oss-dev" ]
	[ ! -L "$HOME_FIXTURE/.local/bin/oss-dev" ]
}

@test 'setup preserves foreign and user-owned oss-dev paths' {
	mkdir -p "$HOME_FIXTURE/.local/bin" "$TEST_ROOT/foreign"
	ln -s "$TEST_ROOT/foreign" "$HOME_FIXTURE/.local/bin/oss-dev"
	run_setup
	[ -L "$HOME_FIXTURE/.local/bin/oss-dev" ]
	[ "$(readlink "$HOME_FIXTURE/.local/bin/oss-dev")" = "$TEST_ROOT/foreign" ]
	rm "$HOME_FIXTURE/.local/bin/oss-dev"
	printf 'user file\n' >"$HOME_FIXTURE/.local/bin/oss-dev"
	run_setup
	[ ! -L "$HOME_FIXTURE/.local/bin/oss-dev" ]
	[ "$(cat "$HOME_FIXTURE/.local/bin/oss-dev")" = 'user file' ]
}

@test 'required shared skill inventory failure makes actual setup fail' {
	rm "$REPO/skills/sample/SKILL.md"
	run run_setup
	[ "$status" -ne 0 ]
}

@test 'fresh setup works without Fish, ghq, or Zsh and keeps private config and user data' {
	mkdir -p "$HOME_FIXTURE/.codex" "$HOME_FIXTURE/.agents/skills/user-skill" "$HOME_FIXTURE/.gemini/config/agents/patch-reviewer"
	printf 'private config\n' >"$HOME_FIXTURE/.codex/config.toml"
	printf 'owned AGY agent\n' >"$HOME_FIXTURE/.gemini/config/agents/patch-reviewer/agent.md"
	printf 'user data\n' >"$HOME_FIXTURE/.agents/skills/user-skill/data"
	run_setup
	[ "$(cat "$HOME_FIXTURE/.codex/config.toml")" = 'private config' ]
	[ "$(cat "$HOME_FIXTURE/.gemini/config/agents/patch-reviewer/agent.md")" = 'owned AGY agent' ]
	[ -f "$HOME_FIXTURE/.agents/skills/user-skill/data" ]
	[ -L "$HOME_FIXTURE/.config/fish/config.fish" ]
}

@test 'compatibility entrypoints are idempotent and runtime flakes are copied' {
	for entrypoint in setup_fish.sh create_symlink.sh setup_fish.sh create_symlink.sh; do env -i HOME="$HOME_FIXTURE" PATH="$PATH" bash "$REPO/scripts/build_env/$entrypoint"; done
	[ "$(realpath "$HOME_FIXTURE/.agents/skills/sample")" = "$(realpath "$REPO/skills/sample")" ]
	[ -L "$HOME_FIXTURE/.claude/commands" ]
	[ "$(readlink "$HOME_FIXTURE/.claude/commands")" = "$(realpath "$REPO")/claude/commands" ]
	[ ! -e "$REPO/claude/commands/commands" ]
	cmp "$REPO/devbox/runtime-packages/flake.nix" "$HOME_FIXTURE/.local/share/devbox/global/default/runtime-packages/flake.nix"
	cmp "$REPO/devbox/runtime-packages/versions.json" "$HOME_FIXTURE/.local/share/devbox/global/default/runtime-packages/versions.json"
}

@test 'setup retires only its own Hunk skill link' {
	hunk="$HOME_FIXTURE/.local/share/devbox/global/default/.devbox/nix/profile/default/share/hunk/skills/hunk-review"
	link="$HOME_FIXTURE/.agents/skills/hunk-review"
	mkdir -p "$HOME_FIXTURE/.agents/skills"
	ln -s "$hunk" "$link"
	run_setup
	[ ! -L "$link" ]

	ln -s "$TEST_ROOT/other/hunk-review" "$link"
	run_setup
	[ "$(readlink "$link")" = "$TEST_ROOT/other/hunk-review" ]
}

@test 'setup refuses symlink runtime destinations and retires only exact owned jj and AGY links' {
	mkdir -p "$HOME_FIXTURE/.agents/skills" "$HOME_FIXTURE/.codex/skills" "$HOME_FIXTURE/.gemini/config/agents/patch-reviewer" "$TEST_ROOT/foreign"
	ln -s "$(realpath "$REPO")/skills/jj" "$HOME_FIXTURE/.agents/skills/jj"
	ln -s "$(realpath "$REPO")/skills/jj" "$HOME_FIXTURE/.codex/skills/jj"
	ln -s "$REPO/antigravity/agents/patch-reviewer/agent.md" "$HOME_FIXTURE/.gemini/config/agents/patch-reviewer/agent.md"
	ln -s "$TEST_ROOT/foreign" "$HOME_FIXTURE/.agents/skills/jj-workspace"
	run_setup
	[ ! -L "$HOME_FIXTURE/.agents/skills/jj" ]
	[ ! -L "$HOME_FIXTURE/.codex/skills/jj" ]
	[ ! -e "$HOME_FIXTURE/.gemini/config/agents/patch-reviewer/agent.md" ]
	[ -L "$HOME_FIXTURE/.agents/skills/jj-workspace" ]
	runtime="$HOME_FIXTURE/.local/share/devbox/global/default/runtime-packages"
	rm -rf "$runtime"
	ln -s "$TEST_ROOT/foreign" "$runtime"
	run env -i HOME="$HOME_FIXTURE" PATH="$PATH" bash "$REPO/scripts/build_env/setup.sh"
	[ "$status" -ne 0 ]
	[ -L "$runtime" ]
}

@test 'setup preserves foreign links and non-owned AGY agents' {
	mkdir -p "$HOME_FIXTURE/.config"
	ln -s "$TEST_ROOT/foreign" "$HOME_FIXTURE/.config/cmux"
	mkdir -p "$HOME_FIXTURE/.agents/skills" "$HOME_FIXTURE/.codex/skills" "$HOME_FIXTURE/.gemini/config/agents/patch-reviewer" "$TEST_ROOT/foreign"
	ln -s "$TEST_ROOT/foreign" "$HOME_FIXTURE/.agents/skills/jj"
	ln -s "$TEST_ROOT/foreign" "$HOME_FIXTURE/.codex/skills/jj"
	ln -s "$TEST_ROOT/foreign" "$HOME_FIXTURE/.gemini/config/agents/patch-reviewer/agent.md"
	mkdir -p "$HOME_FIXTURE/.gemini/config/agents/regular-agent"
	printf 'regular agent\n' >"$HOME_FIXTURE/.gemini/config/agents/regular-agent/agent.md"
	run_setup
	[ "$(readlink "$HOME_FIXTURE/.config/cmux")" = "$TEST_ROOT/foreign" ]
	[ -L "$HOME_FIXTURE/.agents/skills/jj" ]
	[ "$(readlink "$HOME_FIXTURE/.agents/skills/jj")" = "$TEST_ROOT/foreign" ]
	[ -L "$HOME_FIXTURE/.codex/skills/jj" ]
	[ "$(readlink "$HOME_FIXTURE/.codex/skills/jj")" = "$TEST_ROOT/foreign" ]
	[ -L "$HOME_FIXTURE/.gemini/config/agents/patch-reviewer/agent.md" ]
	[ "$(readlink "$HOME_FIXTURE/.gemini/config/agents/patch-reviewer/agent.md")" = "$TEST_ROOT/foreign" ]
	[ "$(cat "$HOME_FIXTURE/.gemini/config/agents/regular-agent/agent.md")" = 'regular agent' ]
	# Runtime file symlink refusal must leave its external target untouched.
	runtime="$HOME_FIXTURE/.local/share/devbox/global/default/runtime-packages"
	rm "$runtime/flake.nix"
	printf 'external sentinel\n' >"$TEST_ROOT/sentinel"
	ln -s "$TEST_ROOT/sentinel" "$runtime/flake.nix"
	run env -i HOME="$HOME_FIXTURE" PATH="$PATH" bash "$REPO/scripts/build_env/setup.sh"
	[ "$status" -ne 0 ]
	[ -L "$runtime/flake.nix" ]
	[ "$(cat "$TEST_ROOT/sentinel")" = 'external sentinel' ]
}

@test 'setup retires only its own mcp-delegate links' {
	mkdir -p "$HOME_FIXTURE/.agents/skills" "$HOME_FIXTURE/.codex/skills"
	ln -s "$(realpath "$REPO")/codex/skills/mcp-delegate" "$HOME_FIXTURE/.agents/skills/mcp-delegate"
	ln -s "$TEST_ROOT/foreign" "$HOME_FIXTURE/.codex/skills/mcp-delegate"

	run_setup

	[ ! -L "$HOME_FIXTURE/.agents/skills/mcp-delegate" ]
	[ "$(readlink "$HOME_FIXTURE/.codex/skills/mcp-delegate")" = "$TEST_ROOT/foreign" ]

	rm "$HOME_FIXTURE/.codex/skills/mcp-delegate"
	ln -s "$(realpath "$REPO")/codex/skills/mcp-delegate" "$HOME_FIXTURE/.codex/skills/mcp-delegate"
	ln -s "$TEST_ROOT/foreign" "$HOME_FIXTURE/.agents/skills/mcp-delegate"

	run_setup

	[ ! -L "$HOME_FIXTURE/.codex/skills/mcp-delegate" ]
	[ "$(readlink "$HOME_FIXTURE/.agents/skills/mcp-delegate")" = "$TEST_ROOT/foreign" ]
}

@test 'setup preserves a real user-owned retired jj directory' {
	mkdir -p "$HOME_FIXTURE/.agents/skills/jj"
	printf 'user jj data\n' >"$HOME_FIXTURE/.agents/skills/jj/data"
	run_setup
	[ -d "$HOME_FIXTURE/.agents/skills/jj" ]
	[ ! -L "$HOME_FIXTURE/.agents/skills/jj" ]
	[ "$(cat "$HOME_FIXTURE/.agents/skills/jj/data")" = 'user jj data' ]
}

stub_kernel() {
	local kernel=$1 release=${2:-synthetic-generic}
	cat >"$BIN/uname" <<EOF
#!/usr/bin/env bash
if [[ \$# -eq 1 && \$1 == -s ]]; then printf '%s\n' '$kernel'; exit; fi
if [[ \$# -eq 1 && \$1 == -r ]]; then printf '%s\n' '$release'; exit; fi
exec /usr/bin/uname "\$@"
EOF
	chmod +x "$BIN/uname"
}

prepare_1password() {
	mkdir -p "$HOME_FIXTURE/.ssh"
	printf 'synthetic-public-key\n' >"$HOME_FIXTURE/.ssh/1password-github.pub"
	printf 'synthetic-signer synthetic-public-key\n' >"$HOME_FIXTURE/.ssh/1password-allowed-signers"
	printf 'synthetic git signing config\n' >"$REPO/gitconfig.1password"
	printf 'synthetic jj signing config\n' >"$REPO/jjconfig.1password.toml"
	mkdir -p "$REPO/scripts/wsl"
	printf 'synthetic WSL git signing config\n' >"$REPO/gitconfig.1password-wsl"
	printf 'synthetic WSL jj signing config\n' >"$REPO/jjconfig.1password-wsl.toml"
	printf '#!/bin/sh\n' >"$REPO/scripts/wsl/1password-ssh-sign"
}

@test 'WSL links WSL signing configs and the agent-pinned signer when key files exist' {
	stub_kernel Linux 6.6.0-microsoft-standard-WSL2
	prepare_1password
	run_setup
	[ "$(readlink "$HOME_FIXTURE/.config/git/1password-signing.inc")" = "$(realpath "$REPO")/gitconfig.1password-wsl" ]
	[ "$(readlink "$HOME_FIXTURE/.config/jj/conf.d/1password-signing.toml")" = "$(realpath "$REPO")/jjconfig.1password-wsl.toml" ]
	[ "$(readlink "$HOME_FIXTURE/.local/bin/1password-ssh-sign")" = "$(realpath "$REPO")/scripts/wsl/1password-ssh-sign" ]
}

@test 'macOS links 1Password signing configs when both prepared key files exist' {
	stub_kernel Darwin
	prepare_1password
	run_setup
	[ "$(readlink "$HOME_FIXTURE/.config/git/1password-signing.inc")" = "$(realpath "$REPO")/gitconfig.1password" ]
	[ "$(readlink "$HOME_FIXTURE/.config/jj/conf.d/1password-signing.toml")" = "$(realpath "$REPO")/jjconfig.1password.toml" ]
}

@test 'signing configs are not linked without both prepared files or on non-WSL Linux' {
	stub_kernel Darwin
	prepare_1password
	: >"$HOME_FIXTURE/.ssh/1password-github.pub"
	run_setup
	[ ! -L "$HOME_FIXTURE/.config/git/1password-signing.inc" ]
	[ ! -L "$HOME_FIXTURE/.config/jj/conf.d/1password-signing.toml" ]
	printf 'synthetic-public-key\n' >"$HOME_FIXTURE/.ssh/1password-github.pub"
	rm "$HOME_FIXTURE/.ssh/1password-allowed-signers"
	run_setup
	[ ! -L "$HOME_FIXTURE/.config/git/1password-signing.inc" ]
	[ ! -L "$HOME_FIXTURE/.config/jj/conf.d/1password-signing.toml" ]

	stub_kernel Linux
	prepare_1password
	run_setup
	[ ! -L "$HOME_FIXTURE/.config/git/1password-signing.inc" ]
	[ ! -L "$HOME_FIXTURE/.config/jj/conf.d/1password-signing.toml" ]
}

@test 'an existing 1Password signing link is kept when prepared key files are later removed' {
	stub_kernel Darwin
	prepare_1password
	run_setup
	rm "$HOME_FIXTURE/.ssh/1password-github.pub" "$HOME_FIXTURE/.ssh/1password-allowed-signers"
	run_setup
	[ "$(readlink "$HOME_FIXTURE/.config/git/1password-signing.inc")" = "$(realpath "$REPO")/gitconfig.1password" ]
	[ "$(readlink "$HOME_FIXTURE/.config/jj/conf.d/1password-signing.toml")" = "$(realpath "$REPO")/jjconfig.1password.toml" ]
}

@test 'setup updates its Codex hooks and keeps hooks added by other tools' {
	local target="$HOME_FIXTURE/.codex/hooks.json" first
	mkdir -p "$HOME_FIXTURE/.codex"
	printf '%s\n' '{"hooks":{"PreToolUse":[{"hooks":[{"command":"\"$HOME\"/.codex/hooks/new.sh"}]}]}}' >"$REPO/codex/hooks.json"
	printf '%s\n' '{"hooks":{"PreToolUse":[{"hooks":[{"command":"\"$HOME\"/.codex/hooks/old.sh"}]},{"hooks":[{"command":"/other/pre.sh"}]}],"Stop":[{"hooks":[{"command":"/other/stop.sh"}]}]}}' >"$target"
	run run_setup
	[ "$status" -eq 0 ]
	[ ! -L "$target" ]
	[ "$(jq -c '.hooks | map_values(map(.hooks[].command))' "$target")" = '{"PreToolUse":["\"$HOME\"/.codex/hooks/new.sh","/other/pre.sh"],"Stop":["/other/stop.sh"]}' ]
	first=$(shasum "$target")
	run run_setup
	[ "$status" -eq 0 ]
	[ "$(shasum "$target")" = "$first" ]
}

@test 'setup leaves an unreadable Codex hooks file untouched and warns' {
	local target="$HOME_FIXTURE/.codex/hooks.json"
	mkdir -p "$HOME_FIXTURE/.codex"
	printf '%s\n' '{"hooks":{}}' >"$REPO/codex/hooks.json"
	printf 'not json\n' >"$target"
	run run_setup
	[ "$status" -eq 0 ]
	[[ "$output" == *"warning: could not update Codex hooks"* ]]
	[ "$(cat "$target")" = 'not json' ]
}

@test 'fresh setup installs Codex hooks without jq' {
	printf '%s\n' '{"hooks":{"PreToolUse":[]}}' >"$REPO/codex/hooks.json"
	printf '#!/usr/bin/env bash\nexit 127\n' >"$BIN/jq"
	chmod +x "$BIN/jq"
	run run_setup
	[ "$status" -eq 0 ]
	cmp "$REPO/codex/hooks.json" "$HOME_FIXTURE/.codex/hooks.json"
}

@test 'setup replaces the old Codex hooks link without changing the repository file' {
	local target="$HOME_FIXTURE/.codex/hooks.json" before
	mkdir -p "$HOME_FIXTURE/.codex"
	printf '%s\n' '{"hooks":{"PreToolUse":[{"hooks":[{"command":"\"$HOME\"/.codex/hooks/new.sh"}]}]}}' >"$REPO/codex/hooks.json"
	before=$(cat "$REPO/codex/hooks.json")
	ln -s "$REPO/codex/hooks.json" "$target"
	run run_setup
	[ "$status" -eq 0 ]
	[ ! -L "$target" ]
	[ "$(jq -c . "$target")" = "$before" ]
	[ "$(cat "$REPO/codex/hooks.json")" = "$before" ]
}

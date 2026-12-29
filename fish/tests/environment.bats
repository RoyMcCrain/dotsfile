#!/usr/bin/env bats

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
FISH_BIN="$(command -v fish)"
FISH_LIB="$(dirname "$FISH_BIN")"
TOOL_PATH="$FISH_LIB:/usr/bin:/bin"

setup() {
	SOCKET_PIDS=()
	SOCKET_PATHS=()
	TEST_ROOT="$BATS_TEST_TMPDIR/env-test"
	HOME="$TEST_ROOT/home"
	STUB_BIN="$TEST_ROOT/stub-bin"
	LOCAL_BIN="$HOME/.local/bin"
	OP_CALL_LOG="$TEST_ROOT/op-called"
	SEC_CALL_LOG="$TEST_ROOT/security-called"
	mkdir -p "$HOME/.config/fish" "$LOCAL_BIN" "$STUB_BIN/devbox-tools"
	install_security_stubs
	export HOME USER="${USER:-testuser}"
	rm -f "$OP_CALL_LOG" "$SEC_CALL_LOG"
	write_bootstrap
	install_empty_fish_extras
}

teardown() {
	local pid socket_path
	for pid in "${SOCKET_PIDS[@]}"; do
		kill "$pid" 2>/dev/null || true
	done
	for socket_path in "${SOCKET_PATHS[@]}"; do
		rm -f "$socket_path"
	done
}

# Keeps nc listening on a Unix socket until teardown. fish only checks that the socket file exists.
listen_unix_socket() {
	local dir=$1 name=$2 _
	(cd "$dir" && exec nc -lU "$name" >/dev/null 2>&1) &
	SOCKET_PIDS+=("$!")
	SOCKET_PATHS+=("$dir/$name")
	for _ in $(seq 50); do
		[[ -S "$dir/$name" ]] && return 0
		sleep 0.1
	done
	return 1
}

write_bootstrap() {
	cat >"$TEST_ROOT/bootstrap.fish" <<'EOF'
# Keep test stubs first: config prepends /usr/bin, and fish --no-config skips normal fish_add_path setup.
function __pin_test_stubs --on-variable PATH
    if test "$PATH[1]" != "$HOME/.local/bin"
        set -gx PATH "$HOME/.local/bin" $PATH
    end
end
set -gx PATH "$HOME/.local/bin" $PATH
function devbox
    $STUB_BIN/devbox $argv
end
function direnv
    return 0
end
function jj
    return 0
end
function fzf
    return 0
end
function uname
    echo Linux
end
EOF
}

install_security_stubs() {
	local command_name marker_file
	for command_name in security op; do
		case "$command_name" in
		security) marker_file="$SEC_CALL_LOG" ;;
		op) marker_file="$OP_CALL_LOG" ;;
		esac
		cat >"$LOCAL_BIN/$command_name" <<EOF
#!/bin/sh
: >"$marker_file"
exit 1
EOF
		chmod +x "$LOCAL_BIN/$command_name"
	done
}

write_devbox_fish_stub() {
	local pnpm_home="${1:-$HOME/.local/share/pnpm}"
	cat >"$STUB_BIN/devbox" <<EOF
#!/bin/sh
if [ "\$1" = global ] && [ "\$2" = shellenv ]; then
  printf '%s\\n' "set -gx PNPM_HOME '$pnpm_home'"
  printf '%s\\n' "set -gx PATH '$STUB_BIN/devbox-tools' \"\\\$PATH\""
fi
EOF
	chmod +x "$STUB_BIN/devbox"
}

write_devbox_zsh_stub() {
	local pnpm_home="${1:-$HOME/.local/share/pnpm}"
	cat >"$STUB_BIN/devbox" <<EOF
#!/bin/sh
if [ "\$1" = global ] && [ "\$2" = shellenv ]; then
  printf '%s\n' "export PNPM_HOME='$pnpm_home'"
  printf '%s\n' "export PATH='$STUB_BIN/devbox-tools':\"\\\$PATH\""
fi
EOF
	chmod +x "$STUB_BIN/devbox"
}

install_empty_fish_extras() {
	: >"$HOME/.config/fish/abbreviations.fish"
	: >"$HOME/.config/fish/fzf.fish"
}

link_repo_config() {
	ln -sf "$REPO_ROOT/fish/config.fish" "$HOME/.config/fish/config.fish"
}

run_fish() {
	env -i \
		HOME="$HOME" \
		XDG_CONFIG_HOME="$HOME/.config" \
		USER="$USER" \
		LANG=C.UTF-8 \
		PATH="$STUB_BIN:$TOOL_PATH" \
		STUB_BIN="$STUB_BIN" \
		"$FISH_BIN" --no-config -c "
		set -gx STUB_BIN '$STUB_BIN'
		source '$TEST_ROOT/bootstrap.fish'
		$1
	"
}

run_zsh_profile() {
	env -i \
		HOME="$HOME" \
		USER="$USER" \
		LANG=C.UTF-8 \
		PATH="$STUB_BIN:/usr/bin:/bin" \
		zsh -f -c "$1"
}

# --- config / API keys ---

@test "fish config resolves security and op to inert temporary stubs" {
	link_repo_config
	write_devbox_fish_stub

	run run_fish "
		source '$HOME/.config/fish/config.fish'
		command -v security
		command -v op
	"

	[ "$status" -eq 0 ]
	[[ "$output" == *"$LOCAL_BIN/security"* ]]
	[[ "$output" == *"$LOCAL_BIN/op"* ]]
	[ ! -e "$SEC_CALL_LOG" ]
	[ ! -e "$OP_CALL_LOG" ]
}

@test "config does not retrieve API keys or invoke security or op at startup" {
	link_repo_config
	write_devbox_fish_stub

	run run_fish "
		source '$HOME/.config/fish/config.fish'
		set -q OPEN_ROUTER_API_KEY; and echo marker:open_router_set; or echo marker:open_router_unset
	"

	[ "$status" -eq 0 ]
	[[ "$output" == *marker:open_router_unset* ]]
	[ ! -e "$SEC_CALL_LOG" ]
	[ ! -e "$OP_CALL_LOG" ]
}

@test "config preserves an API key supplied by op run" {
	link_repo_config
	write_devbox_fish_stub

	run run_fish "
		set -gx OPEN_ROUTER_API_KEY synthetic-op-run-value
		source '$HOME/.config/fish/config.fish'
		test \"\$OPEN_ROUTER_API_KEY\" = synthetic-op-run-value; and echo marker:value_preserved
	"

	[ "$status" -eq 0 ]
	[[ "$output" == *marker:value_preserved* ]]
	[ ! -e "$SEC_CALL_LOG" ]
	[ ! -e "$OP_CALL_LOG" ]
}

# --- 1Password SSH agent ---

@test "fish uses the WSL 1Password socket and prefers the macOS socket when both exist" {
	link_repo_config
	write_devbox_fish_stub
	listen_unix_socket "$HOME" .1password-ssh-agent.sock
	run run_fish "source '$HOME/.config/fish/config.fish'; echo \"sock:\$SSH_AUTH_SOCK\""
	[ "$status" -eq 0 ]
	[[ "$output" == *"sock:$HOME/.1password-ssh-agent.sock"* ]]

	local sock_dir="$HOME/Library/Group Containers/2BUA8C4S2C.com.1password/t"
	mkdir -p "$sock_dir"
	# Bind relative to stay under the unix socket path length limit.
	listen_unix_socket "$sock_dir" agent.sock

	run run_fish "
		set -gx SSH_AUTH_SOCK /tmp/launchd-default
		source '$HOME/.config/fish/config.fish'
		echo \"sock:\$SSH_AUTH_SOCK\"
	"

	[ "$status" -eq 0 ]
	[[ "$output" == *"sock:$sock_dir/agent.sock"* ]]
}

# --- PNPM PATH (fish) ---

@test "fish config appends PNPM_HOME/bin including nonexistent directory" {
	link_repo_config
	write_devbox_fish_stub "$HOME/my pnpm home"

	run run_fish "
		source '$HOME/.config/fish/config.fish'
		set -l want \"\$PNPM_HOME/bin\"
		contains -- \$want \$PATH; and echo marker:pnpm_in_path
	"

	[ "$status" -eq 0 ]
	[[ "$output" == *marker:pnpm_in_path* ]]
}

@test "fish config does not duplicate PNPM bin on re-source" {
	link_repo_config
	write_devbox_fish_stub

	run run_fish "
		source '$HOME/.config/fish/config.fish'
		set -l bin \"\$PNPM_HOME/bin\"
		set -l n1 0
		for p in \$PATH
			test \"\$p\" = \"\$bin\"; and set n1 (math \$n1 + 1)
		end
		source '$HOME/.config/fish/config.fish'
		set -l n2 0
		for p in \$PATH
			test \"\$p\" = \"\$bin\"; and set n2 (math \$n2 + 1)
		end
		test \$n1 -eq 1 -a \$n2 -eq 1; and echo marker:once
	"

	[ "$status" -eq 0 ]
	[[ "$output" == *marker:once* ]]
}

@test "fish config omits PNPM bin when PNPM_HOME is empty" {
	link_repo_config
	cat >"$STUB_BIN/devbox" <<'EOF'
#!/bin/sh
[ "$1 $2" = "global shellenv" ] && printf '%s\n' 'set -gx PNPM_HOME ""'
EOF
	chmod +x "$STUB_BIN/devbox"

	run run_fish "
		source '$HOME/.config/fish/config.fish'
		set -l legacy '$HOME/.local/share/pnpm/bin'
		contains -- \$legacy \$PATH; and echo marker:bad; or echo marker:absent
	"

	[ "$status" -eq 0 ]
	[[ "$output" == *marker:absent* ]]
}

@test "fish PNPM append keeps devbox pnpm ahead of PNPM_HOME bin" {
	link_repo_config
	write_devbox_fish_stub
	printf '%s\n' '#!/bin/sh' 'echo devbox-pnpm' >"$STUB_BIN/devbox-tools/pnpm"
	chmod +x "$STUB_BIN/devbox-tools/pnpm"

	run run_fish "
		source '$HOME/.config/fish/config.fish'
		set -l p (command -v pnpm)
		string match -q '*devbox-tools*' \$p; and echo marker:devbox_first
	"

	[ "$status" -eq 0 ]
	[[ "$output" == *marker:devbox_first* ]]
}

# --- PNPM PATH (zprofile) ---

@test "zprofile appends PNPM_HOME/bin after devbox" {
	write_devbox_zsh_stub "$HOME/zsh pnpm home"

	run run_zsh_profile "
		source '$REPO_ROOT/zprofile'
		parts=( \${(s.:.)PATH} )
		count=0
		for p in \$parts; do
		  [[ \"\$p\" == \"\$PNPM_HOME/bin\" ]] && (( count++ ))
		done
		(( count == 1 )) && echo marker:once
	"

	[ "$status" -eq 0 ]
	[[ "$output" == *marker:once* ]]
}

@test "zprofile idempotent PNPM bin append" {
	write_devbox_zsh_stub

	run run_zsh_profile "
		source '$REPO_ROOT/zprofile'
		parts=( \${(s.:.)PATH} )
		n1=0
		for p in \$parts; do [[ \"\$p\" == \"\$PNPM_HOME/bin\" ]] && (( n1++ )); done
		source '$REPO_ROOT/zprofile'
		parts=( \${(s.:.)PATH} )
		n2=0
		for p in \$parts; do [[ \"\$p\" == \"\$PNPM_HOME/bin\" ]] && (( n2++ )); done
		(( n1 == 1 && n2 == 1 )) && echo marker:once
	"

	[ "$status" -eq 0 ]
	[[ "$output" == *marker:once* ]]
}

@test "zprofile skips PNPM bin when PNPM_HOME unset" {
	cat >"$STUB_BIN/devbox" <<'EOF'
#!/bin/sh
[ "$1 $2" = "global shellenv" ] && export PATH="/usr/bin"
EOF
	chmod +x "$STUB_BIN/devbox"

	run run_zsh_profile "
		unset PNPM_HOME
		source '$REPO_ROOT/zprofile'
		parts=( \${(s.:.)PATH} )
		for p in \$parts; do
		  [[ \"\$p\" == *pnpm/bin* ]] && { echo marker:bad; exit 0; }
		done
		echo marker:absent
	"

	[ "$status" -eq 0 ]
	[[ "$output" == *marker:absent* ]]
}

# --- refresh-global ---

prepare_runtime_refresh() {
	local export_line=$1
	local global_dir="$HOME/.local/share/devbox/global/default"
	mkdir -p "$global_dir/runtime-packages"
	ln -s "$REPO_ROOT/devbox/devbox.json" "$global_dir/devbox.json"
	printf 'old flake\n' >"$global_dir/runtime-packages/flake.nix"
	printf 'old lock\n' >"$global_dir/runtime-packages/flake.lock"
	printf 'old versions\n' >"$global_dir/runtime-packages/versions.json"
	cat >"$STUB_BIN/devbox" <<EOF
#!/bin/sh
if [ "\$1 \$2" = "global shellenv" ]; then
  if [ "\$3 \$4" = "--preserve-path-stack -r" ]; then
    : >'$TEST_ROOT/refresh-called'
    for item in flake.nix flake.lock versions.json; do
      cmp -s '$REPO_ROOT/devbox/runtime-packages/'"\$item" '$global_dir/runtime-packages/'"\$item" || exit 9
    done
    printf '%s\\n' '$export_line'
  fi
fi
EOF
	chmod +x "$STUB_BIN/devbox"
}

@test "fish refresh-global syncs linked runtimes before applying shellenv" {
	link_repo_config
	prepare_runtime_refresh 'export REFRESHED=yes'

	run run_fish "
		source '$HOME/.config/fish/config.fish'
		not cmp -s '$REPO_ROOT/devbox/runtime-packages/flake.nix' '$HOME/.local/share/devbox/global/default/runtime-packages/flake.nix'
		and not cmp -s '$REPO_ROOT/devbox/runtime-packages/flake.lock' '$HOME/.local/share/devbox/global/default/runtime-packages/flake.lock'
		and not cmp -s '$REPO_ROOT/devbox/runtime-packages/versions.json' '$HOME/.local/share/devbox/global/default/runtime-packages/versions.json'
		and refresh-global
		and test \"\$REFRESHED\" = yes
		and echo marker:refreshed
	"

	[ "$status" -eq 0 ]
	[[ "$output" == *marker:refreshed* ]]
	[ -f "$TEST_ROOT/refresh-called" ]
}

@test "zsh refresh-global syncs linked runtimes before applying shellenv" {
	prepare_runtime_refresh 'export REFRESHED=yes'

	run run_zsh_profile "
		alias refresh-global='false'
		source '$REPO_ROOT/zprofile'
		! cmp -s '$REPO_ROOT/devbox/runtime-packages/flake.nix' '$HOME/.local/share/devbox/global/default/runtime-packages/flake.nix' &&
		! cmp -s '$REPO_ROOT/devbox/runtime-packages/flake.lock' '$HOME/.local/share/devbox/global/default/runtime-packages/flake.lock' &&
		! cmp -s '$REPO_ROOT/devbox/runtime-packages/versions.json' '$HOME/.local/share/devbox/global/default/runtime-packages/versions.json' &&
		eval refresh-global &&
		[[ \$REFRESHED == yes ]] &&
		echo marker:refreshed
	"

	[ "$status" -eq 0 ]
	[[ "$output" == *marker:refreshed* ]]
	[ -f "$TEST_ROOT/refresh-called" ]
}

@test "fish refresh-global does not recalculate after rejecting a symlink destination" {
	link_repo_config
	mkdir -p "$HOME/.local/share/devbox/global/default/runtime-packages" "$TEST_ROOT/outside"
	ln -s "$REPO_ROOT/devbox/devbox.json" "$HOME/.local/share/devbox/global/default/devbox.json"
	ln -s "$TEST_ROOT/outside/versions.json" "$HOME/.local/share/devbox/global/default/runtime-packages/versions.json"
	cat >"$STUB_BIN/devbox" <<EOF
#!/bin/sh
if [ "\$1 \$2 \$3 \$4" = "global shellenv --preserve-path-stack -r" ]; then
  : >'$TEST_ROOT/refresh-called'
fi
EOF
	chmod +x "$STUB_BIN/devbox"

	run run_fish "source '$HOME/.config/fish/config.fish'; refresh-global"

	[ "$status" -ne 0 ]
	[ -L "$HOME/.local/share/devbox/global/default/runtime-packages/versions.json" ]
	[ ! -e "$TEST_ROOT/outside/versions.json" ]
	[ ! -e "$TEST_ROOT/refresh-called" ]
}

@test "fish refresh-global leaves an unmanaged global config untouched" {
	link_repo_config
	mkdir -p "$HOME/.local/share/devbox/global/default/runtime-packages"
	printf 'foreign config\n' >"$HOME/.local/share/devbox/global/default/devbox.json"
	printf 'old flake\n' >"$HOME/.local/share/devbox/global/default/runtime-packages/flake.nix"
	cat >"$STUB_BIN/devbox" <<EOF
#!/bin/sh
if [ "\$1 \$2" = "global shellenv" ] && [ "\$3 \$4" = "--preserve-path-stack -r" ]; then
  : >'$TEST_ROOT/refresh-called'
  printf '%s\\n' 'set -gx REFRESHED yes'
fi
EOF
	chmod +x "$STUB_BIN/devbox"

	run run_fish "source '$HOME/.config/fish/config.fish'; refresh-global; test \"\$REFRESHED\" = yes; and echo marker:refreshed"

	[ "$status" -eq 0 ]
	[[ "$output" == *marker:refreshed* ]]
	[ -f "$TEST_ROOT/refresh-called" ]
	[ "$(<"$HOME/.local/share/devbox/global/default/runtime-packages/flake.nix")" = 'old flake' ]
}

# --- WSL gh wrapper PATH ---

install_wsl_gh_wrapper() {
	WSL_BIN="$HOME/.local/share/dotsfile/wsl-bin"
	mkdir -p "$WSL_BIN"
	ln -sf "$REPO_ROOT/scripts/wsl/gh" "$WSL_BIN/gh"
}

@test "fish puts the WSL gh wrapper directory first once across reloads without calling op" {
	link_repo_config
	write_devbox_fish_stub
	install_wsl_gh_wrapper

	run run_fish "
		functions -e __pin_test_stubs
		set -gx PATH '$WSL_BIN' '$WSL_BIN' '$STUB_BIN' \$PATH
		source '$HOME/.config/fish/config.fish'
		source '$HOME/.config/fish/config.fish'
		set -l n (count (string match -- '$WSL_BIN' \$PATH))
		test \$PATH[1] = '$WSL_BIN'; and contains -- '$STUB_BIN' \$PATH; and echo first:ok
		echo count:\$n
	"

	[ "$status" -eq 0 ]
	[[ "$output" == *first:ok* ]]
	[[ "$output" == *count:1* ]]
	[ ! -e "$OP_CALL_LOG" ]
}

@test "zprofile puts the WSL gh wrapper directory first once across reloads without calling op" {
	write_devbox_zsh_stub
	install_wsl_gh_wrapper

	run run_zsh_profile "
		source '$REPO_ROOT/zprofile'
		PATH='$WSL_BIN':\$PATH
		source '$REPO_ROOT/zprofile'
		parts=( \${(s.:.)PATH} )
		n=0
		for p in \$parts; do [[ \"\$p\" == '$WSL_BIN' ]] && (( n++ )); done
		[[ \"\$parts[1]\" == '$WSL_BIN' && \":\$PATH:\" == *:/usr/bin:* ]] && echo first:ok
		echo count:\$n
	"

	[ "$status" -eq 0 ]
	[[ "$output" == *first:ok* ]]
	[[ "$output" == *count:1* ]]
	[ ! -e "$OP_CALL_LOG" ]
}

@test "bash_profile puts the WSL gh wrapper directory first once across reloads" {
	install_wsl_gh_wrapper

	run env -i HOME="$HOME" PATH="/usr/bin:/bin" bash --noprofile --norc -c "
		source '$REPO_ROOT/bash_profile'
		PATH='$WSL_BIN':\$PATH
		source '$REPO_ROOT/bash_profile'
		IFS=: read -r -a parts <<<\"\$PATH\"
		n=0
		for p in \"\${parts[@]}\"; do [[ \"\$p\" == '$WSL_BIN' ]] && n=\$((n + 1)); done
		[[ \"\${parts[0]}\" == '$WSL_BIN' && \":\$PATH:\" == *:/usr/bin:* ]] && echo first:ok
		echo count:\$n
	"

	[ "$status" -eq 0 ]
	[[ "$output" == *first:ok* ]]
	[[ "$output" == *count:1* ]]
	[ ! -e "$OP_CALL_LOG" ]
}

@test "fish ignores a user-owned executable and a foreign gh link" {
	link_repo_config
	write_devbox_fish_stub
	WSL_BIN="$HOME/.local/share/dotsfile/wsl-bin"
	mkdir -p "$WSL_BIN" "$TEST_ROOT/foreign"
	printf '#!/bin/sh\n' >"$WSL_BIN/gh"
	chmod +x "$WSL_BIN/gh"

	run run_fish "
		source '$HOME/.config/fish/config.fish'
		contains -- '$WSL_BIN' \$PATH; and echo marker:bad; or echo marker:absent
	"

	[ "$status" -eq 0 ]
	[[ "$output" == *marker:absent* ]]

	rm "$WSL_BIN/gh"
	printf '#!/bin/sh\n' >"$TEST_ROOT/foreign/gh"
	chmod +x "$TEST_ROOT/foreign/gh"
	ln -s "$TEST_ROOT/foreign/gh" "$WSL_BIN/gh"
	run run_fish "
		source '$HOME/.config/fish/config.fish'
		contains -- '$WSL_BIN' \$PATH; and echo marker:bad; or echo marker:absent
	"
	[ "$status" -eq 0 ]
	[[ "$output" == *marker:absent* ]]
}

@test "shell PATH skips the WSL gh wrapper directory when it has no gh" {
	link_repo_config
	write_devbox_fish_stub
	mkdir -p "$HOME/.local/share/dotsfile/wsl-bin"

	run run_fish "
		source '$HOME/.config/fish/config.fish'
		contains -- '$HOME/.local/share/dotsfile/wsl-bin' \$PATH; and echo marker:bad; or echo marker:absent
	"

	[ "$status" -eq 0 ]
	[[ "$output" == *marker:absent* ]]
}

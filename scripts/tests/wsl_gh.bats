#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
	TEST_ROOT="$BATS_TEST_TMPDIR/gh-fixture"
	REAL_BIN="$TEST_ROOT/real-bin"
	FAKE_BIN="$TEST_ROOT/fake-bin"
	SELF_BIN="$TEST_ROOT/self-bin"
	HOME_DIR="$TEST_ROOT/home"
	RUNTIME="$TEST_ROOT/runtime"
	DATA_HOME="$TEST_ROOT/data"
	GH_LOG="$TEST_ROOT/gh.log"
	OP_LOG="$TEST_ROOT/op.log"
	WRAPPER="$BATS_TEST_DIRNAME/../wsl/gh"
	mkdir -p "$REAL_BIN" "$FAKE_BIN" "$SELF_BIN" "$HOME_DIR/.local/bin" "$HOME_DIR/.local/share/devbox/global/default/.devbox/nix/profile/default/bin" "$RUNTIME"
	ln -s "$(command -v bun)" "$HOME_DIR/.local/share/devbox/global/default/.devbox/nix/profile/default/bin/bun"
	printf '%s\n' '#!/usr/bin/env bash' "printf called >\"\$BUN_LOG\"" 'exit 99' >"$FAKE_BIN/bun"
	chmod +x "$FAKE_BIN/bun"
	chmod 700 "$RUNTIME"
	cat >"$REAL_BIN/gh" <<'EOF'
#!/usr/bin/env bash
printf 'args:' >>"$GH_LOG"
printf ' <%s>' "$@" >>"$GH_LOG"
printf '\nstdin:' >>"$GH_LOG"
if [[ ${GH_STUB_READ_STDIN:-0} == 1 ]]; then cat >>"$GH_LOG"; fi
printf '\ntoken=%s github-token=%s\n' "${GH_TOKEN-}" "${GITHUB_TOKEN-}" >>"$GH_LOG"
exit "${GH_STUB_RC:-0}"
EOF
	cat >"$HOME_DIR/.local/bin/op.exe" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$OP_LOG"
if [[ ${OP_STUB_RC:-0} != 0 ]]; then
	printf '%s\n' "${OP_STUB_STDERR-}" >&2
	exit "$OP_STUB_RC"
fi
printf '%s' "${OP_STUB_PASSWORD- fixture-password}"
EOF
	chmod +x "$REAL_BIN/gh" "$HOME_DIR/.local/bin/op.exe"
	BASE_ENV=(
		PATH="$FAKE_BIN:$REAL_BIN:/usr/bin:/bin"
		BUN_LOG="$TEST_ROOT/bun.log"
		HOME="$HOME_DIR"
		XDG_RUNTIME_DIR="$RUNTIME"
		GH_LOG="$GH_LOG"
		OP_LOG="$OP_LOG"
		TEST_ROOT="$TEST_ROOT"
	)
}

run_gh() { run env -i "${BASE_ENV[@]}" "$@"; }

prepare_isolated_bus() {
	local daemon
	daemon=$(command -v gnome-keyring-daemon) || skip 'GNOME Keyring daemon is unavailable'
	command -v dbus-run-session >/dev/null || skip 'dbus-run-session is unavailable'
	mkdir -p "$DATA_HOME/dbus-1/services"
	cat >"$DATA_HOME/dbus-1/services/org.freedesktop.secrets.service" <<SERVICE
[D-BUS Service]
Name=org.freedesktop.secrets
Exec=$daemon --start --foreground --components=secrets
SERVICE
}

run_isolated_bus() {
	local script=$1
	run env -i "${BASE_ENV[@]}" XDG_DATA_HOME="$DATA_HOME" WRAPPER="$WRAPPER" \
		/usr/bin/dbus-run-session -- /bin/bash -euo pipefail -c "$script"
}

@test 'arguments, stdin, exit status and explicit token bypass are preserved' {
	printf 'input-data' >"$TEST_ROOT/input"
	run env -i "${BASE_ENV[@]}" GH_TOKEN=caller-token GH_STUB_READ_STDIN=1 "$WRAPPER" repo view 'two words' <"$TEST_ROOT/input"
	[ "$status" -eq 0 ]
	[[ $(<"$GH_LOG") == *'<repo> <view> <two words>'*'stdin:input-data'*'token=caller-token'*'github-token='* ]]
	[ ! -e "$OP_LOG" ]

	run_gh GITHUB_TOKEN=other-token GH_STUB_RC=23 "$WRAPPER" repo view
	[ "$status" -eq 23 ]
	[[ $(<"$GH_LOG") == *'github-token=other-token'* ]]
	[ ! -e "$OP_LOG" ]
}

@test '--version bypasses keyring and PATH lookup skips wrapper symlinks and glob characters' {
	ln -s "$WRAPPER" "$SELF_BIN/gh"
	mkdir -p "$TEST_ROOT/cli1"
	printf '#!/bin/sh\nexit 99\n' >"$TEST_ROOT/cli1/gh"
	chmod +x "$TEST_ROOT/cli1/gh"
	run_gh PATH="$SELF_BIN:$TEST_ROOT/cli[1]:$REAL_BIN:/usr/bin:/bin" "$SELF_BIN/gh" --version
	[ "$status" -eq 0 ] || {
		echo "status=$status output=$output"
		false
	}
	[[ $(<"$GH_LOG") == *'<--version>'* ]]
	[ ! -e "$OP_LOG" ]
}

@test 'non-executable gh file on PATH is skipped' {
	mkdir -p "$TEST_ROOT/plain"
	printf 'not executable\n' >"$TEST_ROOT/plain/gh"
	chmod 644 "$TEST_ROOT/plain/gh"
	run_gh PATH="$TEST_ROOT/plain:$REAL_BIN:/usr/bin:/bin" "$WRAPPER" --version
	[ "$status" -eq 0 ]
	[[ $(<"$GH_LOG") == *'<--version>'* ]]
}

@test 'hardlink to wrapper is skipped while finding real gh' {
	local other_bin="$TEST_ROOT/other-bin"
	mkdir -p "$other_bin"
	cp "$WRAPPER" "$SELF_BIN/wrapper"
	ln "$SELF_BIN/wrapper" "$SELF_BIN/gh"
	ln "$SELF_BIN/wrapper" "$other_bin/gh"
	run_gh PATH="$SELF_BIN:$other_bin:$REAL_BIN:/usr/bin:/bin" /usr/bin/timeout 2s "$SELF_BIN/wrapper" --version
	[ "$status" -eq 0 ]
	[[ $(<"$GH_LOG") == *'<--version>'* ]]
}

@test 'missing real gh fails with 127 before op is called' {
	local nogh_bin="$TEST_ROOT/nogh-bin"
	mkdir -p "$nogh_bin"
	ln -s "$(command -v bash)" "$nogh_bin/bash"
	ln -s "$(command -v readlink)" "$nogh_bin/readlink"
	run -127 env -i PATH="$nogh_bin" HOME="$HOME_DIR" XDG_RUNTIME_DIR="$RUNTIME" \
		GH_LOG="$GH_LOG" OP_LOG="$OP_LOG" "$WRAPPER" repo view
	[[ $output == *'本物の gh'* ]]
	[ ! -e "$OP_LOG" ]
	[ ! -e "$GH_LOG" ]
}

@test 'explicit enterprise hosts use enterprise tokens and public hosts use public tokens' {
	run_gh GITHUB_TOKEN=public-token "$WRAPPER" api --hostname ghe.example user
	[ "$status" -ne 0 ]
	[ ! -e "$GH_LOG" ]
	[ ! -e "$OP_LOG" ]

	run_gh GH_ENTERPRISE_TOKEN=enterprise-token "$WRAPPER" api --hostname ghe.example user
	[ "$status" -eq 0 ]
	[[ $(<"$GH_LOG") == *'<api> <--hostname> <ghe.example> <user>'* ]]
	[ ! -e "$OP_LOG" ]

	rm -f "$GH_LOG"
	run_gh GH_ENTERPRISE_TOKEN=enterprise-token "$WRAPPER" api --hostname github.com user
	[ "$status" -ne 0 ]
	[ ! -e "$GH_LOG" ]
}

@test 'local config and alias queries bypass keyring' {
	run env -i "${BASE_ENV[@]}" DBUS_SESSION_BUS_ADDRESS="unix:path=$RUNTIME/missing" "$WRAPPER" config list
	[ "$status" -eq 0 ]
	[[ $(<"$GH_LOG") == *'<config> <list>'* ]]
	[ ! -e "$OP_LOG" ]
	rm -f "$GH_LOG"
	run env -i "${BASE_ENV[@]}" DBUS_SESSION_BUS_ADDRESS="unix:path=$RUNTIME/missing" "$WRAPPER" alias list
	[ "$status" -eq 0 ]
	[[ $(<"$GH_LOG") == *'<alias> <list>'* ]]
	[ ! -e "$OP_LOG" ]
}

@test 'subcommand --help works without a bus but help after -- is data' {
	run env -i "${BASE_ENV[@]}" DBUS_SESSION_BUS_ADDRESS="unix:path=$RUNTIME/missing" "$WRAPPER" repo view --help
	[ "$status" -eq 0 ]
	[[ $(<"$GH_LOG") == *'<repo> <view> <--help>'* ]]
	[ ! -e "$OP_LOG" ]
	rm -f "$GH_LOG"
	run env -i "${BASE_ENV[@]}" DBUS_SESSION_BUS_ADDRESS="unix:path=$RUNTIME/missing" "$WRAPPER" api -- --help
	[ "$status" -ne 0 ]
	[ ! -e "$GH_LOG" ]
	[ ! -e "$OP_LOG" ]
}

@test 'explicit host and repository flags override host defaults, including auth -h' {
	run_gh GH_TOKEN=public "$WRAPPER" auth status -h corp.example
	[ "$status" -ne 0 ]
	[ ! -e "$GH_LOG" ]

	run_gh GH_ENTERPRISE_TOKEN=fixture "$WRAPPER" auth token -h corp.example
	[ "$status" -eq 0 ]
	[[ $(<"$GH_LOG") == *'<auth> <token> <-h> <corp.example>'* ]]

	run_gh GITHUB_ENTERPRISE_TOKEN=fixture "$WRAPPER" auth refresh -h corp.example
	[ "$status" -eq 0 ]
	[[ $(<"$GH_LOG") == *'<auth> <refresh> <-h> <corp.example>'* ]]

	rm -f "$GH_LOG"
	run_gh GH_REPO=corp.example/a/b GH_ENTERPRISE_TOKEN=fixture "$WRAPPER" api --hostname github.com user
	[ "$status" -ne 0 ]
	[ ! -e "$GH_LOG" ]

	run_gh GH_HOST=github.com GH_ENTERPRISE_TOKEN=fixture "$WRAPPER" pr list --repo corp.example/org/repo
	[ "$status" -eq 0 ]
	[[ $(<"$GH_LOG") == *'<pr> <list> <--repo> <corp.example/org/repo>'* ]]

	run_gh GH_TOKEN=public "$WRAPPER" pr list -R org/repo
	[ "$status" -eq 0 ]
	[[ $(<"$GH_LOG") == *'<pr> <list> <-R> <org/repo>'* ]]

	rm -f "$GH_LOG"
	run_gh GH_HOST=corp.example GH_ENTERPRISE_TOKEN=fixture "$WRAPPER" api user
	[ "$status" -eq 0 ]

	rm -f "$GH_LOG"
	run_gh GH_TOKEN=public "$WRAPPER" api --hostname=CORP.GHE.COM user
	[ "$status" -eq 0 ]

	rm -f "$GH_LOG"
	run_gh GH_ENTERPRISE_TOKEN=fixture "$WRAPPER" api -- --hostname corp.example
	[ "$status" -ne 0 ]
	[ ! -e "$GH_LOG" ]
}

@test 'op failure, empty password and multiline password fail closed without leaking output' {
	prepare_isolated_bus
	local script
	script=$(cat <<'SCRIPT'
set +e
env OP_STUB_RC=1 OP_STUB_STDERR=synthetic-op-failure-marker "$WRAPPER" repo view >"$TEST_ROOT/out-failure" 2>&1
failure_rc=$?
env OP_STUB_PASSWORD= "$WRAPPER" repo view >"$TEST_ROOT/out-empty" 2>&1
empty_rc=$?
env OP_STUB_PASSWORD="$BAD_PASSWORD" "$WRAPPER" repo view >"$TEST_ROOT/out-multiline" 2>&1
multiline_rc=$?
set -e
[ "$failure_rc" -ne 0 ]
[[ $(<"$TEST_ROOT/out-failure") == *'1Password からパスワードを取得できません'* ]]
[[ $(<"$TEST_ROOT/out-failure") != *'GNOME Keyring を解除または作成できません'* ]]
[ "$empty_rc" -ne 0 ]
[ "$multiline_rc" -ne 0 ]
if env GH_KEYRING_OP_REF=invalid "$WRAPPER" repo view >"$TEST_ROOT/out-reference" 2>&1; then exit 1; fi
if env OP_STUB_PASSWORD='   ' "$WRAPPER" repo view >"$TEST_ROOT/out-whitespace" 2>&1; then exit 1; fi
if env OP_STUB_PASSWORD=$'bad\rpassword' "$WRAPPER" repo view >"$TEST_ROOT/out-cr" 2>&1; then exit 1; fi
[ "$(wc -l <"$OP_LOG")" -eq 5 ]
[ ! -e "$GH_LOG" ]
for output_file in "$TEST_ROOT"/out-*; do
	output_text=$(<"$output_file")
	[[ $output_text != *synthetic-op-failure-marker* && $output_text != *fixture-password* && $output_text != *bad* && $output_text != *password* ]]
done
SCRIPT
	)
	run env -i "${BASE_ENV[@]}" XDG_DATA_HOME="$DATA_HOME" WRAPPER="$WRAPPER" BAD_PASSWORD=$'bad\npassword' \
		/usr/bin/dbus-run-session -- /bin/bash -euo pipefail -c "$script"
	[ "$status" -eq 0 ] || {
		echo "status=$status output=$output"
		false
	}
}

@test 'only timeouts are reported as a timeout and stop gh' {
	cp "$WRAPPER" "$SELF_BIN/gh"
	printf 'exit 124\n' >"$SELF_BIN/gh-keyring.sh"
	run_gh "$SELF_BIN/gh" repo view
	[ "$status" -eq 124 ]
	[[ $output == *タイムアウト* ]]
	run_gh DBUS_SESSION_BUS_ADDRESS="unix:path=$RUNTIME/missing" "$WRAPPER" auth status -h github.com
	[ "$status" -ne 0 ]
	[[ $output == *D-Bus* && $output != *タイムアウト* ]]
	[ ! -e "$GH_LOG" ]
	[ ! -e "$OP_LOG" ]
}

@test 'missing or non-executable Devbox Bun fails before op is called' {
	prepare_isolated_bus
	local bun="$HOME_DIR/.local/share/devbox/global/default/.devbox/nix/profile/default/bin/bun"
	mv "$bun" "$bun.disabled"
	local script
	script=$(cat <<'SCRIPT'
if "$WRAPPER" repo view; then exit 1; fi
[ ! -e "$OP_LOG" ]
[ ! -e "$GH_LOG" ]
SCRIPT
	)
	run_isolated_bus "$script"
	[ "$status" -eq 0 ]
	: >"$bun"
	run_isolated_bus "$script"
	[ "$status" -eq 0 ]
}

@test 'isolated GNOME keyring unlocks the existing persistent default collection' {
	prepare_isolated_bus
	run_isolated_bus "\"\$WRAPPER\" repo view"
	[ "$status" -eq 0 ]
	mv "$DATA_HOME/keyrings/login.keyring" "$DATA_HOME/keyrings/Default_keyring.keyring"
	printf %s Default_keyring >"$DATA_HOME/keyrings/default"

	local script
	script=$(cat <<'SCRIPT'
collection=/org/freedesktop/secrets/collection/Default_5fkeyring
[ "$(busctl --user get-property org.freedesktop.secrets "$collection" org.freedesktop.Secret.Collection Locked)" = 'b true' ]
"$WRAPPER" repo view
"$WRAPPER" repo view
[ "$(busctl --user get-property org.freedesktop.secrets "$collection" org.freedesktop.Secret.Collection Locked)" = 'b false' ]
[ "$(busctl --user call org.freedesktop.secrets /org/freedesktop/secrets org.freedesktop.Secret.Service ReadAlias s default)" = 'o "/org/freedesktop/secrets/collection/Default_5fkeyring"' ]
[ "$(busctl --user call org.freedesktop.secrets /org/freedesktop/secrets org.freedesktop.Secret.Service ReadAlias s login)" = 'o "/"' ]
[ "$(wc -l <"$OP_LOG")" -eq 2 ]
[ ! -e "$BUN_LOG" ]
SCRIPT
	)
	run_isolated_bus "$script"
	[ "$status" -eq 0 ] || {
		echo "status=$status output=$output"
		false
	}
}

@test 'a default collection that differs from login is not unlocked' {
	prepare_isolated_bus
	run_isolated_bus "\"\$WRAPPER\" repo view"
	[ "$status" -eq 0 ]
	cp "$DATA_HOME/keyrings/login.keyring" "$DATA_HOME/keyrings/other.keyring"
	printf %s other >"$DATA_HOME/keyrings/default"

	run_isolated_bus "\"\$WRAPPER\" repo view"
	[ "$status" -ne 0 ]
	[ "$(wc -l <"$OP_LOG")" -eq 1 ]
}

@test 'a different Secret Service owner stops gh before op reads a password' {
	prepare_isolated_bus
	local script
	script=$(cat <<'SCRIPT'
busctl() {
	if [[ ${!#} == org.gnome.keyring ]]; then echo 's ":1.999"'; else command busctl "$@"; fi
}
export -f busctl
! "$WRAPPER" repo view && [[ ! -e $OP_LOG && ! -e $GH_LOG ]]
SCRIPT
	)
	run_isolated_bus "$script"
	[ "$status" -eq 0 ]
}

@test 'isolated GNOME keyring refuses a session default collection' {
	prepare_isolated_bus
	local script
	script=$(cat <<'SCRIPT'
busctl --user call org.freedesktop.secrets /org/freedesktop/secrets org.freedesktop.Secret.Service SetAlias so default /org/freedesktop/secrets/collection/session
if "$WRAPPER" repo view; then exit 1; fi
[ ! -e "$OP_LOG" ]
[ ! -e "$GH_LOG" ]
SCRIPT
	)
	run_isolated_bus "$script"
	[ "$status" -eq 0 ] || {
		echo "status=$status output=$output"
		false
	}
}

@test 'isolated GNOME keyring creates, caches unlocked state, and unlocks again after relock' {
	prepare_isolated_bus
	local script
	script=$(cat <<'SCRIPT'
"$WRAPPER" repo view
[ "$(wc -l <"$OP_LOG")" -eq 1 ]
"$WRAPPER" repo view
[ "$(wc -l <"$OP_LOG")" -eq 1 ]
busctl --user call org.freedesktop.secrets /org/freedesktop/secrets org.freedesktop.Secret.Service Lock ao 1 /org/freedesktop/secrets/collection/login
if env OP_STUB_PASSWORD=' fixture-passworD' "$WRAPPER" repo view >"$TEST_ROOT/out-unlock" 2>&1; then exit 1; fi
[[ $(<"$TEST_ROOT/out-unlock") == *'GNOME Keyring を解除または作成できません'* ]]
[ "$(wc -l <"$OP_LOG")" -eq 2 ]
gh_count=0
while IFS= read -r line; do
	[[ $line == args:* ]] && ((gh_count += 1))
done <"$GH_LOG"
[ "$gh_count" -eq 2 ]
"$WRAPPER" repo view
[ "$(wc -l <"$OP_LOG")" -eq 3 ]
[[ $(<"$GH_LOG") != *fixture-password* ]]
busctl --user call org.freedesktop.secrets /org/freedesktop/secrets org.freedesktop.Secret.Service Lock ao 1 /org/freedesktop/secrets/collection/login
GH_LOG="$TEST_ROOT/parallel-1.log" "$WRAPPER" repo view &
first_pid=$!
GH_LOG="$TEST_ROOT/parallel-2.log" "$WRAPPER" repo view &
second_pid=$!
first_rc=0
second_rc=0
wait "$first_pid" || first_rc=$?
wait "$second_pid" || second_rc=$?
[ "$first_rc" -eq 0 ]
[ "$second_rc" -eq 0 ]
[ "$(wc -l <"$OP_LOG")" -eq 4 ]
[[ $(<"$TEST_ROOT/parallel-1.log") == *'<repo> <view>'* ]]
[[ $(<"$TEST_ROOT/parallel-2.log") == *'<repo> <view>'* ]]
SCRIPT
	)
	run_isolated_bus "$script"
	[ "$status" -eq 0 ] || {
		echo "status=$status output=$output"
		false
	}
}

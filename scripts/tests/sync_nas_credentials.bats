#!/usr/bin/env bats

setup() {
	TEST_ROOT="$BATS_TEST_TMPDIR/credentials-fixture"
	BIN="$TEST_ROOT/bin"
	mkdir -p "$BIN"
	cat >"$BIN/op.exe" <<'EOF'
#!/usr/bin/env bash
if [[ ${OP_FAIL:-} == "$3" ]]; then
	printf 'synthetic private failure output\n'
	exit 1
fi
case "$3" in
	op://abcdefghijklmnopqrstuvwxyz/NAS\ SMB/username)
		printf '%s' "${OP_USERNAME:-nas-user}"
		;;
	op://abcdefghijklmnopqrstuvwxyz/NAS\ SMB/password) printf '%s' "${OP_PASSWORD-nas-password}" ;;
	*) exit 3 ;;
esac
EOF
	cat >"$BIN/sudo" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$TEST_ROOT/sudo.log"
if [[ $1 == install && $2 == -d ]]; then
	[[ $3 == -m && $4 == 755 && $5 == /etc/samba ]]
elif [[ $1 == install ]]; then
	[[ $2 == -o && $3 == root && $4 == -g && $5 == root && $6 == -m && $7 == 600 && $8 == /dev/stdin ]] || exit 2
	cat >"$TEST_ROOT/installed"
else
	exit 2
fi
EOF
	chmod +x "$BIN/op.exe" "$BIN/sudo"
	PATH="$BIN:/usr/bin:/bin"
	export PATH TEST_ROOT
}

@test 'valid vault id retrieves and installs credentials without exposing them' {
	run "$BATS_TEST_DIRNAME/../wsl/sync_nas_credentials.sh" abcdefghijklmnopqrstuvwxyz
	[ "$status" -eq 0 ]
	[ "$(cat "$TEST_ROOT/installed")" = $'username=nas-user\npassword=nas-password' ]
	[[ $output != *nas-password* ]]
	[[ $(cat "$TEST_ROOT/sudo.log") == *'-o root -g root -m 600 /dev/stdin'* ]]
}

@test 'invalid vault id stops before CLI or sudo' {
	run "$BATS_TEST_DIRNAME/../wsl/sync_nas_credentials.sh" bad
	[ "$status" -eq 2 ]
	[ ! -e "$TEST_ROOT/sudo.log" ]
}

@test 'CLI failure output is suppressed and existing credential file is untouched' {
	printf 'old credentials\n' >"$TEST_ROOT/installed"
	run env OP_FAIL='op://abcdefghijklmnopqrstuvwxyz/NAS SMB/username' "$BATS_TEST_DIRNAME/../wsl/sync_nas_credentials.sh" abcdefghijklmnopqrstuvwxyz
	[ "$status" -eq 1 ]
	[[ $output != *synthetic* ]]
	[ "$(cat "$TEST_ROOT/installed")" = 'old credentials' ]
	[ ! -e "$TEST_ROOT/sudo.log" ]
}

@test 'empty, multiline, and control-containing values are rejected before sudo' {
	for value in '' $'bad\nvalue' $'bad\001value'; do
		run env OP_PASSWORD="$value" "$BATS_TEST_DIRNAME/../wsl/sync_nas_credentials.sh" abcdefghijklmnopqrstuvwxyz
		[ "$status" -eq 1 ]
		[ ! -e "$TEST_ROOT/sudo.log" ]
	done
	run env OP_PASSWORD=$'bad\n' "$BATS_TEST_DIRNAME/../wsl/sync_nas_credentials.sh" abcdefghijklmnopqrstuvwxyz
	[ "$status" -eq 1 ]
	[ ! -e "$TEST_ROOT/sudo.log" ]
}

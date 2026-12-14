#!/usr/bin/env bats

setup() {
	TEST_ROOT="$BATS_TEST_TMPDIR/op-fixture"
	BIN="$TEST_ROOT/bin"
	PARENT_BIN="$TEST_ROOT/parent-bin"
	TMP_DIR="$TEST_ROOT/tmp"
	WORK="$TEST_ROOT/work"
	ARGV_LOG="$TEST_ROOT/op-argv.log"
	WRAPPER="$BATS_TEST_DIRNAME/../wsl/op"
	mkdir -p "$BIN" "$PARENT_BIN" "$TMP_DIR" "$WORK"
	export TEST_ROOT PARENT_BIN ARGV_LOG
	cat >"$BIN/op.exe" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$ARGV_LOG"
# Windows 側には WSLENV に載った OP_ACCOUNT しか届かない
if [[ -n ${OP_ACCOUNT:-} && :${WSLENV:-}: == *:OP_ACCOUNT:* ]]; then
	printf 'account=%s\n' "$OP_ACCOUNT" >>"$ARGV_LOG"
fi
case " $* " in
	*" environment secret list "*)
		# 実際の interop と同じく stdin を読み切る
		cat >/dev/null
		if [[ -n ${OP_LIST_FAIL:-} ]]; then
			printf 'synthetic-list-output\n'
			exit 1
		fi
		printf '[{"name":"SYN_KEY","concealed":true}]\r\n'
		;;
	*" run "*)
		export SYN_KEY=synthetic-secret
		while [[ $1 != -- ]]; do shift; done
		shift
		exec "$@"
		;;
esac
EOF
	cat >"$BIN/wsl.exe" <<'EOF'
#!/usr/bin/env bash
[[ $1 == -d ]] && shift 2
[[ $1 == -e ]] || exit 2
shift
allowed=()
IFS=: read -r -a allowed <<<"${WSLENV:-}" || true
scrubbed=(PATH=/usr/bin:/bin HOME="$HOME")
for name in "${allowed[@]}"; do
	[[ -n ${!name+x} ]] && scrubbed+=("$name=${!name}")
done
exec env -i "${scrubbed[@]}" "$@"
EOF
	cat >"$TEST_ROOT/child.sh" <<'EOF'
#!/usr/bin/env bash
read -r line || line=
printf '%s|%s|%s|%s|%s\n' "$SYN_KEY" "$PARENT_VAR" "$(pwd -P)" "$PATH" "$line"
exit 7
EOF
	chmod +x "$BIN/op.exe" "$BIN/wsl.exe" "$TEST_ROOT/child.sh"
}

@test 'non-run subcommand is forwarded verbatim to op.exe' {
	run env PATH="$BIN:$PATH" WSLENV= "$WRAPPER" --account a vault list
	[ "$status" -eq 0 ]
	[ "$(cat "$ARGV_LOG")" = '--account a vault list' ]
}

@test 'run injects secrets, keeps parent env, cwd and exit status, and removes the env file' {
	cd "$WORK"
	run env PATH="$BIN:$PARENT_BIN:$PATH" WSLENV= TMPDIR="$TMP_DIR" WSL_DISTRO_NAME=Synthetic PARENT_VAR=parent-value \
		"$WRAPPER" run --environment ENV1 -- "$TEST_ROOT/child.sh" <<<'piped-input'
	[ "$status" -eq 7 ]
	[[ $output == "synthetic-secret|parent-value|$(realpath "$WORK")|"*"$PARENT_BIN"*'|piped-input' ]]
	[ -z "$(ls -A "$TMP_DIR")" ]
}

@test 'global account flag is forwarded to both secret listing and run' {
	cd "$WORK"
	run env PATH="$BIN:$PARENT_BIN:$PATH" WSLENV= TMPDIR="$TMP_DIR" WSL_DISTRO_NAME=Synthetic \
		"$WRAPPER" --account acct run --environment ENV1 -- "$TEST_ROOT/child.sh"
	[ "$status" -eq 7 ]
	log=$(cat "$ARGV_LOG")
	[[ $log == *'--account acct environment secret list ENV1 --format json'* ]]
	[[ $log == *'--account acct run --environment ENV1 -- wsl.exe'* ]]
}

@test 'OP_ACCOUNT reaches every op.exe call through WSLENV' {
	cd "$WORK"
	run env PATH="$BIN:$PARENT_BIN:$PATH" WSLENV= TMPDIR="$TMP_DIR" OP_ACCOUNT=acct \
		"$WRAPPER" run --environment ENV1 -- "$TEST_ROOT/child.sh"
	[ "$status" -eq 7 ]
	[ "$(grep -c '^account=acct$' "$ARGV_LOG")" -eq 2 ]
}

@test 'failed secret listing exits non-zero without running the command' {
	cd "$WORK"
	run env PATH="$BIN:$PATH" WSLENV= TMPDIR="$TMP_DIR" OP_LIST_FAIL=1 \
		"$WRAPPER" run --environment ENV1 -- touch "$TEST_ROOT/ran"
	[ "$status" -ne 0 ]
	[[ $output != *synthetic-list-output* ]]
	[ ! -e "$TEST_ROOT/ran" ]
	[[ $(cat "$ARGV_LOG") != *' run '* ]]
}

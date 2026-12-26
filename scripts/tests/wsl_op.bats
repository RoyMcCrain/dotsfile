#!/usr/bin/env bats
# shellcheck disable=SC2030,SC2031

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
	cat >"$TEST_ROOT/stub-lib.sh" <<'EOF'
# WSLENV の名前のうち、指定方向（w: WSL→Windows, u: Windows→WSL）へ渡るものを表示する
wslenv_names() {
	local entry name flags
	local entries=()
	IFS=: read -r -a entries <<<"${WSLENV:-}" || true
	for entry in "${entries[@]}"; do
		name=${entry%%/*}
		flags=
		case $entry in */*) flags=${entry#*/} ;; esac
		[[ -n $name ]] || continue
		if [[ -z $flags || $flags == *"$1"* ]]; then
			printf '%s\n' "$name"
		fi
	done
}
EOF
	cat >"$BIN/op.exe" <<'EOF'
#!/usr/bin/env bash
source "$TEST_ROOT/stub-lib.sh"
printf '%s\n' "$*" >>"$ARGV_LOG"
# Windows 側には WSLENV で w が付いた OP_ACCOUNT だけが届く
if [[ -n ${OP_ACCOUNT:-} ]] && wslenv_names w | grep -qx OP_ACCOUNT; then
	printf 'account=%s\n' "$OP_ACCOUNT" >>"$ARGV_LOG"
fi
synthetic_names() {
	local names=()
	read -r -a names <<<"${SYN_NAMES:-SYN_KEY}" || true
	printf '%s\n' "${names[@]}"
}
case " $* " in
	*" environment secret list "*)
		# 実際の interop と同じく stdin を読み切る
		cat >/dev/null
		if [[ -n ${OP_LIST_FAIL:-} ]]; then
			printf 'synthetic-list-output\n'
			exit 1
		fi
		json=$(synthetic_names | jq -Rsc 'split("\n") | map(select(length > 0) | {name: ., concealed: true})')
		printf '%s\r\n' "$json"
		;;
	*" run "*)
		[[ " $* " == *' --environment '* || " $* " == *' --environment='* ]] || exit 0
		while IFS= read -r name; do
			unset "$name"
			if [[ ${OP_RUN_SKIP:-} != 1 ]]; then export "$name=synthetic-secret"; fi
		done < <(synthetic_names)
		if [[ -n ${SYN_BASH_ENV_FILE:-} ]] && synthetic_names | grep -qx BASH_ENV; then
			export BASH_ENV=$SYN_BASH_ENV_FILE
		fi
		while [[ $1 != -- ]]; do shift; done
		shift
		exec "$@"
		;;
esac
EOF
	cat >"$BIN/wsl.exe" <<'EOF'
#!/bin/bash -p
# -p: 起動時に BASH_ENV などを読まない（Linux 側の bash と同じ前提）
source "$TEST_ROOT/stub-lib.sh"
while [[ $1 == -d || $1 == -u ]]; do
	[[ $1 == -u ]] && printf '%s' "$2" >"$TEST_ROOT/wsl-user"
	shift 2
done
[[ $1 == -e ]] || exit 2
shift
scrubbed=(PATH=/usr/bin:/bin HOME="$HOME")
while IFS= read -r name; do
	[[ -n ${!name+x} ]] && scrubbed+=("$name=${!name}")
done < <(wslenv_names u)
exec env -i "${scrubbed[@]}" "$@"
EOF
	cat >"$TEST_ROOT/child.sh" <<'EOF'
#!/usr/bin/env bash
read -r line || line=
printf 'SYN_KEY=%s\nPARENT_VAR=%s\nname=%s\nenvfile=%s\nWSLENV=%s\nSHELLOPTS=%s\ncwd=%s\nPATH=%s\nSTDIN=%s\n' \
	"$SYN_KEY" "$PARENT_VAR" "$name" "$envfile" "${WSLENV-}" "${SHELLOPTS-}" "$(pwd -P)" "$PATH" "$line"
exit 7
EOF
	chmod +x "$BIN/op.exe" "$BIN/wsl.exe" "$TEST_ROOT/child.sh"
}

field() {
	grep -m1 "^$1=" <<<"$output" | cut -d= -f2-
}

@test 'non-run subcommand and run without environment are forwarded without listing secrets' {
	run env PATH="$BIN:$PATH" WSLENV= "$WRAPPER" --account a vault list
	[ "$status" -eq 0 ]
	[ "$(cat "$ARGV_LOG")" = '--account a vault list' ]

	: >"$ARGV_LOG"
	run env PATH="$BIN:$PATH" WSLENV= "$WRAPPER" run -- touch "$TEST_ROOT/ran"
	[ "$status" -eq 0 ]
	[ "$(cat "$ARGV_LOG")" = "run -- touch $TEST_ROOT/ran" ]
	[ ! -e "$TEST_ROOT/ran" ]
}

@test 'invalid secret names are rejected before run and env file is removed' {
	cd "$WORK"
	run env PATH="$BIN:$PATH" WSLENV= TMPDIR="$TMP_DIR" WSL_DISTRO_NAME=Synthetic \
		SYN_NAMES="SYN_KEY BAD-NAME" \
		"$WRAPPER" run --environment ENV1 -- touch "$TEST_ROOT/ran"
	[ "$status" -ne 0 ]
	[[ $output == *'rejected secret name from environment'* ]]
	[[ $(<"$ARGV_LOG") == *'environment secret list ENV1'* ]]
	[[ ! $(<"$ARGV_LOG") =~ (^|[[:space:]])run([[:space:]]|$) ]]
	[ ! -e "$TEST_ROOT/ran" ]
	[ -z "$(ls -A "$TMP_DIR")" ]
}

@test 'run injects secrets, keeps parent env, cwd and exit status, and removes the env file' {
	cd "$WORK"
	run env PATH="$BIN:$PARENT_BIN:$PATH" WSLENV=PARENT_ONLY TMPDIR="$TMP_DIR" WSL_DISTRO_NAME=Synthetic \
		PARENT_VAR=parent-value name=parent-name envfile=decoy \
		/bin/bash -c 'export SHELLOPTS; exec "$@"' _ "$WRAPPER" run --environment ENV1 -- "$TEST_ROOT/child.sh" \
		<<<'piped-input'
	[ "$status" -eq 7 ]
	[ "$(field SYN_KEY)" = synthetic-secret ]
	[ "$(field PARENT_VAR)" = parent-value ]
	[ "$(field name)" = parent-name ]
	[ "$(field envfile)" = decoy ]
	[ "$(field WSLENV)" = PARENT_ONLY ]
	[ -n "$(field SHELLOPTS)" ]
	[ "$(field cwd)" = "$(realpath "$WORK")" ]
	[[ $(field PATH) == *"$PARENT_BIN"* ]]
	[ "$(field STDIN)" = piped-input ]
	[ "$(cat "$TEST_ROOT/wsl-user")" = "$(id -un)" ]
	[ -z "$(ls -A "$TMP_DIR")" ]
}

assert_account_forwarded() {
	: >"$ARGV_LOG"
	run env PATH="$BIN:$PARENT_BIN:$PATH" WSLENV= TMPDIR="$TMP_DIR" WSL_DISTRO_NAME=Synthetic \
		"$WRAPPER" "$@" --environment ENV1 -- "$TEST_ROOT/child.sh"
	[ "$status" -eq 7 ]
	local log
	log=$(cat "$ARGV_LOG")
	[[ $log == *'--account acct environment secret list ENV1 --format json'* ]]
	[[ $log == *'--account acct run --environment ENV1 -- wsl.exe'* ]]
}

@test 'global account flag is forwarded from either position to secret listing and run' {
	cd "$WORK"
	assert_account_forwarded --account acct run
	assert_account_forwarded run --account acct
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
	[[ ! $(<"$ARGV_LOG") =~ (^|[[:space:]])run([[:space:]]|$) ]]
}

@test 'missing injected secret fails closed even when the parent exports the same name' {
	cd "$WORK"
	run env PATH="$BIN:$PATH" WSLENV= TMPDIR="$TMP_DIR" WSL_DISTRO_NAME=Synthetic \
		SYN_KEY=parent-cred OP_RUN_SKIP=1 \
		"$WRAPPER" run --environment ENV1 -- touch "$TEST_ROOT/ran"
	[ "$status" -ne 0 ]
	[[ $output == *'missing injected secret: SYN_KEY'* ]]
	[ ! -e "$TEST_ROOT/ran" ]
}

@test 'secret named BASH_ENV is not evaluated before the command runs' {
	cd "$WORK"
	printf 'touch "%s"\n' "$TEST_ROOT/bash-env-ran" >"$TEST_ROOT/bash-env.sh"
	run env PATH="$BIN:$PATH" WSLENV= TMPDIR="$TMP_DIR" WSL_DISTRO_NAME=Synthetic \
		SYN_NAMES="SYN_KEY BASH_ENV" SYN_BASH_ENV_FILE="$TEST_ROOT/bash-env.sh" \
		"$WRAPPER" run --environment ENV1 -- /bin/sh -c ": > \"\$1\"" _ "$TEST_ROOT/ran"
	[ "$status" -eq 0 ]
	[ -e "$TEST_ROOT/ran" ]
	[ ! -e "$TEST_ROOT/bash-env-ran" ]
}

@test 'command name containing = is rejected instead of being treated as an env assignment' {
	cd "$WORK"
	run env PATH="$BIN:$PATH" WSLENV= TMPDIR="$TMP_DIR" WSL_DISTRO_NAME=Synthetic \
		"$WRAPPER" run --environment ENV1 -- "SYN_KEY=leak" env
	[ "$status" -ne 0 ]
	[[ $output != *synthetic-secret* ]]
	[[ $output == *'must not contain "="'* ]]
}

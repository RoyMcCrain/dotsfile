#!/usr/bin/env bats

KEY_NAME='dotsfile:gh-token:my.1password.com/imjozobcsnjxscixke37ss7mte/API_KEY'

setup() {
	TEST_ROOT="$BATS_TEST_TMPDIR/gh-fixture"
	OP_BIN="$TEST_ROOT/op-bin"
	KEY_BIN="$TEST_ROOT/key-bin"
	REAL_BIN="$TEST_ROOT/real-bin"
	SELF_BIN="$TEST_ROOT/self-bin"
	TOOLS="$TEST_ROOT/tools"
	KEYRING="$TEST_ROOT/keyring"
	WRAPPER="$BATS_TEST_DIRNAME/../wsl/gh"
	OP_LOG="$TEST_ROOT/op.log"
	KEYCTL_LOG="$TEST_ROOT/keyctl.log"
	GH_LOG="$TEST_ROOT/gh.log"
	mkdir -p "$OP_BIN" "$KEY_BIN" "$REAL_BIN" "$SELF_BIN" "$TOOLS" "$KEYRING" "$TEST_ROOT/home"
	# keyctl を含めない最小ツール群。実環境の keyctl / op / gh は PATH に載せない
	for tool in bash cat jq readlink rm sha1sum; do
		ln -s "$(command -v "$tool")" "$TOOLS/$tool"
	done
	cat >"$REAL_BIN/gh" <<'EOF'
#!/usr/bin/env bash
printf 'token=%s\n' "${GH_TOKEN-}" >>"$GH_LOG"
printf 'args=%s\n' "$*" >>"$GH_LOG"
if [[ $1 == api ]]; then
	[[ -z ${GH_STUB_API_ERR:-} ]] || printf '%s\n' "$GH_STUB_API_ERR" >&2
	exit "${GH_STUB_API_RC:-0}"
fi
exit "${GH_STUB_RC:-0}"
EOF
	cat >"$OP_BIN/op" <<'EOF'
#!/usr/bin/env bash
printf 'op\n' >>"$OP_LOG"
[[ -n ${OP_STUB_VALUE:-} ]] || exit 1
printf '{"value":"%s\\r"}\n' "$OP_STUB_VALUE"
EOF
	# ファイルベースの偽 keyring。鍵名の sha1 を id にする
	cat >"$KEY_BIN/keyctl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$KEYCTL_LOG"
id_of() {
	local id _
	read -r id _ < <(printf '%s' "$1" | sha1sum)
	printf '%s' "$id"
}
case $1 in
search)
	id=$(id_of "$4")
	[[ -e $KEYRING/$id ]] || exit 1
	printf '%s\n' "$id"
	;;
pipe) cat "$KEYRING/$2" ;;
padd)
	id=$(id_of "$3")
	cat >"$KEYRING/$id"
	printf '%s\n' "$id"
	;;
setperm) printf '%s\n' "$3" >"$KEYRING/$2.perm" ;;
timeout) printf '%s\n' "$3" >"$KEYRING/$2.timeout" ;;
unlink) rm -f -- "$KEYRING/$2" "$KEYRING/$2.perm" "$KEYRING/$2.timeout" ;;
*) exit 2 ;;
esac
EOF
	chmod +x "$OP_BIN/op" "$KEY_BIN/keyctl" "$REAL_BIN/gh"
	BASE_ENV=(
		PATH="$OP_BIN:$KEY_BIN:$REAL_BIN:$TOOLS"
		HOME="$TEST_ROOT/home"
		KEYRING="$KEYRING"
		OP_LOG="$OP_LOG"
		KEYCTL_LOG="$KEYCTL_LOG"
		GH_LOG="$GH_LOG"
	)
}

# 空の環境で wrapper を実行する。追加の NAME=value は env にそのまま渡す
run_gh() { run env -i "${BASE_ENV[@]}" "$@"; }

key_path() {
	local id _
	read -r id _ < <(printf '%s' "$KEY_NAME" | sha1sum)
	printf '%s/%s' "$KEYRING" "$id"
}

@test 'cache miss fetches the token from op, strips CR, and stores it with perm 0x3f3f0000 and TTL 3600' {
	run_gh OP_STUB_VALUE=synthetic-token "$WRAPPER" repo view

	[ "$status" -eq 0 ]
	grep -qx 'token=synthetic-token' "$GH_LOG"
	[ "$(cat "$OP_LOG")" = op ]
	[ "$(cat "$(key_path)")" = synthetic-token ]
	[ "$(cat "$(key_path).perm")" = 0x3f3f0000 ]
	[ "$(cat "$(key_path).timeout")" = 3600 ]
	# トークンは keyctl の引数に載せない
	! grep -q synthetic-token "$KEYCTL_LOG"
}

@test 'second call reads the keyring and does not call op' {
	run_gh OP_STUB_VALUE=synthetic-token "$WRAPPER" repo view
	run_gh "$WRAPPER" repo view

	[ "$status" -eq 0 ]
	[ "$(cat "$OP_LOG")" = op ]
	[ "$(grep -c '^token=synthetic-token$' "$GH_LOG")" -eq 2 ]
}

@test 'a caller-supplied GH_TOKEN is passed through without touching op or the keyring' {
	run_gh GH_TOKEN=caller-token "$WRAPPER" repo view

	[ "$status" -eq 0 ]
	grep -qx 'token=caller-token' "$GH_LOG"
	[ ! -e "$OP_LOG" ]
	[ ! -e "$KEYCTL_LOG" ]
}

@test '--version runs the real gh without fetching the token' {
	run_gh "$WRAPPER" --version

	[ "$status" -eq 0 ]
	grep -qx 'args=--version' "$GH_LOG"
	[ ! -e "$OP_LOG" ]
}

@test 'an empty op result exits 1 with the login hint and does not run the real gh' {
	run_gh "$WRAPPER" repo view

	[ "$status" -eq 1 ]
	[[ $output == *'gh auth login は不要'* ]]
	[ ! -e "$GH_LOG" ]
}

@test 'exit 1 with a 401 from api user drops the cached token and keeps the exit code' {
	run_gh OP_STUB_VALUE=synthetic-token GH_STUB_RC=1 GH_STUB_API_RC=1 \
		GH_STUB_API_ERR='gh: Bad credentials (HTTP 401)' "$WRAPPER" repo view

	[ "$status" -eq 1 ]
	[ ! -e "$(key_path)" ]
}

@test 'a non-401 api user failure (network error) keeps the cached token' {
	run_gh OP_STUB_VALUE=synthetic-token GH_STUB_RC=1 GH_STUB_API_RC=1 \
		GH_STUB_API_ERR='error connecting to api.github.com' "$WRAPPER" repo view

	[ "$status" -eq 1 ]
	[ -e "$(key_path)" ]
}

@test 'a PATH entry with glob characters does not select a gh outside PATH' {
	mkdir -p "$TEST_ROOT/cli1"
	printf '#!/usr/bin/env bash\nprintf "rogue=%%s\\n" "${GH_TOKEN-}" >>"$GH_LOG"\n' >"$TEST_ROOT/cli1/gh"
	chmod +x "$TEST_ROOT/cli1/gh"

	run_gh PATH="$TEST_ROOT/cli[1]:$OP_BIN:$KEY_BIN:$REAL_BIN:$TOOLS" OP_STUB_VALUE=synthetic-token "$WRAPPER" repo view

	[ "$status" -eq 0 ]
	! grep -q '^rogue=' "$GH_LOG"
	grep -qx 'token=synthetic-token' "$GH_LOG"
}

@test 'a non-numeric GH_OP_CACHE_TTL exits 2 without running the real gh' {
	run_gh GH_OP_CACHE_TTL=abc OP_STUB_VALUE=synthetic-token "$WRAPPER" repo view

	[ "$status" -eq 2 ]
	[ ! -e "$GH_LOG" ]
}

@test 'exit 1 with a passing api user check keeps the cached token' {
	run_gh OP_STUB_VALUE=synthetic-token GH_STUB_RC=1 GH_STUB_API_RC=0 "$WRAPPER" repo view

	[ "$status" -eq 1 ]
	[ -e "$(key_path)" ]
}

@test 'GH_OP_CACHE_TTL=0 neither reads nor writes the keyring and calls op every run' {
	run_gh GH_OP_CACHE_TTL=0 OP_STUB_VALUE=synthetic-token "$WRAPPER" repo view
	run_gh GH_OP_CACHE_TTL=0 OP_STUB_VALUE=synthetic-token "$WRAPPER" repo view

	[ "$status" -eq 0 ]
	[ "$(grep -c '' "$OP_LOG")" -eq 2 ]
	[ ! -e "$KEYCTL_LOG" ]
}

@test 'without keyctl on PATH the wrapper fetches from op on every run' {
	run_gh PATH="$OP_BIN:$REAL_BIN:$TOOLS" OP_STUB_VALUE=synthetic-token "$WRAPPER" repo view
	run_gh PATH="$OP_BIN:$REAL_BIN:$TOOLS" OP_STUB_VALUE=synthetic-token "$WRAPPER" repo view

	[ "$status" -eq 0 ]
	[ "$(grep -c '' "$OP_LOG")" -eq 2 ]
	grep -qx 'token=synthetic-token' "$GH_LOG"
}

@test 'the token never appears in the wrapper stdout or stderr' {
	run_gh OP_STUB_VALUE=synthetic-token GH_STUB_RC=1 GH_STUB_API_RC=0 "$WRAPPER" repo view

	[ "$status" -eq 1 ]
	[[ $output != *synthetic-token* ]]
}

@test 'a wrapper symlink first on PATH is skipped and the real gh runs once' {
	ln -s "$WRAPPER" "$SELF_BIN/gh"

	run_gh PATH="$SELF_BIN:$OP_BIN:$KEY_BIN:$REAL_BIN:$TOOLS" OP_STUB_VALUE=synthetic-token \
		bash -c 'gh repo view'

	[ "$status" -eq 0 ]
	grep -qx 'token=synthetic-token' "$GH_LOG"
	[ "$(grep -c '' "$GH_LOG")" -eq 2 ]
}

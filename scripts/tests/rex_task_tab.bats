#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
	ROOT=$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd -P)
	TMP="$BATS_TEST_TMPDIR/rex"
	mkdir -p "$TMP"
	export PATH="$TMP:$PATH" REX_CALL="$TMP/call" REX_BLOCK='parent:block'
	export WORKER_OUT="$TMP/worker.out" WORKER_ERR="$TMP/worker.err"
	BRIDGE=(bun --config=/dev/null --no-env-file --no-install run "$ROOT/scripts/rex_task_tab.ts")
	cat >"$TMP/rex" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >"$REX_CALL"
while [[ $# -gt 0 && "$1" != -- ]]; do shift; done
shift
# Like rex window new, return before the worker asks for the job.
REX_BLOCK=block:child nohup "$@" >"$WORKER_OUT" 2>"$WORKER_ERR" </dev/null &
exit 0
SH
	chmod +x "$TMP/rex"
}

teardown() {
	if [[ -s "$TMP/sleep.pid" ]]; then
		kill "$(cat "$TMP/sleep.pid")" 2>/dev/null || true
	fi
}

@test "bridge dispatches exact argv and streams separate output" {
	cat >"$TMP/fixture.sh" <<'SH'
#!/usr/bin/env bash
printf 'out:%s\n' "$1"
printf 'err\n' >&2
printf 'block=%s\n' "$REX_BLOCK"
SH
	chmod +x "$TMP/fixture.sh"
	run "${BRIDGE[@]}" --label '実装｜impl' -- "$BASH" "$TMP/fixture.sh" 'space and "quote"'
	[ "$status" -eq 0 ]
	[[ "$output" == *'out:space and "quote"'* ]]
	[[ "$output" == *'err'* ]]
	[[ "$output" == *'block=block:child'* ]]
	[[ "$(cat "$REX_CALL")" == *'--focus=false'* ]]
}

@test "worker uses its tab block and returns child status and separate streams" {
	cat >"$TMP/child" <<'SH'
#!/usr/bin/env bash
printf 'child stdout\n'
printf 'child stderr\n' >&2
exit 7
SH
	chmod +x "$TMP/child"
	run --separate-stderr "${BRIDGE[@]}" --label 'Web検索｜agy' -- "$TMP/child" banned-query-token
	[ "$status" -eq 7 ]
	[ "$output" = 'child stdout' ]
	[ "$stderr" = 'child stderr' ]
	[[ -s "$WORKER_OUT" && ! -s "$WORKER_ERR" ]]
	[[ "$(cat "$REX_CALL")" != *banned-query-token* ]]
}

@test "failed Rex dispatch reports its status without retrying" {
	cat >"$TMP/rex" <<'SH'
#!/usr/bin/env bash
printf 'called\n' >>"$REX_CALL"
exit 9
SH
	chmod +x "$TMP/rex"
	REX_CALL="$TMP/calls" run --separate-stderr "${BRIDGE[@]}" --label 'Web検索｜agy' -- /bin/true
	[ "$status" -eq 9 ]
	[ "$stderr" = 'rex window new failed (exit 9)' ]
	[ "$(wc -l <"$TMP/calls")" -eq 1 ]
}

@test "Rex dispatch signal status is converted without retrying" {
	cat >"$TMP/rex" <<'SH'
#!/usr/bin/env bash
printf 'called\n' >>"$REX_CALL"
kill -TERM "$$"
SH
	chmod +x "$TMP/rex"
	REX_CALL="$TMP/calls" run --separate-stderr "${BRIDGE[@]}" --label 'Web検索｜agy' -- /bin/true
	[ "$status" -eq 143 ]
	[ "$stderr" = 'rex window new failed (exit 143)' ]
	[ "$(wc -l <"$TMP/calls")" -eq 1 ]
}

@test "worker reports a safe diagnostic when its command cannot start" {
	run -127 --separate-stderr "${BRIDGE[@]}" --label safe-label -- "$TMP/missing-command" secret-argument
	[ "$status" -eq 127 ]
	[ "$stderr" = 'OSError: command could not start' ]
	[[ ! -s "$WORKER_OUT" && ! -s "$WORKER_ERR" ]]
}

@test "parent cancellation stops a helper's TERM-ignoring grandchild" {
	cat >"$TMP/helper.sh" <<'SH'
#!/usr/bin/env bash
bash -c 'trap "" TERM; printf "%s" "$$" >"$1"; while :; do sleep 1; done' _ "$1" &
while :; do sleep 1; done
SH
	chmod +x "$TMP/helper.sh"
	"${BRIDGE[@]}" --label safe-label -- "$BASH" "$TMP/helper.sh" "$TMP/grandchild.pid" &
	parent=$!
	for _ in {1..100}; do
		[[ -s "$TMP/grandchild.pid" ]] && break
		sleep 0.05
	done
	[ -s "$TMP/grandchild.pid" ]
	grandchild=$(cat "$TMP/grandchild.pid")
	kill -TERM "$parent"
	wait "$parent" || true
	for _ in {1..80}; do
		! kill -0 "$grandchild" 2>/dev/null && break
		sleep 0.05
	done
	if kill -0 "$grandchild" 2>/dev/null; then
		return 1
	fi
}

@test "large binary stdout arrives complete and keeps the exit code" {
	cat >"$TMP/large.sh" <<'SH'
#!/usr/bin/env bash
head -c 1048576 /dev/urandom | tee "$1"
exit 3
SH
	chmod +x "$TMP/large.sh"
	export OUT="$TMP/large.out"
	run timeout 30 bash -c '"$@" >"$OUT"' _ "${BRIDGE[@]}" --label 'Web検索｜agy' -- "$BASH" "$TMP/large.sh" "$TMP/expected"
	[ "$status" -eq 3 ]
	[ "$(wc -c <"$OUT" | tr -d ' ')" -eq 1048576 ]
	cmp "$TMP/expected" "$OUT"
}

@test "background grandchild holding stdout does not hang the parent" {
	cat >"$TMP/background.sh" <<'SH'
#!/usr/bin/env bash
sleep 30 &
printf '%s' "$!" >"$1"
printf 'done\n'
SH
	chmod +x "$TMP/background.sh"
	run timeout 20 "${BRIDGE[@]}" --label safe-label -- "$BASH" "$TMP/background.sh" "$TMP/sleep.pid"
	[ "$status" -eq 0 ]
	[[ "$output" == *done* ]]
}

@test "slow reader still receives output left after the child exits" {
	export OUT="$TMP/slow.count"
	run timeout 30 bash -o pipefail -c '"$@" | { sleep 3; wc -c >"$OUT"; }' _ "${BRIDGE[@]}" --label safe-label -- head -c 800000 /dev/zero
	[ "$status" -eq 0 ]
	[ "$(tr -d ' ' <"$OUT")" -eq 800000 ]
}

@test "worker that connects before rex returns still runs the command" {
	sd -F 'exit 0' 'sleep 1' "$TMP/rex"
	run timeout 20 "${BRIDGE[@]}" --label safe-label -- echo ran
	[ "$status" -eq 0 ]
	[ "$output" = ran ]
}

@test "interrupting the worker tab stops the command" {
	sd -F 'exit 0' "echo \"\$!\" >\"$TMP/worker.pid\"" "$TMP/rex"
	"${BRIDGE[@]}" --label safe-label -- "$BASH" -c 'echo "$$" >"$1"; while :; do sleep 1; done' _ "$TMP/sleep.pid" &
	parent=$!
	for _ in {1..100}; do
		[[ -s "$TMP/sleep.pid" && -s "$TMP/worker.pid" ]] && break
		sleep 0.05
	done
	kill -INT "$(cat "$TMP/worker.pid")"
	for _ in {1..100}; do
		kill -0 "$parent" 2>/dev/null || break
		sleep 0.05
	done
	kill "$parent" 2>/dev/null || true
	run kill -0 "$(cat "$TMP/sleep.pid")"
	[ "$status" -ne 0 ]
}

@test "events tab mode passes the tab fd and relays only stderr to the parent" {
	cat >"$TMP/child" <<'SH'
#!/usr/bin/env bash
printf 'plain-stdout\n'
printf 'diag-line\n' >&2
printf 'tab-fd:%s\n' "$REX_TASK_LOG_FD" >&"$REX_TASK_LOG_FD"
SH
	cat >"$TMP/rex" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >"$REX_CALL"
while [[ $# -gt 0 && "$1" != -- ]]; do shift; done
shift
REX_BLOCK=block:child nohup "$@" >"$WORKER_OUT" 2>"$WORKER_ERR" </dev/null &
exit 0
SH
	chmod +x "$TMP/rex" "$TMP/child"
	run --separate-stderr env REX_TASK_LOG=events bun --config=/dev/null --no-env-file --no-install run "$ROOT/scripts/rex_task_tab.ts" --label '実装｜impl' -- "$TMP/child"
	[ "$status" -eq 0 ]
	[ "$output" = 'plain-stdout' ]
	[ "$stderr" = 'diag-line' ]
	[[ "$(cat "$WORKER_OUT")" == *'tab-fd:'* && "$(cat "$WORKER_OUT")" == *'diag-line'* ]]
	[[ "$(cat "$WORKER_OUT")" != *'plain-stdout'* ]]
}

@test "plain tab mode relays stdout and stderr byte-exact and shows them without terminal controls" {
	cat >"$TMP/child" <<'SH'
#!/usr/bin/env bash
printf 'plain-out\n'
printf '\033[31mred\033[0m\n' >&2
SH
	cat >"$TMP/rex" <<'SH'
#!/usr/bin/env bash
while [[ $# -gt 0 && "$1" != -- ]]; do shift; done
shift
REX_BLOCK=block:child nohup "$@" >"$WORKER_OUT" 2>"$WORKER_ERR" </dev/null &
exit 0
SH
	chmod +x "$TMP/rex" "$TMP/child"
	run bash -c 'REX_TASK_LOG=plain bun --config=/dev/null --no-env-file --no-install run "$1" --label "$2" -- "$3" >"$4" 2>"$5"' _ "$ROOT/scripts/rex_task_tab.ts" 'レビュー｜Claude' "$TMP/child" "$TMP/plain.out" "$TMP/plain.err"
	[ "$status" -eq 0 ]
	printf 'plain-out\n' | cmp - "$TMP/plain.out"
	printf '\033[31mred\033[0m\n' | cmp - "$TMP/plain.err"
	[[ "$(cat "$WORKER_OUT")" == *'plain-out'* && "$(cat "$WORKER_OUT")" == *'red'* ]]
	[[ "$(cat "$WORKER_OUT")" != *$'\033[31m'* ]]
}

@test "tab output that cannot open keeps the child streams direct" {
	cat >"$TMP/child" <<'SH'
#!/usr/bin/env bash
printf 'ok-out\n'
printf 'ok-err\n' >&2
SH
	cat >"$TMP/rex" <<'SH'
#!/usr/bin/env bash
while [[ $# -gt 0 && "$1" != -- ]]; do shift; done
shift
REX_BLOCK=block:child nohup "$@" >&- 2>"$WORKER_ERR" </dev/null &
exit 0
SH
	chmod +x "$TMP/rex" "$TMP/child"
	run --separate-stderr env REX_TASK_LOG=plain bun --config=/dev/null --no-env-file --no-install run "$ROOT/scripts/rex_task_tab.ts" --label 'レビュー｜Codex' -- "$TMP/child"
	[ "$status" -eq 0 ]
	[ "$output" = 'ok-out' ]
	[ "$stderr" = 'ok-err' ]
}

@test "unknown tab mode does not expose the tab fd to the child" {
	cat >"$TMP/child" <<'SH'
#!/usr/bin/env bash
printf 'fd:%s\n' "${REX_TASK_LOG_FD-unset}"
printf 'mode:%s\n' "${REX_TASK_LOG-unset}"
SH
	cat >"$TMP/rex" <<'SH'
#!/usr/bin/env bash
while [[ $# -gt 0 && "$1" != -- ]]; do shift; done
shift
REX_BLOCK=block:child nohup "$@" >"$WORKER_OUT" 2>"$WORKER_ERR" </dev/null &
exit 0
SH
	chmod +x "$TMP/rex" "$TMP/child"
	run env REX_TASK_LOG=other bun --config=/dev/null --no-env-file --no-install run "$ROOT/scripts/rex_task_tab.ts" --label 'Web検索｜agy' -- "$TMP/child"
	[ "$status" -eq 0 ]
	[ "$output" = $'fd:unset\nmode:unset' ]
}

@test "plain tab mode keeps a UTF-8 character split across reads intact" {
	cat >"$TMP/child" <<'SH'
#!/usr/bin/env bash
head -c 4097 /dev/zero | tr '\0' a
printf '\xe3'
sleep 0.3
printf '\x81\x82\n'
SH
	cat >"$TMP/rex" <<'SH'
#!/usr/bin/env bash
while [[ $# -gt 0 && "$1" != -- ]]; do shift; done
shift
REX_BLOCK=block:child nohup "$@" >"$WORKER_OUT" 2>"$WORKER_ERR" </dev/null &
exit 0
SH
	chmod +x "$TMP/rex" "$TMP/child"
	run --separate-stderr env REX_TASK_LOG=plain bun --config=/dev/null --no-env-file --no-install run "$ROOT/scripts/rex_task_tab.ts" --label 'レビュー｜Codex' -- "$TMP/child"
	[ "$status" -eq 0 ]
	[[ "$(cat "$WORKER_OUT")" == *'あ'* ]]
	[[ "$(cat "$WORKER_OUT")" != *$'\xef\xbf\xbd'* ]]
}

@test "fallback without the bridge removes the tab fd from the child environment" {
	cat >"$TMP/child" <<'SH'
#!/usr/bin/env bash
printf 'fd:%s\n' "${REX_TASK_LOG_FD-unset}"
SH
	chmod +x "$TMP/child"
	run env -u REX_BLOCK REX_TASK_LOG_FD=9 REX_TASK_LOG=events bun --config=/dev/null --no-env-file --no-install run "$ROOT/scripts/rex_task_tab.ts" --label 'Web検索｜agy' -- "$TMP/child"
	[ "$status" -eq 0 ]
	[ "$output" = 'fd:unset' ]
}

@test "slow parent stderr receives every child stderr byte after the child exits" {
	cat >"$TMP/child" <<'SH'
#!/usr/bin/env bash
head -c 30000 /dev/zero | tr '\0' e >&2
SH
	cat >"$TMP/rex" <<'SH'
#!/usr/bin/env bash
while [[ $# -gt 0 && "$1" != -- ]]; do shift; done
shift
REX_BLOCK=block:child nohup "$@" >"$WORKER_OUT" 2>"$WORKER_ERR" </dev/null &
exit 0
SH
	chmod +x "$TMP/rex" "$TMP/child"
	mkfifo "$TMP/slow.fifo"
	(
		exec 3<"$TMP/slow.fifo"
		sleep 2
		cat <&3 >"$TMP/slow.err"
	) &
	reader=$!
	REX_TASK_LOG=events bun --config=/dev/null --no-env-file --no-install run "$ROOT/scripts/rex_task_tab.ts" --label 'Web検索｜agy' -- "$TMP/child" >/dev/null 2>"$TMP/slow.fifo" && status=0 || status=$?
	wait "$reader"
	[ "$status" -eq 0 ]
	head -c 30000 /dev/zero | tr '\0' e >"$TMP/expected"
	cmp "$TMP/expected" "$TMP/slow.err"
}

@test "broken parent stderr stops the child and fails the job" {
	cat >"$TMP/child" <<'SH'
#!/usr/bin/env bash
head -c 2000000 /dev/zero >&2 && touch "$(dirname "$0")/child.done"
SH
	cat >"$TMP/rex" <<'SH'
#!/usr/bin/env bash
while [[ $# -gt 0 && "$1" != -- ]]; do shift; done
shift
REX_BLOCK=block:child nohup "$@" >"$WORKER_OUT" 2>"$WORKER_ERR" </dev/null &
exit 0
SH
	chmod +x "$TMP/rex" "$TMP/child"
	mkfifo "$TMP/closed.fifo"
	(
		exec 3<"$TMP/closed.fifo"
		head -c 1 <&3 >/dev/null
	) &
	reader=$!
	REX_TASK_LOG=events bun --config=/dev/null --no-env-file --no-install run "$ROOT/scripts/rex_task_tab.ts" --label 'Web検索｜agy' -- "$TMP/child" >/dev/null 2>"$TMP/closed.fifo" && status=0 || status=$?
	wait "$reader" || true
	[ "$status" -ne 0 ]
	[ ! -e "$TMP/child.done" ]
}

@test "parent disconnect ends a worker blocked on full parent stderr after the child exits" {
	cat >"$TMP/child" <<'SH'
#!/usr/bin/env bash
head -c 30000 /dev/zero | tr '\0' e >&2
touch "$(dirname "$0")/child.exited"
SH
	cat >"$TMP/rex" <<'SH'
#!/usr/bin/env bash
while [[ $# -gt 0 && "$1" != -- ]]; do shift; done
shift
REX_BLOCK=block:child nohup "$@" >"$WORKER_OUT" 2>"$WORKER_ERR" </dev/null &
printf '%s\n' "$!" >"$(dirname "$WORKER_OUT")/worker.pid"
exit 0
SH
	chmod +x "$TMP/rex" "$TMP/child"
	mkfifo "$TMP/stuck.fifo"
	(
		exec 3<"$TMP/stuck.fifo"
		exec sleep 10
	) >/dev/null 2>&1 &
	reader=$!
	REX_TASK_LOG=events bun --config=/dev/null --no-env-file --no-install run "$ROOT/scripts/rex_task_tab.ts" --label 'Web検索｜agy' -- "$TMP/child" >"$TMP/launcher.out" 2>"$TMP/stuck.fifo" &
	launcher=$!
	for _ in {1..100}; do
		[[ -e "$TMP/child.exited" ]] && break
		sleep 0.05
	done
	[ -e "$TMP/child.exited" ]
	# The worker polls the child every 0.2 seconds, so one second lets it reach the blocked drain.
	sleep 1
	worker=$(cat "$TMP/worker.pid")
	kill -TERM "$launcher"
	wait "$launcher" || true
	for _ in {1..80}; do
		kill -0 "$worker" 2>/dev/null || break
		sleep 0.05
	done
	kill "$reader" 2>/dev/null || true
	if kill -0 "$worker" 2>/dev/null; then
		kill -KILL "$worker"
		return 1
	fi
}

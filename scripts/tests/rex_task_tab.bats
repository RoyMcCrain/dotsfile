#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
	ROOT=$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd -P)
	TMP="$BATS_TEST_TMPDIR/rex"
	mkdir -p "$TMP"
	export PATH="$TMP:$PATH" REX_CALL="$TMP/call" REX_BLOCK='parent:block'
	export WORKER_OUT="$TMP/worker.out" WORKER_ERR="$TMP/worker.err"
}

@test "bridge dispatches exact argv and streams separate output" {
	cat >"$TMP/fixture.py" <<'PY'
import os, sys
print("out:" + sys.argv[1])
print("err", file=sys.stderr)
print("block=" + os.environ["REX_BLOCK"])
PY
	cat >"$TMP/rex" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >"$REX_CALL"
while [[ $# -gt 0 && "$1" != -- ]]; do shift; done
shift
REX_BLOCK='block:child' nohup "$@" >/dev/null 2>&1 </dev/null &
exit 0
SH
	chmod +x "$TMP/rex"
	run python3 "$ROOT/scripts/rex_task_tab.py" --label '実装｜impl' -- "$(command -v python3)" "$TMP/fixture.py" 'space and "quote"'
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
	cat >"$TMP/rex" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >"$REX_CALL"
while [[ $# -gt 0 && "$1" != -- ]]; do shift; done
shift
# Like rex window new, return before the worker asks for the job.
REX_BLOCK=block:child nohup "$@" >"$WORKER_OUT" 2>"$WORKER_ERR" </dev/null &
exit 0
SH
	chmod +x "$TMP/rex" "$TMP/child"
	export REX_CALL="$TMP/call"
	run --separate-stderr python3 "$ROOT/scripts/rex_task_tab.py" --label 'Web検索｜agy' -- "$TMP/child" banned-query-token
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
	REX_CALL="$TMP/calls" run --separate-stderr python3 "$ROOT/scripts/rex_task_tab.py" --label 'Web検索｜agy' -- /bin/true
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
	REX_CALL="$TMP/calls" run --separate-stderr python3 "$ROOT/scripts/rex_task_tab.py" --label 'Web検索｜agy' -- /bin/true
	[ "$status" -eq 143 ]
	[ "$stderr" = 'rex window new failed (exit 143)' ]
	[ "$(wc -l <"$TMP/calls")" -eq 1 ]
}

@test "worker reports a safe diagnostic when its command cannot start" {
	cat >"$TMP/rex" <<'SH'
#!/usr/bin/env bash
while [[ $# -gt 0 && "$1" != -- ]]; do shift; done
shift
REX_BLOCK=block:child nohup "$@" >"$WORKER_OUT" 2>"$WORKER_ERR" </dev/null &
exit 0
SH
	chmod +x "$TMP/rex"
	run -127 --separate-stderr python3 "$ROOT/scripts/rex_task_tab.py" --label safe-label -- "$TMP/missing-command" secret-argument
	[ "$status" -eq 127 ]
	[ "$stderr" = 'OSError: command could not start' ]
	[[ ! -s "$WORKER_OUT" && ! -s "$WORKER_ERR" ]]
}

@test "parent cancellation stops a helper's TERM-ignoring grandchild" {
	cat >"$TMP/rex" <<'SH'
#!/usr/bin/env bash
while [[ $# -gt 0 && "$1" != -- ]]; do shift; done
shift
REX_BLOCK=block:child nohup "$@" >/dev/null 2>&1 </dev/null &
exit 0
SH
	cat >"$TMP/helper.py" <<'PY'
import subprocess, sys, time
child = subprocess.Popen([sys.executable, "-c", "import os,signal,sys,time; signal.signal(signal.SIGTERM, signal.SIG_IGN); open(sys.argv[1], 'w').write(str(os.getpid())); time.sleep(30)", sys.argv[1]])
while True:
    time.sleep(1)
PY
	chmod +x "$TMP/rex"
	python3 "$ROOT/scripts/rex_task_tab.py" --label safe-label -- "$(command -v python3)" "$TMP/helper.py" "$TMP/grandchild.pid" &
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

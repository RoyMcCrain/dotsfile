#!/usr/bin/env bats
# Offline regression tests for persist-skill.sh (no Cloudflare credentials).

SCRIPT="$BATS_TEST_DIRNAME/../scripts/persist-skill.sh"

setup() {
  local bin="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$bin" "$BATS_TEST_TMPDIR/project"
  # Supply a minimal cloned bundle without contacting GitHub.
  cat >"$bin/git" <<'EOF'
#!/usr/bin/env bash
set -eu
if [[ "$*" == *sparse-checkout* ]]; then
  exit 0
fi
for destination; do :; done
mkdir -p "$destination/skills/turnstile-spin/scripts"
printf 'fixture skill\n' >"$destination/skills/turnstile-spin/SKILL.md"
printf '#!/usr/bin/env bash\n' >"$destination/skills/turnstile-spin/scripts/helper.sh"
EOF
  chmod +x "$bin/git"
  export PATH="$bin:$PATH"
  cd "$BATS_TEST_TMPDIR/project" || return 1
}

last_line() {
  printf '%s\n' "$output" | tail -n 1
}

@test "reports copy_failed when a file blocks the parent directory" {
  printf 'keep this file\n' >.claude

  run bash "$SCRIPT" --path .claude/skills/turnstile-spin/SKILL.md

  [ "$status" -ne 0 ]
  [ "$(last_line)" = '{"status":"error","reason":"copy_failed"}' ]
  [ "$(cat .claude)" = "keep this file" ]
}

@test "copies the bundle into a new target and into an empty existing target" {
  mkdir -p existing/turnstile-spin

  run bash "$SCRIPT" --path new/turnstile-spin/SKILL.md
  [ "$status" -eq 0 ]
  [ "$(cat new/turnstile-spin/SKILL.md)" = "fixture skill" ]
  [ -x new/turnstile-spin/scripts/helper.sh ]

  run bash "$SCRIPT" --path existing/turnstile-spin/SKILL.md
  [ "$status" -eq 0 ]
  jq -e '.status == "ok" and .scripts == ["helper.sh"]' <<<"$(last_line)" >/dev/null
  [ -x existing/turnstile-spin/scripts/helper.sh ]
}

@test "keeps a nonempty target and reports target_not_empty" {
  mkdir turnstile-spin
  printf 'existing skill\n' >turnstile-spin/SKILL.md

  run bash "$SCRIPT" --path turnstile-spin/SKILL.md

  [ "$status" -ne 0 ]
  [ "$(last_line)" = '{"status":"error","reason":"target_not_empty"}' ]
  [ "$(cat turnstile-spin/SKILL.md)" = "existing skill" ]
}

@test "rejects targets that reach outside the project through symlinks" {
  local outside="$BATS_TEST_TMPDIR/outside"
  mkdir -p "$outside"
  ln -s "$outside" link
  ln -s "$outside/missing" dangling

  run bash "$SCRIPT" --path link/turnstile-spin/SKILL.md
  [ "$status" -ne 0 ]
  [ "$(last_line)" = '{"status":"error","reason":"target_outside_project"}' ]
  [ -z "$(ls -A "$outside")" ]

  run bash "$SCRIPT" --path dangling/turnstile-spin/SKILL.md
  [ "$status" -ne 0 ]
  [ "$(last_line)" = '{"status":"error","reason":"target_outside_project"}' ]
  [ ! -e "$outside/missing" ]
}

@test "rejects a target that leaves the project through missing parent directories" {
  run bash "$SCRIPT" --path missing/../../outside/turnstile-spin/SKILL.md

  [ "$status" -ne 0 ]
  [ "$(last_line)" = '{"status":"error","reason":"target_outside_project"}' ]
  [ ! -e "$BATS_TEST_TMPDIR/outside" ]
}

@test "accepts a dot component below a missing directory" {
  run bash "$SCRIPT" --path new/./turnstile-spin/SKILL.md

  [ "$status" -eq 0 ]
  [ -f new/turnstile-spin/SKILL.md ]
}

@test "rejects a target whose physical path ends in a newline" {
  local outside="$BATS_TEST_TMPDIR/outside"
  mkdir -p "$outside" $'data\n'
  ln -s "$outside" data
  ln -s $'data\n' link

  run bash "$SCRIPT" --path link/turnstile-spin/SKILL.md

  [ "$status" -ne 0 ]
  [ -z "$(ls -A "$outside")" ]
}

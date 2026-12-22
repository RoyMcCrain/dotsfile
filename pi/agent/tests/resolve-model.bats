#!/usr/bin/env bats
# shellcheck disable=SC2030,SC2031

setup() {
	TEST_ROOT="$BATS_TEST_TMPDIR/resolve-model"
	FIXTURES="$BATS_TEST_DIRNAME/fixtures"
	mkdir -p "$TEST_ROOT"

	RESOLVER="$BATS_TEST_DIRNAME/../resolve-model.sh"

	CATALOG="$TEST_ROOT/model-roles.json"
	SETTINGS="$TEST_ROOT/settings.json"
	CODEX="$TEST_ROOT/config.toml"

	export MODEL_ROLES_FILE="$CATALOG"
	export PI_SETTINGS_FILE="$SETTINGS"
	export CODEX_CONFIG_FILE="$CODEX"
}

write_catalog() {
	cat >"$CATALOG" <<'EOF'
{
  "roles": {
    "review.test": { "pi": "provider/pi-model:high", "label": "Pi Model" },
    "impl.cursor": { "cursor": "composer-fast", "label": "Composer Fast" },
    "codex.default": { "id": "gpt-test-model", "label": "Codex Test" }
  }
}
EOF
}

write_settings_drifted() {
	cat >"$SETTINGS" <<'EOF'
{
  "defaultProvider": "openai-codex",
  "defaultModel": "runtime-selected-model",
  "enabledModels": ["provider/stale:high"]
}
EOF
}

write_codex_drifted() {
	cat >"$CODEX" <<'EOF'
model = "stale-model-id"
model_reasoning_effort = "medium"
EOF
}

minimal_path_without_sd() {
	local bin="$TEST_ROOT/minimal-path"
	mkdir -p "$bin"
	ln -sf "$(command -v bash)" "$bin/bash"
	ln -sf "$(command -v jq)" "$bin/jq"
	printf '%s\n' "$bin"
}

review_fixture_catalog() {
	cat >"$CATALOG"
}

# Fake `pi --list-models` so -latest resolution never depends on the host.
write_fake_pi() {
	local bin="$TEST_ROOT/fake-pi"
	cat >"$bin" <<'EOF'
#!/usr/bin/env bash
cat <<'LIST'
provider     model                      context
claude-code  claude-opus-4-8            1M
claude-code  claude-opus-5              1M
claude-code  claude-opus-5-10           1M
claude-code  claude-opus-5-6            1M
claude-code  claude-haiku-6-1-20251001  200K
claude-code  claude-haiku-5-20250514    200K
claude-code  claude-haiku-20251001      200K
claude-code  claude-haiku-5-7           1M
claude-code  claude-sonnet-5-6          1M
claude-code  claude-fable-5-2           1M
claude-code  default                    1M
LIST
[[ -z "${FAKE_PI_FAIL:-}" ]] || exit 3
EOF
	chmod +x "$bin"
	export RESOLVE_MODEL_PI_BIN="$bin"
}

@test "resolves .pi for pi roles and .id fallback for codex.default" {
	# Arrange
	write_catalog

	# Act
	run "$RESOLVER" review.test
	[ "$status" -eq 0 ]
	[ "$output" = "provider/pi-model:high" ]

	run "$RESOLVER" codex.default

	# Assert
	[ "$status" -eq 0 ]
	[ "$output" = "gpt-test-model" ]
}

@test "--apply updates Codex and leaves manually scoped Pi settings byte-for-byte unchanged" {
	# Arrange
	write_catalog
	cat >"$SETTINGS" <<'EOF'
{
  "defaultProvider": "anthropic",
  "defaultModel": "runtime-selected-model",
  "defaultThinkingLevel": "max",
  "enabledModels": ["manual/provider-scope"]
}
EOF
	write_codex_drifted
	local settings_before="$TEST_ROOT/settings.before"
	cp "$SETTINGS" "$settings_before"

	# Act
	run "$RESOLVER" --apply

	# Assert
	[ "$status" -eq 0 ]
	cmp -s "$SETTINGS" "$settings_before"
	rg -Fq 'model = "gpt-test-model"' "$CODEX"
}

@test "--apply requires sd and preserves Codex config when it is unavailable" {
	# Arrange
	write_catalog
	write_codex_drifted
	local codex_before="$TEST_ROOT/config.before"
	cp "$CODEX" "$codex_before"
	local minimal_path
	minimal_path="$(minimal_path_without_sd)"

	# Act
	run env PATH="$minimal_path" "$RESOLVER" --apply

	# Assert
	[ "$status" -ne 0 ]
	[[ "$output" == *"sd is required"* ]]
	cmp -s "$CODEX" "$codex_before"
}

@test "--check ignores manually scoped Pi settings and checks Codex only" {
	# Arrange
	write_catalog
	write_settings_drifted
	write_codex_drifted
	local settings_before="$TEST_ROOT/settings.before"
	cp "$SETTINGS" "$settings_before"

	# Act — Codex drift remains an error irrespective of Pi scope.
	run "$RESOLVER" --check
	[ "$status" -ne 0 ]
	[[ "$output" == *"codex model mismatch"* ]]

	# Correct Codex, then check succeeds while Pi settings remain untouched.
	run "$RESOLVER" --apply
	[ "$status" -eq 0 ]
	run "$RESOLVER" --check

	# Assert
	[ "$status" -eq 0 ]
	cmp -s "$SETTINGS" "$settings_before"
}

@test "--apply and --check work without any Pi settings file" {
	# Arrange
	write_catalog
	write_codex_drifted
	rm -f "$SETTINGS"

	# Act — missing Pi settings are irrelevant, while Codex drift is detected.
	run env PI_SETTINGS_FILE="$SETTINGS" "$RESOLVER" --check
	[ "$status" -ne 0 ]
	[[ "$output" == *"codex model mismatch"* ]]
	run env PI_SETTINGS_FILE="$SETTINGS" "$RESOLVER" --apply

	# Assert
	[ "$status" -eq 0 ]
	[ ! -e "$SETTINGS" ]
	rg -Fq 'model = "gpt-test-model"' "$CODEX"
	run env PI_SETTINGS_FILE="$SETTINGS" "$RESOLVER" --check
	[ "$status" -eq 0 ]
}

@test "missing Codex config remains a no-op for apply and check" {
	# Arrange
	write_catalog
	rm -f "$SETTINGS" "$CODEX"

	# Act
	run "$RESOLVER" --apply
	[ "$status" -eq 0 ]
	run "$RESOLVER" --check

	# Assert
	[ "$status" -eq 0 ]
	[ ! -e "$CODEX" ]
	[ ! -e "$SETTINGS" ]
}

write_catalog_with_levels() {
	cat >"$CATALOG" <<'EOF'
{
  "enabledModels": ["provider/pi-model:high"],
  "roles": {
    "review.test": { "pi": "provider/pi-model:high", "label": "Pi Model" },
    "review.antigravity": { "agy": "agy/test-model", "label": "Antigravity Test" },
    "codex.default": { "id": "gpt-test-model", "label": "Codex Test" }
  },
  "reviewTimeouts": {
    "1": { "initial": 45, "retry": 90 },
    "2": { "initial": 180, "retry": 240 }
  },
  "reviewLevels": {
    "1": [
      { "pi": "cursor/fast" },
      { "pi": "anthropic/sonnet:high" },
      { "role": "review.antigravity" }
    ],
    "2": [
      { "pi": "sakana-ai-console/fugu-ultra:high" }
    ]
  }
}
EOF
}

@test "--review-level prints backend, model, initial and retry seconds per reviewer" {
	# Arrange
	write_catalog_with_levels

	# Act
	run "$RESOLVER" --review-level 1

	# Assert
	[ "$status" -eq 0 ]
	[ "${lines[0]}" = "$(printf 'pi	cursor/fast	45	90')" ]
	[ "${lines[1]}" = "$(printf 'pi	anthropic/sonnet:high	45	90')" ]
	[ "${lines[2]}" = "$(printf 'agy	agy/test-model	45	90')" ]
	[ "${#lines[@]}" -eq 3 ]
}

@test "--field cursor resolves .cursor consumer model ids" {
	# Arrange
	write_catalog

	# Act
	run "$RESOLVER" --field cursor impl.cursor

	# Assert
	[ "$status" -eq 0 ]
	[ "$output" = "composer-fast" ]
}

@test "--list includes cursor roles with cursor model ids" {
	# Arrange
	write_catalog

	# Act
	run "$RESOLVER" --list

	# Assert
	[ "$status" -eq 0 ]
	[[ "$output" == *"impl.cursor"$'	'"composer-fast"$'	'"Composer Fast"* ]]
}

@test "--review-level rejects an unknown level" {
	# Arrange
	write_catalog_with_levels

	# Act
	run "$RESOLVER" --review-level 9

	# Assert
	[ "$status" -ne 0 ]
	[[ "$output" == *"unknown review level"* ]]
}

@test "retired Antigravity reviewer role is unavailable in the production catalog" {
	local real_catalog="$BATS_TEST_DIRNAME/../model-roles.json"

	run env MODEL_ROLES_FILE="$real_catalog" "$RESOLVER" --field agy review.antigravity
	[ "$status" -ne 0 ]
	[[ "$output" == *"unknown model role"* ]]
}

@test "--review-level rejects role reference without agy model" {
	cat >"$CATALOG" <<'EOF'
{
  "enabledModels": [],
  "roles": {
    "review.bad": { "pi": "provider/pi-only", "label": "Bad" }
  },
  "reviewTimeouts": { "1": { "initial": 10, "retry": 20 } },
  "reviewLevels": { "1": [ { "role": "review.bad" } ] }
}
EOF

	run "$RESOLVER" --review-level 1
	[ "$status" -ne 0 ]
	[[ "$output" == *no\ agy\ model* ]]
}

@test "--review-level rejects non-positive timeout budgets" {
	cat >"$CATALOG" <<'EOF'
{
  "enabledModels": [],
  "roles": {
    "review.antigravity": { "agy": "agy/test", "label": "Agy" }
  },
  "reviewTimeouts": { "1": { "initial": 0, "retry": 20 } },
  "reviewLevels": { "1": [ { "role": "review.antigravity" } ] }
}
EOF

	run "$RESOLVER" --review-level 1
	[ "$status" -ne 0 ]
	[[ "$output" == *invalid\ reviewTimeouts\ budgets* ]]
}

@test "--review-level rejects entries with both pi and role" {
	cat >"$CATALOG" <<'EOF'
{
  "enabledModels": [],
  "roles": {
    "review.antigravity": { "agy": "agy/test", "label": "Agy" }
  },
  "reviewTimeouts": { "1": { "initial": 10, "retry": 20 } },
  "reviewLevels": { "1": [ { "pi": "provider/model:high", "role": "review.antigravity" } ] }
}
EOF

	run "$RESOLVER" --review-level 1
	[ "$status" -ne 0 ]
	[[ "$output" == *must\ not\ have\ both\ pi\ and\ role* ]]
}

@test "--label falls back to agy model id" {
	cat >"$CATALOG" <<'EOF'
{
  "enabledModels": [],
  "roles": {
    "review.agy-only": { "agy": "gemini-test-model" }
  }
}
EOF

	run "$RESOLVER" --label review.agy-only
	[ "$status" -eq 0 ]
	[ "$output" = "gemini-test-model" ]
}

@test "each parallel-review catalog entry has a single key (pi, role, or current)" {
	local real_catalog="$BATS_TEST_DIRNAME/../model-roles.json"

	jq -e '(.reviewLevels | keys | sort) == ["1", "2"] and (.reviewTimeouts | keys | sort) == ["1", "2"]' "$real_catalog" >/dev/null
	for level in 1 2; do
		jq -e --arg lvl "$level" '
			.reviewLevels[$lvl] as $entries |
			([$entries[] |
				if has("pi") then ("pi:" + .pi)
				elif has("role") then ("role:" + .role)
				elif has("current") then "current"
				else empty end
			] | unique | length == ($entries | length))
		' "$real_catalog" >/dev/null
	done
}

@test "codex apply uses default live path under HOME when CODEX_CONFIG_FILE unset" {
	write_catalog
	write_settings_drifted
	local fake_home="$TEST_ROOT/fake-home"
	local config="$fake_home/.codex/config.toml"
	mkdir -p "$(dirname "$config")"
	cat >"$config" <<'EOF'
model = "stale-model-id"
app_owned = "preserve-me"
EOF

	run env HOME="$fake_home" CODEX_CONFIG_FILE= CODEX_HOME= "$RESOLVER" --apply
	[ "$status" -eq 0 ]
	rg -Fq 'model = "gpt-test-model"' "$config"
	rg -Fq 'app_owned = "preserve-me"' "$config"
}

@test "codex apply respects CODEX_HOME over HOME default" {
	write_catalog
	write_settings_drifted
	local codex_home="$TEST_ROOT/custom-codex"
	local config="$codex_home/config.toml"
	mkdir -p "$codex_home"
	cat >"$config" <<'EOF'
model = "stale-model-id"
EOF

	run env HOME="$TEST_ROOT/unused-home" CODEX_HOME="$codex_home" CODEX_CONFIG_FILE= "$RESOLVER" --apply
	[ "$status" -eq 0 ]
	rg -Fq 'model = "gpt-test-model"' "$config"
	[ ! -f "$TEST_ROOT/unused-home/.codex/config.toml" ]
}

@test "CODEX_CONFIG_FILE overrides CODEX_HOME for codex apply" {
	write_catalog
	write_settings_drifted
	local override="$TEST_ROOT/override/config.toml"
	local codex_home="$TEST_ROOT/custom-codex"
	mkdir -p "$(dirname "$override")" "$codex_home"
	cat >"$override" <<'EOF'
model = "stale-model-id"
EOF
	cat >"$codex_home/config.toml" <<'EOF'
model = "other-stale"
EOF

	run env CODEX_CONFIG_FILE="$override" CODEX_HOME="$codex_home" "$RESOLVER" --apply
	[ "$status" -eq 0 ]
	rg -Fq 'model = "gpt-test-model"' "$override"
	rg -Fq 'model = "other-stale"' "$codex_home/config.toml"
}

@test "codex apply and check do not touch legacy repo codex/config.toml" {
	write_catalog
	write_settings_drifted
	local fake_repo="$TEST_ROOT/fake-repo"
	local fake_home="$TEST_ROOT/fake-home"
	local live="$fake_home/.codex/config.toml"
	local legacy="$fake_repo/codex/config.toml"
	local catalog="$fake_repo/pi/agent/model-roles.json"
	mkdir -p "$(dirname "$live")" "$(dirname "$legacy")" "$(dirname "$catalog")"
	cp "$CATALOG" "$catalog"
	cat >"$live" <<'EOF'
model = "stale-model-id"
app_owned = "preserve-me"
EOF
	cp "$FIXTURES/setup-codex-config/legacy-runtime.toml" "$legacy"
	local legacy_snapshot="$TEST_ROOT/legacy.snapshot"
	cp "$legacy" "$legacy_snapshot"

	run env \
		HOME="$fake_home" \
		CODEX_CONFIG_FILE= \
		CODEX_HOME= \
		MODEL_ROLES_FILE="$catalog" \
		"$RESOLVER" --apply
	[ "$status" -eq 0 ]
	rg -Fq 'model = "gpt-test-model"' "$live"
	rg -Fq 'app_owned = "preserve-me"' "$live"
	cmp -s "$legacy" "$legacy_snapshot"

	printf 'model = "drifted-live-model"\napp_owned = "preserve-me"\n' >"$live"

	run env \
		HOME="$fake_home" \
		CODEX_CONFIG_FILE= \
		CODEX_HOME= \
		MODEL_ROLES_FILE="$catalog" \
		"$RESOLVER" --check
	[ "$status" -ne 0 ]
	cmp -s "$legacy" "$legacy_snapshot"
}

@test "--review-level rejects invalid current model and backend" {
	local real_catalog="$BATS_TEST_DIRNAME/../model-roles.json"

	run env -u PI_PROVIDER -u PI_MODEL -u PI_REASONING_LEVEL \
		MODEL_ROLES_FILE="$real_catalog" "$RESOLVER" --review-level 1 \
		--current-model $'openai-codex/gpt-6-astra:high	injected'
	[ "$status" -ne 0 ]

	run env -u PI_PROVIDER -u PI_MODEL -u PI_REASONING_LEVEL \
		MODEL_ROLES_FILE="$real_catalog" "$RESOLVER" --review-level 1 \
		--current-model "incomplete-model-without-provider"
	[ "$status" -ne 0 ]

	run env -u PI_PROVIDER -u PI_MODEL -u PI_REASONING_LEVEL \
		MODEL_ROLES_FILE="$real_catalog" "$RESOLVER" --review-level 1 \
		--current-backend cursor --current-model "cursor/fast"
	[ "$status" -ne 0 ]
}

@test "review dedupe strips Muse effort off minimal low medium high xhigh max only" {
	review_fixture_catalog <<'EOF'
{
  "enabledModels": [],
  "roles": {
    "review.muse": { "pi": "opencode-go/muse-spark-1.3-contributor:high", "label": "Muse High" },
    "review.antigravity": { "agy": "gemini-3.8-flash-high", "label": "Agy" }
  },
  "reviewTimeouts": { "2": { "initial": 300, "retry": 300 } },
  "reviewLevels": {
    "2": [
      { "role": "review.antigravity" },
      { "pi": "opencode-go/muse-spark-1.3-contributor:high" },
      { "current": true }
    ]
  }
}
EOF
	local muse_high="opencode-go/muse-spark-1.3-contributor:high"
	local agy_model="gemini-3.8-flash-high"

	for effort in low medium minimal off; do
		run env -u PI_PROVIDER -u PI_MODEL -u PI_REASONING_LEVEL \
			"$RESOLVER" --review-level 2 \
			--current-model "opencode-go/muse-spark-1.3-contributor:${effort}"
		[ "$status" -eq 0 ]
		[ "${#lines[@]}" -eq 2 ]
		[ "${lines[0]}" = "$(printf 'agy	%s	300	300' "$agy_model")" ]
		[ "${lines[1]}" = "$(printf 'pi	%s	300	300' "$muse_high")" ]
	done
}

@test "review dedupe does not strip thinking suffix or version tags like 7b" {
	review_fixture_catalog <<'EOF'
{
  "enabledModels": [],
  "roles": {
    "review.muse": { "pi": "opencode-go/muse-spark-1.3-contributor:high", "label": "Muse High" }
  },
  "reviewTimeouts": { "1": { "initial": 10, "retry": 20 } },
  "reviewLevels": {
    "1": [
      { "pi": "opencode-go/muse-spark-1.3-contributor:high" },
      { "current": true }
    ]
  }
}
EOF
	local muse_high="opencode-go/muse-spark-1.3-contributor:high"

	run env -u PI_PROVIDER -u PI_MODEL -u PI_REASONING_LEVEL \
		"$RESOLVER" --review-level 1 \
		--current-model "opencode-go/muse-spark-1.3-contributor:thinking"
	[ "$status" -eq 0 ]
	[ "${#lines[@]}" -eq 2 ]

	run env -u PI_PROVIDER -u PI_MODEL -u PI_REASONING_LEVEL \
		"$RESOLVER" --review-level 1 \
		--current-model "test-provider/some-model-7b:high"
	[ "$status" -eq 0 ]
	[ "${#lines[@]}" -eq 2 ]
	[ "${lines[0]}" = "$(printf 'pi	%s	10	20' "$muse_high")" ]
	[ "${lines[1]}" = "$(printf 'pi	test-provider/some-model-7b:high	10	20')" ]
}

@test "review dedupe matches max and low Muse efforts against fixed Muse high" {
	review_fixture_catalog <<'EOF'
{
  "enabledModels": [],
  "roles": {
    "review.muse": { "pi": "opencode-go/muse-spark-1.3-contributor:high", "label": "Muse High" }
  },
  "reviewTimeouts": { "1": { "initial": 10, "retry": 20 } },
  "reviewLevels": {
    "1": [
      { "pi": "opencode-go/muse-spark-1.3-contributor:high" },
      { "current": true }
    ]
  }
}
EOF
	local muse_high="opencode-go/muse-spark-1.3-contributor:high"

	run env -u PI_PROVIDER -u PI_MODEL -u PI_REASONING_LEVEL \
		"$RESOLVER" --review-level 1 \
		--current-model "opencode-go/muse-spark-1.3-contributor:max"
	[ "$status" -eq 0 ]
	[ "${#lines[@]}" -eq 1 ]
	[ "${lines[0]}" = "$(printf 'pi	%s	10	20' "$muse_high")" ]

	run env -u PI_PROVIDER -u PI_MODEL -u PI_REASONING_LEVEL \
		"$RESOLVER" --review-level 1 \
		--current-model "opencode-go/muse-spark-1.3-contributor:low"
	[ "$status" -eq 0 ]
	[ "${#lines[@]}" -eq 1 ]
}

@test "--review-level rejects string boolean and fractional timeout budgets" {
	review_fixture_catalog <<'EOF'
{
  "enabledModels": [],
  "roles": { "review.antigravity": { "agy": "agy/test", "label": "Agy" } },
  "reviewTimeouts": { "1": { "initial": "300", "retry": 20 } },
  "reviewLevels": { "1": [ { "role": "review.antigravity" } ] }
}
EOF
	run "$RESOLVER" --review-level 1
	[ "$status" -ne 0 ]

	review_fixture_catalog <<'EOF'
{
  "enabledModels": [],
  "roles": { "review.antigravity": { "agy": "agy/test", "label": "Agy" } },
  "reviewTimeouts": { "1": { "initial": true, "retry": 20 } },
  "reviewLevels": { "1": [ { "role": "review.antigravity" } ] }
}
EOF
	run "$RESOLVER" --review-level 1
	[ "$status" -ne 0 ]

	review_fixture_catalog <<'EOF'
{
  "enabledModels": [],
  "roles": { "review.antigravity": { "agy": "agy/test", "label": "Agy" } },
  "reviewTimeouts": { "1": { "initial": 300.5, "retry": 20 } },
  "reviewLevels": { "1": [ { "role": "review.antigravity" } ] }
}
EOF
	run "$RESOLVER" --review-level 1
	[ "$status" -ne 0 ]
}

@test "--review-level rejects static pi and agy strings with whitespace or control chars and emits no stdout" {
	review_fixture_catalog <<'EOF'
{
  "enabledModels": [],
  "roles": { "review.test": { "pi": "provider/model:high", "label": "Ok" } },
  "reviewTimeouts": { "1": { "initial": 10, "retry": 20 } },
  "reviewLevels": { "1": [ { "pi": "provider/bad\nmodel:high" } ] }
}
EOF
	local stdout_file exit_code
	stdout_file="$TEST_ROOT/stdout-pi-bad.txt"
	set +e
	env -u PI_PROVIDER -u PI_MODEL -u PI_REASONING_LEVEL \
		"$RESOLVER" --review-level 1 >"$stdout_file" 2>/dev/null
	exit_code=$?
	set -e
	[ "$exit_code" -ne 0 ]
	[ ! -s "$stdout_file" ]

	review_fixture_catalog <<'EOF'
{
  "enabledModels": [],
  "roles": { "review.test": { "pi": "provider/model:high", "label": "Ok" } },
  "reviewTimeouts": { "1": { "initial": 10, "retry": 20 } },
  "reviewLevels": { "1": [ { "pi": "provider/model	:high" } ] }
}
EOF
	stdout_file="$TEST_ROOT/stdout-pi-tab.txt"
	set +e
	env -u PI_PROVIDER -u PI_MODEL -u PI_REASONING_LEVEL \
		"$RESOLVER" --review-level 1 >"$stdout_file" 2>/dev/null
	exit_code=$?
	set -e
	[ "$exit_code" -ne 0 ]
	[ ! -s "$stdout_file" ]

	review_fixture_catalog <<'EOF'
{
  "enabledModels": [],
  "roles": { "review.bad": { "agy": "agy/bad\nmodel", "label": "Bad" } },
  "reviewTimeouts": { "1": { "initial": 10, "retry": 20 } },
  "reviewLevels": { "1": [ { "role": "review.bad" } ] }
}
EOF
	stdout_file="$TEST_ROOT/stdout-agy-bad.txt"
	set +e
	"$RESOLVER" --review-level 1 >"$stdout_file" 2>/dev/null
	exit_code=$?
	set -e
	[ "$exit_code" -ne 0 ]
	[ ! -s "$stdout_file" ]
}

@test "--review-level rejects non-string role agy and pi model fields" {
	review_fixture_catalog <<'EOF'
{
  "enabledModels": [],
  "roles": { "review.bad": { "agy": 42, "label": "Bad" } },
  "reviewTimeouts": { "1": { "initial": 10, "retry": 20 } },
  "reviewLevels": { "1": [ { "role": "review.bad" } ] }
}
EOF
	run "$RESOLVER" --review-level 1
	[ "$status" -ne 0 ]

	review_fixture_catalog <<'EOF'
{
  "enabledModels": [],
  "roles": { "review.test": { "pi": "provider/model:high", "label": "Ok" } },
  "reviewTimeouts": { "1": { "initial": 10, "retry": 20 } },
  "reviewLevels": { "1": [ { "pi": 99 } ] }
}
EOF
	run "$RESOLVER" --review-level 1
	[ "$status" -ne 0 ]
}

@test "--review-level emits no stdout when valid entries precede a malformed one" {
	review_fixture_catalog <<'EOF'
{
  "enabledModels": [],
  "roles": {
    "review.antigravity": { "agy": "gemini-test", "label": "Agy" },
    "review.muse": { "pi": "opencode-go/muse-spark-1.3-contributor:high", "label": "Muse" }
  },
  "reviewTimeouts": { "2": { "initial": 10, "retry": 20 } },
  "reviewLevels": {
    "2": [
      { "role": "review.antigravity" },
      { "pi": "opencode-go/muse-spark-1.3-contributor:high" },
      { "bogus": true }
    ]
  }
}
EOF
	local stdout_file stderr_file exit_code
	stdout_file="$TEST_ROOT/stdout.txt"
	stderr_file="$TEST_ROOT/stderr.txt"
	set +e
	env -u PI_PROVIDER -u PI_MODEL -u PI_REASONING_LEVEL \
		"$RESOLVER" --review-level 2 \
		--current-model "anthropic/claude-sonnet-5:high" \
		>"$stdout_file" 2>"$stderr_file"
	exit_code=$?
	set -e
	[ "$exit_code" -ne 0 ]
	[ ! -s "$stdout_file" ]
	[ -s "$stderr_file" ]
}

@test "--current-backend agy without explicit model rejects and does not use PI env" {
	review_fixture_catalog <<'EOF'
{
  "enabledModels": [],
  "roles": {
    "review.muse": { "pi": "opencode-go/muse-spark-1.3-contributor:high", "label": "Muse" }
  },
  "reviewTimeouts": { "1": { "initial": 10, "retry": 20 } },
  "reviewLevels": {
    "1": [
      { "pi": "opencode-go/muse-spark-1.3-contributor:high" },
      { "current": true }
    ]
  }
}
EOF
	run env PI_PROVIDER=anthropic PI_MODEL=claude-sonnet-5 PI_REASONING_LEVEL=high \
		"$RESOLVER" --review-level 1 --current-backend agy
	[ "$status" -ne 0 ]

	run env PI_PROVIDER=anthropic PI_MODEL=claude-sonnet-5 \
		"$RESOLVER" --review-level 1 --current-backend unsupported
	[ "$status" -ne 0 ]
}

@test "Pi current provider slash effort only rejects as incomplete model" {
	local real_catalog="$BATS_TEST_DIRNAME/../model-roles.json"

	run env -u PI_PROVIDER -u PI_MODEL -u PI_REASONING_LEVEL \
		MODEL_ROLES_FILE="$real_catalog" "$RESOLVER" --review-level 1 \
		--current-model "openai-codex/:high"
	[ "$status" -ne 0 ]
}

@test "same provider different models are not deduped" {
	review_fixture_catalog <<'EOF'
{
  "enabledModels": [],
  "roles": {
    "review.muse": { "pi": "opencode-go/muse-spark-1.3-contributor:high", "label": "Muse" }
  },
  "reviewTimeouts": { "1": { "initial": 10, "retry": 20 } },
  "reviewLevels": {
    "1": [
      { "pi": "opencode-go/muse-spark-1.3-contributor:high" },
      { "current": true }
    ]
  }
}
EOF
	run env -u PI_PROVIDER -u PI_MODEL -u PI_REASONING_LEVEL \
		"$RESOLVER" --review-level 1 \
		--current-model "opencode-go/another-model:high"
	[ "$status" -eq 0 ]
	[ "${#lines[@]}" -eq 2 ]
	[ "${lines[0]}" = "$(printf 'pi	opencode-go/muse-spark-1.3-contributor:high	10	20')" ]
	[ "${lines[1]}" = "$(printf 'pi	opencode-go/another-model:high	10	20')" ]
}

@test "--review-level rejects empty reviewLevels list" {
	review_fixture_catalog <<'EOF'
{
  "enabledModels": [],
  "roles": {},
  "reviewTimeouts": { "1": { "initial": 10, "retry": 20 } },
  "reviewLevels": { "1": [] }
}
EOF
	run "$RESOLVER" --review-level 1
	[ "$status" -ne 0 ]
}

@test "--review-level rejects current:false before a valid pi entry" {
	review_fixture_catalog <<'EOF'
{
  "enabledModels": [],
  "roles": {},
  "reviewTimeouts": { "1": { "initial": 10, "retry": 20 } },
  "reviewLevels": {
    "1": [
      { "current": false },
      { "pi": "provider/model:high" }
    ]
  }
}
EOF
	local stdout_file="$TEST_ROOT/stdout-invalid-current.txt"
	local stderr_file="$TEST_ROOT/stderr-invalid-current.txt"
	local exit_code

	set +e
	env -u PI_PROVIDER -u PI_MODEL -u PI_REASONING_LEVEL \
		"$RESOLVER" --review-level 1 --current-model "provider/caller:high" \
		>"$stdout_file" 2>"$stderr_file"
	exit_code=$?
	set -e
	[ "$exit_code" -ne 0 ]
	[[ "$(<"$stderr_file")" == *"current must be true"* ]]
	[ ! -s "$stdout_file" ]
}

@test "--review-level rejects more than one current marker in a tier" {
	review_fixture_catalog <<'EOF'
{
  "enabledModels": [],
  "roles": { "review.muse": { "pi": "opencode-go/muse:high", "label": "M" } },
  "reviewTimeouts": { "1": { "initial": 10, "retry": 20 } },
  "reviewLevels": {
    "1": [
      { "current": true },
      { "pi": "opencode-go/muse:high" },
      { "current": true }
    ]
  }
}
EOF
	local stdout_file exit_code
	stdout_file="$TEST_ROOT/stdout-dup-current.txt"
	set +e
	env -u PI_PROVIDER -u PI_MODEL -u PI_REASONING_LEVEL \
		"$RESOLVER" --review-level 1 \
		--current-model "test-provider/caller:high" \
		>"$stdout_file" 2>/dev/null
	exit_code=$?
	set -e
	[ "$exit_code" -ne 0 ]
	[ ! -s "$stdout_file" ]
}

@test "production catalog exposes retained roles and rejects retired roles" {
	local real_catalog="$BATS_TEST_DIRNAME/../model-roles.json"
	export MODEL_ROLES_FILE="$real_catalog"
	run "$RESOLVER" --list
	[ "$status" -eq 0 ]
	[ "$(printf '%s\n' "$output" | cut -f1 | sort)" = "$(printf '%s\n' codex.default impl.default impl.haiku impl.luna impl.muse interactive.claude interactive.codex research.xai review.claude review.codex | sort)" ]
	for role in review.grok review.fugu review.muse review.deepseek route.fugu.base route.fugu.ultra impl.deepseek oss.design oss.impl oss.review; do
		run "$RESOLVER" "$role"
		[ "$status" -ne 0 ]
		[[ "$output" == *"unknown model role"* ]]
	done
	for role in review.codex impl.default impl.haiku impl.luna impl.muse interactive.codex interactive.claude review.claude research.xai; do
		run "$RESOLVER" "$role"
		[ "$status" -eq 0 ]
		case "$role" in
		review.codex | interactive.codex) [[ "$output" == openai/* ]] ;;
		impl.default | impl.luna) [[ "$output" == openai/* ]] ;;
		impl.haiku | review.claude | interactive.claude) [[ "$output" == claude-code/* ]] ;;
		research.xai) [ "$output" = "xai/grok-4.7" ] ;;
		impl.muse) [ "$output" = "meta/muse-spark-1.3-contributor:high" ] ;;
		esac
	done
}

@test "production catalog resolves impl.default to Luna high for Pi" {
	export MODEL_ROLES_FILE="$BATS_TEST_DIRNAME/../model-roles.json"
	run "$RESOLVER" impl.default
	[ "$status" -eq 0 ]
	[ "$output" = "openai/gpt-6-luna:high" ]
}

@test "production catalog resolves impl.haiku to the newest listed Haiku" {
	export MODEL_ROLES_FILE="$BATS_TEST_DIRNAME/../model-roles.json"
	write_fake_pi
	run "$RESOLVER" --field pi impl.haiku
	[ "$status" -eq 0 ]
	[ "$output" = "claude-code/claude-haiku-5-7:high" ]
}

@test "latest resolution stops when pi --list-models fails, even after printing models" {
	export MODEL_ROLES_FILE="$BATS_TEST_DIRNAME/../model-roles.json"
	write_fake_pi
	run env FAKE_PI_FAIL=1 "$RESOLVER" review.claude
	[ "$status" -ne 0 ]
	[[ "$output" == *"pi --list-models claude-code failed"* ]]
	[[ "$output" != *"claude-code/claude-opus"* ]]
}

@test "review tier prints nothing when a later Claude row cannot be resolved" {
	write_fake_pi
	review_fixture_catalog <<'EOF'
{
  "roles": {},
  "reviewTimeouts": { "1": { "initial": 60, "retry": 60 } },
  "reviewLevels": { "1": [
    { "pi": "claude-code/claude-opus-latest:high" },
    { "pi": "claude-code/claude-mythos-latest:high" }
  ] }
}
EOF
	run --separate-stderr "$RESOLVER" --review-level 1
	[ "$status" -ne 0 ]
	[ -z "$output" ]
}

@test "latest resolution leaves the current model and non-Claude -latest ids unchanged" {
	write_fake_pi
	review_fixture_catalog <<'EOF'
{
  "roles": { "other.test": { "pi": "typesafe/jev-latest" } },
  "reviewTimeouts": { "1": { "initial": 60, "retry": 60 } },
  "reviewLevels": { "1": [ { "current": true } ] }
}
EOF
	run "$RESOLVER" other.test
	[ "$status" -eq 0 ]
	[ "$output" = "typesafe/jev-latest" ]
	run "$RESOLVER" --review-level 1 --current-model "other/foo-latest:high"
	[ "$status" -eq 0 ]
	[ "$output" = "$(printf 'pi\tother/foo-latest:high\t60\t60')" ]
}

@test "latest resolution matches the family literally" {
	write_fake_pi
	review_fixture_catalog <<'EOF'
{ "roles": { "review.test": { "pi": "claude-code/claude.opus-latest" } } }
EOF
	run "$RESOLVER" review.test
	[ "$status" -ne 0 ]
	[[ "$output" == *"no claude-code model found"* ]]
}

@test "production Claude roles resolve each family to its newest listed version" {
	export MODEL_ROLES_FILE="$BATS_TEST_DIRNAME/../model-roles.json"
	write_fake_pi
	local role expected
	while read -r role expected; do
		run "$RESOLVER" "$role"
		[ "$status" -eq 0 ]
		[ "$output" = "$expected" ]
	done <<'EOF'
review.claude claude-code/claude-opus-5-10:high
interactive.claude claude-code/claude-opus-5-10
EOF
}

@test "latest resolution applies to any family, including Fable" {
	write_fake_pi
	review_fixture_catalog <<'EOF'
{ "roles": { "review.test": { "pi": "claude-code/claude-fable-latest:max" } } }
EOF
	run "$RESOLVER" review.test
	[ "$status" -eq 0 ]
	[ "$output" = "claude-code/claude-fable-5-2:max" ]
}

@test "latest resolution fails when no model of the family is listed" {
	write_fake_pi
	review_fixture_catalog <<'EOF'
{ "roles": { "review.test": { "pi": "claude-code/claude-mythos-latest:high" } } }
EOF
	run "$RESOLVER" review.test
	[ "$status" -ne 0 ]
	[[ "$output" == *"no claude-code model found for claude-mythos-latest"* ]]
}

@test "production catalog resolves impl.luna for Pi" {
	export MODEL_ROLES_FILE="$BATS_TEST_DIRNAME/../model-roles.json"
	run "$RESOLVER" impl.luna
	[ "$status" -eq 0 ]
	[ "$output" = "openai/gpt-6-luna:high" ]
}

@test "production catalog has no impl.cursor role" {
	export MODEL_ROLES_FILE="$BATS_TEST_DIRNAME/../model-roles.json"
	run "$RESOLVER" --field cursor impl.cursor
	[ "$status" -ne 0 ]
	[[ "$output" == *"unknown model role"* ]]
}

@test "production catalog resolves exactly Codex then Claude for every tier regardless of caller" {
	local real_catalog="$BATS_TEST_DIRNAME/../model-roles.json"
	write_fake_pi
	jq -e '(.reviewLevels | keys | sort) == ["1", "2"] and (.reviewTimeouts | keys | sort) == ["1", "2"]' "$real_catalog" >/dev/null
	export MODEL_ROLES_FILE="$real_catalog"
	for level in 1 2; do
		for caller in codex muse; do
			if [ "$caller" = "codex" ]; then
				run env -u PI_PROVIDER -u PI_MODEL "$RESOLVER" --review-level "$level"
			else
				run env PI_PROVIDER=meta PI_MODEL=muse-spark-1.3:high "$RESOLVER" --review-level "$level"
			fi
			[ "$status" -eq 0 ]
			local lines=()
			mapfile -t lines <<<"$output"
			[ "${#lines[@]}" -eq 2 ]
			[[ "${lines[0]}" == $'pi	'* ]]
			[[ "${lines[1]}" == $'pi	'* ]]
			local codex="${lines[0]#*$'	'}"
			local claude="${lines[1]#*$'	'}"
			codex="${codex%%$'	'*}"
			claude="${claude%%$'	'*}"
			case "$level" in
			1)
				[ "$codex" = "openai/gpt-6.3-astra:xhigh" ] && [ "$claude" = "claude-code/claude-sonnet-5-6:high" ]
				[ "${lines[0]}" = "$(printf 'pi\topenai/gpt-6.3-astra:xhigh\t600\t600')" ]
				[ "${lines[1]}" = "$(printf 'pi\tclaude-code/claude-sonnet-5-6:high\t600\t600')" ]
				;;
			2)
				[ "$codex" = "openai/gpt-6.3-astra:max" ] && [ "$claude" = "claude-code/claude-opus-5-10:max" ]
				[ "${lines[0]}" = "$(printf 'pi\topenai/gpt-6.3-astra:max\t600\t900')" ]
				[ "${lines[1]}" = "$(printf 'pi\tclaude-code/claude-opus-5-10:max\t600\t900')" ]
				;;
			esac
		done
	done
	for level in 3 4 5; do
		run env MODEL_ROLES_FILE="$real_catalog" "$RESOLVER" --review-level "$level"
		[ "$status" -ne 0 ]
		[[ "$output" == *"unknown review level"* ]]
	done
}
@test "unused extensions are excluded while the extension glob remains enabled" {
	local real_settings="$BATS_TEST_DIRNAME/../settings.json"
	run jq -e '
		.extensions as $extensions |
		($extensions | index("extensions/*.ts") != null) and
		(["auto-continue-after-compact.ts", "local-openai.ts", "openrouter-balance.ts", "save-compaction-log.ts"] |
			all(. as $name | $extensions | index("-extensions/" + $name) != null)) and
		(["codex-usage.ts", "cmux-session-name.ts", "repo-memory-local.ts", "workspace-cd.ts"] |
			all(. as $name | $extensions | index("-extensions/" + $name) == null))
	' "$real_settings"
	[ "$status" -eq 0 ]

	local name
	for name in auto-continue-after-compact.ts local-openai.ts openrouter-balance.ts save-compaction-log.ts; do
		[ -f "$BATS_TEST_DIRNAME/../extensions/$name" ]
	done
}

@test "standalone Claude role keeps its label" {
	local real_catalog="$BATS_TEST_DIRNAME/../model-roles.json"
	local real_settings="$BATS_TEST_DIRNAME/../settings.json"
	run env MODEL_ROLES_FILE="$real_catalog" "$RESOLVER" --label review.claude
	[ "$status" -eq 0 ]
	[ "$output" = "Claude Opus (latest) High" ]
	jq -e '[.. | strings | select(test("anthropic/claude-opus-5:"))] | length == 0' "$real_catalog" >/dev/null
	jq -e '[.. | strings | select(test("anthropic/claude-opus-5:"))] | length == 0' "$real_settings" >/dev/null
}

@test "Astra default and standalone Codex role remain separate from review tiers" {
	local real_catalog="$BATS_TEST_DIRNAME/../model-roles.json"
	local codex_id
	codex_id=$(jq -r '.roles["codex.default"].id' "$real_catalog")
	[ "$codex_id" = "gpt-6-astra" ]
	run env MODEL_ROLES_FILE="$real_catalog" "$RESOLVER" review.codex
	[ "$status" -eq 0 ]
	[ "$output" = "openai/gpt-6.3-astra:high" ]
	run env MODEL_ROLES_FILE="$real_catalog" "$RESOLVER" --label review.codex
	[ "$status" -eq 0 ]
	[ "$output" = "Codex GPT-6.3 Astra High" ]
	run env MODEL_ROLES_FILE="$real_catalog" "$RESOLVER" codex.default
	[ "$status" -eq 0 ]
	[ "$output" = "$codex_id" ]
	jq -e '[.. | strings | select(startswith("openai-codex/"))] | length == 0' "$real_catalog" >/dev/null
}

#!/usr/bin/env bats

setup() {
	HOOK="$BATS_TEST_DIRNAME/../../claude/hooks/block-dangerous-commands.sh"
	SETTINGS="$BATS_TEST_DIRNAME/../../claude/settings.json"
}

invoke_hook() {
	printf '%s' "$1" | bash "$HOOK"
}

@test "Read allows sample suffixes and denies real env names" {
	for path in '.env.example' '.env.example.local' '.env.example.bak' '/repo/.env.example.local' '/repo/.env.example.bak'; do
		run invoke_hook "$(jq -cn --arg path "$path" '{tool_name:"Read",tool_input:{file_path:$path}}')"
		[ "$status" -eq 0 ]
		[ -z "$output" ]
	done
	for path in '/repo/.env.production.local' '/repo/.env.local'; do
		run invoke_hook "{\"tool_name\":\"Read\",\"tool_input\":{\"file_path\":\"$path\"}}"
		[[ "$output" == *'"permissionDecision":"deny"'* ]]
	done
}

@test "Bash uses shared env path policy for tokens and option values" {
	for command in \
		'cat .env.example' \
		'cat .env.example.local' \
		'cat .env.example.bak' \
		'cat /repo/.env.example.local' \
		'cat ".env.example.local"' \
		'cat /repo/.env.example.local /repo/.env.local' \
		'cat ".env.example.local" "/repo/.env.local"' \
		'cat /repo/.env.local' \
		'cat "config/.env.production.local"' \
		'rg --file=.env.example.local x' \
		'rg --file=.env.local x' \
		'cat .env.example.key' \
		'cat .env.example.pem' \
		'cat .env.example.p12' \
		'cat .env.example.pfx'; do
		run invoke_hook "$(jq -cn --arg command "$command" '{tool_name:"Bash",tool_input:{command:$command}}')"
		case "$command" in
		*'.env.local'* | *'.env.production.local'* | *'.env.example.key'* | *'.env.example.pem'* | *'.env.example.p12'* | *'.env.example.pfx'*)
			[[ "$output" == *'"permissionDecision":"deny"'* ]]
			;;
		*) [ -z "$output" ] ;;
		esac
	done
	run invoke_hook '{"tool_name":"Bash","tool_input":{"command":"cat .env.example.local/.env.local"}}'
	[[ "$output" == *'"permissionDecision":"deny"'* ]]
	run invoke_hook '{"tool_name":"Bash","tool_input":{"command":"cat .env.example.local/file"}}'
	[[ "$output" == *'"permissionDecision":"deny"'* ]]
}

@test "Bash denies protected credential paths without reader commands" {
	for command in \
		'python3 -c '\''print(open("/home/alice/.pi/agent/auth.json").read())'\''' \
		'cp ~/.pi/agent/auth.json /tmp/x' \
		'cat ~/.pi/agent/./auth.json' \
		'cat ~/.pi/agent/../agent/auth.json' \
		'cp ~/.ssh/google_compute_engine /tmp/x' \
		'python3 -c '\''print(open("/home/alice/.config/gh/hosts.yml").read())'\''' \
		'sudo cat /etc/samba/creds-nas' \
		'secret=.env; cat "$secret"' \
		'cat < .env'; do
		run invoke_hook "$(jq -cn --arg command "$command" '{tool_name:"Bash",tool_input:{command:$command}}')"
		[[ "$output" == *'"permissionDecision":"deny"'* ]]
	done
}

@test "Bash resolves symlinked credential paths" {
	root="$BATS_TEST_TMPDIR/symlink-policy"
	mkdir -p "$root/home/.pi/agent/subdir"
	printf '%s\n' secret >"$root/home/.pi/agent/auth.json"
	ln -s "$root/home/.pi/agent/subdir" "$root/link"
	run invoke_hook "$(jq -cn --arg command "cat $root/link/../auth.json" '{tool_name:"Bash",tool_input:{command:$command}}')"
	[[ "$output" == *'"permissionDecision":"deny"'* ]]

	printf '%s\n' public >"$root/public.txt"
	ln -s "$root/public.txt" "$root/.env"
	run invoke_hook "$(jq -cn --arg command "cat $root/.env" '{tool_name:"Bash",tool_input:{command:$command}}')"
	[[ "$output" == *'"permissionDecision":"deny"'* ]]
	ln -s "$root/home/.pi/agent/auth.json" "$root/auth-link"
	run invoke_hook "$(jq -cn --arg command "cat $root/auth-link" '{tool_name:"Bash",tool_input:{command:$command}}')"
	[[ "$output" == *'"permissionDecision":"deny"'* ]]
	run invoke_hook "$(jq -cn --arg cwd "$root" '{cwd:$cwd,tool_name:"Bash",tool_input:{command:"cat auth-link"}}')"
	[[ "$output" == *'"permissionDecision":"deny"'* ]]
}

@test "Grep and Glob deny protected credential paths" {
	for payload in \
		'{"tool_name":"Read","tool_input":{"file_path":"~/.pi/agent/auth.json"}}' \
		'{"tool_name":"Read","tool_input":{"file_path":"/home/alice/.ssh/google_compute_engine"}}' \
		'{"tool_name":"Read","tool_input":{"file_path":"/tmp/x\n/../.env"}}' \
		'{"tool_name":"Grep","tool_input":{"path":"~/.ssh","pattern":"x"}}' \
		'{"tool_name":"Grep","tool_input":{"glob":"**/.env","pattern":"x"}}' \
		'{"tool_name":"Glob","tool_input":{"pattern":"**/.env"}}' \
		'{"tool_name":"Glob","tool_input":{"pattern":"**/*.pem"}}'; do
		run invoke_hook "$payload"
		[[ "$output" == *'"permissionDecision":"deny"'* ]]
	done
	run invoke_hook '{"tool_name":"Grep","tool_input":{"path":"pi","pattern":"auth.json"}}'
	[ -z "$output" ]
	run invoke_hook '{"tool_name":"Glob","tool_input":{"pattern":"**/*.md"}}'
	[ -z "$output" ]
}

@test "main push guard remains active" {
	for command in 'git push origin main' 'git push' 'jj git push -b main'; do
		run invoke_hook "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"$command\"}}"
		[[ "$output" == *'"permissionDecision":"deny"'* ]]
	done
}

@test "settings denies protected paths for file search tools and registers their hook" {
	run jq -e '
    def protected_rules($tool):
      [$tool + "(~/.config/gh/**)", $tool + "(~/.pi/agent/auth.json)", $tool + "(~/.ssh/**)", $tool + "(/etc/samba/creds-nas)", $tool + "(**/.env)", $tool + "(**/.env.local)", $tool + "(**/.envrc.local)"];
    (.permissions.deny | index("Read(**/.env.*.local)")) == null and
    ((protected_rules("Read") - .permissions.deny) | length) == 0 and
    ((protected_rules("Grep") - .permissions.deny) | length) == 0 and
    ((protected_rules("Glob") - .permissions.deny) | length) == 0 and
    ([.hooks.PreToolUse[] | select(.matcher == "Bash|Read|Grep|Glob") | .hooks[] | select(.command | startswith("\"$HOME\"/.claude/hooks/block-dangerous-commands.sh"))] | length) == 1
  ' "$SETTINGS"
	[ "$status" -eq 0 ]
}

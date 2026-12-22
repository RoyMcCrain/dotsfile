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

@test "settings denies protected Read paths, has no Grep or Glob deny rules, and registers the hook" {
	run jq -e '
    def read_rules:
      ["Read(~/.config/gh/**)", "Read(~/.pi/agent/auth.json)", "Read(~/.ssh/**)", "Read(//etc/samba/creds-nas)", "Read(**/.env)", "Read(**/.env.local)", "Read(**/.envrc.local)"];
    (.permissions.deny | index("Read(**/.env.*.local)")) == null and
    ((read_rules - .permissions.deny) | length) == 0 and
    ([.permissions.deny[] | select(startswith("Grep(") or startswith("Glob("))] | length) == 0 and
    ([.hooks.PreToolUse[] | select(.matcher == "Bash|Read|Grep|Glob") | .hooks[] | select((.command | startswith("\"$HOME\"/.claude/hooks/block-dangerous-commands.sh")) and (.onFailure == "block"))] | length) == 1
  ' "$SETTINGS"
	[ "$status" -eq 0 ]
}

@test "Read resolves symlink with protected name to non-protected target" {
	root="$BATS_TEST_TMPDIR/symlink-read"
	mkdir -p "$root/fx"
	printf '%s\n' secret >"$root/fx/runtime.conf"
	ln -s runtime.conf "$root/fx/.env.production"
	run invoke_hook "$(jq -cn --arg path "$root/fx/.env.production" '{tool_name:"Read",tool_input:{file_path:$path}}')"
	[[ "$output" == *'"permissionDecision":"deny"'* ]]
}

@test "Bash allows ordinary commands that mention secret-like names" {
	cd "$BATS_TEST_TMPDIR" || return 1
	mkdir -p empty
	cd empty || return 1
	for command in \
		'git commit -m "document secrets policy"' \
		'mkdir secrets' \
		'echo done > notes.key' \
		'ssh example.com'; do
		run invoke_hook "$(jq -cn --arg command "$command" '{tool_name:"Bash",tool_input:{command:$command}}')"
		[ "$status" -eq 0 ]
		[ -z "$output" ]
	done
}

@test "Bash denies generic secret names without reader command when file exists or token has slash" {
	cd "$BATS_TEST_TMPDIR" || return 1
	mkdir -p work/config
	cd work || return 1
	printf '%s\n' x >.env
	run invoke_hook "$(jq -cn --arg command 'cp .env /tmp/x' '{tool_name:"Bash",tool_input:{command:$command}}')"
	[[ "$output" == *'"permissionDecision":"deny"'* ]]
	run invoke_hook "$(jq -cn --arg command 'python3 -c '\''print(open("config/secrets.json").read())'\''' '{tool_name:"Bash",tool_input:{command:$command}}')"
	[[ "$output" == *'"permissionDecision":"deny"'* ]]
	run invoke_hook "$(jq -cn --arg command 'python3 -c '\''print(open(".env").read())'\''' '{tool_name:"Bash",tool_input:{command:$command}}')"
	[[ "$output" == *'"permissionDecision":"deny"'* ]]
	run invoke_hook "$(jq -cn --arg command $'cat .e\\\nnv' '{tool_name:"Bash",tool_input:{command:$command}}')"
	[[ "$output" == *'"permissionDecision":"deny"'* ]]
	printf '%s\n' x >'.env production'
	run invoke_hook "$(jq -cn --arg command 'cp ".env production" /tmp/x' '{tool_name:"Bash",tool_input:{command:$command}}')"
	[[ "$output" == *'"permissionDecision":"deny"'* ]]
}

@test "Bash allows multiline arguments without secret paths" {
	run invoke_hook "$(jq -cn --arg command $'git commit -m "first\nsecond"' '{tool_name:"Bash",tool_input:{command:$command}}')"
	[ -z "$output" ]
	run invoke_hook "$(jq -cn --arg command $'python3 -c \'print(1)\nprint(2)\'' '{tool_name:"Bash",tool_input:{command:$command}}')"
	[ -z "$output" ]
}

@test "Bash denies commands when hook cwd cannot be entered" {
	root="$BATS_TEST_TMPDIR/inaccessible-cwd"
	mkdir -p "$root"
	chmod 600 "$root"
	run invoke_hook "$(jq -cn --arg cwd "$root" '{cwd:$cwd,tool_name:"Bash",tool_input:{command:"cat /etc/passwd"}}')"
	chmod 700 "$root"
	[[ "$output" == *'"permissionDecision":"deny"'* ]]
}

@test "Grep and Glob deny split path and relative name for protected credential files" {
	root="$BATS_TEST_TMPDIR/split"
	mkdir -p "$root/.pi/agent"
	run invoke_hook "$(jq -cn --arg path "$root/.pi/agent" '{tool_name:"Grep",tool_input:{path:$path,glob:"auth.json",pattern:"x"}}')"
	[[ "$output" == *'"permissionDecision":"deny"'* ]]
	run invoke_hook "$(jq -cn --arg path "$root/.pi/agent" '{tool_name:"Glob",tool_input:{path:$path,pattern:"auth.json"}}')"
	[[ "$output" == *'"permissionDecision":"deny"'* ]]
}

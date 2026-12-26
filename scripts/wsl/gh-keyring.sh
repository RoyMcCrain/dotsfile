#!/usr/bin/env bash
set -euo pipefail
export PATH=/usr/bin:/bin

error() {
	printf 'gh: %s\n' "$1" >&2; exit 1
}
dir=${BASH_SOURCE[0]%/*}
runtime=${XDG_RUNTIME_DIR:-}
[[ -n $runtime && -d $runtime ]] || error 'XDG_RUNTIME_DIR がありません。ユーザーセッションを確認してください'
lock_file=$runtime/gh-keyring.lock
[[ ! -L $lock_file ]] || error 'Keyring のロックを作成できません'
exec {lock_fd}<>"$lock_file" || error 'Keyring のロックを作成できません'
flock -x "$lock_fd" || error 'Keyring のロックを取得できません'

address=${DBUS_SESSION_BUS_ADDRESS:-unix:path=$runtime/bus}
[[ $address =~ ^unix:path=(/[^,]+)(,guid=[[:xdigit:]]+)?$ ]] || error 'D-Bus セッションアドレスが無効です'
socket=${BASH_REMATCH[1]}
[[ -S $socket ]] || error 'D-Bus セッションソケットがありません'

busctl_args=(--address="$address")
if [[ -z ${DBUS_SESSION_BUS_ADDRESS:-} ]]; then
	busctl_args=(--user)
fi
call() { busctl "${busctl_args[@]}" call "$@"; }
property() { busctl "${busctl_args[@]}" get-property "$@"; }

call org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus StartServiceByName su org.freedesktop.secrets 0 >/dev/null 2>&1 || error 'D-Bus Secret Service を起動できません'
owner=$(call org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus GetNameOwner s org.freedesktop.secrets 2>/dev/null | awk -F '"' '{print $2}') || error 'Secret Service の所有者を確認できません'
keyring_owner=$(call org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus GetNameOwner s org.gnome.keyring 2>/dev/null | awk -F '"' '{print $2}') || error 'GNOME Keyring の所有者を確認できません'
[[ $owner =~ ^:[0-9]+\.[0-9]+$ && $owner == "$keyring_owner" ]] || error 'GNOME Keyring 以外の Secret Service は使えません'

alias_path() {
	local result
	result=$(call "$owner" /org/freedesktop/secrets org.freedesktop.Secret.Service ReadAlias s "$1" 2>/dev/null) || return 1
	result=$(printf '%s\n' "$result" | awk -F '"' '$1 == "o " && NF == 3 { print $2 }')
	[[ $result == / || $result == /org/freedesktop/secrets/collection/* ]] || return 1
	printf '%s' "$result"
}
collection_path=$(alias_path default) || error '既定コレクションを確認できません'
login_path=$(alias_path login) || error 'login コレクションを確認できません'
if [[ $collection_path == / && $login_path == / ]]; then
	collection_path=
elif [[ $collection_path != /org/freedesktop/secrets/collection/* || $collection_path == */session || $collection_path == /org/freedesktop/secrets/collection/*/* || ($login_path != / && $login_path != "$collection_path") ]]; then
	error '既定コレクションが GNOME Keyring の永続コレクションではありません'
fi

locked() {
	local result
	result=$(property "$owner" "$1" org.freedesktop.Secret.Collection Locked 2>/dev/null) || return 1
	[[ $result == 'b true' || $result == 'b false' ]] || return 1
	printf '%s' "$result"
}
if [[ -n $collection_path ]]; then
	state=$(locked "$collection_path") || error 'Keyring のロック状態を確認できません'
	[[ $state == 'b true' ]] || exit 0
fi

reference=${GH_KEYRING_OP_REF:-'op://Personal/WSL GNOME Keyring/password'}
account=${GH_OP_ACCOUNT:-my.1password.com}
[[ $reference == op://* && $reference != *$'\n'* && $reference != *$'\r'* ]] || error '1Password の参照先が無効です'
bun="$HOME/.local/share/devbox/global/default/.devbox/nix/profile/default/bin/bun"
[[ -f $bun && -x $bun ]] || error 'Devbox の Bun を実行できません'
[[ -d $dir/node_modules/@homebridge/dbus-native ]] || error "Bun 依存がありません。bun install --cwd $dir --frozen-lockfile --ignore-scripts を実行してください"
op="$HOME/.local/bin/op.exe"
[[ -x $op ]] || error '1Password CLI を実行できません'
mode=unlock
[[ -n $collection_path ]] || mode=create
set +e
{
	"$op" --account "$account" read --no-newline "$reference" </dev/null 2>/dev/null || {
		printf '\0\0'
		exit 1
	}
	printf '\0'
} | /usr/bin/env -i HOME="$HOME" PATH=/usr/bin:/bin \
	"$bun" --config=/dev/null --no-env-file --no-install "$dir/gh-keyring.ts" \
	"$mode" "${collection_path:-/org/freedesktop/secrets/collection/login}" "$socket" "$owner" 2>/dev/null
pipeline_status=("${PIPESTATUS[@]}")
set -e
((pipeline_status[0] == 0)) || error '1Password からパスワードを取得できません'
((pipeline_status[1] == 0)) || error 'GNOME Keyring を解除または作成できません'
collection_path=${collection_path:-/org/freedesktop/secrets/collection/login}
verified=$(alias_path default) || error '既定コレクションを再確認できません'
[[ $verified == "$collection_path" ]] || error '既定コレクションが作成されていません'
state=$(locked "$collection_path") || error 'Keyring のロック状態を確認できません'
[[ $state == 'b false' ]] || error 'GNOME Keyring は解除されていません。パスワードを確認してください'

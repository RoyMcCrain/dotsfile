#!/usr/bin/env bash
# Sync NAS SMB credentials from 1Password for the credentials= mount option in /etc/fstab.
set +x
set -euo pipefail

CREDS_PATH="/etc/samba/creds-nas"

if [[ $# -ne 1 || ! $1 =~ ^[a-z0-9]{26}$ ]]; then
	printf 'Usage: %s <26-character vault id>\n' "${0##*/}" >&2
	exit 2
fi
vault_id=$1

if command -v op.exe >/dev/null 2>&1; then
	op_cli=$(command -v op.exe)
elif command -v op >/dev/null 2>&1; then
	op_cli=$(command -v op)
else
	printf '1Password CLI (op.exe or op) is required\n' >&2
	exit 1
fi

read_secret() {
	local value
	# A sentinel keeps command substitution from silently stripping trailing newlines.
	value=$("$op_cli" read --no-newline "op://${vault_id}/NAS SMB/$1" 2>/dev/null && printf '.') || return 1
	value=${value%.}
	[[ -n $value && $value != *[[:cntrl:]]* ]] || return 1
	printf '%s' "$value"
}

if ! username=$(read_secret username) || ! password=$(read_secret password); then
	printf 'Unable to read valid NAS SMB credentials from 1Password\n' >&2
	exit 1
fi

if ! sudo install -d -m 755 /etc/samba ||
	! printf 'username=%s\npassword=%s\n' "$username" "$password" | sudo install -o root -g root -m 600 /dev/stdin "$CREDS_PATH"; then
	printf 'Unable to install NAS SMB credentials\n' >&2
	exit 1
fi

printf 'Synced NAS SMB credentials into %s\n' "$CREDS_PATH"

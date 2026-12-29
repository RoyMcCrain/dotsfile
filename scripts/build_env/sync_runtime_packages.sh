#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)

if (($# == 0)); then
	repo_dir=$(cd -- "$SCRIPT_DIR/../.." && pwd -P)
	repo_runtime_dir="$repo_dir/devbox/runtime-packages"
	global_dir="$HOME/.local/share/devbox/global/default"
	[[ "$global_dir/devbox.json" -ef "$repo_dir/devbox/devbox.json" ]] || exit 0
elif (($# == 2)); then
	repo_runtime_dir=$1
	global_dir=$2
else
	printf 'sync_runtime_packages: expected zero or two arguments\n' >&2
	exit 2
fi

items=(flake.nix flake.lock versions.json)
runtime_dest="$global_dir/runtime-packages"
[[ ! -L "$runtime_dest" ]] || {
	printf 'sync_runtime_packages: refusing symlink runtime packages directory: %s\n' "$runtime_dest" >&2
	exit 1
}
[[ ! -e "$runtime_dest" || -d "$runtime_dest" ]] || {
	printf 'sync_runtime_packages: invalid runtime packages directory: %s\n' "$runtime_dest" >&2
	exit 1
}
for item in "${items[@]}"; do
	source="$repo_runtime_dir/$item"
	dest="$runtime_dest/$item"
	[[ -f "$source" ]] || {
		printf 'sync_runtime_packages: missing source file: %s\n' "$source" >&2
		exit 1
	}
	[[ ! -L "$dest" ]] || {
		printf 'sync_runtime_packages: refusing symlink runtime package file: %s\n' "$dest" >&2
		exit 1
	}
	[[ ! -e "$dest" || -f "$dest" ]] || {
		printf 'sync_runtime_packages: invalid runtime package file: %s\n' "$dest" >&2
		exit 1
	}
done
mkdir -p -- "$runtime_dest"
for item in "${items[@]}"; do
	cmp -s -- "$repo_runtime_dir/$item" "$runtime_dest/$item" || cp -- "$repo_runtime_dir/$item" "$runtime_dest/$item"
done

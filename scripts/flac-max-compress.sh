#!/usr/bin/env bash
# Re-encode one FLAC at maximum compression, verifying the result.
# Usage: flac-max-compress.sh INPUT.flac OUTPUT.flac
# INPUT is only read. OUTPUT must not exist (a dangling symlink counts as existing).
set -euo pipefail

if (($# != 2)); then
	echo "usage: $(basename -- "$0") INPUT.flac OUTPUT.flac" >&2
	exit 2
fi
if [[ ! -f $1 ]]; then
	echo "error: input is not a regular file: $1" >&2
	exit 1
fi
if [[ -e $2 || -L $2 ]]; then
	echo "error: output already exists (refusing to overwrite): $2" >&2
	exit 1
fi

exec flac --best --verify --output-name="$2" -- "$1"

#!/usr/bin/env bash
# Build a max-compressed, 24-bit/48 kHz, ReplayGain-tagged copy of a FLAC album tree.
# Usage: flac-workflow.sh INPUT_DIR OUTPUT_DIR
#   INPUT_DIR   one album directory, or a tree whose track parent directories are albums.
#               It is only read, never written.
#   OUTPUT_DIR  must not exist yet. Its parent must exist and lie outside INPUT_DIR.
# Work happens in a private stage directory beside OUTPUT_DIR; only a fully verified
# tree is published with `mv -nT`. On failure, the stage is kept for inspection.
set -euo pipefail
shopt -s inherit_errexit
unset CDPATH

physical_dir() (
	cd -P -- "$1" && printf '%s\0' "$PWD"
)

IFS= read -r -d '' script_parent < <(dirname -z -- "${BASH_SOURCE[0]}")
IFS= read -r -d '' SCRIPT_DIR < <(physical_dir "$script_parent")
MAX_SCRIPT="$SCRIPT_DIR/flac-max-compress.sh"
RG_SCRIPT="$SCRIPT_DIR/replaygain.sh"
REPLAYGAIN_TAGS=(REPLAYGAIN_TRACK_GAIN REPLAYGAIN_TRACK_PEAK REPLAYGAIN_ALBUM_GAIN REPLAYGAIN_ALBUM_PEAK)

IN_DIR=""
OUT_DIR=""
PARENT_DIR=""
STAGE=""
TREE=""
SCRATCH=""
TRACKS=()
ARTS=()

die() {
	echo "error: $*" >&2
	exit 1
}

usage() {
	echo "usage: $(basename -- "$0") INPUT_DIR OUTPUT_DIR" >&2
	exit 2
}

require_tools() {
	local tool
	for tool in ffmpeg flac metaflac fd rsgain nproc; do
		command -v "$tool" >/dev/null 2>&1 || die "missing required tool: $tool"
	done
}

# resolve_paths INPUT OUTPUT: canonicalize paths and reject unsafe output locations.
resolve_paths() {
	local out_arg=${2%/} name parent
	IFS= read -r -d '' IN_DIR < <(physical_dir "$1" 2>/dev/null) || die "input is not an accessible directory: $1"
	[[ -n $out_arg ]] || die "output must name a new directory"
	IFS= read -r -d '' name < <(basename -z -- "$out_arg")
	[[ $name != . && $name != .. ]] || die "output must end in a directory name: $2"
	IFS= read -r -d '' parent < <(dirname -z -- "$out_arg")
	IFS= read -r -d '' PARENT_DIR < <(physical_dir "$parent" 2>/dev/null) ||
		die "output parent must be accessible: $parent"
	OUT_DIR="${PARENT_DIR%/}/$name"
	if [[ -e $OUT_DIR || -L $OUT_DIR ]]; then
		die "output already exists: $OUT_DIR (choose a fresh output path)"
	fi
	case "$OUT_DIR/" in
	"${IN_DIR%/}/"*) die "output must not be inside the input directory" ;;
	esac
}

collect_tracks() {
	local paths="$SCRATCH/paths" errors="$SCRATCH/scan.log" rel
	# fd can return zero even when part of the tree was unreadable.
	if ! (cd -- "$IN_DIR" && fd --show-errors -I -t f -e flac -e jpg -e jpeg -e png -0) >"$paths" 2>"$errors" || [[ -s $errors ]]; then
		die "could not scan the complete input tree; see $errors"
	fi
	while IFS= read -r -d '' rel; do
		case ${rel,,} in
		*.flac) TRACKS+=("$rel") ;;
		*) ARTS+=("$rel") ;;
		esac
	done <"$paths"
	rm -- "$paths" "$errors"
	((${#TRACKS[@]} > 0)) || die "no FLAC tracks found under $IN_DIR"
}

create_stage() {
	STAGE=$(mktemp -d -- "$PARENT_DIR/.flac-stage.XXXXXX")
	TREE="$STAGE/tree"
	SCRATCH="$STAGE/scratch"
	mkdir -- "$TREE" "$SCRATCH"
}

# flac_format FILE: prints "BPS RATE CHANNELS".
flac_format() {
	local out
	out=$(metaflac --show-bps --show-sample-rate --show-channels -- "$1") || return 1
	paste -sd' ' <<<"$out"
}

copy_art() {
	local rel dst
	for rel in "${ARTS[@]}"; do
		dst="$TREE/$rel"
		mkdir -p -- "${dst%/*}"
		cp -- "$IN_DIR/$rel" "$dst"
	done
}

# convert_24_48 SRC DST: resample to 24-bit/48 kHz, keeping channels and metadata.
convert_24_48() {
	ffmpeg -nostdin -n -v error -xerror -i "$1" \
		-map 0:a:0 -map '0:v?' -map_metadata 0 \
		-c:a flac -compression_level 0 -sample_fmt s32 -ar 48000 -bits_per_raw_sample 24 \
		-c:v copy -fflags +bitexact "$2"
	[[ -f $2 && ! -L $2 ]] || die "ffmpeg did not produce $2"
}

# process_track REL INDEX: verify input, convert only if needed, then compress.
process_track() {
	local rel=$1 index=$2 src dst work fmt
	src="$IN_DIR/$rel"
	dst="$TREE/$rel"
	work=$src
	mkdir -p -- "${dst%/*}"
	flac -s -t -- "$src" || die "input failed FLAC verification: $rel"
	fmt=$(flac_format "$src")
	if [[ $fmt != "24 48000 "* ]]; then
		work="$SCRATCH/track-$index.flac"
		convert_24_48 "$src" "$work"
	fi
	bash "$MAX_SCRIPT" "$work" "$dst"
	if [[ $work != "$src" ]]; then
		rm -f -- "$work"
	fi
}

encode_all() {
	local i
	for i in "${!TRACKS[@]}"; do
		process_track "${TRACKS[$i]}" "$i"
	done
}

# ReplayGain runs once per album directory, inside the output tree only.
apply_replaygain() {
	(cd -- "$TREE" && bash "$RG_SCRIPT")
}

# has_tag TAGS NAME: true if a non-empty NAME=value line exists (duplicates are fine).
has_tag() {
	local line key
	while IFS= read -r line; do
		key=${line%%=*}
		if [[ ${key^^} == "$2" && $line == *=?* ]]; then
			return 0
		fi
	done <<<"$1"
	return 1
}

# verify_track SRC DST REL: format, channel count, decode, and ReplayGain fields.
verify_track() {
	local src=$1 dst=$2 rel=$3 fmt want tags name
	[[ -f $dst && ! -L $dst ]] || die "output missing: $rel"
	fmt=$(flac_format "$dst") || die "unreadable output: $rel"
	[[ $fmt == "24 48000 "* ]] || die "unexpected format for $rel: $fmt"
	want=$(flac_format "$src")
	[[ ${fmt##* } == "${want##* }" ]] || die "channel count changed: $rel"
	flac -s -t -- "$dst" || die "decode check failed: $rel"
	tags=$(metaflac --export-tags-to=- -- "$dst") || die "cannot read tags: $rel"
	for name in "${REPLAYGAIN_TAGS[@]}"; do
		has_tag "$tags" "$name" || die "missing $name: $rel"
	done
}

verify_all() {
	local rel
	for rel in "${TRACKS[@]}"; do
		verify_track "$IN_DIR/$rel" "$TREE/$rel" "$rel"
	done
}

# publish: mv -nT skips silently if OUT_DIR appeared, so confirm the tree moved.
publish() {
	mv -nT -- "$TREE" "$OUT_DIR"
	[[ ! -e $TREE ]] || die "not published: $OUT_DIR was created concurrently"
	[[ -d $OUT_DIR && ! -L $OUT_DIR ]] || die "publish check failed: $OUT_DIR"
}

# remove_empty_stage: remove only the empty directories we created (no recursion).
remove_empty_stage() {
	rmdir -- "$SCRATCH" 2>/dev/null || true
	rmdir -- "$STAGE" 2>/dev/null || echo "warning: could not remove empty stage: $STAGE" >&2
}

on_exit() {
	local rc=$?
	if ((rc != 0)) && [[ -n $STAGE && -e $STAGE ]]; then
		echo "no output was published. Stage kept for inspection: $STAGE" >&2
		echo "retry with a fresh output path; do not reuse this stage. Remove it manually after inspection." >&2
	fi
}
trap on_exit EXIT

main() {
	(($# == 2)) || usage
	require_tools
	resolve_paths "$1" "$2"
	create_stage
	collect_tracks
	copy_art
	encode_all
	apply_replaygain
	verify_all
	publish
	remove_empty_stage
	echo "published: $OUT_DIR"
}

main "$@"

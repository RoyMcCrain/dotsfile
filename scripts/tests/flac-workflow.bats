#!/usr/bin/env bats
# Integration tests for scripts/flac-workflow.sh and scripts/flac-max-compress.sh.
# All media is synthesized with ffmpeg inside BATS_TEST_TMPDIR; no user audio.

setup() {
	local tool
	for tool in ffmpeg flac metaflac fd rg rsgain nproc; do
		command -v "$tool" >/dev/null 2>&1 || skip "missing audio workflow dependency: $tool"
	done
	WF="$BATS_TEST_DIRNAME/../flac-workflow.sh"
	MAX="$BATS_TEST_DIRNAME/../flac-max-compress.sh"
	WORK="$BATS_TEST_TMPDIR/work"
	IN="$WORK/in"
	OUT="$WORK/out-parent/out"
	mkdir -p "$IN" "$WORK/out-parent"
	COVER="$WORK/cover.png"
	ffmpeg -nostdin -v error -f lavfi -i color=c=red:s=32x32 -frames:v 1 "$COVER"
}

assert_no_stage() {
	run fd -H -I -t d flac-stage "$WORK/out-parent"
	[ "$status" -eq 0 ]
	[ -z "$output" ]
}

# make_flac OUT RATE BITS CHANNELS [ffmpeg metadata args...]
make_flac() {
	local out=$1 rate=$2 bits=$3 channels=$4 fmt=s16
	shift 4
	if ((bits == 24)); then fmt=s32; fi
	mkdir -p "${out%/*}"
	ffmpeg -nostdin -v error -f lavfi -i "sine=frequency=440:duration=3:sample_rate=$rate" \
		-ac "$channels" -sample_fmt "$fmt" -bits_per_raw_sample "$bits" -c:a flac "$@" "$out"
}

# attach_cover FLAC: embed $COVER as an attached picture, in place.
attach_cover() {
	local tagged="$BATS_TEST_TMPDIR/tagged.flac"
	ffmpeg -nostdin -v error -i "$1" -i "$COVER" -map 0:a:0 -map 1:v:0 -c copy \
		-disposition:v:0 attached_pic "$tagged"
	mv -- "$tagged" "$1"
}

make_tree() {
	local album_one="$IN/Album One"
	make_flac "$album_one/01 Intro.flac" 44100 16 2 -metadata album="Album One" -metadata title="Intro"
	attach_cover "$album_one/01 Intro.flac"
	make_flac "$album_one/02 Mono.flac" 44100 16 1 -metadata album="Album One" -metadata title="Mono"
	cp -- "$COVER" "$album_one/Cover.PNG"
	make_flac "$IN/nested/Album Two/hi.flac" 48000 24 2 -af volume=0.1 -metadata album="Album Two" -metadata title="Hi"
}

# snapshot DIR: sha256 of every regular file under DIR, sorted (NUL-safe).
snapshot() {
	(
		cd "$1" || exit 1
		fd -H -I -0 . | sort -z | sha256sum
		fd -H -I -t f -0 . | sort -z | xargs -0 sha256sum
	)
}

# format_of FILE -> "BPS RATE CHANNELS"
format_of() {
	metaflac --show-bps --show-sample-rate --show-channels -- "$1" | paste -sd' ' -
}

# pcm_md5 FILE: MD5 of decoded PCM samples.
pcm_md5() {
	flac -dcs -- "$1" | md5sum | cut -d' ' -f1
}

# tag_values FILE NAME: values of Vorbis comment NAME (case-insensitive).
tag_values() {
	local line key
	while IFS= read -r line; do
		key=${line%%=*}
		if [[ ${key^^} == "${2^^}" ]]; then printf '%s\n' "${line#*=}"; fi
	done < <(metaflac --export-tags-to=- -- "$1")
	return 0
}

@test "publishes 24-bit/48 kHz tree, keeps channels, and never modifies input" {
	make_tree
	before=$(snapshot "$IN")
	cd "$WORK" || return 1

	run env CDPATH=. bash "$WF" in 'out-parent/out'

	[ "$status" -eq 0 ]
	[ "$(snapshot "$IN")" = "$before" ]
	[ "$(format_of "$OUT/Album One/01 Intro.flac")" = "24 48000 2" ]
	[ "$(format_of "$OUT/Album One/02 Mono.flac")" = "24 48000 1" ]
	[ "$(format_of "$OUT/nested/Album Two/hi.flac")" = "24 48000 2" ]
	[ "$(ls -A "$WORK/out-parent")" = "out" ]
}

@test "48 kHz/24-bit source keeps its PCM; title, album, and art survive" {
	make_tree
	pcm_before=$(pcm_md5 "$IN/nested/Album Two/hi.flac")

	run bash "$WF" "$IN" "$OUT"

	[ "$status" -eq 0 ]
	[ "$(pcm_md5 "$OUT/nested/Album Two/hi.flac")" = "$pcm_before" ]
	[ "$(tag_values "$OUT/nested/Album Two/hi.flac" TITLE)" = "Hi" ]
	[ "$(tag_values "$OUT/nested/Album Two/hi.flac" ALBUM)" = "Album Two" ]
	[ "$(tag_values "$OUT/Album One/01 Intro.flac" ALBUM)" = "Album One" ]
	[ "$(metaflac --list --block-type=PICTURE -- "$OUT/Album One/01 Intro.flac" | rg -c 'type:')" -ge 1 ]
	[ -f "$OUT/Album One/Cover.PNG" ]
}

@test "every track carries all four ReplayGain fields; album gain is shared per album" {
	make_tree

	run bash "$WF" "$IN" "$OUT"

	[ "$status" -eq 0 ]
	for f in "$OUT/Album One/01 Intro.flac" "$OUT/Album One/02 Mono.flac" "$OUT/nested/Album Two/hi.flac"; do
		[ -n "$(tag_values "$f" REPLAYGAIN_TRACK_GAIN)" ]
		[ -n "$(tag_values "$f" REPLAYGAIN_TRACK_PEAK)" ]
		[ -n "$(tag_values "$f" REPLAYGAIN_ALBUM_GAIN)" ]
		[ -n "$(tag_values "$f" REPLAYGAIN_ALBUM_PEAK)" ]
	done
	album_one_gain=$(tag_values "$OUT/Album One/01 Intro.flac" REPLAYGAIN_ALBUM_GAIN)
	[ "$album_one_gain" = "$(tag_values "$OUT/Album One/02 Mono.flac" REPLAYGAIN_ALBUM_GAIN)" ]
	[ "$album_one_gain" != "$(tag_values "$OUT/nested/Album Two/hi.flac" REPLAYGAIN_ALBUM_GAIN)" ]
}

@test "does not confuse paths that differ by a trailing newline" {
	album="$WORK/Album"$'\n'
	dest="$WORK/Converted"$'\n'
	make_flac "$WORK/Album/01.flac" 44100 24 2 -metadata title='Different song'
	make_flac "$album/01.flac" 44100 24 2 -metadata title='Requested song'

	run bash "$WF" "$album" "$dest"

	[ "$status" -eq 0 ]
	[ ! -e "$WORK/Converted" ]
	[ "$(tag_values "$dest/01.flac" TITLE)" = 'Requested song' ]
}

@test "refuses an existing output directory without touching it" {
	make_flac "$IN/Album One/01.flac" 48000 24 2
	mkdir -p "$OUT"
	printf keep >"$OUT/sentinel"

	run bash "$WF" "$IN" "$OUT"

	[ "$status" -ne 0 ]
	[ "$(cat "$OUT/sentinel")" = keep ]
	[ ! -e "$OUT/Album One" ]
	assert_no_stage
}

@test "refuses a dangling symlink at the output path without writing through it" {
	make_flac "$IN/01.flac" 48000 24 2
	ln -s "$WORK/missing-target" "$OUT"

	run bash "$WF" "$IN" "$OUT"

	[ "$status" -ne 0 ]
	[ ! -e "$WORK/missing-target" ]
	[ "$(readlink -- "$OUT")" = "$WORK/missing-target" ]
	assert_no_stage
}

@test "rejects an output missing ReplayGain tags and keeps other metadata" {
	make_flac "$IN/01.flac" 48000 24 2 -metadata title='Keep this title'
	stub_bin="$WORK/stub-bin"
	mkdir -p "$stub_bin"
	printf '#!/usr/bin/env bash\nexit 0\n' >"$stub_bin/rsgain"
	chmod +x "$stub_bin/rsgain"

	run env PATH="$stub_bin:$PATH" bash "$WF" "$IN" "$OUT"

	[ "$status" -ne 0 ]
	[ ! -e "$OUT" ]
	[[ "$output" == *"missing REPLAYGAIN_"* ]]
	stage=$(fd -H -I -t d flac-stage "$WORK/out-parent")
	staged_track="$stage/tree/01.flac"
	[ "$(tag_values "$staged_track" TITLE)" = 'Keep this title' ]
	[ -z "$(tag_values "$staged_track" REPLAYGAIN_TRACK_GAIN)" ]
}

@test "refuses an output path inside the input tree" {
	make_tree

	run bash "$WF" "$IN" "$IN/out"

	[ "$status" -ne 0 ]
	[ ! -e "$IN/out" ]
}

@test "a corrupt track fails, publishes nothing, and keeps the stage for inspection" {
	make_tree
	printf 'not a flac' >"$IN/Album One/03 Broken.flac"

	run bash "$WF" "$IN" "$OUT"

	[ "$status" -ne 0 ]
	[ ! -e "$OUT" ]
	[ "$(fd -H -I -t d flac-stage "$WORK/out-parent" | wc -l)" -eq 1 ]
}

@test "an unreadable album fails rather than publishing an incomplete tree" {
	[[ $EUID -ne 0 ]] || skip 'requires a user subject to file permissions'
	make_tree
	restricted="$IN/nested/Album Two"
	chmod 000 -- "$restricted"

	run bash "$WF" "$IN" "$OUT"
	chmod u+rwx -- "$restricted"

	[ "$status" -ne 0 ]
	[ ! -e "$OUT" ]
}

@test "an input with no FLAC tracks fails" {
	mkdir -p "$IN/empty"
	printf x >"$IN/empty/cover.jpg"

	run bash "$WF" "$IN" "$OUT"

	[ "$status" -ne 0 ]
	[ ! -e "$OUT" ]
}

@test "flac-max-compress writes a new FLAC and refuses existing or dangling outputs" {
	make_flac "$WORK/src.flac" 48000 24 2
	run bash "$MAX" "$WORK/src.flac" "$WORK/dst.flac"
	[ "$status" -eq 0 ]
	[ "$(pcm_md5 "$WORK/dst.flac")" = "$(pcm_md5 "$WORK/src.flac")" ]
	metaflac --set-tag='COMMENT=Keep existing output' -- "$WORK/dst.flac"
	before=$(sha256sum -- "$WORK/dst.flac")

	run bash "$MAX" "$WORK/src.flac" "$WORK/dst.flac"
	[ "$status" -ne 0 ]
	[ "$(sha256sum -- "$WORK/dst.flac")" = "$before" ]

	ln -s "$WORK/nowhere" "$WORK/dangling.flac"
	run bash "$MAX" "$WORK/src.flac" "$WORK/dangling.flac"
	[ "$status" -ne 0 ]
	[ ! -e "$WORK/nowhere" ]
}

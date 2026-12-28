#!/usr/bin/env bash
set -euo pipefail

usage() {
	printf 'Usage: update_runtimes.sh [--check] [--no-build] [--install] [--now bun]... | --pinned --install\n' >&2
}

die() {
	printf 'update_runtimes: %s\n' "$*" >&2
	exit 1
}

check=false
no_build=false
install=false
pinned=false
overrides=()
while (($#)); do
	case "$1" in
	--check)
		check=true; shift
		;;
	--no-build)
		no_build=true; shift
		;;
	--install)
		install=true; shift
		;;
	--pinned)
		pinned=true; shift
		;;
	--now)
		(($# >= 2)) || {
			usage; exit 1
		}
		case "$2" in bun) overrides+=("$2") ;; *)
			usage; exit 1
			;;
		esac
		shift 2
		;;
	*)
		usage
		exit 1
		;;
	esac
done
if { $check && $install; } || { $pinned && { ! $install || $check || ((${#overrides[@]})); }; }; then
	usage
	exit 1
fi

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
REPO_DIR=$(cd -- "$SCRIPT_DIR/../.." && pwd)
RUNTIME_DIR=${RUNTIME_DIR:-$REPO_DIR/devbox/runtime-packages}
DEVBOX_GLOBAL_DIR=${DEVBOX_GLOBAL_DIR:-$HOME/.local/share/devbox/global/default}
AX_BIN=${AX_BIN:-ax}
NIX_BIN=${NIX_BIN:-nix}
DEVBOX_BIN=${DEVBOX_BIN:-devbox}
VERSIONS=$RUNTIME_DIR/versions.json
install_runtime() {
	local runtime_dest item
	runtime_dest=$DEVBOX_GLOBAL_DIR/runtime-packages
	[[ ! -L $runtime_dest ]] || die "refusing symlink runtime packages directory: $runtime_dest"
	mkdir -p -- "$runtime_dest"
	for item in flake.nix flake.lock versions.json; do
		[[ ! -L $runtime_dest/$item ]] || die "refusing symlink runtime package file: $runtime_dest/$item"
	done
	for item in flake.nix flake.lock versions.json; do
		cp -- "$RUNTIME_DIR/$item" "$runtime_dest/$item"
	done
	"$DEVBOX_BIN" global install
}
if $pinned; then
	install_runtime
	exit 0
fi
SYSTEMS=(aarch64-darwin x86_64-linux aarch64-linux)
TOOLS=(nodejs bun temurin-bin-21 terminal-browser)
NOW=${UPDATE_RUNTIMES_NOW:-$(date -u +%s)}
[[ $NOW =~ ^[0-9]+$ ]] || die 'UPDATE_RUNTIMES_NOW must be epoch seconds'
TMP=$(mktemp "$RUNTIME_DIR/.versions.XXXXXX")
OLD=$(mktemp "$RUNTIME_DIR/.versions-old.XXXXXX")
restore_on_exit=false
cleanup() {
	if $restore_on_exit; then cp -- "$OLD" "$VERSIONS"; fi
	rm -f -- "$TMP" "$TMP.next" "$TMP.formatted" "$OLD"
}
trap cleanup EXIT
cp -- "$VERSIONS" "$OLD"
cp -- "$VERSIONS" "$TMP"

# ax reports redirects on stderr; GitHub release assets redirect to long signed URLs.
fetch() {
	"$AX_BIN" -f --body -m 30 "$1" 2>/dev/null || return 1
}
fail_tool() {
	printf '%s: %s\n' "$1" "$2" >&2
	exit 1
}
valid_result() {
	local tool=$1 version=$2 prefix=$3 data=$4
	[[ $version =~ ^[0-9]+(\.[0-9]+){1,3}(\+[0-9]+)?$ ]] || fail_tool "$tool" "invalid version: $version"
	for system in "${SYSTEMS[@]}"; do
		local url sha
		url=$(jq -er --arg s "$system" '.systems[$s].url' <<<"$data") || fail_tool "$tool" "missing URL for $system"
		sha=$(jq -er --arg s "$system" '.systems[$s].sha256' <<<"$data") || fail_tool "$tool" "missing checksum for $system"
		[[ $url == "$prefix"* ]] || fail_tool "$tool" "unexpected URL for $system: $url"
		[[ $sha =~ ^[0-9a-f]{64}$ ]] || fail_tool "$tool" "invalid checksum for $system"
	done
}

resolve_nodejs() {
	local major version sums data
	major=$(jq -er '.nodejs.major' "$VERSIONS") || fail_tool nodejs 'missing major'
	version=$(fetch https://nodejs.org/dist/index.json | jq -er --arg p "^v${major}\\." '[.[] | select(.version | test($p))][0].version | ltrimstr("v")') || fail_tool nodejs 'unable to resolve release'
	sums=$(fetch "https://nodejs.org/dist/v$version/SHASUMS256.txt") || fail_tool nodejs 'unable to fetch checksums'
	data='{"systems":{}}'
	local names=("node-v${version}-darwin-arm64.tar.gz" "node-v${version}-linux-x64.tar.xz" "node-v${version}-linux-arm64.tar.xz")
	local i sha sys url
	for i in 0 1 2; do
		sys=${SYSTEMS[$i]}
		url="https://nodejs.org/dist/v$version/${names[$i]}"
		sha=$(awk -v f="${names[$i]}" '$2 == f {print $1; exit}' <<<"$sums")
		[[ -n $sha ]] || fail_tool nodejs "missing checksum for ${names[$i]}"
		data=$(jq -c --arg s "$sys" --arg u "$url" --arg h "$sha" '.systems[$s]={url:$u,sha256:$h}' <<<"$data")
	done
	valid_result nodejs "$version" https://nodejs.org/dist/ "$data"
	jq -cn --arg version "$version" --argjson systems "$(jq -c .systems <<<"$data")" '{version:$version,systems:$systems}'
}

pick_github_release() {
	local tool=$1 repo=$2 tag_prefix=$3 current=$4 age=$5 releases rows epoch cutoff override=false eligible=''
	local version
	if ((${#overrides[@]})); then
		for override_tool in "${overrides[@]}"; do [[ $override_tool == "$tool" ]] && override=true; done
	fi
	if $override || ((age == 0)); then cutoff=9223372036854775807; else cutoff=$((NOW - age * 86400)); fi
	releases=$(fetch "https://api.github.com/repos/$repo/releases?per_page=30") || fail_tool "$tool" 'unable to fetch releases'
	# jq converts the timestamp so this also works with BSD date (macOS).
	rows=$(jq -r --arg prefix "$tag_prefix" '.[] | select(.draft == false and .prerelease == false and (.tag_name | type == "string" and startswith($prefix))) | (.published_at | try fromdateiso8601 catch empty) as $epoch | "\(.tag_name | ltrimstr($prefix)) \($epoch)"' <<<"$releases") || fail_tool "$tool" 'invalid release list'
	SELECTED_VERSION=$current
	ELIGIBLE_VERSION=''
	NEWEST_VERSION=''
	while read -r version epoch; do
		[[ -n $version && $epoch =~ ^[0-9]+$ ]] || continue
		[[ $version =~ ^[0-9]+(\.[0-9]+){1,3}(\+[0-9]+)?$ ]] || continue
		if [[ -z $NEWEST_VERSION ]] || [[ $(printf '%s\n%s\n' "$NEWEST_VERSION" "$version" | sort -V | tail -n1) == "$version" ]]; then NEWEST_VERSION=$version; fi
		if ((epoch <= cutoff)) && { [[ -z $eligible ]] || [[ $(printf '%s\n%s\n' "$eligible" "$version" | sort -V | tail -n1) == "$version" ]]; }; then eligible=$version; fi
	done <<<"$rows"
	[[ -n $NEWEST_VERSION ]] || fail_tool "$tool" 'no stable releases found'
	ELIGIBLE_VERSION=$eligible
	if [[ -n $eligible ]] && [[ $(printf '%s\n%s\n' "$current" "$eligible" | sort -V | tail -n1) == "$eligible" ]]; then SELECTED_VERSION=$eligible; fi
	HOLDING_VERSION=''
	if [[ -n $NEWEST_VERSION && (-z $ELIGIBLE_VERSION || $(printf '%s\n%s\n' "$ELIGIBLE_VERSION" "$NEWEST_VERSION" | sort -V | tail -n1) == "$NEWEST_VERSION" && $ELIGIBLE_VERSION != "$NEWEST_VERSION") ]] && [[ $(printf '%s\n%s\n' "$SELECTED_VERSION" "$NEWEST_VERSION" | sort -V | tail -n1) == "$NEWEST_VERSION" && $SELECTED_VERSION != "$NEWEST_VERSION" ]] && ! $override && ((age > 0)); then HOLDING_VERSION=$NEWEST_VERSION; fi
	unset eligible
}

resolve_bun() {
	local version sums data asset sys url sha
	version=$SELECTED_VERSION
	sums=$(fetch "https://github.com/oven-sh/bun/releases/download/bun-v$version/SHASUMS256.txt") || fail_tool bun 'unable to fetch checksums'
	data='{"systems":{}}'
	local assets=(bun-darwin-aarch64.zip bun-linux-x64-baseline.zip bun-linux-aarch64.zip)
	local i
	for i in 0 1 2; do
		sys=${SYSTEMS[$i]}
		asset=${assets[$i]}
		url="https://github.com/oven-sh/bun/releases/download/bun-v$version/$asset"
		sha=$(awk -v f="$asset" '$2 == f {print $1; exit}' <<<"$sums")
		[[ -n $sha ]] || fail_tool bun "missing checksum for $sys"
		data=$(jq -c --arg s "$sys" --arg u "$url" --arg h "$sha" '.systems[$s]={url:$u,sha256:$h}' <<<"$data")
	done
	valid_result bun "$version" https://github.com/oven-sh/bun/releases/download/ "$data"
	jq -cn --arg version "$version" --argjson systems "$(jq -c .systems <<<"$data")" '{version:$version,systems:$systems}'
}

resolve_terminal_browser() {
	local script version data platform url sha system rows
	script=$(fetch https://terminal-browser.sh/install) || fail_tool terminal-browser 'unable to fetch installer metadata'
	version=$(sed -nE 's/^[[:space:]]*VERSION="v?([0-9]+(\.[0-9]+){1,3})".*/\1/p' <<<"$script" | head -n1)
	[[ -n $version ]] || fail_tool terminal-browser 'missing version'
	rows=$(awk '
		/PLATFORMS="/ { sub(/^.*PLATFORMS="/, "") }
		{ gsub(/"$/, ""); if ($1 ~ /^(darwin-arm64|linux-arm64|linux-x64)$/) print $1, $2, $3 }
	' <<<"$script")
	data='{"systems":{}}'
	while read -r platform url sha; do
		case "$platform" in
		darwin-arm64) system=aarch64-darwin ;;
		linux-x64) system=x86_64-linux ;;
		linux-arm64) system=aarch64-linux ;;
		*) continue ;;
		esac
		data=$(jq -c --arg s "$system" --arg u "$url" --arg h "$sha" '.systems[$s]={url:$u,sha256:$h}' <<<"$data")
	done <<<"$rows"
	valid_result terminal-browser "$version" "https://terminal-browser.sh/install/dl/stable/v$version/" "$data"
	jq -cn --arg version "$version" --argjson systems "$(jq -c .systems <<<"$data")" '{version:$version,systems:$systems}'
}

resolve_temurin() {
	local entries version name data sys os arch entry url sha release
	entries=$(fetch 'https://api.adoptium.net/v3/assets/latest/21/hotspot?image_type=jdk') || fail_tool temurin-bin-21 'unable to fetch assets'
	data='{"systems":{}}'
	version=''
	local pairs=('mac aarch64' 'linux x64' 'linux aarch64')
	local pair
	for pair in "${pairs[@]}"; do
		read -r os arch <<<"$pair"
		entry=$(jq -ce --arg os "$os" --arg arch "$arch" '[.[] | select(.binary.image_type=="jdk" and .binary.os==$os and .binary.architecture==$arch)][0]' <<<"$entries") || fail_tool temurin-bin-21 "missing $os/$arch asset"
		release=$(jq -er '.release_name' <<<"$entry") || fail_tool temurin-bin-21 'missing release name'
		name=${release#jdk-}
		if [[ -z $version ]]; then version=$name; elif [[ $version != "$name" ]]; then fail_tool temurin-bin-21 'systems have different releases'; fi
		sys=aarch64-darwin
		[[ $os == mac ]] || { [[ $arch == x64 ]] && sys=x86_64-linux || sys=aarch64-linux; }
		url=$(jq -er '.binary.package.link' <<<"$entry") || fail_tool temurin-bin-21 "missing URL for $sys"
		sha=$(jq -er '.binary.package.checksum' <<<"$entry") || fail_tool temurin-bin-21 "missing checksum for $sys"
		data=$(jq -c --arg s "$sys" --arg u "$url" --arg h "$sha" '.systems[$s]={url:$u,sha256:$h}' <<<"$data")
	done
	valid_result temurin-bin-21 "$version" https://github.com/adoptium/temurin21-binaries/releases/download/ "$data"
	jq -cn --arg version "$version" --argjson systems "$(jq -c .systems <<<"$data")" '{version:$version,systems:$systems}'
}

changed=()
for tool in "${TOOLS[@]}"; do
	jq -e --arg t "$tool" 'if (.[$t] | has("min_age_days")) then (.[$t].min_age_days | type == "number" and floor == . and . >= 0) else true end' "$VERSIONS" >/dev/null || fail_tool "$tool" 'min_age_days must be a non-negative integer'
	age=$(jq -r --arg t "$tool" '.[$t].min_age_days // 0' "$VERSIONS")
	if [[ $tool == nodejs || $tool == temurin-bin-21 || $tool == terminal-browser ]] && jq -e --arg t "$tool" '.[$t] | has("min_age_days")' "$VERSIONS" >/dev/null; then fail_tool "$tool" "min_age_days is not supported for $tool"; fi
	current=$(jq -er --arg t "$tool" '.[$t].version' "$VERSIONS") || fail_tool "$tool" 'missing current version'
	HOLDING_VERSION=''
	case "$tool" in
	nodejs) latest=$(resolve_nodejs) ;;
	bun)
		pick_github_release bun oven-sh/bun bun-v "$current" "$age"
		if [[ $SELECTED_VERSION == "$current" ]]; then latest=$(jq -cn --arg version "$current" '{version:$version,systems:{}}'); else latest=$(resolve_bun); fi
		;;
	temurin-bin-21) latest=$(resolve_temurin) ;;
	terminal-browser) latest=$(resolve_terminal_browser) ;;
	esac
	new=$(jq -er '.version' <<<"$latest")
	if [[ $current == "$new" ]]; then
		line="$tool: $current (up to date)"
	else
		line="$tool: $current -> $new"
		changed+=("$tool")
		jq --arg t "$tool" --argjson value "$latest" '.[$t] |= (.version=$value.version | .systems=$value.systems)' "$TMP" >"$TMP.next"
		mv -- "$TMP.next" "$TMP"
	fi
	if [[ -n $HOLDING_VERSION ]]; then line+=" [holding back $HOLDING_VERSION until it is ${age}d old; --now $tool to override]"; fi
	printf '%s\n' "$line"
done
output_has_version() {
	local output=$1 version=$2 escaped
	escaped=${version//./\\.}
	escaped=${escaped//+/\\+}
	[[ $output =~ (^|[^0-9.])${escaped}($|[^0-9.+]) ]]
}
if $check; then
	((${#changed[@]} == 0)) || exit 10
	exit 0
fi
if ((${#changed[@]})); then
	jq '.' "$TMP" >"$TMP.formatted"
	restore_on_exit=true
	mv -- "$TMP.formatted" "$VERSIONS"
	if ! $no_build; then
		for tool in "${changed[@]}"; do
			path=$("$NIX_BIN" build "path:$RUNTIME_DIR#$tool" --no-link --print-out-paths) || fail_tool "$tool" 'build failed'
			case "$tool" in
			nodejs) exe=bin/node ;;
			bun) exe=bin/bun ;;
			temurin-bin-21) exe=bin/java ;;
			terminal-browser) exe=bin/terminal-browser ;;
			esac
			if [[ $tool != terminal-browser || $(uname -s) == Darwin ]]; then
				output=$("$path/$exe" --version 2>&1) || fail_tool "$tool" 'smoke test failed'
				version=$(jq -er --arg t "$tool" '.[$t].version' "$VERSIONS")
				output_has_version "$output" "$version" || fail_tool "$tool" 'smoke test version mismatch'
			fi
		done
	fi
	restore_on_exit=false
fi
if $install; then install_runtime; fi

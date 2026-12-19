#!/usr/bin/env bats

setup() {
	ROOT=$(cd "$BATS_TEST_DIRNAME/../.." && pwd)
	FIXTURE="$BATS_TEST_TMPDIR/runtime"
	RUNTIME_DIR="$FIXTURE/runtime-packages"
	BIN="$FIXTURE/bin"
	mkdir -p "$RUNTIME_DIR" "$BIN"
	cat >"$RUNTIME_DIR/versions.json" <<'EOF'
{
  "nodejs": {"major": 26, "version": "26.1.0", "systems": {"aarch64-darwin": {"url":"https://nodejs.org/dist/v26.1.0/a","sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},"x86_64-linux":{"url":"https://nodejs.org/dist/v26.1.0/b","sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},"aarch64-linux":{"url":"https://nodejs.org/dist/v26.1.0/c","sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}}},
  "deno": {"version":"2.1.0","min_age_days":3,"systems":{}},
  "bun": {"version":"1.1.0","min_age_days":3,"systems":{}}, 
  "temurin-bin-21": {"version":"21.1.0+1","systems":{}}
}
EOF
	printf 'fixture flake\n' >"$RUNTIME_DIR/flake.nix"
	printf 'fixture lock\n' >"$RUNTIME_DIR/flake.lock"
	cat >"$BIN/ax" <<'EOF'
#!/usr/bin/env bash
url=''
for arg in "$@"; do [[ $arg == https://* ]] && url=$arg; done
case "$url" in
	https://nodejs.org/dist/index.json) printf '[{"version":"v27.9.0"},{"version":"v26.2.0"}]\n' ;;
	https://nodejs.org/dist/v26.2.0/SHASUMS256.txt) i=1; for f in node-v26.2.0-darwin-arm64.tar.gz node-v26.2.0-linux-x64.tar.xz node-v26.2.0-linux-arm64.tar.xz; do printf '%064d  %s\n' "$i" "$f"; ((i+=1)); done ;;
	https://api.github.com/repos/denoland/deno/releases?per_page=30) printf '%s\n' "$FAKE_DENO_RELEASES" ;;
	https://github.com/denoland/deno/releases/download/v2.2.0/*) case "$url" in *aarch64-apple-darwin*) n=11 ;; *x86_64-unknown-linux-gnu*) n=12 ;; *) n=13 ;; esac; printf '%064d asset\n' "$n" ;;
	https://api.github.com/repos/oven-sh/bun/releases?per_page=30) printf '%s\n' "$FAKE_BUN_RELEASES" ;;
	https://github.com/oven-sh/bun/releases/download/bun-v*/SHASUMS256.txt) i=21; for f in bun-darwin-aarch64.zip bun-linux-x64-baseline.zip bun-linux-aarch64.zip; do [[ ${FAKE_MODE:-} == missing-bun && $f == bun-linux-aarch64.zip ]] || printf '%064d  %s\n' "$i" "$f"; ((i+=1)); done ;;
	https://api.adoptium.net/*) link=https://github.com/adoptium/temurin21-binaries/releases/download/a; [[ ${FAKE_MODE:-} == bad-temurin ]] && link=https://example.invalid/; printf '[{"release_name":"jdk-21.2.0+2","binary":{"image_type":"jdk","os":"mac","architecture":"aarch64","package":{"link":"%s/a","checksum":"%064d"}}},{"release_name":"jdk-21.2.0+2","binary":{"image_type":"jdk","os":"linux","architecture":"x64","package":{"link":"%s/b","checksum":"%064d"}}},{"release_name":"jdk-21.2.0+2","binary":{"image_type":"jdk","os":"linux","architecture":"aarch64","package":{"link":"%s/c","checksum":"%064d"}}}]\n' "$link" 31 "$link" 32 "$link" 33 ;; 
	*) exit 22 ;;
esac
EOF
	chmod +x "$BIN/ax"
	mkdir -p "$FIXTURE/out/bin"
	for prog in node deno bun java; do
		case "$prog" in
		node) version=26.2.0 ;;
		deno) version=2.2.0 ;;
		bun) version=1.2.0 ;;
		java) version=21.2.0+2 ;;
		esac
		cat >"$FIXTURE/out/bin/$prog" <<EOF
#!/usr/bin/env bash
printf '%s\\n' "\${SMOKE_VERSION:-$version}"
EOF
		chmod +x "$FIXTURE/out/bin/$prog"
	done
	cat >"$BIN/nix" <<EOF
#!/usr/bin/env bash
printf '%s\\n' "\$*" >>"$FIXTURE/nix.log"
printf '%s\\n' "$FIXTURE/out"
EOF
	cat >"$BIN/devbox" <<EOF
#!/usr/bin/env bash
printf '%s\\n' "\$*" >>"$FIXTURE/devbox.log"
EOF
	chmod +x "$BIN/nix" "$BIN/devbox"
	export RUNTIME_DIR AX_BIN="$BIN/ax" NIX_BIN="$BIN/nix" DEVBOX_BIN="$BIN/devbox" DEVBOX_GLOBAL_DIR="$FIXTURE/global" FIXTURE FAKE_MODE SMOKE_VERSION
	export UPDATE_RUNTIMES_NOW=1800000000
	export FAKE_DENO_RELEASES='[{"tag_name":"v2.2.0","published_at":"2026-12-16T08:00:00Z","prerelease":false,"draft":false}]'
	export FAKE_BUN_RELEASES='[{"tag_name":"bun-v1.2.0","published_at":"2026-12-16T08:00:00Z","prerelease":false,"draft":false}]'
	SCRIPT="$ROOT/scripts/build_env/update_runtimes.sh"
}

@test 'all runtimes update from official upstream metadata and preserve Node major' {
	run "$SCRIPT" --no-build
	[ "$status" -eq 0 ] || {
		printf '%s\\n' "$output" >&2; return 1
	}
	jq -e '.nodejs.major == 26 and .nodejs.version == "26.2.0" and .deno.version == "2.2.0" and .bun.version == "1.2.0" and .["temurin-bin-21"].version == "21.2.0+2"' "$RUNTIME_DIR/versions.json"
	[ "$(jq '.nodejs.systems|length' "$RUNTIME_DIR/versions.json")" -eq 3 ]
	jq -e '
	  .nodejs.systems | to_entries | all(.[]; .value.url | contains("/v26.2.0/"))
	' "$RUNTIME_DIR/versions.json"
	jq -e '
	  .deno.systems["aarch64-darwin"].url | endswith("deno-aarch64-apple-darwin.zip")
	' "$RUNTIME_DIR/versions.json"
	jq -e '
	  (.deno.systems["aarch64-darwin"].url | contains("/v2.2.0/")) and
	  (.deno.systems["x86_64-linux"].url | contains("/v2.2.0/")) and
	  (.deno.systems["aarch64-linux"].url | contains("/v2.2.0/")) and
	  (.bun.systems["aarch64-darwin"].url | contains("bun-v1.2.0/")) and
	  (.bun.systems["x86_64-linux"].url | contains("bun-v1.2.0/")) and
	  (.bun.systems["aarch64-linux"].url | contains("bun-v1.2.0/")) and
	  (.["temurin-bin-21"].systems["aarch64-darwin"].url | contains("/download/a/a")) and
	  (.["temurin-bin-21"].systems["x86_64-linux"].url | contains("/download/a/b")) and
	  (.["temurin-bin-21"].systems["aarch64-linux"].url | contains("/download/a/c"))
	' "$RUNTIME_DIR/versions.json"
	jq -e '
	  .deno.systems["aarch64-darwin"].sha256 == ("0" * 62 + "11") and
	  .deno.systems["x86_64-linux"].sha256 == ("0" * 62 + "12") and
	  .deno.systems["aarch64-linux"].sha256 == ("0" * 62 + "13") and
	  .bun.systems["aarch64-darwin"].sha256 == ("0" * 62 + "21") and
	  .bun.systems["x86_64-linux"].sha256 == ("0" * 62 + "22") and
	  .bun.systems["aarch64-linux"].sha256 == ("0" * 62 + "23") and
	  .["temurin-bin-21"].systems["aarch64-darwin"].sha256 == ("0" * 62 + "31") and
	  .["temurin-bin-21"].systems["x86_64-linux"].sha256 == ("0" * 62 + "32") and
	  .["temurin-bin-21"].systems["aarch64-linux"].sha256 == ("0" * 62 + "33")
	' "$RUNTIME_DIR/versions.json"
	[[ "$output" == *'nodejs: 26.1.0 -> 26.2.0'* ]]
	[ ! -e "$FIXTURE/nix.log" ]
}

@test 'builds and smoke-tests each changed runtime' {
	run "$SCRIPT"
	[ "$status" -eq 0 ]
	jq -e '.nodejs.version == "26.2.0" and .deno.version == "2.2.0" and .bun.version == "1.2.0" and .["temurin-bin-21"].version == "21.2.0+2"' "$RUNTIME_DIR/versions.json"
	[ "$(wc -l <"$FIXTURE/nix.log")" -eq 4 ]
	for tool in nodejs deno bun temurin-bin-21; do
		[[ "$(cat "$FIXTURE/nix.log")" == *"#$tool "* ]]
	done
}

@test 'check reports available updates without writing or building' {
	cp "$RUNTIME_DIR/versions.json" "$FIXTURE/before"
	run "$SCRIPT" --check
	[ "$status" -eq 10 ]
	cmp "$FIXTURE/before" "$RUNTIME_DIR/versions.json"
	[ ! -e "$FIXTURE/nix.log" ]
}

@test 'missing upstream checksum fails without changing versions.json' {
	cp "$RUNTIME_DIR/versions.json" "$FIXTURE/before"
	FAKE_MODE=missing-bun
	export FAKE_MODE
	run "$SCRIPT" --no-build
	[ "$status" -ne 0 ]
	[[ "$output" == *'bun:'* ]]
	cmp "$FIXTURE/before" "$RUNTIME_DIR/versions.json"
}

@test 'Adoptium URL outside the official prefix fails without changing versions.json' {
	cp "$RUNTIME_DIR/versions.json" "$FIXTURE/before"
	FAKE_MODE=bad-temurin
	export FAKE_MODE
	run "$SCRIPT" --no-build
	[ "$status" -ne 0 ]
	[[ "$output" == *'temurin-bin-21:'* ]]
	cmp "$FIXTURE/before" "$RUNTIME_DIR/versions.json"
}

@test 'failed smoke test restores the previous versions.json' {
	cp "$RUNTIME_DIR/versions.json" "$FIXTURE/before"
	SMOKE_VERSION=unexpected
	export SMOKE_VERSION
	run "$SCRIPT"
	[ "$status" -ne 0 ]
	[[ "$output" == *'nodejs:'* ]]
	[[ "$output" == *'version mismatch'* ]]
	[ -s "$FIXTURE/nix.log" ]
	cmp "$FIXTURE/before" "$RUNTIME_DIR/versions.json"
}

@test 'smoke output with expected version as a prefix is rejected' {
	cp "$RUNTIME_DIR/versions.json" "$FIXTURE/before"
	cat >"$FIXTURE/out/bin/node" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' 'v26.2.01'
EOF
	chmod +x "$FIXTURE/out/bin/node"
	run "$SCRIPT"
	[ "$status" -ne 0 ]
	[[ "$output" == *'version mismatch'* ]]
	cmp "$FIXTURE/before" "$RUNTIME_DIR/versions.json"
}

@test 'all current versions leave versions.json unchanged and skip builds' {
	jq '.nodejs.version="26.2.0" | .deno.version="2.2.0" | .bun.version="1.2.0" | .["temurin-bin-21"].version="21.2.0+2"' "$RUNTIME_DIR/versions.json" >"$FIXTURE/current"
	mv "$FIXTURE/current" "$RUNTIME_DIR/versions.json"
	cp "$RUNTIME_DIR/versions.json" "$FIXTURE/before"
	run "$SCRIPT"
	[ "$status" -eq 0 ]
	[[ "$output" == *'(up to date)'* ]]
	cmp "$FIXTURE/before" "$RUNTIME_DIR/versions.json"
	[ ! -e "$FIXTURE/nix.log" ]
}

@test 'bun honors minimum age and chooses the highest eligible release' {
	FAKE_BUN_RELEASES='[{"tag_name":"bun-v1.3.0","published_at":"2027-01-14T08:00:00Z","prerelease":false,"draft":false},{"tag_name":"bun-v1.2.0","published_at":"2026-12-16T08:00:00Z","prerelease":false,"draft":false}]'
	export FAKE_BUN_RELEASES
	run "$SCRIPT" --no-build
	[ "$status" -eq 0 ]
	[ "$(jq -r '.bun.version' "$RUNTIME_DIR/versions.json")" = 1.2.0 ]
	[[ "$output" == *'holding back 1.3.0'* ]]
}

@test 'bun at newest release does not report holding back' {
	FAKE_BUN_RELEASES='[{"tag_name":"bun-v1.3.0","published_at":"2027-01-14T08:00:00Z","prerelease":false,"draft":false},{"tag_name":"bun-v1.2.0","published_at":"2026-12-16T08:00:00Z","prerelease":false,"draft":false}]'
	export FAKE_BUN_RELEASES
	jq '.bun.version="1.3.0"' "$RUNTIME_DIR/versions.json" >"$FIXTURE/current"
	mv "$FIXTURE/current" "$RUNTIME_DIR/versions.json"
	run "$SCRIPT" --no-build
	[ "$status" -eq 0 ]
	[[ "$output" == *'bun: 1.3.0 (up to date)'* ]]
	[[ "$output" != *'holding back'* ]]
}

@test '--now bun selects a release inside minimum age' {
	FAKE_BUN_RELEASES='[{"tag_name":"bun-v1.3.0","published_at":"2027-01-14T08:00:00Z","prerelease":false,"draft":false},{"tag_name":"bun-v1.2.0","published_at":"2026-12-16T08:00:00Z","prerelease":false,"draft":false}]'
	export FAKE_BUN_RELEASES
	run "$SCRIPT" --no-build --now bun
	[ "$status" -eq 0 ]
	[ "$(jq -r '.bun.version' "$RUNTIME_DIR/versions.json")" = 1.3.0 ]
}

@test 'held release alone does not make check report an update' {
	FAKE_BUN_RELEASES='[{"tag_name":"bun-v1.3.0","published_at":"2027-01-14T08:00:00Z","prerelease":false,"draft":false},{"tag_name":"bun-v1.2.0","published_at":"2026-12-16T08:00:00Z","prerelease":false,"draft":false}]'
	export FAKE_BUN_RELEASES
	jq '.nodejs.version="26.2.0" | .deno.version="2.2.0" | .bun.version="1.2.0" | .["temurin-bin-21"].version="21.2.0+2"' "$RUNTIME_DIR/versions.json" >"$FIXTURE/current"
	mv "$FIXTURE/current" "$RUNTIME_DIR/versions.json"
	run "$SCRIPT" --check
	[ "$status" -eq 0 ]
	[[ "$output" == *'holding back 1.3.0'* ]]
}

@test 'older eligible release never downgrades current version' {
	FAKE_BUN_RELEASES='[{"tag_name":"bun-v1.3.0","published_at":"2027-01-14T08:00:00Z","prerelease":false,"draft":false},{"tag_name":"bun-v1.2.0","published_at":"2026-12-16T08:00:00Z","prerelease":false,"draft":false}]'
	export FAKE_BUN_RELEASES
	jq '.bun.version="1.3.0"' "$RUNTIME_DIR/versions.json" >"$FIXTURE/current"
	mv "$FIXTURE/current" "$RUNTIME_DIR/versions.json"
	jq -c '.bun' "$RUNTIME_DIR/versions.json" >"$FIXTURE/bun-before"
	run "$SCRIPT" --no-build
	[ "$status" -eq 0 ]
	jq -c '.bun' "$RUNTIME_DIR/versions.json" >"$FIXTURE/bun-after"
	cmp "$FIXTURE/bun-before" "$FIXTURE/bun-after"
}

@test 'release ordering ignores prerelease and draft entries' {
	FAKE_BUN_RELEASES='[{"tag_name":"bun-v1.2.0","published_at":"2026-12-16T08:00:00Z","prerelease":false,"draft":false},{"tag_name":"bun-v1.4.0","published_at":"2026-12-16T08:00:00Z","prerelease":false,"draft":true},{"tag_name":"bun-v1.5.0","published_at":"2026-12-16T08:00:00Z","prerelease":true,"draft":false},{"tag_name":"bun-v1.3.0","published_at":"2026-12-16T08:00:00Z","prerelease":false,"draft":false}]'
	export FAKE_BUN_RELEASES
	run "$SCRIPT" --no-build
	[ "$status" -eq 0 ]
	[ "$(jq -r '.bun.version' "$RUNTIME_DIR/versions.json")" = 1.3.0 ]
}

@test '--now rejects unsupported tool without writing versions.json' {
	cp "$RUNTIME_DIR/versions.json" "$FIXTURE/before"
	run "$SCRIPT" --now nodejs
	[ "$status" -eq 1 ]
	cmp "$FIXTURE/before" "$RUNTIME_DIR/versions.json"
}

@test 'install copies runtime files and invokes global install without version changes' {
	jq '.nodejs.version="26.2.0" | .deno.version="2.2.0" | .bun.version="1.2.0" | .["temurin-bin-21"].version="21.2.0+2"' "$RUNTIME_DIR/versions.json" >"$FIXTURE/current"
	mv "$FIXTURE/current" "$RUNTIME_DIR/versions.json"
	run "$SCRIPT" --install
	[ "$status" -eq 0 ]
	for item in flake.nix flake.lock versions.json; do
		cmp "$RUNTIME_DIR/$item" "$DEVBOX_GLOBAL_DIR/runtime-packages/$item"
	done
	[ "$(cat "$FIXTURE/devbox.log")" = 'global install' ]
}

@test 'install refuses a symlink destination directory' {
	jq '.nodejs.version="26.2.0" | .deno.version="2.2.0" | .bun.version="1.2.0" | .["temurin-bin-21"].version="21.2.0+2"' "$RUNTIME_DIR/versions.json" >"$FIXTURE/current"
	mv "$FIXTURE/current" "$RUNTIME_DIR/versions.json"
	mkdir -p "$FIXTURE/outside"
	mkdir -p "$FIXTURE/global"
	ln -s "$FIXTURE/outside" "$FIXTURE/global/runtime-packages"
	run "$SCRIPT" --no-build --install
	[ "$status" -ne 0 ]
	[ ! -e "$FIXTURE/devbox.log" ]
	[ -z "$(ls -A "$FIXTURE/outside")" ]
}

@test 'install refuses a symlink versions file before copying other files' {
	mkdir -p "$DEVBOX_GLOBAL_DIR/runtime-packages"
	printf 'keep flake\n' >"$DEVBOX_GLOBAL_DIR/runtime-packages/flake.nix"
	printf 'sentinel\n' >"$FIXTURE/sentinel"
	ln -s "$FIXTURE/sentinel" "$DEVBOX_GLOBAL_DIR/runtime-packages/versions.json"
	run "$SCRIPT" --no-build --install
	[ "$status" -ne 0 ]
	[ "$(cat "$FIXTURE/sentinel")" = 'sentinel' ]
	[ "$(cat "$DEVBOX_GLOBAL_DIR/runtime-packages/flake.nix")" = 'keep flake' ]
}

@test '--pinned installs checked-in versions without contacting upstream' {
	cp "$RUNTIME_DIR/versions.json" "$FIXTURE/before"
	cat >"$BIN/no-ax" <<EOF
#!/usr/bin/env bash
printf 'called\\n' >>"$FIXTURE/ax.log"
exit 1
EOF
	chmod +x "$BIN/no-ax"
	AX_BIN="$BIN/no-ax"
	export AX_BIN
	run "$SCRIPT" --pinned --install
	[ "$status" -eq 0 ]
	[ ! -e "$FIXTURE/ax.log" ]
	cmp "$FIXTURE/before" "$RUNTIME_DIR/versions.json"
	for item in flake.nix flake.lock versions.json; do
		cmp "$RUNTIME_DIR/$item" "$DEVBOX_GLOBAL_DIR/runtime-packages/$item"
	done
	[ "$(cat "$FIXTURE/devbox.log")" = 'global install' ]
}

@test '--pinned rejects missing install, check, and now' {
	for args in '--pinned' '--pinned --install --check' '--pinned --install --now bun'; do
		run "$SCRIPT" $args
		[ "$status" -eq 1 ]
		[[ "$output" == *'Usage:'* ]]
	done
}

#!/usr/bin/env bash
# Persists the canonical Spin skill bundle into the current project.

set +x
set -uo pipefail

unset CLOUDFLARE_API_TOKEN CF_API_TOKEN CLOUDFLARE_API_KEY CF_API_KEY
unset CLOUDFLARE_EMAIL CF_API_EMAIL WIDGET_SECRET TURNSTILE_SECRET
unset WRANGLER_BIN WRANGLER_VERSION
unset GITHUB_TOKEN GH_TOKEN GITLAB_TOKEN NPM_TOKEN

need_arg() {
  if [[ -z "${2-}" || "$2" == --* ]]; then
    echo "persist-skill: missing value for $1" >&2
    exit 2
  fi
}

# Prints the physical path of a directory that may not exist yet. Prints nothing
# when the path leaves the project through `..`, a symlink, or a dangling symlink.
resolve_target_dir() {
  local dir="$1"
  local missing=""
  local resolved
  while [[ ! -d "$dir" ]]; do
    if [[ -L "$dir" ]]; then
      return 1
    fi
    [[ "${dir##*/}" == . ]] || missing="/${dir##*/}$missing"
    dir="${dir%/*}"
    [[ -n "$dir" ]] || dir="/"
  done
  case "$missing/" in
    */../*) return 1 ;;
  esac
  # Command substitution drops trailing newlines, which would change the path.
  resolved="$(cd -P -- "$dir" && [[ "$PWD" != *$'\n'* ]] && pwd -P)" || return 1
  printf '%s%s\n' "${resolved%/}" "$missing"
}

# True when the directory exists and has no entries.
is_empty_dir() {
  [[ -d "$1" && -z "$(ls -A -- "$1")" ]]
}

# Copies the bundle into place and makes its helper scripts executable.
copy_bundle() {
  local script
  if [[ -e "$TARGET_DIR" ]]; then
    rmdir -- "$TARGET_DIR" || return 1
  fi
  mkdir -p -- "$(dirname "$TARGET_DIR")" || return 1
  # mkdir fails if another run created the target. -L copies linked files, not links.
  mkdir -- "$TARGET_DIR" || return 1
  cp -RL -- "$SOURCE_DIR"/. "$TARGET_DIR"/ || return 1
  for script in "$TARGET_DIR"/scripts/*.sh; do
    if [[ -f "$script" ]]; then
      chmod 755 "$script" || return 1
    fi
  done
}

# Prints each helper script name on its own line.
script_names() {
  local script
  for script in "$TARGET_DIR"/scripts/*.sh; do
    if [[ -f "$script" ]]; then
      printf '%s\n' "${script##*/}"
    fi
  done
}

PATH_ARG=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --path)
      need_arg "$1" "${2-}"
      PATH_ARG="$2"; shift 2
      ;;
    *)
      echo "persist-skill: unknown arg $1" >&2; exit 2
      ;;
  esac
done

[[ -n "$PATH_ARG" ]] || {
  echo "persist-skill: --path required" >&2; exit 2
}
if [[ "$(basename "$PATH_ARG")" != "SKILL.md" ]]; then
  echo "persist-skill: --path must end in SKILL.md for a directory-based skill bundle" >&2
  echo '{"status":"error","reason":"file_target_not_supported"}'
  exit 2
fi

for command_name in git jq; do
  command -v "$command_name" >/dev/null 2>&1 || {
    echo "persist-skill: $command_name is required" >&2
    echo "{\"status\":\"error\",\"reason\":\"${command_name}_not_available\"}"
    exit 1
  }
done

PROJECT_ROOT="$(pwd -P)"
PARENT_ARG="$(dirname "$PATH_ARG")"
case "$PARENT_ARG" in
  /*) ;;
  *) PARENT_ARG="$PROJECT_ROOT/$PARENT_ARG" ;;
esac
TARGET_DIR="$(resolve_target_dir "$PARENT_ARG")"
if [[ -z "$TARGET_DIR" || ("$TARGET_DIR" != "$PROJECT_ROOT" && "$TARGET_DIR" != "$PROJECT_ROOT/"*) ]]; then
  echo "persist-skill: target must be inside the current project" >&2
  echo '{"status":"error","reason":"target_outside_project"}'
  exit 1
fi
if [[ -e "$TARGET_DIR" ]] && ! is_empty_dir "$TARGET_DIR"; then
  echo "persist-skill: target directory is not empty" >&2
  echo '{"status":"error","reason":"target_not_empty"}'
  exit 1
fi

if ! TEMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/turnstile-spin-persist.XXXXXX")"; then
  echo "persist-skill: could not create a temporary directory" >&2
  echo '{"status":"error","reason":"temporary_directory_failed"}'
  exit 1
fi
trap 'rm -rf "$TEMP_DIR"' EXIT

if ! git -c core.hooksPath=/dev/null clone \
  --quiet \
  --depth 1 \
  --filter=blob:none \
  --sparse \
  "https://github.com/cloudflare/skills.git" \
  "$TEMP_DIR/repo"; then
  echo "persist-skill: clone failed" >&2
  echo '{"status":"error","reason":"clone_failed"}'
  exit 1
fi
if ! git -C "$TEMP_DIR/repo" -c core.hooksPath=/dev/null sparse-checkout set skills/turnstile-spin; then
  echo "persist-skill: sparse checkout failed" >&2
  echo '{"status":"error","reason":"sparse_checkout_failed"}'
  exit 1
fi

SOURCE_DIR="$TEMP_DIR/repo/skills/turnstile-spin"
if [[ ! -f "$SOURCE_DIR/SKILL.md" ]]; then
  echo "persist-skill: canonical bundle is missing SKILL.md" >&2
  echo '{"status":"error","reason":"skill_missing"}'
  exit 1
fi

if ! copy_bundle; then
  echo "persist-skill: bundle copy failed" >&2
  echo '{"status":"error","reason":"copy_failed"}'
  exit 1
fi

scripts_json="$(script_names | jq -Rsc 'split("\n") | map(select(length > 0))')"
jq -cn --arg path "$PATH_ARG" --arg bundle_root "$TARGET_DIR" --argjson scripts "$scripts_json" \
  '{status: "ok", path: $path, bundle_root: $bundle_root, scripts: $scripts}'

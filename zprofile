# このファイル(zprofile)は login shell が読む。
# Claude Code の Bash ツールと Zed GUI は login 非interactive な zsh を使い zshrc を読まないため、
# fish と同じ dev 環境(devbox global 由来のツール)はここで揃える。zsh は対話作業に使わないので zshrc は持たない。

# devbox global tools (jj, go, gh, node, pnpm, ...)
unalias refresh-global 2>/dev/null || :
function refresh-global() {
  local profile_dir="${${(%):-%x}:A:h}"
  bash "$profile_dir/scripts/build_env/sync_runtime_packages.sh" || return
  local env_lines
  env_lines="$(devbox global shellenv --preserve-path-stack -r)" || return
  eval "$env_lines" && hash -r
}
command -v devbox >/dev/null && eval "$(devbox global shellenv)"

# 追加 PATH（cargo / ローカル bin / npm global / gcloud / windsurf）
for d in "$HOME/.cargo/bin" "$HOME/.local/bin" \
         "$HOME/.local/share/npm-global/bin" \
         "$HOME/.local/google-cloud-sdk/bin" \
         "$HOME/.codeium/windsurf/bin"; do
  [ -d "$d" ] && PATH="$d:$PATH"
done
if [ -n "${PNPM_HOME:-}" ]; then
  case ":${PATH}:" in
    *":${PNPM_HOME}/bin:"*) ;;
    *) PATH="${PATH}:${PNPM_HOME}/bin" ;;
  esac
fi
# WSL の gh ラッパーを先頭に置く（再読み込みしても重複させない）
wsl_bin="$HOME/.local/share/dotsfile/wsl-bin"
if [ -L "$wsl_bin/gh" ] && [ -x "$wsl_bin/gh" ]; then
  profile_repo="${${(%):-%x}:A:h}"
  gh_link="$wsl_bin/gh"
  gh_link="${gh_link:A}"
  if [ "$gh_link" = "$profile_repo/scripts/wsl/gh" ]; then
    path_parts=()
    for path_part in $path; do
      [ -n "$path_part" ] && [ "$path_part" != "$wsl_bin" ] && path_parts+=("$path_part")
    done
    path=("$wsl_bin" "${path_parts[@]}")
  fi
fi
unset wsl_bin profile_repo gh_link path_parts path_part
export PATH

# direnv: login 非interactive shell（Claude/Zed の Bash）では precmd hook が発火しない。
# そのため起動時に cwd の .envrc を直接評価し repo-local ツール（cld など）を通す。
# PATH 構築後に実行して repo-local を優先させる。loading ログは抑制（2>/dev/null）。
# .envrc が未許可だと黙ってスキップされるので、repo-local ツールが見つからない時は
# `direnv status` / `direnv allow` を確認する。
command -v direnv >/dev/null && eval "$(direnv export zsh 2>/dev/null)"

export PATH="$HOME/.local/bin:$PATH"
# WSL の gh ラッパーを先頭に置く（再読み込みしても重複させない）
wsl_bin="$HOME/.local/share/dotsfile/wsl-bin"
if [ -L "$wsl_bin/gh" ] && [ -x "$wsl_bin/gh" ]; then
	profile_repo=$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")
	if [ "$(readlink -f "$wsl_bin/gh")" = "$profile_repo/scripts/wsl/gh" ]; then
		new_path="$wsl_bin"
		IFS=: read -r -a path_parts <<<"$PATH"
		for path_part in "${path_parts[@]}"; do
			[ -n "$path_part" ] && [ "$path_part" != "$wsl_bin" ] && new_path="$new_path:$path_part"
		done
		PATH=$new_path
		export PATH
	fi
fi
unset wsl_bin profile_repo new_path path_parts path_part

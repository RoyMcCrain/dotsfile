export PATH="$HOME/.local/bin:$PATH"
# WSL の gh ラッパーを先頭に置く（再読み込みしても重複させない）
wsl_bin="$HOME/.local/share/dotsfile/wsl-bin"
if [ -x "$wsl_bin/gh" ]; then
	PATH=":${PATH}:"
	PATH=${PATH//":${wsl_bin}:"/:}
	PATH=${PATH#:}
	export PATH="${wsl_bin}:${PATH%:}"
fi
unset wsl_bin

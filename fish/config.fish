# Fish shell configuration
# zshからの移行版 ✨

# 基本パス（source時にPATHが壊れている場合の対策）
set -gx PATH /usr/local/bin /usr/bin /bin /usr/sbin /sbin $PATH

# devboxパス
if test -d "$HOME/.local/bin"
    fish_add_path $HOME/.local/bin
end

# cargo (Rust)
if test -d "$HOME/.cargo/bin"
    fish_add_path $HOME/.cargo/bin
end

# gcloud（devbox より後で追加すると、direnv が PATH を作り直すときに消える）
if test -d "$HOME/.local/google-cloud-sdk/bin"
    fish_add_path $HOME/.local/google-cloud-sdk/bin
end

# 環境変数
set -gx LANG ja_JP.UTF-8
set -gx GIT_EDITOR nvim
set -gx EDITOR nvim
set -gx TERM xterm-256color
set -gx DFT_DISPLAY side-by-side-show-both

# 1Password SSH agent socket を SSH_AUTH_SOCK に設定
# IdentityAgent を参照しないツール(jj/git)からも agent を使えるようにする
set -l op_mac_sock "$HOME/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"
if test -S $op_mac_sock
    set -gx SSH_AUTH_SOCK $op_mac_sock
else if test -S ~/.1password-ssh-agent.sock
    # WSL: systemd の socat ブリッジ
    set -gx SSH_AUTH_SOCK ~/.1password-ssh-agent.sock
end

# devbox
# SSH の Match exec が $SHELL を execve するため絶対パスを設定する（裸の "fish" だと exec 失敗）
set -gx SHELL (status fish-path)
devbox global shellenv | source

# pnpm global binaries (devbox sets PNPM_HOME; append so devbox tools stay first)
if test -n "$PNPM_HOME"
    set -l pnpm_bin "$PNPM_HOME/bin"
    if not contains -- $pnpm_bin $PATH
        set -gx PATH $PATH $pnpm_bin
    end
end

# JAVA_HOME (devbox's temurin)
if command -q java
    set -l java_path (command -v java)
    if test -L $java_path
        set java_path (readlink -f $java_path)
    end
    set -gx JAVA_HOME (string replace -r '/bin/java$' '' $java_path)
end

# npm global packages path
if test -d "$HOME/.local/share/npm-global/bin"
    fish_add_path $HOME/.local/share/npm-global/bin
end

# direnv
if command -q direnv
    direnv hook fish | source
end

# jj dynamic completions
if command -q jj
    COMPLETE=fish jj | source
end

# Fish specific settings
set fish_greeting ""  # 起動メッセージを非表示

# Ctrl+S/Ctrl+Q のフロー制御(XOFF/XON)を無効化（端末が固まるのを防ぐ）
if status is-interactive
    stty -ixon
end

# プロンプト設定（zshから移行）
# %F{163}λ%f の再現
function fish_prompt
    set_color magenta  # %F{163} に相当
    echo -n "λ "       # λ記号とスペース
    set_color normal   # %f に相当（色をリセット）
end

function fish_right_prompt
    if command -q jj; and test -d .jj
        set_color green
        set -l bm (jj log -r @ -T 'bookmarks' --no-graph 2>/dev/null | string replace -ra '[*?]' '')
        if test -z "$bm"
            set bm (jj log -r @- -T 'bookmarks' --no-graph 2>/dev/null | string replace -ra '[*?]' '')
        end
        printf '%s' $bm
        set_color normal
    else if command -q git
        set_color green
        printf '%s' (fish_git_prompt)
        set_color normal
    end
end

# OS別設定
switch (uname)
    case Darwin
        # Mac用の設定
        set -gx CLICOLOR 1
        # macOS では GCE metadata server を使わないため、gcloud 起動時の接続待ちを避ける
        set -gx CLOUDSDK_CORE_CHECK_GCE_METADATA false
        if test -f /opt/homebrew/bin/brew
            eval (/opt/homebrew/bin/brew shellenv)
        end
        # brew が PATH 先頭になるので、devbox 管理の bash 等を優先し直す
        set -l devbox_bin "$HOME/.local/share/devbox/global/default/.devbox/nix/profile/default/bin"
        if test -d $devbox_bin
            fish_add_path --move --path $devbox_bin
        end
        # docker CLI と認証ヘルパーは Kiri 同梱のものを使う
        if test -d "$HOME/.kiri/bin"
            fish_add_path --append $HOME/.kiri/bin
        end
    case Linux
        # Linux用の設定
        set -gx RUBY_CONFIGURE_OPTS "--with-openssl-dir=/usr"
end

# 略語設定を読み込み
source $__fish_config_dir/abbreviations.fish

# fzf設定を読み込み
source $__fish_config_dir/fzf.fish

# ghq-get-cd function (fishバージョン)
function ghq-get-cd
    ghq get $argv[1]
    and cd (ghq list --exact --full-path $argv[1])
    rm -f "$HOME/.cache/ghq-fzf-list"  # ghq-fzfキャッシュを無効化（次回再生成）
end

# ghq get の略語用に関数を設定
abbr ghq-get 'ghq-get-cd'

# jj describe with AI commit message
function aid
    set_color yellow
    echo "メッセージ生成中..."
    set_color normal
    set -l msg (ai-commit -m)
    echo
    set_color green
    echo "生成されたメッセージ:"
    set_color normal
    echo "$msg"
    echo
    jj describe -m "$msg"
end



# LM Studio CLI (lms)
if test -d "$HOME/.lmstudio/bin"
    fish_add_path --append $HOME/.lmstudio/bin
end

# WSL の gh ラッパーを PATH 先頭に置く（devbox・gcloud より前にする）
# fish_user_paths を変える fish_add_path より後に置く（先頭を取り返されないため）
set -l wsl_bin "$HOME/.local/share/dotsfile/wsl-bin"
if test -L "$wsl_bin/gh"; and test -x "$wsl_bin/gh"
    set -l config_dir (path dirname (path resolve (status filename)))
    set -l repo_gh (path resolve "$config_dir/../scripts/wsl/gh")
    if test (path resolve "$wsl_bin/gh") = "$repo_gh"
        set -l cleaned_path
        for path_entry in $PATH
            if test -n "$path_entry"; and test "$path_entry" != "$wsl_bin"
                set -a cleaned_path "$path_entry"
            end
        end
        set -gx PATH "$wsl_bin" $cleaned_path
    end
end

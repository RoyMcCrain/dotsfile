function gh --wraps gh --description 'Run gh with GH_TOKEN read from a 1Password Environment (never stored on disk)'
    # WSL 専用（keyring が無いため）。macOS 等は Keychain 保存の通常 gh を使う。
    # 呼び出し元で GH_TOKEN / GITHUB_TOKEN を export 済み（非空）ならそれを優先
    if not set -q WSL_DISTRO_NAME
        or begin
            set -qx GH_TOKEN; and test -n "$GH_TOKEN"
        end
        or begin
            set -qx GITHUB_TOKEN; and test -n "$GITHUB_TOKEN"
        end
        command gh $argv
        return $status
    end

    # 認証不要なサブコマンド（補完含む）は 1Password を呼ばない
    switch "$argv[1]"
        case __complete __completeNoDesc completion --version version help --help -h
            command gh $argv
            return $status
    end

    # 参照先は環境変数で上書き可能
    set -l env_id imjozobcsnjxscixke37ss7mte
    set -l secret API_KEY
    set -l account my.1password.com
    set -q GH_OP_ENVIRONMENT; and set env_id $GH_OP_ENVIRONMENT
    set -q GH_OP_SECRET; and set secret $GH_OP_SECRET
    set -q GH_OP_ACCOUNT; and set account $GH_OP_ACCOUNT
    set -l ref "$account/$env_id/$secret"

    # シェルセッション内のメモリにだけキャッシュ（-g は非 export・非永続。-U は disk に書くので使わない）
    # 参照先が変わったら取り直す
    if not set -q __gh_op_token; or test "$__gh_op_ref" != "$ref"
        # op.exe 経由だと CRLF が付くので trim する
        set -l token (op --account $account environment secret get $secret \
            --environment $env_id --reveal --format json </dev/null | jq -r '.value // empty' | string trim)
        if test -z "$token"
            set -e __gh_op_token __gh_op_ref
            echo "gh: 1Password Environment からトークンを取得できませんでした ($ref)" >&2
            return 1
        end
        set -g __gh_op_token $token
        set -g __gh_op_ref $ref
    end

    GH_TOKEN=$__gh_op_token command gh $argv
    set -l rc $status
    # 失効・差し替え時は gh が 1（401）または 4 を返す。トークン自体が無効な場合だけ破棄して次回再取得
    if test $rc -eq 1 -o $rc -eq 4
        if not GH_TOKEN=$__gh_op_token command gh api user --silent >/dev/null 2>&1
            set -e __gh_op_token __gh_op_ref
        end
    end
    return $rc
end

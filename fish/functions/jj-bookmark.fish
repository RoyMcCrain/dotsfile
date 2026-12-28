function jj-bookmark --description 'Create bookmark from commit message'
    if not test -d .jj
        echo "Error: Not a jj repository" >&2
        return 1
    end

    set -l bookmark $argv[1]

    # 引数なし: コミットメッセージからbookmark名を生成
    if test -z "$bookmark"
        set -l desc (jj log -r @ --no-graph -T 'description' 2>/dev/null | head -1 | string trim)
        if test -z "$desc"
            echo "Error: コミットメッセージがありません。先に jj describe してください。" >&2
            return 1
        end

        set bookmark (echo "$desc" | sed 's/: /\//' | sed 's/ /-/g' | sed 's/[^a-zA-Z0-9\/_-]//g' | string lower | string sub -l 50)
        # 日本語は除かれるため、名前が残らないことがある
        if not string match -qr '[a-z0-9]$' -- "$bookmark"
            echo "Error: bookmark名を作れません。jj-bookmark <name> で指定してください。" >&2
            return 1
        end
    end

    jj bookmark set "$bookmark" -r @
    echo "bookmark作成: $bookmark"
    jj log -r @ --no-graph
end

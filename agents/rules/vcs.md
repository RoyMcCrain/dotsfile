---
trigger: always_on
---

# VCS Rule

## 基本方針

- `.jj` ディレクトリが存在する場合は、`git` ではなく `jj` を使う。読み取りだけの操作も `jj` を使う（対応は後述の表）。
- エディタの入力待ちを防ぐため、`jj` を実行するときは必ず `JJ_EDITOR=true` を付ける。
- 作業前に `jj status` と `jj log -r @` で現在のリビジョンを確認する。
- `jj` は auto-commit なので `git add` は不要。メッセージは `JJ_EDITOR=true jj describe -m "message"` で設定する。
- 不明な操作は `jj --version`、`jj <command> --help`、`jj --no-pager help -k <topic>` で確認する。解決しない場合のみ、インストール済みバージョンに対応する公式ドキュメント（https://docs.jj-vcs.dev/）を参照する。

## push と履歴の書き換え

- `force-push` は、ユーザーが当該ターンで明示的に依頼した場合だけ行う。
- 初push と、ローカルでの分割（`jj split`）では force を使わない。
- push 済みのリビジョンに追記するときは、既存のリビジョンを書き換えず、`jj new` で新しいリビジョンを作る。push を依頼されたら `jj bookmark move <bookmark-name> --to @` で bookmark を移動してから `jj git push` を実行する。
- 未push のローカル変更は、必要なら `JJ_EDITOR=true jj split` で意味単位に分割してよい。分割後は `JJ_EDITOR=true jj describe -r <change-id> -m "..."` で各リビジョンに説明を付ける。

## bookmark

- 1 bookmark = 1 PR。PR を分けない限り bookmark を増やさない。
- bookmark を新規作成するとき、ユーザーが名前を指定したらその名前を使う。指定がなければ変更内容から名前を生成する。
- 複数 bookmark にまたがる作業では、各変更がどの bookmark に属するかを確認してから操作する。

## コマンド対応表

| git | jj |
|-----|-----|
| git status | jj status |
| git diff | jj diff |
| git log | jj log |
| git add + commit | jj describe -m "message" |
| git push | jj git push |
| git pull | jj git fetch |
| git branch | jj bookmark |
| git checkout | jj edit / jj new |

## 読み取り系の対応表

| 用途 | git | jj |
|------|-----|-----|
| ファイル一覧 | git ls-files \<glob\> | jj file list 'glob:\<glob\>'（prefix なら glob: 不要） |
| ファイル内容(特定rev) | git show \<rev\>:\<path\> | jj file show -r \<rev\> \<path\> |
| コミット内容表示 | git show \<rev\> | jj show \<rev\> |
| ファイル履歴 | git log -- \<path\> | jj log \<path\> |
| 行の由来(blame) | git blame \<path\> | jj file annotate \<path\> |
| 範囲diff | git diff A..B | jj diff --from A --to B |
| 操作履歴(reflog) | git reflog | jj op log |
| ブランチ一覧 | git branch -a | jj bookmark list |

`git grep` に直接相当するコマンドは無い。`jj file list` で対象を絞ってから `rg` を使う。

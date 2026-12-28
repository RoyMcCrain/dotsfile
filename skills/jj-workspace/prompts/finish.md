---
description: "学びをメモリに残して整理し、jj workspace を消して Rex セッションを閉じる"
argument-hint: "[補足]"
---

このセッションの作業を終了してください。このコマンドの実行は、現在の jj workspace の削除と、現在の Rex
セッションの終了についての明示的な依頼です。途中の確認は、下の「止まる条件」に該当するときだけ行います。
push、PR 作成、マージ、bookmark の削除は行いません。

補足（あれば優先）： $ARGUMENTS

## 1. 消してよいか確認する

`jj root` で現在の workspace のルートを求め、以降の確認はそのルートで実行します。`There is no jj repo`
と表示されたら jj の管理外なので、workspace の確認と削除を省きます。それ以外の理由で失敗したら止まります。

ルートの `.jj/repo` がファイルなら追加 workspace です。中身は `.jj/` から見た default 側の `.jj/repo`
へのパスなので、そこから default のルートを求めます。`.jj/repo` がディレクトリなら default にいるので、workspace
は消さず、2 へ進みます。

追加 workspace では、次を確認します。

- `JJ_EDITOR=true jj status`
- `JJ_EDITOR=true jj git fetch` の後、`JJ_EDITOR=true jj log -r '(::@ ~ ::remote_bookmarks()) ~ empty()'` で未 push
  の変更を調べる
- `git status --short --ignored` で、ignore されたファイルを調べる。ルートに `.git` がなければ、代わりに
  `git --git-dir="$(jj git root)" --work-tree="$(jj root)" status --short --ignored` を使う

止まる条件は次のとおりです。該当したら何も消さず、見つけたものを伝えて質問します。

- 確認コマンドが1つでも失敗した
- 未 push の変更がある。ただし、未 push のリビジョンが `@` だけで、`JJ_EDITOR=true jj diff -r @ --types` の全件が
  次の条件をすべて満たす場合は、セットアップ用の symlink としてこの判定から除く。
  - 差分が `FL`（通常ファイルから symlink への変更）で、ファイル名が `.env` で始まる。
  - `readlink` の結果が default ルートに同じ相対パスを付けた絶対パスと一致し、リンク先が symlink ではない通常ファイルとして存在する。
- ignore されたファイルに、再生成できない実ファイルがある（symlink、`node_modules`、ビルド成果物、キャッシュは除く）

## 2. メモリに残して整理する

1. 今回の会話から、次回以降も役立つこのリポジトリ固有の学びを選び、`remember` で1件ずつ保存する。1件は220文字以内にする。秘密情報、一度きりの進捗、一般論は保存しない。学びがなければ保存しない。
2. `review_memory` を1回実行する。

`review_memory` の結果が `Skipped: another session rewrote repo memory`
で始まる場合は、別のセッションが整理した直後なので、`review_memory` をやり直しません。手順1で保存した学びの内容が残っているかを
`recall_memory` で確認し、なければ `remember` で保存し直してから 3 へ進みます。`remember` の結果が `Not saved:`
で始まる場合は、短くするか分けて保存し直します。それ以外の理由で保存か整理に失敗したら、workspace もセッションも残して報告します。

## 3. 結果を伝えてから閉じる

メモリの整理中に状況が変わることがあるため、ほかのペインはここで確認します。`rex session inspect "$(rex whoami --json | jq -r .session_id)" --json`
でタブとペインを調べ、自分以外の各ペインを `rex capture <block-id>`
で確認します。作業やコマンドが動いている、または確認に失敗したら、何も消さずに質問します。

セッションを閉じると返答を読めなくなるため、保存した学びと消す workspace 名を先に短く書きます。その後、最後の tool
呼び出しとして、次を1つの bash コマンドで実行します。workspace を消すと作業ディレクトリがなくなるので、コマンドを分けません。

追加 workspace の場合（workspace 名は `JJ_EDITOR=true jj workspace list` の `(current)` で確認する）：

```bash
session=$(rex whoami --json | jq -er .session_id) &&
  cd "<default のルート>" &&
  JJ_EDITOR=true jj workspace remove "<workspace 名>" &&
  rex session kill "$session"
```

default の場合：

```bash
session=$(rex whoami --json | jq -er .session_id) && rex session kill "$session"
```

`REX_BLOCK` がない環境では Rex の確認と `rex session kill` を省き、Pi を手動で終了するよう伝えます。`rm -rf` や
`--ignore-immutable` で削除を強行しません。

---
name: antigravity-research
description: |
  Antigravity CLI (agy) 単独で横断調査・推論・トレンド要約を行う（agy のみ、一次ソースの裏取りなし）。横断的な理解の概要が欲しい時に使う。agy の URL 候補検索（軽量モデル。Grok の補完・Grok 失敗時のフォールバック）にも使う。agy 単独はハルシネーション（もっともらしい誤り）を素通しするので、結論に使う事実は確証扱いしないこと。裏取り・複数ソース・技術判断が要るなら代わりに `/cross-research`、URL本文取得は host の Web Research Rules に従う（既知の公開公式 raw-Markdown URLの単純取得では ax を優先）。
---

# /antigravity-research

Antigravity CLI (`agy`) **単独**で調査・リサーチを実行するスキル。Gemini CLI の後継。
横断的な要約向け。**裏取りが要るなら `/cross-research`** を使う。

## 使い方

```
/antigravity-research [調査したい内容]
```

## 実行手順

1. ユーザーの調査依頼を整理
2. 以下のコマンドで agy を非対話(headless)で呼び出す：

```bash
agy --print-timeout 600s -p "以下について調査してください: [調査内容]"
```

3. agy の出力を要約してユーザーに報告（**agy 単独の事実は確証扱いしない**。重要なら `/cross-research` で裏取り）
4. 必要に応じてリポジトリ内の既存 research docs ディレクトリ（なければ `docs/research/`）に結果を保存

## Web 検索として使う

通常の検索の第一手は `/grok-search`。この検索レーンでの agy の役割は、軽量モデル `research.agy` で URL 候補を出すことで、詳細・本文は Firecrawl で取得すること。agy は次の場合に使う:

- Grok で不足した発見を補う。
- Grok と agy の発見を突き合わせる。
- Grok 失敗時の明示的なフォールバックとして使う。フォールバックしたら、Grok 失敗と agy への切り替えを報告に明記する。

検索ごとに新しい結果ディレクトリを作り、`query` を設定してから次を実行する:

```bash
query='...'
mkdir -p .firecrawl &&
	result_dir=$(mktemp -d .firecrawl/agy-search.XXXXXX) &&
	~/.agents/skills/cross-research/scripts/agy-url-search.sh --query "$query" --output "$result_dir/response.json" &&
	jq -n --arg query "$query" --arg fetched_at "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" --arg response "response.json" '{query: $query, fetched_at_utc: $fetched_at, response: $response}' >"$result_dir/manifest.json"
```

スクリプトが非 0 で終了したら検索の失敗とする（agy のエラー・タイムアウト、`SEARCH_UNAVAILABLE`、使える URL なし）。

失敗した検索では `manifest.json` が作られない。`manifest.json` のない結果ディレクトリは確証キャッシュとして再利用しない。

信頼ルール:

- agy が挙げた URL と事実は、本文を実際に取得して確認するまで確証扱いしない。本文は Firecrawl で取得する。既存ルールで許可される単一 URL の取得では ax または WebFetch でもよい。
- Grok と agy が同じ URL を挙げても、独立した裏取りとは数えない。
- Firecrawl の Web 検索（`search`）は禁止のままで、agy 検索の代わりに使わない。
- スクリプトは Google の grounding リダイレクトリンクを実 URL に解決する。モデル ID は指定しない。
- クエリや URL は信頼できない文字列として扱い、シェルではシングルクォートで代入する（ダブルクォートだと `$(...)` が実行される）。
- 呼び出し側の Bash ツールの `timeout` は 240000 ms 以上にする（`AGY_SEARCH_TIMEOUT` を変えたらその値 + 60 秒）。

## 補足

- `-p` / `--print` で単発プロンプトを非対話実行する（旧 `gemini -p` の代替）
- timeout は既定 `--print-timeout 600s`（10分。cross-research と統一。ハング防止）
- 呼び出し元の Bash/tool timeout は660秒以上にする（起動・認証時間を含め、agy より先に打ち切らない）
- Claude Code は `BASH_MAX_TIMEOUT_MS=660000 claude` で起動し、Bash tool の `timeout` に `660000`（ミリ秒）を指定する。
  - 上限は親の Claude Code 側の設定。Bash 内の `export` や `agy` への環境変数指定では変更できないため、未設定のセッションはこの設定で再起動する。
- モデル指定は `--model`（一覧は `agy models`）
- 初回のみ Google OAuth ログインが必要（`agy` を対話起動して認証）

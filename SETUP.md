# セットアップ手順

## init

### Mac

Xcode Command Line Toolsをインストール：
```bash
xcode-select --install
```

### Linux (WSL2)

```bash
sudo apt update && sudo apt install -y build-essential zsh zip language-pack-ja
```

## ghのインストール

devboxを先にインストールしてghを追加：
```bash
curl -fsSL https://get.jetify.com/devbox | bash
devbox global add gh jq bash
devbox global install
eval "$(devbox global shellenv)"
```

## SSH鍵の設定

パスワード/キーのセットアップは [README の 1Password CLI](README.md#1password-cli) を参照してください。

```bash
gh auth login
```

SSHを選択してGitHubと接続する

## dotsfilesのclone

```bash
mkdir -p ~/ghq/github.com/RoyMcCrain
git clone git@github.com:RoyMcCrain/dotsfile.git ~/ghq/github.com/RoyMcCrain/dotsfile
cd ~/ghq/github.com/RoyMcCrain/dotsfile
```

## シンボリックリンク作成

```bash
./scripts/build_env/setup.sh
```

これにより以下がシンボリックリンクされる：
- nvim, fish, gitconfig等の基本設定
- claude/, codex/, antigravity/ のAI Tools設定

セットアップは Bash のみを使い、Fish・Zsh・ghq は必要ありません。互換性のため `setup_fish.sh` と `create_symlink.sh` も残していますが、どちらも同じ `setup.sh` を呼び出します。

あわせて `setup.sh` が git の `core.hooksPath` を `.githooks` に設定し、
push 前に `scripts/run_tests.sh`（Bun + Node + bats）が走る pre-push hook が有効になる。

> **注意**: git hooks は `git push` でのみ発火する。`jj git push` は git hooks を実行しないため、
> jj で push する場合は事前に `./scripts/run_tests.sh` を手動で実行すること。

## Obsidian Desktop CLI

セットアップ後は `~/.local/bin/obsidian-local` を利用できます。リポジトリから直接実行する場合は `scripts/obsidian/obsidian-local` です。`~/.local/bin` が PATH に含まれていない場合は追加してください。

Obsidian Desktop アプリを起動し、必要に応じて Settings → General → Command line interface で CLI を有効化・登録してください。例：

```bash
obsidian-local help
obsidian-local search 'query=キーワード'
obsidian-local read 'path=Folder/Note.md'
obsidian-local daily:read
```

既定の Vault を指定するには Fish で `set -gx OBSIDIAN_CLI_VAULT 'My Vault'`、POSIX shell で `export OBSIDIAN_CLI_VAULT='My Vault'` を設定します。明示的な指定は優先されます：

```bash
obsidian-local 'vault=Work Notes' search 'query=キーワード'
```

Vault を指定しない場合は公式 CLI の既定動作に従います。書き込み操作の前に対象 Vault を確認してください。これは Obsidian Desktop のローカル操作であり、既存の `ob` Sync ツールではありません。

## devboxツールのインストール

`setup.sh`実行後（devbox.jsonのシンボリックリンク作成後）：

```bash
devbox global install
```

### npmグローバルパッケージのインストール

初回セットアップ時、またはNode.js更新後に実行：
```bash
devbox global run setup-npm
```

これにより`neovim`, `typescript`, `@typescript/native-preview`がインストールされる。

Pi と移行済み shared skills の TypeScript テストは Bun、Node テストは Node、シェルテストは Bats で実行する。依存は初回と `pi/agent/package.json` 更新時に入れる：

```bash
bun install --cwd pi/agent
bash scripts/run_tests.sh
```

Bun に実行時サンドボックスはない。テストランナーは隔離された HOME/TMPDIR/XDG を使うが、ファイルシステムやネットワークのサンドボックスではない。

### Batsのミューテーションテスト

`devbox global run setup-mutsh`で[mutsh](https://github.com/t4k44/mutsh)を`~/.cargo/bin`にインストールする。Rustのstableツールチェーンがなければ、自動でインストールされる。

## macOSではHomebrewをcaskに限定する

Homebrewで個別に入れるときは`brew install --cask <名前>`を使う。一括で入れるときは、caskと必要なtapだけを記載した`brew/Brewfile`を使う。

```bash
brew bundle install --file=brew/Brewfile
```

formulaが必要なツールはDevboxで管理する。`1password-cli`など、caskで配布されるCLIは利用できる。`1password-cli`をDevboxに入れると、WSL用の`~/.local/bin/op`より優先されるため、caskで管理する。

`setup.sh`を実行すると、`brew/brew.env`へのリンクが`~/.homebrew/brew.env`に作られる。`XDG_CONFIG_HOME`または`HOMEBREW_XDG_CONFIG_HOME`が設定されている場合は、先に挙げた変数を優先し、その配下の`homebrew/brew.env`が使われる。既存の通常ファイルはバックアップされる。

`HOMEBREW_FORBIDDEN_TAPS=homebrew/core`で公式formulaのインストールを禁止し、`HOMEBREW_DISABLE_LOAD_FORMULA=1`で外部tapなどのRuby製formulaの読み込みを止める。formulaに依存するcaskもインストールできない。既存のformulaは削除されない。`--dry-run`では禁止判定の前にインストール計画が表示される場合がある。

## Antigravity CLI (agy)

旧 Gemini CLI の後継。公式スクリプトで`~/.local/bin/agy`に入れる。起動中に自動更新されるため、DevboxやHomebrewでは版を管理しない：
```bash
curl -fsSL https://antigravity.google/cli/install.sh | bash
agy   # 初回のみ対話起動して Google OAuth ログイン
```

スクリプトは`bash_profile`、`fish/config.fish`、`zprofile`の末尾にPATHを追記する。`~/.local/bin`は設定済みで、追記が残るとPATHの優先順位が変わるため、`jj diff`で確認して取り消す。

MCP は使わない（旧 Gemini の Context7 は廃止）。リサーチは `agy -p "..."` の Web 検索で代替する。

## Neovim/goda セットアップ

Neovimのプラグインは、Go製の[goda-pm.vim](https://github.com/Shougo/goda-pm.vim)で管理する。必要なのはGo 1.26以上とNeovim 0.11以上で、どちらもdevboxで入る。

| 場所 | 内容 |
|------|------|
| `nvim/toml/` | プラグインの一覧 |
| `nvim/goda-pm/` | プラグインマネージャーの設定 |
| `nvim/goda-cmp/` | 補完の設定 |
| `nvim/goda-fi/` | ファイル検索の設定と、Gitの変更ファイルを一覧する自作ソース |

### 初回の手順

1. `nvim`を起動する。goda本体がクローンされ、プラグインの状態が作成される。
2. 「状態を作成しました」と表示されたら、Neovimを再起動する。
3. `:PmInstall`を実行し、完了したらもう一度再起動する。

補完とファイル検索の実行ファイルは、最初に使うときに`~/.cache/nvim/`へビルドされる。

### 日常の操作

| コマンド | 動作 |
|----------|------|
| `:PmInstall` | 未導入のプラグインを入れる |
| `:PmUpdate` | プラグインを更新する |
| `:PmRefresh` | TOMLや設定を変えたあと、状態を作り直す |
| `:PmClean` | 使っていないプラグインを、確認のうえ削除する |

## トラブルシューティング

### godaでエラーが出る場合

`:echo goda#log()`でエラーの内容を確認する。直らないときは次のコマンドでプラグインと実行ファイルを消し、「初回の手順」をやり直す。

```bash
rm -fr ~/.cache/goda-pm ~/.cache/nvim/goda-{pm,cmp,fi}
```

## WSL2固有の設定

### Windows Terminal: Shift+Enter → pi 改行

Mac Ghostty と同じ `Shift+Enter` で pi に改行を入れるため、Windows Terminal
の `settings.json` で `shift+enter` を `\u001b[13;2u` にリマップする。
詳細は `pi/README.md` の「Shift+Enter (WSL / Windows Terminal)」を参照。

### xsel
```bash
sudo apt install xsel
```

### WSL-Hello-sudo

https://github.com/nullpo-head/WSL-Hello-sudo

```bash
wget http://github.com/nullpo-head/WSL-Hello-sudo/releases/latest/download/release.tar.gz
tar xvf release.tar.gz
cd release
./install.sh
```

```bash
cd ../
rm -fr ./release.tar.gz ./release
```

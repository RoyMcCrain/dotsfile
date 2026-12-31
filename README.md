# dotsfile

いろいろ設定集

初回セットアップは [SETUP.md](SETUP.md) を参照。

FLAC アルバムの変換手順は [docs/flac-workflow.md](docs/flac-workflow.md) を参照。

## devbox

https://www.jetify.com/devbox/docs/installing_devbox/

### 設定ファイルの場所

devbox globalの設定は以下のように管理：
```
~/.local/share/devbox/global/default/devbox.json → dotsfile/devbox/devbox.json (symlink)
~/.local/share/devbox/global/default/runtime-packages/ (実ディレクトリ。flake.nix、flake.lock、versions.json のコピー)
```
Nix の pure evaluation がこの構成での symlink 経由の flake 参照を拒否するため、`runtime-packages` は symlink ではなく実体のコピーにする。

### パッケージ管理

パッケージ追加：
```bash
devbox global add <package>
```

パッケージ削除：
```bash
devbox global rm <package>
```

インストール済みパッケージ一覧：
```bash
devbox global list
```

環境の更新（パッケージ追加後、または pull 後）：
```bash
refresh-global
```

Fish と Zsh で `refresh-global` を実行すると、管理対象の global 設定に限り、リポジトリの runtime flake を同期してから環境を再計算する。すでに開いていたシェルでは、設定を再読み込みしてから初回の `refresh-global` を実行する。

### Runtime versions

Node.js 26、Bun、Eclipse Temurin JDK 21、terminal-browser は、`devbox/runtime-packages` の flake で公式バイナリをインストールする。バージョン、URL、SHA-256 は `versions.json` にあり、`flake.nix` が読み込む。

最新版と公式チェックサムを取得して更新するには、次のコマンドを実行する。更新後、変更分を `nix build` して起動を確認し、global 側へコピーして `devbox global install` を実行する。更新の確認だけなら `--check` を指定し、更新がある場合は終了コード 10 が返る。

```bash
./scripts/build_env/update_runtimes.sh --install
```

Bun は、公開から `versions.json` の `min_age_days`（3 日）を過ぎたリリースの中で最新のものを選ぶ。待機中の新しい版があれば、更新スクリプトの出力に表示される。セキュリティ修正などで急ぐときは `--now bun` で待機を無視できる。Node.js、Temurin、terminal-browser は待機なしで最新を選ぶ。

Node.js のメジャーバージョンは `versions.json` の `nodejs.major` で固定する。自動同期を使わず直接インストールするときは、pull で `versions.json` が変わった後に `./scripts/build_env/update_runtimes.sh --pinned --install` を使う（固定された版を入れ、配布元には問い合わせず、`versions.json` も書き換えない）。

### terminal-browser

[terminal-browser](https://github.com/zenbu-labs/terminal-browser)は、Rexのペインで開くブラウザーである。nixpkgsにないため、上記の flake で公式バイナリをインストールする。macOS専用で、Linuxでは空のパッケージになる。更新にも`update_runtimes.sh`を使う。

パスキーでのログインなど、terminal-browserでできない操作には、[mac-browser](skills/mac-browser/SKILL.md)の手順で実物のChromeを使う。

Rex Serverの再起動後にタブを復元する規則は`rex/init.lua`、エージェント向けの操作手順と1Password連携は`skills/terminal-browser/`にある。複数の1Passwordアカウントを使う端末では、`~/.config/fish/conf.d/1password-environments.fish`に`TERMINAL_BROWSER_OP_ACCOUNT`を設定する。

### pnpm / gopls

`devbox/devbox.json`で管理：
- pnpm: nixpkgsパッケージ
- gopls: nixpkgsパッケージ（Claude Code の gopls-lsp プラグインと、Pi の MCP サーバー `gopls mcp` で使用）

## AI Tools

Claude Code、Pi、Codex CLI、Antigravity CLI (agy) の設定を管理する。

```
claude/        → ~/.claude/                  # rules, skills, hooks
pi/agent/      → ~/.pi/agent/                # APPEND_SYSTEM.md, mcp.json, extensions
codex/         → ~/.codex/                   # instructions.md, hooks
antigravity/   → ~/.gemini/antigravity-cli/  # AGENTS.md, instructions.md (旧 Gemini CLI)
```

共通ルールは `agents/rules/` の 7 ファイル（language, japanese-writing, testing, principles, typescript, required-tools, vcs）で管理する。Claude Code、Antigravity、`~/.agents/rules/` からは、リンクを通じてこれらのファイルが直接読み込まれる。

Pi と Codex では、共通ルールと各ツールの設定をまとめた `AGENTS.md` が `~/.agents/generated/` に生成される。共通ルールまたは `pi/agent/AGENTS.md`、`codex/AGENTS.md` を変更したら、`bash scripts/build_env/sync_agent_rules.sh` を実行して再生成する。

このマシンだけで使うルールは、リポジトリの外の `~/.agents/rules/local.md` に書く。先頭には共通ルールと同じ `trigger: always_on` のヘッダーを付ける。同じコマンドを実行すると、全エージェントに反映される。

## 1Password CLI

### 初期設定（macOS）

1Password Desktop と CLI 2.41.0 以降が必要です。CLI をインストールし、Desktop の **Settings > Developer > Integrate with 1Password CLI** を有効にします（SSH agent は別設定）。

```sh
brew install --cask 1password-cli
op --version
```

### Environments

1. **Developer > View Environments > New environment** でプロジェクト・ステージ・ツールごとに Environment を作ります。
2. **Import .env file** で `.env` を取り込むか、アプリで変数を追加します。既存の vault 項目や Keychain からは自動移行されません。
3. **Manage environment > Copy environment ID** で ID（vault ID とは別）をコピーします。

プロジェクトごとに、直下の `.envrc` に **ID だけ** を設定します。Fish の universal 変数は別の端末にも反映されるため、以前の共有設定があれば一度だけ `set -eU PROJECT_ENV_ID` で解除してください。

```bash
# .envrc
export PROJECT_ENV_ID='<environment-id>'
```

`.envrc` はシェルスクリプトです。内容を確認し、信頼できる場合にだけ `direnv allow` を実行します。次のプロンプトで ID が反映されたら、例えば `API_KEY` を必要とするアプリは以下のように起動できます。

```fish
if test -n "$PROJECT_ENV_ID"
    env -u API_KEY op run --environment "$PROJECT_ENV_ID" -- sh -c 'test -n "$API_KEY" && exec pnpm dev'
end
```

同名の変数は Environment が優先されます。ほかの変数は親から継承されるため、移行時は古いキーを持つ端末やエディタも再起動してください。動作確認後に元の平文 `.env` や Keychain キャッシュの要否を確認します。

`op run` の出力マスクは完全ではありません。子孫プロセスにも値が渡り、同じユーザーの別プロセスから読まれる可能性があります。また、`op run -- …` は Fish 関数を経由しないため、`claude` のように関数でサンドボックスを適用するコマンドを直接指定しないでください。

キーは用途別に分け、全エージェントへまとめて付与しないでください。

| キー | 用途 |
| --- | --- |
| `FIRECRAWL_API_KEY` | 専用 Firecrawl runner（例: `~/.agents/skills/firecrawl-cli/scripts/run.sh --status`。`firecrawl --status` 相当） |
| `DEVIN_API_KEY` | Devin MCP を使うクライアントのみ（例: `codex/config.toml.example` の `mcp_servers.devin`） |
| `OPEN_ROUTER_API_KEY` | 使用する推論 CLI のみ |
| `OPEN_ROUTER_MANAGEMENT_KEY` | 任意の Pi 残高 extension（既定で無効）専用の別 Environment |

Firecrawl の runner は、`FIRECRAWL_ENV_ID` があれば `op run` を使い、失敗時は別の認証で再試行しません。ID 未設定なら従来の CLI 認証を使います。

端末ごとの設定例（`~/.config/fish/conf.d/1password-environments.fish`）。API キーは書かず、Environment ID とサインインアドレスだけを設定します。

```fish
set -gx FIRECRAWL_ENV_ID '<firecrawl-env-id>'
set -gx FIRECRAWL_OP_ACCOUNT '<your-firecrawl-account>.1password.com'
```

複数アカウントの場合は `OP_ACCOUNT` をグローバルに固定せず、各 `*_OP_ACCOUNT` で指定します。単一アカウントならこの指定は省略できます。プロジェクト別に切り替える場合は、上記の `.envrc` で ID とアカウントを一緒に設定します。設定後は新しい Fish を開き、エージェントを起動し直してください。

既存 vault 項目を参照する場合に限り、`.env.op` に `API_KEY=op://Vault/item/field` のような参照を書き、`op run --env-file=./.env.op -- pnpm dev` を使えます。Local .env file が必要なら **Environment > Connect > Local .env file** を利用できます（macOS/Linux の FIFO）。承認後、1Password がロックされるまで他プロセスも読み取れます。並行アクセスや Vite の監視と相性が悪い場合があります。

公式: [CLI run](https://developer.1password.com/docs/cli/reference/commands/run/) · [Environments](https://developer.1password.com/docs/environments/) · [Secrets と環境変数](https://developer.1password.com/docs/cli/secrets-environment-variables/) · [SSH agent](https://developer.1password.com/docs/ssh/get-started/)

### SSH

macOS は SSH キー項目を 1Password に登録し、Desktop の SSH agent を有効化します（CLI 統合とは別設定）。`IdentityAgent` の公式ソケットは `~/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock` です。

#### 1Password でコミット署名（macOS / WSL）

1. 1Password の SSH 項目から**公開鍵だけ**を `~/.ssh/1password-github.pub` に保存し、GitHub にも [Signing key](https://github.com/settings/ssh/new) として追加します。認証用に登録済みでも署名用の登録は別です。
2. 検証用に `~/.ssh/1password-allowed-signers` を用意します。1 行の形式は `gitのメール,jjのメール namespaces="git" ssh-ed25519 公開鍵本体` です。許可する本人のメールアドレスだけを指定します。
3. 両ファイルを準備して `scripts/build_env/setup.sh` を実行すると、macOS では `op-ssh-sign`、WSL では `~/.1password-ssh-agent.sock` に固定した `ssh-keygen`（`1password-ssh-sign`）が有効になります。Git はコミット時、jj は `jj git push` 時に自分の未署名の可変コミットに署名します。

#### gcloud IAP と Fleet（macOS）

1. 業務用の鍵は組織が許可した保管庫でのみ扱います。Agent 対象の保管庫で [New Item → SSH Key → Add Private Key → Import a Key File](https://developer.1password.com/docs/ssh/manage-keys/#import-an-ssh-key) から `~/.ssh/google_compute_engine`（`.pub` でない方）を取り込み、保存します。
2. `ssh-keygen -lf ~/.ssh/google_compute_engine.pub` と `env SSH_AUTH_SOCK="$HOME/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock" ssh-add -l` で同じ SHA256 指紋を確認します。[`ssh-add` は `IdentityAgent` を参照しません](https://developer.1password.com/docs/ssh/agent/compatibility/#ssh-add)。
3. 取り込んだだけでは元ファイルは暗号化されません。通常の [`gcloud compute ssh`](https://cloud.google.com/sdk/gcloud/reference/compute/ssh) は鍵ペアを確認するので、両ファイルを残し、手元で `ssh-keygen -p -f ~/.ssh/google_compute_engine` を実行します。新しい強いパスフレーズを安全に保管し、対話で入力してください。公開鍵は変わりません。
4. 通常の IAP 接続を試し、Fleet の次回チェックで警告の解消を確認します。`UseKeychain` と `AddKeysToAgent` はファイルを暗号化する設定ではありません。

#### WSL

どのリポジトリからでも、[wsl-browser](skills/wsl-browser/SKILL.md)で画面を見ながらブラウザーを操作できます。初回はリンク先の手順でユーザー領域にPlaywrightを用意します。`wsl-browser demo open http://localhost:5173/`でWSLgのChromiumを開き、`wsl-browser demo read`で画面を読み、`wsl-browser demo close`で閉じます。1Passwordで手動ログインする場合は、`open`のURLの後に`--edge <label>`を指定して専用Edgeを使います。

WSL から Windows 側 Desktop を使う場合、Windows 版 `op.exe`（WinGet 版は `setup.sh` が `~/.local/bin/op.exe` にリンク）と Desktop の SSH agent 連携を有効にします。ほかの agent と競合しないよう確認してください。

WSL では `setup.sh` が `~/.local/bin/op` に `scripts/wsl/op` をリンクします。Linux 版 `op` は不要です。`op run --environment <ID> -- <cmd>` だけは Environment の変数名を `WSLENV`（Windows→WSL の `/u`）に載せ、`wsl.exe` 経由で WSL のコマンドを親の環境変数ごと起動します。秘密が1つでも届かなければ、親の同名の値で実行せず失敗します。それ以外は `op.exe` にそのまま渡します。複数アカウントがある場合は `--account` か `OP_ACCOUNT` を指定します。`--env-file` は未対応です。

WSLでは、`gh auth login`で取得したOAuthトークンをGNOME Keyringに保存します。`gh`ラッパー（`~/.local/share/dotsfile/wsl-bin/gh`）を通すと、ロック中のKeyringが1Passwordに保存した解除用パスワードで自動的に解除されます。

準備する項目は次のとおりです。

- `gnome-keyring`、`dbus-user-session`、`busctl`、`flock`、Devbox の Bun を入れます。依存を入れるには `bun install --cwd scripts/wsl --frozen-lockfile --ignore-scripts` を実行します。Python は不要です。
- Windows 版 `op.exe` を用意します。`setup.sh` が `~/.local/bin/op.exe` にリンクします。
- `setup.sh` を実行したあと、シェルを再起動します。

パスワードは 1Password の `op://Personal/WSL GNOME Keyring/password` から読み取ります。参照先は `GH_KEYRING_OP_REF`、アカウントは `GH_OP_ACCOUNT` で変えられます。既定のアカウントは `my.1password.com` です。

- 既定の Keyring がある場合は、その現在のパスワードを 1Password に保存します。
- Keyringがまだない場合は、1Passwordで専用のパスワードを生成して保存します。初回実行時に`login`が作成されます。
- 1Password からパスワードを取得するのは、初回作成時と再ロック後の解除時だけです。
- 接続先に対応するトークンを設定すると、解除処理が省略されます。`github.com`、`github.localhost`、`*.ghe.com`には`GH_TOKEN`または`GITHUB_TOKEN`を使います。GitHub Enterprise Serverのホストを明示した場合は`GH_ENTERPRISE_TOKEN`または`GITHUB_ENTERPRISE_TOKEN`を使います。
- パスワードはDevboxの`$HOME/.local/share/devbox/global/default/.devbox/nix/profile/default/bin/bun`にだけ渡されます。`PATH`にある別のBunは使われません。
- 1Passwordの応答待ちを含む解除処理が120秒を超えた場合や、解除に失敗した場合は、`gh`本体は起動しません。

この自動解除は `gh` 限定で、1Password をロックしても Keyring の解除状態は変わりません。`gh auth status` で保存先が keyring と表示されることを確認してください。

新しい `1password-ssh-agent.service` は `setup.sh` で再設定します。socat と npiperelay を使う場合、ソケットは `~/.1password-ssh-agent.sock` です。

NAS 資格情報は自動同期されません。必要な場合に限り明示実行します。既存 `/etc/samba/creds-nas` に `0600` で保存されます。

```bash
scripts/wsl/sync_nas_credentials.sh '<vault-id>'
```

対象は `NAS SMB` 項目の username/password です。実行前に vault ID と対象を確認してください。

# goda-cmp.vim - 自動補完

Insert モードで自動的に動作（コマンドラインは `:` と `;` で有効化）

## キーマッピング

### Insertモード
| キー | 説明 |
|------|------|
| `C-n` / `PageDown` | 次の補完候補を選択 |
| `C-p` / `PageUp` | 前の補完候補を選択 |
| `C-k` | 選択中の候補で確定 |
| `C-e` | 補完をキャンセル |

### Commandlineモード
| キー | 説明 |
|------|------|
| `Tab` / `C-n` | 次の補完候補を選択 |
| `S-Tab` / `C-p` | 前の補完候補を選択 |
| `C-y` | 選択中の候補で確定 |
| `C-e` | 補完をキャンセル |

### Normalモード
| キー | 説明 |
|------|------|
| `:` / `;` | コマンドライン補完を有効化 |

## コマンド

| コマンド | 説明 |
|----------|------|
| `:call goda_cmp#enable()` | goda-cmpを有効化 |
| `:call goda_cmp#disable()` | goda-cmpを無効化 |
| `:call goda_cmp#patch_global()` | グローバル設定を変更 |
| `:call goda_cmp#enable_cmdline()` | コマンドライン補完を有効化 |
| `:call goda#rebuild('cmp')` | goda-cmpの設定を再ビルド |
| `:call pum#map#confirm()` | 補完候補を確定 |
| `:call pum#map#cancel()` | 補完をキャンセル |
| `:call pum#map#insert_relative()` | 相対位置の候補を選択 |

## 補完ソース

### 有効なソース
- **buffer** - バッファ内の単語補完（マーク: B）
  - 別バッファからも補完
  - 制限: 5MB
- **cmdline** - コマンドライン補完（マーク: CMD）
- **cmdlinehistory** - コマンド履歴補完（マーク: H）
- **around** - カーソル周辺の単語補完（マーク: A）

## 設定詳細

設定は `nvim/goda-cmp/main.go`（Goのモジュール）で行います。
ビルド後の実行ファイルは `$XDG_CACHE_HOME/nvim/goda-cmp/` に出力されます。

### マッチャー・ソーター・コンバーター
- **matcherhead** - 入力の先頭に一致する候補を残す（大文字小文字を区別しない。大文字を入力すると区別する）
- **sorterrank** - ランクベースのソート
- **converterremoveoverlap** - 重複項目の削除

## 使用例

```vim
" 通常の補完
" Insertモードで文字を入力すると自動的に補完が表示される
" C-nで次の候補、C-kで確定

" コマンドライン補完
" :またはで開始すると自動的に補完が有効化
" Tabで候補選択、C-yで確定
```

# goda-fi.vim - ファジーファインダー

プレフィックス: `,`（`[goda-fi]` に割り当て。表の `[goda-fi]g` は `,g` と打つ）

## キーマッピング

### ファインダー起動
| キー | 説明 | 検索対象 |
|------|------|----------|
| `[goda-fi]g` | Grep検索 | ファイル内容を正規表現で検索 |
| `[goda-fi],` | ファイル検索 | ファイル名、バッファ、レジスタ、履歴を部分一致で検索 |
| `[goda-fi]b` | バッファ検索 | 開いているバッファから検索 |
| `[goda-fi]m` | 履歴検索 | 最近開いたファイルから検索（MRU） |
| `[goda-fi]r` | レジスタ検索 | レジスタの内容を検索 |
| `[goda-fi]w` | カーソル下の単語で検索 | 現在の単語でGrep |
| `[goda-fi]d` | Git diff ファイル | 変更されたファイルを表示 |

`[goda-fi],`、`[goda-fi]b`、`[goda-fi]m`、`[goda-fi]r` は、開くと同時に絞り込みの入力を始めます。
Grep（`[goda-fi]g`、`[goda-fi]w`）と Git diff（`[goda-fi]d`）は入力を始めません。

### 一覧内での操作
| キー | 説明 | モード |
|------|------|--------|
| `Enter` | 選択して開く | Normal |
| `v` | 垂直分割で開く | Normal |
| `s` | 水平分割で開く | Normal |
| `i` | 絞り込みの入力を始める | Normal |
| `p` | プレビュー表示切り替え | Normal |
| `Esc` | キャンセル | Normal |

### 絞り込みの入力
絞り込みは、コマンドラインで入力します。
`Enter` で確定し、`Esc` で取り消します。

## コマンド

| コマンド | 説明 | 例 |
|----------|------|-----|
| `:call goda_fi#start()` | goda-fiを起動 | `:call goda_fi#start({'sources': ['buffer']})` |
| `:call goda_fi#ui#do_action()` | UIアクションを実行 | `:call goda_fi#ui#do_action('quit')` |
| `:call goda#rebuild('fi')` | goda-fiの設定を再ビルド | - |

## ソース一覧

| ソース名 | 説明 | パラメータ |
|----------|------|-----------|
| `filerec` | ファイル検索（再帰的） | `ignoredDirectories`: 無視するディレクトリ |
| `buffer` | 開いているバッファ | - |
| `register` | レジスタ内容 | - |
| `fileold` | MRU（最近使ったファイル） | - |
| `rg` | ripgrepによる検索 | `input`: 検索文字列, `args`: 追加引数 |
| `gitdiff` | Gitの変更ファイル（カスタム） | - |

## 設定

設定は `nvim/goda-fi/main.go`（Goのモジュール）で行います。
Vim から設定を変えるときは `nvim/lua/plugins/goda-fi.lua` を編集します。

### UI設定 (ff)
- **WinWidth**: ウィンドウ幅（画面の90%）
- **Split**: `floating` - フローティングウィンドウ
- **FloatingBorder**: `rounded` - 角丸ボーダー
- **PreviewFloating**: プレビューもフローティング表示

### Grep検索の特殊設定
- ripgrepを使用（`--json`オプション付き）
- 入力欄は浮動ウィンドウで開く

## 使用例

```vim
" ファイル検索
,,

" カーソル下の単語でGrep検索
,w

" バッファ一覧から選択
,b

" Git差分ファイルを表示
,d

" カスタムソースで goda-fi を起動
:call goda_fi#start(#{sources: [#{name: 'rg', params: #{input: 'TODO'}}]})
```

## Tips
- Grep検索（`,g`）では検索ワード入力用のフローティングウィンドウが表示されます
- Git diff（`,d`）では変更タイプが表示されます：
  - `●` = staged
  - `M` = modified
  - `+` = added
  - `-` = deleted
  - `R` = renamed
  - `C` = copied
  - `T` = type changed
  - `!` = conflict

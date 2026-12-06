# FLAC ワークフロー

FLAC アルバムを、最大圧縮・24bit/48kHz・ReplayGain タグ付きの新しいツリーに変換する手順です。
元のファイルは読み取り専用で扱い、一切変更しません。

## 依存関係

- Bash 5 / GNU/Linux（WSL2 を含む）。macOS での動作は保証しません。
- `ffmpeg`, `flac`（`metaflac` を含む）, `fd`, `rsgain`, GNU `coreutils`（`mv -nT`, `mktemp`, `nproc`）を `PATH` に用意します。
- 開発時のチェックには `bats`, `rg`, `shellcheck`, `shfmt` を使います。

## 使い方

以下は dotfiles のルートから実行します。別の場所から使う場合は、スクリプトを絶対パスで指定してください。

```bash
bash scripts/flac-workflow.sh "/path/to/Music/Album Name" "/path/to/Output/Album Name"
```

- 入出力のパスに空白を含めても構いません。
- 入力は 1 枚のアルバムディレクトリ、またはトラックの親ディレクトリがアルバムになっているツリーです。
- 出力先は**存在しない新しいパス**を指定します。親ディレクトリは既に存在している必要があり、
  入力ディレクトリの内側にはできません。既存パス（壊れたシンボリックリンクを含む）は拒否され、
  何も書き込みません。

例（架空のパス）:

```bash
mkdir -p ~/Converted
# 1 アルバムだけ変換
bash scripts/flac-workflow.sh ~/Music/Sample/Album-A ~/Converted/Album-A
# アルバムを含むディレクトリごと変換
bash scripts/flac-workflow.sh ~/Music/Sample ~/Converted/Sample-tree
```

## ファイル構成とアルバムの扱い

- 入力のうち、拡張子が `flac` / `jpg` / `jpeg` / `png`（大文字小文字を問わない）の**通常ファイル**だけを対象にします。
  隠しファイル・隠しディレクトリは除外し、アルバム内のシンボリックリンクは辿りません。
- 相対パスは出力先でもそのまま保たれます。
- ReplayGain の album 値は、**各 FLAC の親ディレクトリ**をアルバムとして計算します。
  アルバムごとにディレクトリを分けておいてください。

## 出力される内容

- 各トラックは `flac --best --verify`（圧縮レベル 8）で再エンコードされた FLAC です。
- 入力が 24bit かつ 48kHz の場合は**リサンプルしません**（PCM は変わりません）。
  それ以外は ffmpeg で 24bit/48kHz に変換してから圧縮します。チャンネル数（モノラル/ステレオ）は保持されます。
- 基本的な Vorbis タグ（タイトル、アルバム等）と、添付画像（attached picture）は引き継がれます。
  ただし、すべての FLAC 固有ブロックや正確なタグの並びまで保証するものではありません。
- JPEG/PNG の画像ファイルは、そのままコピーされます。
- 各トラックに ReplayGain の `REPLAYGAIN_TRACK_GAIN` / `REPLAYGAIN_TRACK_PEAK` /
  `REPLAYGAIN_ALBUM_GAIN` / `REPLAYGAIN_ALBUM_PEAK` が付与されます。
  `rsgain easy` の既定動作（既存タグも再計算）に従います。
- 音量（ゲイン）は PCM に適用しません。ReplayGain はタグとして記録するだけです。

## 注意事項

- **リサンプルで新しい音の情報は増えません。** 44.1kHz などからの変換は、既存の音をリサンプルするだけです。
- 最大圧縮でも、サンプル数が増えると変換後のファイルは元より大きくなることがあります。
- 入力は読み取り専用で扱います。`scripts/hires.sh` は元ファイルを変換・削除・リネームするため、**このワークフローでは使用しません**。
- 読み取れないフォルダや壊れた FLAC があると、出力を確定せずに停止します。
  作業用ステージ（`.flac-stage.*`）が残った場合は、中身を確認してから手動で削除してください。
  再実行するときは、元の入力とまだ存在しない出力パスを指定し、残ったステージは再利用しません。

## 出力の確認方法

24bit/48kHz、チャンネル数:

```bash
metaflac --show-bps --show-sample-rate --show-channels "OUTPUT/Album/01 Track.flac"
```

デコードできるかを確認（エラーがなければ成功）:

```bash
flac -s -t "OUTPUT/Album/01 Track.flac" && echo OK
```

ReplayGain の 4 つのタグ（値が表示されること）:

```bash
metaflac --export-tags-to=- "OUTPUT/Album/01 Track.flac" | grep -i '^REPLAYGAIN_'
```

## 圧縮だけを行う場合

サンプルレートやビット深度を変えず、最大圧縮だけ行う場合は、次のスクリプトを 1 ファイルずつ使います。

```bash
bash scripts/flac-max-compress.sh "/path/to/input.flac" "/path/to/new-output.flac"
```

- 出力は新しいパスである必要があります。既存ファイルや壊れたシンボリックリンクは拒否します。
- 以前インストールされていた `flac-max-compress` コマンドと同等の動作を意図していますが、
  このスクリプトは既存のコマンドやインストーラーを変更しません。

---
name: flac-workflow
description: FLAC アルバムを原本を残して 24bit/48 kHz に揃え、最大圧縮（レベル8）と曲・アルバム単位の ReplayGain を適用する。「FLAC をハイレゾ処理して」「hires と replaygain（replygain）をかけて」「FLAC を最大圧縮して」などの依頼で使う。処理を依頼されていない場合は手順の案内だけ行う。
compatibility: GNU/Linux（WSL2 を含む）。Bash 5、ffmpeg、flac、metaflac、fd、rsgain、GNU coreutils が必要。
---

# FLAC ワークフロー

このスキルの実体は dotfiles の `skills/flac-workflow/` にある。グローバルのシンボリックリンクから読んだ場合は、先に `realpath` で実体を確認し、そのディレクトリから `../..` を dotfiles のルートとして使う。実行前にルートの `docs/flac-workflow.md` を読む。

1. ユーザーが指定した入力を確認する。「ここ」の場合は実際のカレントディレクトリを確認する。各トラックの親フォルダが 1 アルバムとして扱われる。
2. 出力先は、親フォルダが存在する、入力の外側の新規パスにする。指定がなければ、入力と同じ階層の `<入力名> - 24bit 48kHz` を候補にする。既存の出力を上書きしない。
3. 一括処理を依頼された場合は、`repo`（dotfiles のルート）、`input`、`output` を確認した値に設定してから、次を実行する。

   ```bash
   bash "$repo/scripts/flac-workflow.sh" "$input" "$output"
   ```

4. 成功後、曲数と保存先を伝える。必要に応じてマニュアルの `metaflac` と `flac -t` で確認する。失敗時は未完成の出力を完成扱いせず、表示されたステージのパスと原因を伝える。

入力がすでに 24bit/48 kHz ならリサンプルしない。ReplayGain はタグだけを付け、音量を音声データに焼き込まない。圧縮だけを依頼された場合は `scripts/flac-max-compress.sh INPUT.flac OUTPUT.flac` を使い、リサンプルや ReplayGain は追加しない。旧 `scripts/hires.sh` は元ファイルを削除するため、この手順では使わない。

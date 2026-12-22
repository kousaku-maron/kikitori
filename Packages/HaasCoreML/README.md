# HaasCoreML

日本語の音声認識モデル [Haas-ja-v1.5](https://huggingface.co/third-intelligence/Haas-ja-v1.5) を Core ML で動かす、Third Intelligence の Swift パッケージです。kikitori に取り込み、手を加えています。

- 元: [third-intelligence/Haas-ASR](https://github.com/third-intelligence/Haas-ASR) の `ondevice/coreml/swift`、リビジョン `b4c7a4febb51c91ca8ec9d11e1851ae61022866c`
- ライセンス: Apache License 2.0（[LICENSE](LICENSE)）
- 取り込んだ理由: パッケージが元のリポジトリの奥のフォルダにあり、SwiftPM から直接は参照できません。文字の時刻を取る入り口もありません。

モデルは含みません。アプリの設定からダウンロードします（`Sources/Kikitori/HaasModel.swift`）。

## 変えたところ

変えたファイルの先頭には `Modified by kikitori` と書いてあります。

- `HaasTranscriber.transcribeTimed`: 文字のかたまりごとに、始まりと終わりの時刻（80 ミリ秒刻み）を返します。`DecoderSession.spans` と `Tokenizer.pieces` がその元です。
- `StreamSession.pieces`、`LiveSession.openPieces`、`LivePhrase.pieces`: 録音中の文字にも、同じ時刻を付けて返します。
- `HaasTranscriber.load(windows:)`: 使う窓を選びます。窓ごとに、Neural Engine 向けの準備が 10〜20 秒かかるためです。
- アプリは macOS 14.2 から動くので、パッケージの下限を下げ、macOS 15 が要る型に `@available` を付けました。そのため `voiceprintUnitTolerance` を型の外へ出しました。
- コマンドライン、見本のアプリ、プライバシーの宣言ファイルは取り込んでいません。

## 新しい版を取り込むとき

元のファイルを上書きし、`git diff` で上の変更を戻してから、`swift test --package-path Packages/HaasCoreML` と、アプリの `SceneReplayTests/testScenesGetTheirNamesWithHaas`（モデルが要ります）を通します。

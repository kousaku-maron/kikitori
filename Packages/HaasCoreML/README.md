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
- 用語の一覧（`Vocabulary`）を使うときも、時刻を付けます。元は、一覧を渡すと時刻が取れませんでした。
  - `HaasTranscriber.transcribeTimed(_:mode:vocabulary:)` が一覧を受け取ります。`StreamSession.pieces` も、一覧があるときに使えます。一覧がなければ、通る道も結果も前と同じです。
  - `TimedLine.swift`（足したファイル）: どの文字が、どの読み取りの、どの時刻から来たかを持つ行です。`Vocabulary.format` もこの形で受け取れます。
  - 時刻は、いつも一覧を使わない読み取りから取ります。用語に置き換わった所は、元の言葉の始まりから終わりまでを1つのかたまりにするので、用語の途中で話し手や行が変わることはありません。元になかった言葉は、前後の間に収めます。
  - `Decoder.decodeTimed` は、用語を優先した読み取り（boost）でも使えます。
- `BoostingGuard`: 置き換えを断る条件を2つ直しました。短い用語が、前後の文まで消すことがあったためです。
  - 用語が置き換えてよい長さを、読みの長さで決めます。元は英字1字を3字ぶんと数えていました。読みのない用語は元のままです。
  - 文の終わり（。？！）が減る置き換えはしません。
- `BoostingGuard`: 用語のすぐ後ろの「に」「とか」「側」などを残します。用語を優先した読み取りは、用語の終わりをその上に重ねて書き、後ろの言葉を落とすことがあります。用語の読みがその音で終わるときは、用語の一部とみなします。
- `SoundMatcher.swift`、`Sound.swift`（足したファイル）: 用語を、音の近さでも探して書き直します。モデルは知らない名前を、音の近いふつうの言葉で毎回違うように書くので、つづりの一致だけでは足りないためです。漢字の読みは macOS の辞書（`CFStringTokenizer`）で調べます。`transcribeTimed` は全体の最後に、`StreamSession` は発言が終わったときに通します。`transcribe` は元のままです。
- `HaasTranscriber.load(windows:)`: 使う窓を選びます。窓ごとに、Neural Engine 向けの準備が 10〜20 秒かかるためです。
- モデルと音声を使わない部分は、Linux でもコンパイルでき、テストできます。`Package.swift` が Linux では残りのファイルを外し、`LiveSession.swift` のモデルを使う入り口を `#if canImport(CoreML)` で囲んでいます。
- コマンドライン、見本のアプリ、プライバシーの宣言ファイルは取り込んでいません。

## 新しい版を取り込むとき

元のファイルを上書きし、`git diff` で上の変更を戻してから、`swift test --package-path Packages/HaasCoreML` と、アプリの `SceneReplayTests/testScenesGetTheirNamesWithHaas`（モデルが要ります）を通します。

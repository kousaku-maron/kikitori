# kikitori

Mac 用の会議文字起こしアプリ（自分／相手を分けて記録）。

録音中、相手の声がスピーカーからマイクに回り込む分は、システム音声を参照にした WebRTC AEC3 で取り除きます（比較は `experiments/echo/README.md`）。

## 動作環境

- macOS 14.2 以降（Core Audio のプロセスタップを使うため）
- Xcode 16 以降のコマンドラインツール（`swift` と `codesign`）
- `brew install meson ninja`（WebRTC AEC3 を初回にビルドするため）

## ビルド

```sh
./scripts/build-app.sh
```

初回は `scripts/build-deps.sh` が WebRTC AEC3（freedesktop の webrtc-audio-processing、固定リビジョン）と abseil を静的ライブラリとして `.deps/` にビルドします（30 秒ほど）。そのあと SwiftPM でビルドし、`build/kikitori.app` を組み立てて署名します。アプリは Homebrew のライブラリに実行時には依存しません。

署名には、キーチェーンにある変わらない証明書を使います。macOS は許可（マイク、システム音声）をアプリの署名にひもづけて覚えます。ad-hoc 署名はビルドのたびに変わるので、そのたびに許可ダイアログが出直します。スクリプトは次の順で署名に使う証明書を選びます。

1. 環境変数 `KIKITORI_SIGN_IDENTITY`（証明書の SHA-1 か名前）
2. キーチェーンの最初の `Apple Development` か `Developer ID Application` 証明書
3. どちらもなければ ad-hoc（警告を出します）

使える証明書は `security find-identity -v -p codesigning` で確認できます。

## 起動

```sh
open build/kikitori.app
```

ターミナルからバイナリを直接実行しないでください。直接実行すると、許可が kikitori ではなくターミナルに付きます。

「録音」を押すと、初回だけ2つの許可ダイアログが出ます。

1. マイク
2. システム音声（ほかのアプリの音声の収録）

画面には「録音／停止」ボタン、経過時間、2本のトラック（自分＝マイク、相手＝システム音声）の音量メーターがあります。スペースキーでも録音と停止を切り替えられます。

### 決まった秒数だけ録音する

```sh
open build/kikitori.app --args --record-seconds 120
```

起動するとすぐ録音を始め、120 秒で停止してアプリを終了します。手を使わずに試験するためのモードです。

### 過去の録音を流し直す

```sh
open build/kikitori.app --args --replay "<会議フォルダ>" --record-seconds 64
```

マイクとスピーカーを使わずに、過去の会議の mic.caf と system.caf を実時間で流し、新しい会議として処理します。エコー除去や文字起こしを、同じ入力で何度でも試せます。

## 録音の仕組み

- マイク（既定の入力デバイス）と、kikitori 自身を除く全プロセスの音を取る Core Audio プロセスタップ（`CATapDescription`、`AudioHardwareCreateProcessTap`）を、1つの非公開の集約デバイスに入れます。
- 集約デバイスの時計はマイクです。タップはドリフト補正でマイクの時計に合わせます。2本は同じ IOProc で同じフレーム数ずつ書かれます。
- ScreenCaptureKit は使いません。画面収録の許可は求めません。
- IOProc は2本を CAF に書くのと同時に、ロックを使わないリングバッファへ渡します。別のスレッドが 16 kHz に変換し、system を参照にして WebRTC AEC3 でマイクから回り込みを取り除き、`mic.aec.caf` に書きます。この音声を文字起こしに使います。

## 会議フォルダ

```
~/Library/Application Support/kikitori/meetings/<id>/
  meeting.json
  mic.caf      自分（マイク、モノラル 16-bit PCM、録音デバイスのサンプルレート）
  system.caf   相手（システム音声、モノラル 16-bit PCM、同じサンプルレート）
  mic.aec.caf  自分から相手の回り込みを除いたもの（モノラル 16-bit PCM、16 kHz）
```

`mic.caf` と `system.caf` は生データで、あとから処理し直すための元です。`mic.aec.caf` はそこから作った派生物です。

`<id>` は録音開始時刻（ローカル時刻）から作る `yyyyMMdd-HHmmss` で、あとから変わりません。

`meeting.json` の例:

```json
{
  "devices" : {
    "mic" : "MacBook Air Microphone",
    "system" : "All other apps (Core Audio process tap)"
  },
  "endedAt" : "2026-12-18T01:23:45Z",
  "id" : "20261218-102000",
  "sampleRate" : 48000,
  "startedAt" : "2026-12-18T01:20:00Z",
  "state" : "done",
  "version" : 1
}
```

- `state` は録音中が `recording`、停止後が `done` です。アプリが落ちた会議は `recording` のまま残ります。
- `meeting.json` は一時ファイルに書いてから名前変更で置き換えるので、読む側が書きかけを見ることはありません。
- CAF はアプリが落ちてもそこまで読めます（最後の 1 秒弱は失われることがあります）。
- 形式を変えるときは `version` を上げます。

## 録音の確認とずれの測定

```sh
swift scripts/check-meeting.swift            # いちばん新しい会議
swift scripts/check-meeting.swift <フォルダ>
```

`meeting.json`、2本の長さ（フレーム数と秒）、長さの差、音量（ピークと RMS）を出します。

スピーカーで音を流しながら録ると、マイクにもシステム音声が入ります。そのときは、最初と最後の 30 秒それぞれで2本の相互相関をとり、マイクが何フレーム遅れているかと、その変化（ずれ）を出します。イヤホンで録った場合は相関が低くなり、ずれの値は無視するよう表示します。

ログは次で見られます。

```sh
log stream --predicate 'subsystem == "app.kikitori"'
```

## サードパーティのライセンス

アプリには次のライブラリを静的にリンクしています。ライセンス文はアプリの `Contents/Resources/Licenses/` に同梱しています。

- [webrtc-audio-processing](https://gitlab.freedesktop.org/pulseaudio/webrtc-audio-processing)（WebRTC の音声処理部分）: BSD-3-Clause。WebRTC の特許の追加許諾（`webrtc/PATENTS`）が付きます。Copyright (c) 2011, The WebRTC project authors.
- [Abseil](https://github.com/abseil/abseil-cpp): Apache License 2.0。

# kikitori

Mac 用の会議文字起こしアプリ（自分／相手を分けて記録）。

いまは最初の段階で、権限の取得と2トラック録音だけを試作しています。文字起こしはまだありません。

## 動作環境

- macOS 14.2 以降（Core Audio のプロセスタップを使うため）
- Xcode 16 以降のコマンドラインツール（`swift` と `codesign`）

## ビルド

```sh
./scripts/build-app.sh
```

SwiftPM でビルドし、`build/kikitori.app` を組み立てて署名します。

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

## 録音の仕組み

- マイク（既定の入力デバイス）と、kikitori 自身を除く全プロセスの音を取る Core Audio プロセスタップ（`CATapDescription`、`AudioHardwareCreateProcessTap`）を、1つの非公開の集約デバイスに入れます。
- 集約デバイスの時計はマイクです。タップはドリフト補正でマイクの時計に合わせます。2本は同じ IOProc で同じフレーム数ずつ書かれます。
- ScreenCaptureKit は使いません。画面収録の許可は求めません。

## 会議フォルダ

```
~/Library/Application Support/kikitori/meetings/<id>/
  meeting.json
  mic.caf      自分（マイク、モノラル 16-bit PCM）
  system.caf   相手（システム音声、モノラル 16-bit PCM）
```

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

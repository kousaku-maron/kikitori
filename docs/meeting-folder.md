# 会議フォルダの形式（version 1）

kikitori は会議ごとにフォルダを1つ作ります。将来の MCP サーバー（読み取り専用の別プロセス）などはこの形式を読みます。この文書が読み手との約束です。

```
~/Library/Application Support/kikitori/meetings/<id>/
  meeting.json      会議の情報と状態
  mic.caf           自分（マイク）の生データ
  system.caf        相手（ほかのアプリの音）の生データ
  mic.aec.caf       mic.caf から相手の回り込みを除いたもの（16 kHz）
  transcript.json   文字起こし（正本）
  transcript.md     transcript.json から作った読みやすい写し
```

## 共通の約束

- `<id>` は録音開始時刻（ローカル時刻）の `yyyyMMdd-HHmmss` で、あとから変わりません。
- JSON と Markdown は、一時ファイル（`.<名前>.<uuid>.tmp`）に書いてから名前変更で置き換えます。読み手が書きかけを見ることはありません。`.` で始まるファイルは無視してください。
- 時刻は ISO 8601（UTC、例 `2026-12-18T01:20:00Z`）です。区間の `start`／`end` は録音開始からの秒数です。
- 読み手は知らないフィールドを無視してください。互換性のない変更をするときは `version` を上げます。
- 音声は CAF（モノラル 16-bit PCM）です。アプリが落ちても、そこまでの音声は読めます。

## meeting.json

| フィールド | 型 | 説明 |
|---|---|---|
| `version` | number | 1 |
| `id` | string | フォルダ名と同じ |
| `state` | string | `recording`（録音中）→ `transcribing`（停止後の清書中）→ `done` |
| `startedAt` | string | 録音開始 |
| `endedAt` | string または なし | 録音停止。録音中はありません |
| `sampleRate` | number | mic.caf と system.caf のサンプルレート |
| `devices.mic` | string | マイクの名前 |
| `devices.system` | string | 相手側の音の取り方 |

`state` が `recording` のまま更新されない会議は、アプリが途中で落ちたものです。音声はそこまで読めますが、transcript.json は録音中の版か、ないことがあります。

## transcript.json

```json
{
  "version" : 1,
  "meetingId" : "20261218-102000",
  "pass" : "final",
  "model" : "whisper-large-v3-turbo",
  "language" : "ja",
  "segments" : [
    { "speaker" : "other", "start" : 5.4, "end" : 9.8, "text" : "まず先週の進捗について共有させてください。" },
    { "speaker" : "me", "start" : 10.2, "end" : 12.0, "text" : "お願いします。" },
    { "speaker" : "me", "start" : 6.0, "end" : 9.7, "text" : "先週の進捗について", "dropped" : "echo" }
  ]
}
```

| フィールド | 説明 |
|---|---|
| `pass` | `live`（録音中に作った版）か `final`（停止後の清書）。`final` があれば、それが確定版です |
| `model` | 文字起こしのモデル |
| `segments[].speaker` | `me`（自分、マイク）か `other`（相手、システム音声） |
| `segments[].start` / `end` | 録音開始からの秒数。`start` の昇順に並びます |
| `segments[].text` | 発言 |
| `segments[].dropped` | ある区間は表示から外したものです。`no_speech`（無音からの出力）、`hallucination`（Whisper の定型の幻聴）、`echo`（相手の発言がマイクに回り込んだもの）。普通の読み手は `dropped` のある区間を無視してください |

## transcript.md

transcript.json の `dropped` のない区間を、時刻順に話し手ごとにまとめた写しです。人が読むためのもので、機械で読むときは transcript.json を使ってください。

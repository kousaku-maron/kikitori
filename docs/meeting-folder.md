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
  speakers.jsonl    相手の話者の区間。ないこともあります
  mic-state.jsonl   自分が Google Meet でミュートしていた時間。ないこともあります
```

音声の3つ（`*.caf`）は、ユーザーが音声だけを削除するか、設定の自動削除が働くと、まとめてなくなります。音声があるかどうかは、ファイルがあるかどうかで判断してください。ほかのファイルは変わりません。

開発版のアプリ（kikitori Dev）は、同じ形式で `~/Library/Application Support/kikitori-dev/` に書きます。`folders.json` も同じです。読み手は、本番の `kikitori/` だけを読んでください。

## 共通の約束

- `<id>` は録音開始時刻（ローカル時刻）の `yyyyMMdd-HHmmss` で、あとから変わりません。同じ秒に2つ始まったとき（夏時間が終わる日の重なる1時間も含む）は、`-2`、`-3` を付けます。
- JSON と Markdown は、一時ファイル（`.<名前>.<uuid>.tmp`）に書いてから名前変更で置き換えます。読み手が書きかけを見ることはありません。`.` で始まるファイルは無視してください。
- 時刻は ISO 8601（UTC、例 `2026-12-18T01:20:00Z`）です。区間の `start`／`end` は録音開始からの秒数です。
- 読み手は知らないフィールドを無視してください。互換性のない変更をするときは `version` を上げます。
- 音声は CAF（モノラル 16-bit PCM）です。アプリが落ちても、そこまでの音声は読めます。

## meeting.json

| フィールド | 型 | 説明 |
|---|---|---|
| `version` | number | 1 |
| `id` | string | フォルダ名と同じ |
| `state` | string | `recording`（録音中）→ `transcribing`（停止後の清書中）→ `done`。`interrupted` は下を参照 |
| `startedAt` | string | 録音開始。音声の最初のフレームとほぼ同じ時刻で、区間の `start` はここからの秒数です |
| `endedAt` | string または なし | 録音停止。録音中はありません |
| `sampleRate` | number | mic.caf と system.caf のサンプルレート |
| `devices.mic` | string | マイクの名前 |
| `devices.system` | string | 相手側の音の取り方 |
| `title` | string または なし | ユーザーが付けた会議の題名。任意の項目です。ないときは、`startedAt` の日時から題名を作ってください（アプリは「12月18日（金） 10:15 の会議」の形にします）。録音中、清書中、終わったあとのどの時点でも、ほかの項目を変えずに足されたり消されたりします |

`title` は version 1 のあとから足した項目です。知らないフィールドを無視する読み手はそのまま読めるので、`version` は上げていません。

状態の意味:

- `recording`／`transcribing`: アプリがまだ書いています。読み手は transcript.json を確定版とみなさないでください。
- `done`: アプリはもうこの会議を書き換えません（ユーザーが「清書し直す」を押したときと、題名や話者の名前を直したとき、音声だけを削除したときを除く）。ただし文字起こしが揃っているとは限りません。transcript.json がない（API キーも、この Mac のモデルもない）、`pass` が `live`（清書をしなかった、または失敗した）、`missing` が空でない（一部を清書できなかった）ことがあります。
- `interrupted`: アプリが `done` になる前に終了したか落ちました。次の起動時にアプリが `recording`／`transcribing` のまま残った会議をこの状態にします。音声はそこまで読めます。transcript.json は録音中の版か、ありません。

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
| `model` | 文字起こしのモデル。Groq なら `whisper-large-v3-turbo` か `whisper-large-v3`、この Mac の中なら `haas-ja-v1.5-int8` |
| `segments[].speaker` | `me`（自分、マイク）か `other`（相手、システム音声） |
| `segments[].start` / `end` | 録音開始からの秒数。`start` の昇順に並びます |
| `segments[].text` | 発言 |
| `segments[].name` | 話した人の名前。任意の項目で、`speaker` が `other` の区間にだけ付きます。誰か分からない区間にはありません（「相手」として扱ってください）。ユーザーが直した名前もここに入ります |
| `missing` | 清書できなかった区間 `{speaker, start, end}` の配列。空なら全部できています。ないこともあります（空と同じ） |
| `segments[].dropped` | ある区間は表示から外したものです。`no_speech`（無音からの出力）、`hallucination`（Whisper の定型の幻聴）、`filler`（1文字だけの行と、「えー」「えっと」などのつなぎ言葉だけの行）、`echo`（相手の発言がマイクに回り込んだもの）。普通の読み手は `dropped` のある区間を無視してください |

`name` は version 1 のあとから足した項目です。知らないフィールドを無視する読み手はそのまま読めるので、`version` は上げていません。清書では、話者が変わるところで区間を分けます。録音中の版（`pass` が `live`）には `name` がありません。この Mac のモデルで文字にしているとき、録音中の版には、話し終えた行が入ります。

## speakers.jsonl

相手のうち誰がいつ話していたかを、1行に1つの JSON で書いたものです。録音中に Google Meet の画面から読み取り、清書のときに声の見分けの結果を足して、`segments[].name` を付けるのに使います。文字起こしを読むだけなら、`transcript.json` の `name` で足ります。

```json
{"end":15.2,"name":"名前A","source":"ax","start":12.4}
{"end":18.6,"name":"名前B","source":"ax","start":15.2}
{"end":14.9,"source":"voice","start":11.9,"voice":"1"}
```

| フィールド | 説明 |
|---|---|
| `start` / `end` | 録音開始からの秒数 |
| `name` | 話していた人の名前。`voice` の行と、ユーザーが名前を消した行にはありません |
| `voice` | 声のまとまりの ID（`"1"`、`"2"`、…）。`source` が `voice` の行にだけあります。同じ ID は同じ声で、ID はその会議の中だけで通じます |
| `source` | 出どころ。`ax` は Meet のタイルの「話している」目印（声より少し遅れて点き、遅れて消えます）。`screen` は、`ax` では分からないカメラがオンの人について、タイルのマイクの印の形を画面で見たもの（画像は残しません）。`one-on-one` は、相手が1人だけの通話だったので、録音の全体をその人としたもの。`voice` は、清書のときに `system.caf` を声ごとに分けたもの（[voice-separation.md](voice-separation.md)）。だれの声かは書かず、`ax` と `screen` の行との重なりから決めます |

- ファイルがなければ、話者は分かっていません（設定がオフ、許可がない、Meet ではない、誰も見分けられなかった、この形式より古い会議）。
- 区間は重なることがあります（同時に話したとき、`one-on-one` と `ax`、`voice` とほかの行）。
- 録音中は1行ずつ足します。途中で落ちると、最後の行が書きかけのことがあります。読めない行は飛ばしてください。録音を止めると、自分の行を除き、`start` の順に並べたものに置き換えます。清書で声を分けると、`voice` の行を後ろに足します（前の行はそのまま）。
- 知らないフィールドと知らない `source` は無視し、`name` のない行は飛ばしてください。
- アプリで名前を直すと、`transcript.json` と `transcript.md` と一緒に、この `name` も変わります。名前を消すと（「相手」に戻すと）、行は残り、`name` だけがなくなります。

`voice` と `screen` は version 1 のあとから足した項目です。知らない `source` と `name` のない行を飛ばす読み手はそのまま読めるので、`version` は上げていません。

## mic-state.jsonl

自分が Google Meet のマイクを入れ切りした記録です。1行に1つの JSON で、変わったときだけ書きます。

```json
{"start":0.4,"state":"open"}
{"start":12.35,"state":"muted"}
{"start":41.02,"state":"open"}
{"start":58.61,"state":"unknown"}
```

| フィールド | 説明 |
|---|---|
| `start` | 録音開始からの秒数。`mic.caf` の先頭から数えます |
| `state` | `start` から次の行までの状態。`open`（マイクが入っている）、`muted`（ミュート中）、`unknown`（分からない） |

- 最後の行の状態は、録音の終わりまで続きます。最初の行より前は `unknown` です。
- `muted` の間の自分の声は、録音中の文字起こしにも清書にも渡しません。`transcript.json` の `me` の行にも入りません。書き出した m4a でも、その間の自分の側は無音です。`open` と `unknown` の間は文字にします。
- `mic.caf` と `mic.aec.caf` には、ミュート中の声もそのまま残ります。音声を読むときは、この記録を見て扱いを決めてください。
- 「ミュート中も含めて清書し直す」を使った会議では、`transcript.json` にミュート中の発言が入ります。このファイルは変わりません。次にふつうの「清書し直す」をすると、また外れます。
- 画面は 0.2 秒ごとに読み、少し遅れて変わります。`start` はその遅れのぶんを戻した時刻です（`muted` は 0.4 秒、`open` は 0.6 秒）。ミュートを解いた直後の言葉が欠けないように、解いた側を長くしています。
- ファイルがなければ、ミュートは分かっていません（許可がない、Meet ではない、この形式より古い会議）。全部を文字にします。
- 録音中は1行ずつ足します。途中で落ちると、最後の行が書きかけのことがあります。読めない行は飛ばしてください。知らない `state` は `unknown` として扱います。
- Mac の中だけに置き、クラウド同期では上げません。

このファイルは version 1 のあとから足しました。知らないファイルを無視する読み手はそのまま読めるので、`version` は上げていません。

## transcript.md

transcript.json の `dropped` のない区間を、時刻順に話し手ごとにまとめた写しです。名前の分かる区間には、「相手」の代わりに名前が付きます。人が読むためのもので、機械で読むときは transcript.json を使ってください。

## folders.json（会議の整理）

アプリのフォルダ（一覧で会議を分ける入れ物）は、会議フォルダの外の1つのファイルに持ちます。会議を整理しても、会議フォルダの中のファイルは変わりません。

```
~/Library/Application Support/kikitori/folders.json
```

```json
{
  "version" : 1,
  "folders" : [
    { "id" : "6F1C2A3B-…", "name" : "定例" },
    { "id" : "0B9D4E5F-…", "name" : "採用" }
  ],
  "meetings" : {
    "20261218-102000" : "6F1C2A3B-…"
  }
}
```

| フィールド | 説明 |
|---|---|
| `version` | 1 |
| `folders` | フォルダの配列。並び順は画面の表示順です |
| `folders[].id` | フォルダの id（UUID）。名前を変えても変わりません |
| `folders[].name` | 表示名 |
| `meetings` | 会議 `<id>` → フォルダ `id`。1つの会議が入るフォルダは1つまでです。ここにない会議は未分類です |

- ファイルがなければ、フォルダはありません。
- 書き方は会議フォルダと同じで、一時ファイルに書いてから名前変更で置き換えます。
- `meetings` には、もうない会議や、`folders` にないフォルダの id が残ることがあります。読み手はそれを無視してください。
- フォルダを消しても会議は消えません。その会議は `meetings` から外れ、未分類になります。
- アプリが読めないファイル（壊れた JSON、新しい `version`）は `folders.json.broken` に移し、フォルダなしで始めます。

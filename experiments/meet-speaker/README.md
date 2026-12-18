# Google Meet の話者を AX で読む試作

Granola の speaker tags と同じように、Chromium 系ブラウザ（Chrome、Dia、Arc）で開いた Google Meet の画面から、参加者名と「いま話している人」を macOS のアクセシビリティ（AX）API で読めるかを確かめるための道具です。アプリ本体（`Sources/Kikitori`）と会議フォルダの形式には触れません。

**状態: 道具はできていますが、実機ではまだ試していません。** macOS 27 で AX の許可の付け方が変わり（下）、許可が付くまでに至っていないため、Meet の AX ツリーのどこに名前と発話の目印があるかは未確認です。

## macOS 27 での AX の許可

macOS 27.3 では、以前の「プライバシーとセキュリティ > アクセシビリティ」の一覧は、画面読み上げや音声コントロールなど Accessibility designation を持つアプリだけのものになりました。ふつうのアプリの AX の許可は、新しい「システムとアプリの保護の上書き」（System & App Protection Override）に移っています。

- `AXIsProcessTrustedWithOptions` に prompt を付けても、ダイアログは出ません。tccd のログには要求が残ります（`kTCCServiceAccessibility ... low friction entitlement: claims none`）。
- 許可するには、「システムとアプリの保護の上書き」で「+」を押し、「最近の要求」か「アプリを選択…」からアプリを足します。
- 許可は、制御できるアプリを1つずつ選べます（「常に許可」「最初に尋ねる」）。「このMac全体とすべてのアプリを制御」をオンにしなくても、Google Chrome だけを選べば足りる見込みです。
- システム設定の文言は、使用中の利用者には強い警告に見えます（「すべてのデータにアクセス」など）。製品に入れるなら、この画面への案内と、Chrome だけに絞れることの説明が要ります。Granola のように AX を使う製品も同じ画面を通ると考えられます（このマシンの Granola の entitlements に特別なものはありません）。
`Meet.extract` は空を返す仮置きで、下の手順で記録を取ってから埋めます。

## ここまでの経過（2026-12-18）

1. MeetSpeaker が AX の許可を要求しても、ダイアログは出なかった（上の macOS 27 の節）。
2. オーナーが「システムとアプリの保護の上書き」で MeetSpeaker を許可し、制御できるアプリとして Google Chrome と Dia を選んだ。そのあと `AXIsProcessTrusted` は true になり、ブラウザの AX ツリーを読めた。
3. Meet の通話は Chrome ではなく Dia（`company.thebrowser.dia`、Chromium 系）で開かれていた。Chrome には AX から見えるウィンドウがなく、`AXManualAccessibility` を立てようとすると `-25205`（属性なし）が返った。Dia では `AXManualAccessibility` が通り（0）、前面タブの Web ツリー（数千ノード）が見えた。
4. このため、対象を Chrome、Dia、Arc に広げ、Meet タブが前面に出るまで最大15分待つようにした。ただし Meet タブが前面に出ないまま、オーナーの都合で中断した。Meet の AX ツリーはまだ一度も読めていない。

残っている手順:

1. Dia か Chrome で Meet の通話に入り、Meet タブを前面に出す（もう1人はスマホ）。
2. `./run.sh trace --guide` を実行し、約6分、案内パネルに従う。
3. `swift run MeetSpeaker analyze out/<時刻>/trace.jsonl` を実行し、その結果から `Meet.extract` を埋める。そのあと `replay` で遅延と取りこぼしを測る。

`./run.sh webareas` を使うと、各ブラウザのウィンドウで前面に出ている Web 領域を、ホスト名だけ（会議コードは出さない）で一覧できます。

## 作り

| ファイル | 役割 |
|---|---|
| `AX.swift` | Chrome の AX ツリーを読む。`AXManualAccessibility`（必要なら `AXEnhancedUserInterface`）を立てて Web 部分のツリーを作らせ、`AXURL` が `meet.google.com` の `AXWebArea` を探して、その下を1回の IPC で属性ごとに読む |
| `Trace.swift` | 一定間隔（既定 200 ms）で読み、`trace.jsonl` に書く。10 秒ごとに全ノード、その間は変わったノードだけ。時刻は単調時計（`CLOCK_UPTIME_RAW`）と壁時計（ISO 8601 UTC）の両方 |
| `Guide.swift` | 案内パネル。「スマホに向かって6秒話す／6秒黙る」をレイアウトやウィンドウ状態を変えながら繰り返させ、いまの手順名を各行の `phase` に書く。これが正解データになる |
| `Analyze.swift` | 「話している手順のときだけある」AX の特徴（パスごとのクラス名、説明、存在）を点数順に出す。発話インジケータは +1 に近くなる。走査時間の分布とウィンドウ状態の変化も出す |
| `Meet.swift` | ノード一覧から `{participants, speaking}` を作る（未実装） |

読む属性は `AXRole`、`AXSubrole`、`AXTitle`、`AXDescription`、`AXValue`、`AXHelp`、`AXDOMIdentifier`、`AXDOMClassList`、位置と大きさです。Chromium は Mac で DOM の class を `AXDOMClassList` として出すので、Meet の難読化された class でもタイルの発話状態の切り替わりを見られる見込みです（未確認）。

## 使い方

```sh
cd experiments/meet-speaker
./build.sh                 # build/MeetSpeaker.app（kikitori と同じ選び方で安定した証明書で署名）
./run.sh check             # 許可の有無、Chrome、Meet タブのノード数と走査時間
./run.sh trace --guide     # 案内つき約6分の記録 → out/<時刻>/trace.jsonl
swift run MeetSpeaker analyze out/<時刻>/trace.jsonl
swift run MeetSpeaker replay  out/<時刻>/trace.jsonl   # extract を埋めたあと、JSON Lines で再生
./run.sh watch --seconds 60                            # その場で speakers.jsonl を書く
```

`run.sh` は `open` 経由で起動します。端末から直接起動すると、許可が端末アプリに付くためです。`out/` と `*.jsonl` は実名を含むので `.gitignore` で除外しています。

出力の1行（`watch` と `replay`）:

```json
{"phase":"tile:phone-talk1","reading":{"participants":["…"],"speaking":["…"]},"t":{"mono":1234.5,"wall":"2026-12-18T01:20:00.200Z"},"walkMs":38,"window":{"chromeFront":true,"meetTabs":1,"minimized":false}}
```

`reading` が `null` の行は、Meet タブが AX から見えなかった時刻です。

## 実機で確かめること（次回）

`./run.sh trace --guide` を1回流せば、次が `analyze` の出力から分かるように組んであります。

1. `AXManualAccessibility` だけで Web のツリーが出るか（ログの `before any switch` と `after AXManualAccessibility` のノード数）。10 秒で出なければ `AXEnhancedUserInterface` も立てて記録する
2. 名前と発話の目印がどの属性・ロールにあるか（`analyze` の上位）
3. レイアウトごと（`tile`、`spotlight`、`share`）に同じ目印が使えるか
4. 背面（`background`）、最小化（`minimized`）、別タブ表示（`othertab`）で値が更新され続けるか。Chrome は前面のタブしか AX に出さないので、`othertab` は取れない見込み。最小化や隠れたウィンドウでは描画が止まり、インジケータのアニメーションも止まる可能性がある
5. 遅延: 「話す」手順の開始から目印が立つまでの時間（人の反応時間を含む粗い値）。取りこぼし: 「話す」手順のうち目印が一度も立たなかった割合
6. 走査時間: 200 ms 間隔に収まるか（`walk ms` の p95）

参加者が多いとき（タイルに収まらず「ほか N 人」になる場合）は、3人以上で入れるときに別途確かめます。画面に出ていない参加者の発話は、AX でも取れない見込みです。

## AX がだめな場合: Chrome 拡張案の見積もり

Granola も代替として持っている方式です。

- **作り**: Manifest V3 の拡張。`meet.google.com/*` の content script が `MutationObserver` で参加者タイル（`data-participant-id` などの属性）と発話インジケータを見張り、変化があったときだけ `{t, participants, speaking}` を送る。送り先は kikitori が立てるローカルの口（Chrome の native messaging でアプリ同梱の小さな実行ファイルにつなぐのが素直。`localhost` の WebSocket は他のサイトからも叩けるので、使うなら合言葉が要る）
- **利点**: DOM を直接見るので、ウィンドウが背面でもタブの状態に左右されにくい（ただし背面タブは Chrome がタイマーを絞るので、`MutationObserver` で受ける作りにする）。AX の許可が要らない
- **欠点**: Meet の class 名は難読化されて頻繁に変わるので、セレクタの保守が続く。拡張のインストールと配布（Chrome Web Store か手動の読み込み）が要る。Chrome 以外（Arc などの Chromium 系は動く見込み、Safari は別物）
- **工数の見積もり**: 拡張本体と DOM のセレクタ 1〜2 日、native messaging ホストと kikitori 側の受け口 1〜2 日、Meet の UI 変更に追従する保守が月に数時間。合わせて初回 3〜4 日

## 会議フォルダへの足し方（提案のみ、実装しない）

会議フォルダの形式は MCP との約束なので、決めるのはオーナーです。案は次のとおりです。

1. **`speakers.jsonl` を別ファイルで足す（推奨）**。録音中に変化があったときだけ1行書く。
   ```json
   {"start": 12.4, "speaking": ["名前A"], "participants": ["名前A", "名前B", "自分"], "source": "meet-ax"}
   ```
   `start` は `transcript.json` と同じく録音開始からの秒数（単調時計で測って `meeting.json` の `startedAt` に合わせる）。追記だけなので、落ちてもそこまで読める。読み手が知らなければ無視されるので、`version` は上げずに済む
2. **清書のときに `transcript.json` の `other` 区間へ名前を割り当てる**。区間 `[start, end]` と重なる時間がいちばん長い話者を選び、`segments[].name` を足す（`speaker` は `me`／`other` のまま残す）。重なりが短い、または同時に2人以上が話しているときは付けない。インジケータには遅れがあるので、割り当ての前に話者区間を 0.3〜0.5 秒ほど前へずらすのがよさそう（遅延の実測で決める）
3. `meeting.json` に `participants`（名前の一覧）を足す。MCP から「誰がいた会議か」を引けるようにする
4. `transcript.md` は `name` があれば「相手」の代わりに名前を出す

どれも `docs/meeting-folder.md` の更新と一緒に、別の PR で入れます。

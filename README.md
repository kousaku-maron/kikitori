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

初回は `scripts/build-deps.sh` が WebRTC AEC3（freedesktop の webrtc-audio-processing、固定リビジョン）と abseil を静的ライブラリとして `.deps/` にビルドします（30 秒ほど）。`scripts/fetch-voice-models.sh` は、声を見分けるモデル（21 MB、固定リビジョン）を `.deps/` に取り、SHA-256 を確かめます。そのあと SwiftPM でビルドし、`build.noindex/kikitori Dev.app` を組み立てて署名します。名前が `.noindex` で終わるフォルダは Spotlight が索引しないので、開発用のアプリは検索に出ません。アプリは Homebrew のライブラリに実行時には依存しません。

署名には、キーチェーンにある変わらない証明書を使います。macOS は許可（マイク、システム音声）をアプリの署名にひもづけて覚えます。ad-hoc 署名はビルドのたびに変わるので、そのたびに許可ダイアログが出直します。スクリプトは次の順で署名に使う証明書を選びます。

1. 環境変数 `KIKITORI_SIGN_IDENTITY`（証明書の SHA-1 か名前）
2. キーチェーンの最初の `Apple Development` か `Developer ID Application` 証明書
3. どちらもなければ ad-hoc（警告を出します）

使える証明書は `security find-identity -v -p codesigning` で確認できます。

## 開発版と本番のアプリ

`scripts/build-app.sh` が作るのは開発版の「kikitori Dev」です。GitHub Release の本番とは別のアプリなので、並べて入れて同時に開けます。開発中に録った会議は、本番の一覧に出ません。アイコンは白黒が逆で、ウインドウの題名は「kikitori Dev」です。

| | 本番（`scripts/release.sh`） | 開発版（`scripts/build-app.sh`） |
|---|---|---|
| 識別子 | `app.kikitori` | `app.kikitori.dev` |
| 会議、フォルダ、用語、モデル（`~/Library/Application Support/` の中） | `kikitori/` | `kikitori-dev/` |
| 設定（`~/Library/Preferences/` の中） | `app.kikitori.plist` | `app.kikitori.dev.plist` |
| キャッシュ（`~/Library/Caches/` の中） | `app.kikitori/` | `app.kikitori.dev/` |
| 一時ファイル（`$TMPDIR` の中） | `app.kikitori/` | `app.kikitori.dev/` |
| Groq の API キー（キーチェーンのサービス名） | `app.kikitori.groq` | `app.kikitori.dev.groq` |
| ログの subsystem | `app.kikitori` | `app.kikitori.dev` |
| 自動更新 | する | しない |

場所は `Sources/Kikitori/AppEdition.swift` の1か所で決めます。識別子が `app.kikitori` でないもの（テストなど）は、すべて開発版として動きます。

開発版を初めて使うときは、次の3つが要ります。

1. **許可を付ける。** macOS は許可を識別子ごとに覚えるので、本番の許可は効きません。マイク、システム音声、画面収録、アクセシビリティを「kikitori Dev」にも付けます。`--replay` で試すだけなら要りません。
2. **Groq の API キーを入れ直す。** キーは開発版の設定（⌘,）で入れます。本番のキーは読まず、書き換えません。
3. **モデルを入れる（「この Mac」で文字にするとき）。** 本番に同じリビジョンのモデルがあれば、「ダウンロード」を押しても通信せず、それを写します。APFS の複製なので、モデルのぶんのディスクは増えません。写したあとは別々で、片方で削除しても、もう片方には残ります。macOS が Neural Engine 向けに作るキャッシュ（約 1.8 GB）は、アプリごとにできます。

## 起動

```sh
open "build.noindex/kikitori Dev.app"
```

ターミナルからバイナリを直接実行しないでください。直接実行すると、許可が kikitori Dev ではなくターミナルに付きます。

足りないものがあると、起動したときに「録音の準備」が開き、次の5つを順に案内します。

1. マイクの許可
2. システム音声の許可（ほかのアプリの音声の収録）
3. 文字起こし。モデルを選び、Groq のモデルなら API キーを入れ、この Mac で動くモデルならダウンロードします（なくても録音はできます）
4. Google Meet の画面を読む許可。ミュートと、話している人の名前を読みます（なくても録音はできます。「使わない」を選ぶと、もう聞きません）
5. カメラがオンの人の名前を読むための、画面収録の許可（4 と同じで、なくても録音はでき、断れます）

1つ済むと次へ進み、全部済むと「録音開始」が出ます。許可を断ったあとは、macOS がもう一度聞かないので、システム設定を開くボタンに変わります。「あとで設定する」で閉じられ、メニューの「kikitori > 録音の準備を確かめる…」でいつでも開けます。システム音声の許可の状態を読む公開の API はないため、macOS の非公開の関数（TCC）を実行時に探して使います。見つからない macOS では「確認できません」と出します。

ふだんの画面は会議の一覧です。日ごとに、時刻、題名、参加者、入っているフォルダ、長さが並びます。参加者は、名前が分かった相手の名前で、Google Meet では、発言しなかった人もあとに並びます。分からなければ「自分と相手」と出ます。文字起こしの中身は一覧に出しません。行をクリックすると会議が開き、Esc か左上の矢印で一覧に戻ります。

下の中央の「録音開始」を押すと、録音中の会議の画面に切り替わります。録音中は同じ場所に、経過時間、2本のトラック（自分＝マイク、相手＝システム音声）の音量の波形、「停止」が出て、その上をライブの文字起こしがチャットのように流れます。自分の発言は右、相手の発言は左に並び、同じ人の続いた発言は1つの吹き出しにまとまります。話の途中に入ったほかの人の相づちは、その吹き出しの下に小さく並びます。スペースキーか ⌘R でも録音と停止を切り替えられます。

録音と清書は裏で続くので、その間もほかの画面を使えます。

- 録音中も、Esc か左上の矢印で一覧に戻り、過去の会議を開いて読んだり、題名を直したりできます。ほかの画面では、下の同じ場所に経過時間と「録音に戻る」「停止」が出ます。一覧の行にも「録音中」と出ます。スペースキーが録音を止めるのは、録音中の会議の画面だけです（⌘R はどこでも効きます）。一度に録れる会議は1つです。
- 停止すると、録音中の文字を残したまま、裏で清書が始まります。待っている、進んでいる、できなかった、のどれかが、一覧の行と会議の画面に出ます。できなかったときは、そこから「清書し直す」を押せます。清書中に次の会議を録り始められます。清書が重なったら、頼んだ順に1つずつ進めます。
- 録音中は、清書より録音とライブの文字を先にします。Groq に送る清書は1つずつにし、ライブの返事を待っている間は送りません。
- 清書の途中や順番待ちでアプリを終えると、次に開いたときに続きから始めます（1つの会議の清書は、はじめからやり直します）。録音中に終えると、そこまでを保存し、清書は次に開いたときに行います。清書の途中でアプリが落ちたときは、その会議だけは自動では始めず、「清書し直す」を待ちます。同じ会議で落ち続けないためです。

会議名はクリックするとその場で書き換えられ、Return か外側のクリックで決まり、Esc で取り消せます。空にすると日付の名前に戻ります。名前は `meeting.json` の `title` に入ります。

色、余白、角丸は `Sources/Kikitori/Theme.swift`、文字は `Sources/Kikitori/Typography.swift` にまとめてあります。使い方の決まりは [docs/design/system.md](docs/design/system.md)、考え方は [docs/design/principles.md](docs/design/principles.md)、画面と状態の一覧は [docs/design/inventory.md](docs/design/inventory.md) にあります。

設定は、ウインドウの右上の歯車のアイコンか ⌘, で開きます。アイコンは録音中の画面にもあります。

テーマは、設定の「表示」で「自動」（Mac の設定に合わせる）、「ライト」、「ダーク」から選べます。選ぶとすぐ、すべてのウインドウに効きます。

文字の大きさは、設定か ⌘+ と ⌘- で小・中・大から選べます。

### キーボード

| キー | 動き |
|---|---|
| スペース、⌘R | 録音開始、停止（ボタンを Tab で選んでいるとき、スペースはそのボタンを押します。録音中にほかの画面を見ているとき、停止は ⌘R だけです） |
| Tab | 次の場所へ。システム設定の「キーボードナビゲーション」がオフでも、ボタンに届きます |
| ↑↓ | 一覧や文字起こしの中を移る。一覧では ⇧ を足すと複数選択 |
| ← → | 一覧で、見るフォルダを切り替える |
| Return | 選んだ会議を開く。一番上の会議から ↑ でフォルダに移ると、フォルダの名前を変える |
| Esc、⌘[ | 会議から一覧に戻る。録音中の会議からも戻れ、録音は続く |
| ⌘E | マークダウンで保存 |
| ⌘⌫ | 選んだ会議か、開いている会議を削除する（確認あり）。フォルダに移っているときは、そのフォルダを削除する |
| ⌘D | 会議か音声の削除の確認で「削除」を押す。Return では消えない。Esc でやめる |
| ⌘N | フォルダを作る |
| ⌘C | 文字起こしで選んでいる吹き出しを写す |

右クリックやドラッグでする操作は、メニューバーの「会議」にもあります。

アプリのアイコンは、黒地に白いペンで一気に描いた耳です。`scripts/make-icon.swift` が Core Graphics で描き、`Resources/AppIcon.icns` と、白黒を逆にした開発版の `Resources/AppIconDev.icns` を作ります。描き直すときは `swift scripts/make-icon.swift` を実行します。`swift scripts/make-icon.swift /tmp/icon-1024.png /tmp/icon-32.png` のように PNG のパスを付けると、その大きさの見本も書き出します。

### 画面の見本を PNG に書き出す

```sh
KIKITORI_SNAPSHOT_DIR=/tmp/kikitori-snapshots swift test --filter DesignSnapshots
```

架空の会議と文字起こしを一時フォルダに作り、録音の準備、録音中、一覧、会議の詳細、設定を PNG にします。ダークモードとライトモードのほか、空の一覧、お知らせ、会議名の編集中、フォルダ名の入力中と複数選択の画面も出します。アプリは起動せず、マイクも画面収録の許可も使いません。変数を付けないと、このテストは飛ばされます。

### 決まった秒数だけ録音する

```sh
open "build.noindex/kikitori Dev.app" --args --record-seconds 120
```

起動するとすぐ録音を始め、120 秒で停止してアプリを終了します。手を使わずに試験するためのモードです。

### 過去の録音を流し直す

```sh
open "build.noindex/kikitori Dev.app" --args --replay "<会議フォルダ>" --record-seconds 64
```

マイクとスピーカーを使わずに、過去の会議の mic.caf と system.caf を実時間で流し、新しい会議として処理します。エコー除去や文字起こしを、同じ入力で何度でも試せます。`--watch-meet` を足すと、いま開いている Google Meet の画面も読むので、ミュートの操作だけを本物で試せます。

## 録音の仕組み

- マイク（既定の入力デバイス）と、kikitori 自身を除く全プロセスの音を取る Core Audio プロセスタップ（`CATapDescription`、`AudioHardwareCreateProcessTap`）を、1つの非公開の集約デバイスに入れます。
- 集約デバイスの時計はマイクです。タップはドリフト補正でマイクの時計に合わせます。2本は同じ IOProc で同じフレーム数ずつ書かれます。
- 録音には ScreenCaptureKit を使いません。画面収録の許可がなくても録れます（使うのは、下の「話している人の名前」だけです）。
- IOProc は2本を CAF に書くのと同時に、ロックを使わないリングバッファへ渡します。別のスレッドが 16 kHz に変換し、system を参照にして WebRTC AEC3 でマイクから回り込みを取り除き、`mic.aec.caf` に書きます。この音声を文字起こしに使います。

## 会議フォルダ

会議ごとに `~/Library/Application Support/kikitori/meetings/<id>/`（開発版は `kikitori-dev/`）を作り、生の音声2本、回り込みを除いた音声、`meeting.json`、`transcript.json`、`transcript.md`、話者が分かれば `speakers.jsonl`、ミュートが分かれば `mic-state.jsonl`、通話にいた人が分かれば `participants.json` を置きます。形式は将来の MCP サーバーとの約束なので、[docs/meeting-folder.md](docs/meeting-folder.md) に決めてあります。

一覧の上に並ぶフォルダで会議を分けられます。会議の行をフォルダへドラッグするか、右クリックの「フォルダに移動」で入れます。⌘ と Shift を押しながらクリックすると複数の会議を選べ、まとめて動かせます。フォルダ名はその場で直接打ちます（Return で確定、Esc で取り消し）。キーボードでは、⌘N で新しいフォルダ、フォルダに移って Return で名前の変更、⌘⌫ で削除（確認あり）、↑↓ で会議を移れます。どの会議がどのフォルダにあるかは、会議フォルダではなく `~/Library/Application Support/kikitori/folders.json` に持ちます（形式は同じ文書にあります）。

## 録音の確認とずれの測定

```sh
swift scripts/check-meeting.swift            # 開発版のいちばん新しい会議
swift scripts/check-meeting.swift <フォルダ>
```

`meeting.json`、2本の長さ（フレーム数と秒）、長さの差、音量（ピークと RMS）を出します。

スピーカーで音を流しながら録ると、マイクにもシステム音声が入ります。そのときは、最初と最後の 30 秒それぞれで2本の相互相関をとり、マイクが何フレーム遅れているかと、その変化（ずれ）を出します。イヤホンで録った場合は相関が低くなり、ずれの値は無視するよう表示します。

ログは次で見られます。

```sh
log stream --predicate 'subsystem == "app.kikitori.dev"'   # 本番は "app.kikitori"
```

## 過去の会議と書き出し

- 左の一覧に過去の会議が並びます。選ぶと文字起こしを表示します。
- 会議の詳細の「エクスポート」から、マークダウン（`transcript.md`）、Json ファイル（`transcript.json`）、2本を混ぜた聞き返し用の音声ファイル（m4a、16 kHz、AAC 48 kbps）のどれかを「ダウンロード」フォルダに保存します。同じ名前のファイルがあれば「名前 2」のように番号を付け、上書きしません。自分の側は回り込みを除いた音声を使うので、相手の声が二重に聞こえません。
- 一覧の会議を右クリックすると「清書し直す」と「Finder で表示」があります。「清書し直す」は停止後の清書をやり直します。API キーを入れる前の会議や、Groq の上限に当たった会議に使います。
- 会議は、一覧の右クリック、会議の詳細の右上の「…」、メニューバーの「会議」の「会議を削除」か、⌘⌫ で消せます。複数を選べば、まとめて消します。会議フォルダごと完全に消し、ゴミ箱には移しません。録音は容量が大きく、ほかの人の声も入っているので、残さないためです。元に戻せないので、消す前に件数と空く容量を出して確かめます。録音中、清書を待っている間、清書中、書き出し中の会議は消せません。
- 同じメニューの「音声だけを削除」は、3つの音声ファイルだけを完全に消し、文字起こしを残します。音声がない会議では、清書のやり直し、話者の見分けのやり直し、m4a の書き出しができません。マークダウンと JSON は書き出せます。
- 設定の「音声を自動で削除」は、清書が終わった会議の音声を、すぐ、7日後、30日後のどれかで消します。はじめは「しない」です。アプリの起動時、1日1回、録音か清書が終わったときに確かめます。清書が終わった時刻は `transcript.json` の更新日時で見るので、話者の名前を直すと、そこから数え直します。清書していない、失敗した、抜けた区間がある、言葉が1つもない会議の音声は消しません。いまある音声がすぐ消える選び方のときは、件数と容量を出して確かめます。
- 音声が使っている容量は、合計が設定に、会議ごとの分が会議の詳細に出ます。
- 試験用に、`--export <会議フォルダ> <zip のパス>` と `--retranscribe <会議フォルダ>`（`--include-muted` を足すとミュート中も含める）で、画面を使わずに実行して終了できます。`--groq-replies <音声> <JSON のパス>` は、音声1本への Groq の返事を保存します（場面を作るときに使います）。

## ミュート中の声を文字にしない（Google Meet）

Google Meet でミュートしている間の自分の声は、録音中の文字起こしにも清書にも渡しません。Groq にも、この Mac のモデルにも渡りません。相手の声は、今までどおり文字にします。

- 使うには、下の「話している人の名前」と同じ許可が要ります。名前を付ける設定がオフでも働きます。許可がなければ、ミュート中の声も文字になり、録音中の画面でそのことを知らせます。
- 自分のマイクのボタンを 0.2 秒ごとに読みます。通話の画面と小窓だけを信じ、参加する前の画面のボタンは見ません。
- **ミュートだと確かに読めたときだけ、文字にしません。** 分からない間（小窓も見えない、通話が終わった、2つの通話の答えが違う）は文字にします。声を失うほうが、余分に文字になるより困るためです。
- ミュート中に画面が隠れて小窓に移るとき、2〜3 秒は読めません。前後ともミュートで、間が 4 秒以内なら、ミュートが続いたとみなします。
- 切り替えは少し遅れて画面に出ます。ミュートした直後の声が漏れず、解いた直後の言葉が欠けないように、時刻を少し戻して区切ります。その代わり、ミュートする直前の 0.6 秒ほどは文字にならず、解く直前の 0.8 秒ほどは文字になることがあります。
- ミュートかどうかが決まるまで待つので、自分の行は 0.6 秒ほど遅れて出ます。ミュート中に画面が隠れたときは、最長 4 秒待ちます。
- 録音（`mic.caf`、`mic.aec.caf`）には、ミュート中の声もそのまま残ります。書き出した m4a では、その間の自分の側は無音です。
- 読み違いがあったときは、会議の右クリックから「ミュート中も含めて清書し直す」を選ぶと、全部を文字にします。

本物の通話で確かめたのは Dia だけです。測った値は [experiments/meet-speaker/README.md](experiments/meet-speaker/README.md)、記録の形式は [docs/meeting-folder.md](docs/meeting-folder.md) にあります。

## 話している人の名前（Google Meet）

Chrome、Dia、Arc で開いた Google Meet の画面から、話している人の名前を読み、文字起こしの「相手」に付けます。本物の通話で確かめたのは Dia だけです。

- 使うには、システム設定の「プライバシーとセキュリティ > システムとアプリの保護の上書き」（macOS 26 までは「アクセシビリティ」）で kikitori を許可します。macOS 27.3 からは、読むブラウザも1つずつ選びます。選んでいないブラウザの Meet は読めず、ミュート中の声も文字になります。起動中のブラウザがどれも読めないときは録音中に知らせ、一部だけのときは設定に名前を出します。設定（⌘,）の「話している人の名前を付ける」でオフにできます。
- 名前は、単語ごとの時刻と、話していた時刻の重なりで決め、話者が変わるところで行を分けます。
- **録音中の文字にも名前が付きます。** 文字は名前を待たずに出て、名前は遅れて付くことがあります。録音中は画面だけで決めるので、停止後の清書より「相手」が多くなります。清書の名前が確定版です。Groq の録音中の文字には単語の時刻がないので、行を分けず、1人がほとんどを話した行にだけ付けます。
- **名前が付くのは、話している目印がちょうど1人に付いているときです。** 2人以上に付いている間は、清書で、声が文の途中の1人をはっきり示すところに付けます。文の途中に残った短い言葉には、その文を話している人の名前を付けます。返事だけの言葉や、前後が違う人のところは「相手」のままにします（[docs/voice-separation.md](docs/voice-separation.md)）。
- **カメラがオンの人は、画面を読み取って見分けます。** Meet は、カメラがオンの人の目印をアクセシビリティに出しません。そこで、その人のタイルにあるマイクの印（声が出ると点が縦の棒になる）を画面で見ます。
  - システム設定の「画面収録とシステムオーディオ録音」で kikitori を許可し、開き直す必要があります。設定（⌘,）の「カメラがオンの人は、画面を読み取って見分ける」でオフにすると、画面は取りません。
  - ScreenCaptureKit で Meet のウィンドウだけを、録音中に、カメラがオンでミュートしていない人がいる間だけ、1 秒に 5 回まで取ります。使うのは印の円の中（28×28 点）だけで、顔は見分けません。画像は Mac のメモリの中で捨て、保存も送信もしません。取っている間は macOS がメニューバーに印を出し、そこから止めると、その録音が終わるまで取りません。
  - アクセシビリティで分かる人は、そちらで決めます。画面は、分からない人にだけ使います。両方を合わせて2人以上が話しているときは、上と同じ規則です。
  - 印が出ない、または読めない人がほかにいて、その人の声かもしれないときは、名前を付けません。同じ部屋の人の音声を Meet が1つにまとめたとき（アダプティブ オーディオ）は印が出ないことがあり、その間は「相手」のままです。
- 相手が1人だけの通話では、相手の声をすべてその人の名前にします。どちらが自分かを知る必要があり、参加者パネルの「（あなた）」か、マイクを入れ切りしたときのタイルの動きから見つけて、次の通話のために覚えます。
- Meet が隠れると（最小化、別のタブ、完全に隠れている）、Meet はピクチャー イン ピクチャーの小窓を開き、タイルをそこへ移します。アプリは小窓も読むので、別の作業をしている間も画面から名前が付きます。切り替わりの 1〜3 秒は読めません。
- 小窓も見えていない間（小窓を閉じたなど）は、読み取った内容を信じないので、画面からは名前が付きません。隠れたページは、止まって最後に話していた人が点いたままになることがあるためです（Chrome の模倣ページで確認）。
- 読めない間は、声で名前を引き継ぎます。停止後の清書で相手の音声を声ごとに分け、画面で名前が見えていたときの声と同じなら、その名前を付けます。Mac の中だけで動き、1 時間の会議で 20 秒ほどかかります（M2）。macOS 15 以降が必要です。方式を選んだ理由と精度は [docs/voice-separation.md](docs/voice-separation.md) にあります。
- 会議の詳細の「相手の名前」で名前をクリックすると、直せます。その人の行がすべて変わり、「清書し直す」をしても残ります。空にすると「相手」に戻ります。
- **会議の題名と、発言しなかった参加者も、同じ画面から入れます。** 「話している人の名前を付ける」がオフなら入れません。
  - 題名は、予定から作った Meet に入っているときに、予定の題名を入れます。題名が空のときだけで、自分で付けた題名も、自分で消した題名も変えません。予定のない Meet は、会議コードなどが題名の代わりに出るので、入れません。タブの題名とページの見出しが同じときだけ信じます。
  - 参加者は、タイルか、参加者パネルの通話中の人に、1 秒以上出た名前です。途中で抜けた人も残ります。「ほか n 人」にまとめられた人、画面共有のタイル、招待されただけの人は入りません。会議室の端末は、Meet に出る名前のまま入ります。どれが自分か分からない通話では、だれも入れません。
  - 1つの録音に入るのは、最初に入った通話のものだけです。別の Meet のタブを開いただけでは変わらず、続けて別の会議に移っても混ざりません。
  - 発言しなかった参加者は `participants.json` に書きます。クラウド同期がオンなら、題名も参加者の名前も同期します。オフなら、どちらも Mac の外へは送りません。
- 録音中だけ、ブラウザのアクセシビリティ用のスイッチ（Chrome は `AXEnhancedUserInterface`、Dia と Arc は `AXManualAccessibility`）を入れ、終わると戻します。

手がかりは、どこから来ても同じ形（`SpeakerCue`: 区間、人の名前か声の ID、確からしさ、出どころ）にそろえ、`SpeakerNamer` の1か所で名前に変えます。画面の読み取りも、声の見分けも、この形で入ります。ロジックは `Packages/MeetingSpeakers` にあり、`swift test --package-path Packages/MeetingSpeakers` で Linux でも試せます。実際の通話を録った「場面」をアプリに流し、名前がどれだけ正しく付くかを毎回のテストで確かめます（[Packages/MeetingSpeakers/Scenes/README.md](Packages/MeetingSpeakers/Scenes/README.md)）。分かっていることと試し方は [experiments/meet-speaker/README.md](experiments/meet-speaker/README.md) にあります。

## 文字起こしのモデル

設定の「文字起こしのモデル」で1つ選びます。選んだモデルのすぐ下に、使うために要るもの（API キーかダウンロード）が出ます。

| モデル | 動く場所 | 要るもの | 日本語の誤り率（CER） | 料金（1時間の音声） |
|---|---|---|---|---|
| Whisper Large v3 Turbo（`whisper-large-v3-turbo`、既定） | Groq | API キー | 8.79% | 0.04 ドル |
| Whisper Large v3（`whisper-large-v3`） | Groq | API キー | 7.12% | 0.111 ドル |
| Haas-ja-v1.5（`haas-ja-v1.5-int8`） | この Mac | 717 MB のダウンロード、Apple シリコン、macOS 15 以降 | 5.11% | なし |

- Groq で使える音声認識のモデルは、この2つだけです（[Speech to Text](https://console.groq.com/docs/speech-to-text)、2026-12-19 に確認）。どちらも多言語のモデルで、料金も同じページの値です。
- 誤り率は、Haas の開発元が asr-ja-bench v2.0 で測って[公開している値](https://huggingface.co/third-intelligence/Haas-ja-v1.5)です。アプリが使う INT8 版や、Groq の上で測った値ではありません。
- 準備ができていないモデルを選んでいても、録音はできます。録音を始めたときに足りないものを知らせます。準備ができたら、会議の一覧の「清書し直す」で文字にできます。ほかのモデルに黙って切り替えることはありません。
- 選んだモデルは、設定の `transcriptionModelID` に上の名前で入ります。0.2 までの設定（`transcriptionEngine` と `transcriptionModel`）は、最初の起動で引き継ぎます。「この Mac」を選んでいれば Haas-ja-v1.5、Groq なら選んでいた Whisper です。古い値は、古い版を開いたときのために残します。
- モデルを足すときは、`Sources/Kikitori/TranscriptionModel.swift` に足します。

### この Mac の中だけで文字にする

Haas-ja-v1.5 を選ぶと、音声をどこにも送らずに文字にします。

- モデルは [Haas-ja-v1.5](https://huggingface.co/third-intelligence/Haas-ja-v1.5)（Third Intelligence、Apache License 2.0）の Core ML 版（INT8）です。Apple シリコンと macOS 15 以降が要ります。ほかの Mac では選択肢を出しません。
- モデルはアプリに入っていません。設定か最初の案内の「ダウンロード」を押したときだけ、Hugging Face の固定リビジョンから 717 MB を取ります。一時停止でき、アプリを開き直しても続きから取れます。12 ファイルすべての SHA-256 を、アプリが持つ値と照らし合わせてから使います。
- 置き場所は `~/Library/Application Support/kikitori/models/<リビジョン>/` で、バックアップの対象から外しています。ディスクは、モデルが約 0.7 GB、macOS が Neural Engine 向けに作るキャッシュが約 1.8 GB で、合わせて約 2.5 GB 使います。入れるときは、一時的に約 3.5 GB の空きが要ります。「削除」で、`models` フォルダと、`~/Library/Caches/app.kikitori` の中の `com.apple.e5rt.e5bundlecache` を消します。macOS のキャッシュはアプリから消せないので、消えるのは macOS が片付けるときです。
- API キーは要りません。うまくいかないときは知らせて止まり、Groq には送りません。
- 「えーと」「まあ」などのつなぎ言葉と、言い直しの多くは書きません。モデルの2つの書き方のうち、話した人が言おうとしたことを書く `intended` を、録音中にも清書にも使います。前に録った会議は「清書し直す」と、この書き方になります。録音は元のまま残ります。
- 録音中は、自分と相手の音声をそれぞれ流し込み、話してから 1〜2 秒で文字を出します。出た文字は変わらず、行が伸びていきます。0.8 秒の間か 30 秒で次の行に移ります。
- 停止後の清書は、Neural Engine で 1 時間の会議に 30 秒ほどです（M2、声の見分けを除く）。文字のかたまりごとの時刻が取れるので、話している人の名前も同じように付きます。
- Whisper の `no_speech_prob` などはないので、それを使う区間の判定は働きません。つなぎ言葉だけの行と、回り込みは同じように外します。
- モデルを動かす部分は [Packages/HaasCoreML](Packages/HaasCoreML/README.md) に取り込んでいます。

手を使わずに試すときは、`open` の `--args` に次のように付けます。`-transcriptionModelID haas-ja-v1.5-int8` は、その1回だけモデルを変えます。前の `-transcriptionEngine` を付けると、文字起こしをせずに知らせます。

```sh
open "build.noindex/kikitori Dev.app" --args --install-model          # モデルをダウンロードして終了する
open "build.noindex/kikitori Dev.app" --args --retranscribe "<会議フォルダ>" -transcriptionModelID haas-ja-v1.5-int8
```

モデルを使うテストは CI では飛ばします。手元では、入れたモデルのフォルダを渡して動かします。

```sh
KIKITORI_HAAS_MODEL="<モデルのフォルダ>" swift test --filter "testScenesGetTheirNamesWithHaas|HaasWritingTests|HaasTermsTests"
```

### 用語

設定の「用語」に名前や言葉を足すと、録音中の文字も清書も、書いたとおりになります。Haas-ja-v1.5 を選んだときだけ効きます。Groq には送りません。

- 書き方と、読みを入れます。読みはなくても足せますが、あるほうがずっと効きます。いくつもあるときは「、」で区切ります。
- 変えた用語は、次の録音から効きます。録音中に変えても、その録音は清書まで前の一覧のままです。前の会議は「清書し直す」で変わります。
- いつも効くとは限りません。合成音声では、読みを付けた言葉のうち、清書で 6 割、録音中で 5 割ほどが書いたとおりになりました。ふつうの文は変わりませんでした。人の声では測っていません（[experiments/terms/README.md](experiments/terms/README.md)）。
- 同じ音のふつうの言葉になるとき（kikitori が「聞き取り」など）は、出てきた書き方を読みに足すと直ります。その言葉をふつうの意味で言ったときも変わるので、よく使う言葉には向きません。
- 数に上限はありません。300 で測って、清書の時間も録音中の遅れもほとんど変わりませんでした。
- かなだけの読みは、カタカナにしてモデルに渡します。ひらがなのままだと、「ただし」の中の「ただ」のような所にも当たるためです。
- 一覧は `~/Library/Application Support/kikitori/terms.json` にだけ置きます。会議フォルダ、書き出し、R2 には入りません。開発版は `kikitori-dev/` の別のファイルを使います。読めないファイルは `terms.json.broken` に移し、空の一覧で始めます。

### Groq で文字にする

- 設定で Groq のモデルを選ぶと、すぐ下に API キーの欄が出ます。キーはログインキーチェーン（サービス名 `app.kikitori.groq`）に保存し、ログには出しません。未設定のときは録音だけ行い、画面に伝えます。
- 言語は日本語（`ja`）です。
- 録音中: 自分（回り込みを除いたマイク）と相手（システム音声）を別々に、12〜18 秒の中で一番静かなところで区切って送ります（最長 20 秒）。発話が 0.4 秒未満の区切りは送りません。
- 単語の時刻: 名前を付ける清書では `verbose_json` に `timestamp_granularities[]` の `segment` と `word` を付けて送ります。返り値には、いちばん外側に `words`（`word`、`start`、`end`）と `segments` が並びます。日本語の「単語」は 1〜数文字で、句読点は前の単語に付きます（2026-12-18 に実際の返り値で確認。`Tests/KikitoriTests/Fixtures/groq-word-times.json`）。
- 停止後の清書: 両トラックを無音で区切り直し、3 秒以上の無音は送らず、最長 5 分の区切りで送り直します（2 本ずつ並行）。とても小さい音で録れたトラックは、その大きさに合わせて発話を見つけます。結果で画面と transcript.json を置き換えます。
- 品質: `no_speech_prob` と `avg_logprob`、`compression_ratio`、定型の幻聴（「ご視聴ありがとうございました」など）で区間を外します。同じ時刻に相手側にほぼ同じ文がある自分側の区間は、回り込みとして外します。外した区間は transcript.json に理由付きで残ります。
- `--fake-transcriber` で起動すると、ネットワークを使わない偽の文字起こしで流れを試せます。

#### Groq の上限と、送る量

上限の出典は Groq の公式ドキュメントです（2026-12-18 に確認）。

- [Speech to Text](https://console.groq.com/docs/speech-to-text): ファイルの上限は 25 MB（free tier）／100 MB（dev tier）です。1 リクエストは最短 10 秒分として課金されます。料金は `whisper-large-v3-turbo` が 1 時間 $0.04、`whisper-large-v3` が $0.111 です。
- [Rate Limits](https://console.groq.com/docs/rate-limits): 両モデルとも RPM 10、RPD 100、ASH（1 時間あたりの音声秒数）1,800、ASD（1 日あたり）7,200 と書かれています。実際の値は組織ごとに Groq コンソールの Limits ページで確かめる必要があります。

1 時間の2人の会議で送る量の見積もりです。

| | リクエスト数 | 音声の秒数 |
|---|---|---|
| 録音中（2 トラック × 15 秒ごと、無音の区切りは送らない） | 最大 1 分に 8、1 時間に 480 | 最大 7,200 |
| 停止後の清書（無音を除いた発話だけ） | 数十 | 発話の合計。おおよそ 3,600 前後 |

- 1 区切りのファイルは最大 20 秒（録音中、約 0.6 MB）と 5 分（清書、約 9.6 MB）の 16-bit WAV で、25 MB には当たりません。
- RPM 10 には録音中だけなら当たりません。清書は 2 本並行なので、短い区切りが多いと当たることがあります。429 を受けたら `retry-after` の秒数だけ待って送り直します。
- 上の表の RPD 100 と ASH 1,800 だと、録音中の文字起こしは十数分で上限に当たります。清書も含めると、1 時間の会議は 1 日の ASD 7,200 を超えます。実際の上限がこの値なら、長い会議では上限に当たります。そのときは、待ってから清書をやり直してください。
- 実際の上限は、Groq の応答ヘッダー（`x-ratelimit-*`）をログに出しているので、`log stream --predicate 'subsystem == "app.kikitori.dev"'`（本番は `app.kikitori`）で確かめられます。

## 会議と個人の情報を入れない

このリポジトリは公開です。会議の中身と本物の名前が、push や投稿で外に出る前に止めます。どの検査も決まった規則だけで動き、同じ入力なら結果は同じです。

| 守り | 止めるもの | 動くところ |
|---|---|---|
| 会議との照合 | この Mac の kikitori の会議にある発言、題名、参加者名、会議フォルダの名前 | コミットの前、push の前、Claude Code が `gh` で投稿する前 |
| ファイルの種類 | 音声、動画、画像、圧縮ファイルなどのバイナリと、会議フォルダの形のファイルのうち、`scripts/allowed-files.txt` にないもの | 同上、CI（全履歴） |
| 数字 | 本物の会議で測った数字 | 同上、CI（新しいコミットと、PR の題名と本文） |
| 禁止リスト | 守りたい名前とメールアドレス。大文字と小文字、全角と半角、空白の違いは無視する | 同上、CI（全履歴と、PR の題名、本文、ブランチ名）、場面を作るとき |
| 許可リスト | 場面と fixture の文字のうち、`Packages/MeetingSpeakers/Scenes/allowed-texts.txt` にないもの | `swift test`（`TestDataTests`）、CI |
| 伏せて録る | 記録の道具（`experiments/meet-speaker`）が書き出す参加者の名前（`Participant A` などに置き換える） | 録るとき |

push の前には、送るコミットを1つずつ見ます。途中で足して消したもの、コミットの文、ファイル名、ブランチ名、タグ名とその文も対象です。会議は毎回この Mac から読み、一覧もハッシュもどこにも残しません。出すのは場所と種類だけで、見つけた言葉は出しません。規則と、止まったときの直し方は [docs/leak-checks.md](docs/leak-checks.md) にあります。

### フックを入れる

`./scripts/build-app.sh` が、このリポジトリの設定に `core.hooksPath` を入れます。手で入れるなら次のとおりです。クローンごとに1回で、worktree にも効きます。

```sh
git config core.hooksPath .githooks
```

入っていなければ、`swift test` が失敗して知らせ、Claude Code の `git commit` と `git push` は止まります。

### 止められないもの

- **Claude Code 以外からの投稿。** ほかのエージェント、人が打つ `gh`、GitHub の画面、Claude Code でも `gh` を通らない投稿（ブラウザの操作など）は、出る前に調べません。PR の題名と本文だけは、出たあとに CI が数字と禁止リストを調べます。
- **わざと避けた書き方。** この検査そのものを書き換えれば、何でも通ります。Claude Code のコマンドは、よくある書き方だけを読みます。スクリプトの中の `git push --no-verify` や `gh`、別名（alias）、`.git/config` を直接書き換えること、フックの動く Claude Code を通さない `--no-verify` は止まりません。`gh` に渡すファイルを、同じコマンドの中の別のプログラムがこっそり書き換えることにも気づきません。
- **言い換えと短い言葉。** 要約、翻訳、12 文字より短い引用、base64 などに変えた文は見つけません。題名や名前の一部は、公開済みの main にある言葉なら、ふつうの言葉とみなします。
- **この Mac にない会議。** 消した会議と、ほかの Mac の会議は照らせません。会議のない Mac と CI では、会議との照合を飛ばします（飛ばしたことは出します）。
- **画像と音声の中身。** 許可の一覧に足すときに、人かエージェントが中を見て確かめます。
- **この検査より古いブランチ。** main を取り込むまで、push の前のフックがありません。

### 禁止リスト

会議に出てこない名前も守るためのものです。中身はリポジトリに入れません。1行に1つ、`#` からはコメントで、次の2か所に置きます。一覧のない Mac では、知らせてから飛ばします。

```sh
mkdir -p ~/.config/kikitori && chmod 700 ~/.config/kikitori
$EDITOR ~/.config/kikitori/denylist && chmod 600 ~/.config/kikitori/denylist
gh secret set PII_DENYLIST -R kousaku-maron/kikitori < ~/.config/kikitori/denylist   # CI の分
```

手で調べるには `scripts/check-names.py files`（今のファイル）か `scripts/check-names.py history --all`（全ブランチの全コミット）を使います。fork と Dependabot からの PR には GitHub が Secrets を渡さないので、CI は理由を書いて飛ばし、マージのあとの main で調べます。

## 更新とリリース

アプリは [Sparkle](https://sparkle-project.org/) で自分を更新します。起動したときと1日1回、GitHub の最新リリースにある `appcast.xml` を見て、新しい版があれば知らせます。入れるのは、ユーザーがボタンを押したときだけです。録音中、清書中、書き出し中は確かめも入れもせず、終わってから続けます。「設定」の「更新」で、自動の確認を止めたり、すぐに確かめたりできます。

リリースは、main のコミットに `v0.2.0` の形のタグを打つと、GitHub Actions が作ります。

```sh
git switch main && git pull
git tag v0.2.0 && git push origin v0.2.0
```

版の番号の決め方、最初に1回だけ要る準備（証明書、公証、Secrets）、タグを打つ前の試し方は [docs/release.md](docs/release.md) にあります。

## Cloudflare R2 への自動同期と CLI

会議ログの軽量ファイル（JSON / Markdown / JSONL、音声は除く。発言しなかった人も含む参加者の名前が入ります）を、ユーザー自身の Cloudflare R2 バケットへ自動アップロードし、別の Mac / Linux / WSL / Windows から外部依存ゼロの Go 製単一バイナリ `kikitori` で一覧・検索・取得できます。

認証は **特定バケット限定の R2 API トークン**（アプリは `Object Read & Write`、CLI は `Object Read only`）のみを使います。

- 仕様・権限・失敗時の扱い: [docs/r2-sync.md](docs/r2-sync.md)
- CLI ソース・エージェント用スキル: [cli/](cli/)、[skills/kikitori-r2/SKILL.md](skills/kikitori-r2/SKILL.md)

Mac / Linux（WSL 含む）へはワンライナーで導入できます（SHA-256 を検証して `~/.local/bin/kikitori` に配置します）。

```sh
curl -fsSL https://raw.githubusercontent.com/kousaku-maron/kikitori/main/scripts/install-cli.sh | sh
```

版や配置先を変える場合は `KIKITORI_VERSION=v0.6.0` や `KIKITORI_INSTALL_DIR=/usr/local/bin` を付けます。

```sh
kikitori auth                # S3 Endpoint URL とキーを検証して ~/.config/kikitori/config.json (0600) に保存
kikitori verify
kikitori list-meetings --range this-week
kikitori search-meetings "定例"
kikitori get-meeting-transcript <meeting-id>
```

## サードパーティのライセンス

取り込んだコードと、アプリがダウンロードするモデルは [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) にまとめています。

アプリには次のライブラリを静的にリンクしています。ライセンス文はアプリの `Contents/Resources/Licenses/` に同梱しています。

- [webrtc-audio-processing](https://gitlab.freedesktop.org/pulseaudio/webrtc-audio-processing)（WebRTC の音声処理部分）: BSD-3-Clause。WebRTC の特許の追加許諾（`webrtc/PATENTS`）が付きます。Copyright (c) 2011, The WebRTC project authors.
- [Abseil](https://github.com/abseil/abseil-cpp): Apache License 2.0。
- [Sparkle](https://github.com/sparkle-project/Sparkle): MIT。これだけは静的リンクではなく、`Contents/Frameworks/` に入れています。中に含むもののライセンスも、同じ文書にあります。
- [FluidAudio](https://github.com/FluidInference/FluidAudio): Apache License 2.0。中に fastcluster（BSD-2-Clause）、VBx（Apache License 2.0）、NeMo Text Processing（Apache License 2.0、アプリでは使いません）を含みます。

声を見分けるモデルは、[FluidInference/speaker-diarization-coreml](https://huggingface.co/FluidInference/speaker-diarization-coreml) の Community-1 の Core ML 変換（CC-BY-4.0）をそのまま同梱しています。元は [pyannote speaker-diarization-community-1](https://huggingface.co/pyannote/speaker-diarization-community-1)、WeSpeaker の声の特徴、BUT Speech@FIT の PLDA で、Fluid Inference が Core ML に変換しました。ライセンス文と帰属の表示は、アプリの `Contents/Resources/VoiceModels/` の `LICENSE` と `NOTICE.md` にあります。

Google Meet の画面の目印の表には、[Vexa](https://github.com/Vexa-ai/vexa)（Apache License 2.0）と [Anarlog](https://github.com/fastrepl/anarlog)（MIT）の値を使っています（[詳細](experiments/meet-speaker/THIRD_PARTY_NOTICES.md)）。

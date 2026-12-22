# Google Meet の話者を AX で読む試作

Granola の speaker tags と同じように、Chromium 系ブラウザ（Chrome、Dia、Arc）で開いた Google Meet の画面から、参加者名と「いま話している人」を macOS のアクセシビリティ（AX）API で読めるかを確かめるための道具です。規則と AX の読み取りは [`Packages/MeetingSpeakers`](../../Packages/MeetingSpeakers) にあり、アプリ本体も同じものを使います。ここに残るのは、記録、分析、画面解析の試作です。

**状態: 本物の Meet で、macOS の AX から話している人の目印が取れました（2026-12-18、記録2回）。ただし、取れるのはその人のカメラがオフで、Meet のページか小窓が画面に見えているあいだだけです。カメラがオンの人は、画面のマイクの印で補います。** 目印は読み上げ向けの情報ではなく、DOM の class（`AXDOMClassList`）でした。下の2つの「実機の結果」を見てください。

## 会議の題名と参加者の読み取り（2026-12-23、Dia、主催者1人だけの通話）

| 場面 | タブの題名（AXWebArea） | 見出し（AXHeading、レベル1） |
|---|---|---|
| 参加する前、予定あり | `Meet - <予定の題名>` | `<予定の題名>` |
| 参加する前、予定なし | `Meet - <会議コード>` | 「参加の準備は整いましたか？」/ "Ready to join?" |
| 通話中、予定あり | `Meet - <予定の題名>` | `<予定の題名>` |
| 通話中、予定なし | `Meet - <会議コード>` | `<会議コード>` |
| 退出を確かめている間 | `Meet - <予定の題名>` か `Meet - <会議コード>` | なし。ページのほかの部分は読めない |
| 退出したあと | `Meet - <予定の題名>` か `Meet - <会議コード>` | 「ミーティングから退出しました」/ "You left the meeting" |

- 日本語と英語で、タブの題名の形は同じ。参加する前と退出したあとにもタブに題名が残るので、通話のボタンがある間だけ読む
- 参加者パネルの通話中の人は、日本語では「協力者 1」の中の「参加者」、英語では "Contributors 1" の中の "Participants" という一覧
- 開発版のアプリに日本語の通話を読ませ、予定ありでは題名が入り、予定なしでは空のままだった

確かめていないこと: 題名のない予定、招待されただけの人の一覧、ほかの人の画面共有、会議室の端末。

## 自分のミュートの読み取り（2026-12-22、Dia、主催者1人だけの通話）

自分のマイクのボタン（「マイクをオフにする」「マイクをオンにする」）を、アプリと同じ経路で 0.2 秒ごとに読んだ。遅れは、操作してから、その状態を最初に読んだ走査が始まるまで。

| 場面 | 切り替え | ミュートの遅れ（中央値 / 最大） | 解除の遅れ（中央値 / 最大） | 誤り |
|---|---|---|---|---|
| ボタン | 20 回 | 199 / 272 ms | 97 / 285 ms | 0 |
| ⌘D | 20 回 | 154 / 334 ms | 113 / 208 ms | 0 |
| 画面の共有中、ボタン | 15 回 | 154 / 331 ms | 116 / 223 ms | 0 |
| 画面の共有中、⌘D | 5 回 | 206 / 305 ms | なし | 0 |
| 英語の画面、ボタン | 10 回 | 166 / 210 ms | 120 / 147 ms | 0 |
| 英語の画面、⌘D | 10 回 | 152 / 207 ms | 122 / 165 ms | 0 |

- 通話が隠れてから小窓で読めるまでは、別のタブで約 2.4 秒、最小化と別のウィンドウの後ろで約 1.8 秒。前の記録では 0.2〜3 秒。小窓を閉じると、戻るまで読めない
- 参加する前の画面にも同じ名前のボタンがある。45 回の走査で、1回も通話中とは読まなかった
- ミュートしたまま退出すると、約 0.4 秒後に通話のボタンがないページになる
- 切り替えの直前に始まった走査は、もう次の状態を読むことがある（⌘D で 4 回）。`mute-lag` はこれを誤りに数えない

確かめていないこと: ほかの人に消音されたとき（2人要る）、Chrome と Arc の本物の通話。Chrome は Meet にマイクの許可がなく、ボタンが「マイクに問題があります」になったので測れなかった（この間は「分からない」と読む）。

```sh
./run.sh record-scene "$PWD/scenes/mute-button.txt" --cast "$PWD/out/cast.json" --out "$PWD/out/raw-mute-button"
swift run MeetSpeaker mute-lag out/raw-mute-button
```

## 画面の読み取り（2026-12-19、Dia、3人）

カメラがオンの人は、タイルのマイクの印を画面で見て見分ける。規則は `MeetModel/MicIcon.swift` と `Meet.swift`、画面を取るのは `MeetAX/WindowCamera.swift`。

- カメラがオンでミュートしていないタイルでは、`lH9pqf` の中の class `JHK7jb` のノードが印の場所になる（28×28 pt、小さいタイルでは 24）。カメラがオフなら、代わりに今までの目印 `DYfzY` が出る。両方が出たことはない
- 印は水色（168, 199, 250）の円に濃い青の線。一番高い線は、無音の点で円の高さの 0.14、棒で 0.29〜0.57。境は 0.22
- **しばらく話していない人の印は、Meet が描かない。** ノードは残るので、AX からは分からない。音が入ると出る。最後に話した人（`kssMZb`）の印だけは残る。だから、印がないタイルは「黙っている」、`kssMZb` があるのに印がないタイルは「何かに隠れて読めない」とする
- 話している間も、単語の切れ目で点に戻る。1.2 秒までは続いているとみなす
- 同じ部屋の人の音声を Meet がまとめると（アダプティブ オーディオ）、だれにも印が出ないことがある。その間は名前を付けられない
- 「スタジオ サウンド」（雑音の除去）がオンだと、スピーカーから流した合成音声は 2 秒ほどで消され、印も止まった。人の声では起きないはずだが、確かめていない
- 青い四角の枠を見る `HighlightDetector` は使っていない
- 確かめていないこと: Chrome と Arc、明るいテーマ、タイルにマウスを重ねたとき

**負荷**（`ps` の CPU 時間。100 % が1コア。カメラがオンの通話、12 秒ずつ）:

| | 読み取りなし | 読み取りあり |
|---|---|---|
| アプリ側（MeetSpeaker） | 10.2 % | 11.0〜11.5 % |
| `replayd`（macOS の画面取得） | 0.4 % | 0.8〜1.1 % |
| WindowServer | 48.3 % | 47.5 % |
| Dia | 127.5 % | 126.5〜129.8 % |

見える通話のウィンドウが2つあるときに1つの `SCStream` を付け替えると、読むたびに取り直しになり、`replayd` だけで 50 % を超えた。そのため、ウィンドウごとに1つずつ持つ。

## 自動のゲストは入れなかった（2026-12-18 夜）

1台の Mac だけで3人の通話を記録しようとして、入室の前で止まった（3回とも同じ）。下の「実機で確かめること」はどれも進んでいない。

- 主催者は Dia（ログイン済み）で入れた。ゲストは、ログインしていない一時プロファイルの Chrome 2つで、`--use-fake-ui-for-media-stream --use-fake-device-for-media-stream --use-file-for-fake-audio-capture=<wav>` と `--remote-debugging-port=0 --mute-audio` を付けて開いた
- ゲストは2つとも、名前を入れる画面の前に「You can't join this video call」「No one can join a meeting unless invited or admitted by the host」と出て、参加のリクエストを送れなかった。主催者の画面にも知らせは出なかった
- 会議の設定が原因ではなさそう。アクセスの種類は「信頼済み」で、「リンクを知っているユーザーなら誰でも参加をリクエストできます」はオンだった。「オープン」に変えてからもう一度開いても、同じ表示で断られた（変えた設定は戻した）
- 残る見立ては、Meet がこの起動方法の Chrome を断っていること。どのオプションが理由かは分けていない。すり抜ける方法は探していない

## 小窓を読む（2026-12-18 深夜）

アプリは小窓も読むようになった。判定は `Sources/MeetModel/Place.swift` の純粋なロジックで、実機の木（`Tests/MeetModelTests/Fixtures/ax-windows/`）で確かめている。

### 見分け方

小窓の `AXWebArea` の `AXURL` は `about:blank` で、ウィンドウの枠には、どのサイトが開いたかをブラウザが `meet.google.com` と書く。**アドレスにホスト名がなく、ページの外にブラウザが描いた文字が `meet.google.com` と完全に一致すれば、小窓とする。** ページの中の文字は、どのサイトでも書けるので見ない。そのうえで、通話中か、タイルがあるかは、元のページと同じ `Meet.extract` で決める。

| 手がかり | Dia | Chrome 159 | 使うか |
|---|---|---|---|
| `AXURL` | `about:blank` | `about:blank` | 使う |
| 枠に出るサイト名（`AXStaticText` の value） | `meet.google.com` | `meet.google.com` | 使う |
| サブロール | `AXSystemDialog` | `AXStandardWindow`（ふつうのウィンドウと同じ） | 使わない。ブラウザで違う |
| ウィンドウのタイトル | 空 | 元のページのタイトル | 使わない。ブラウザで違う |
| 親ウィンドウ | `AXApplication`（元のページとのつながりは出ない） | 調べていない | 使わない |
| ウィンドウの高さ（window server の layer） | 3 | 3 | 使わない。ほかの小窓も同じはず |

### どちらを信じるか

見えているものだけを読み、`Reading.believed` で1つに決める。足し合わせないので、重複して数えない。

1. 通話中で、タイルがあるほう。小窓がタイルを持っている間、元のページは見えていても「通話中、タイル 0」になる（実機で確認）
2. 両方にタイルがあれば、元のページ。人が多く出るため（この状態は実機では見ていない）
3. どちらも見えていなければ、答えを捨てる

読む場所が変わったときは、隠れていたページが戻ったときと同じく、最初の1回を信じない（`CueTracker`）。また、小窓には全員が出ないかもしれないので、小窓だけを見て「相手は1人だけ」とは決めない（`one-on-one` には、元のページでタイルを5回以上読めていることが要る）。

### 実機の結果

Dia（本物の Meet、1人、カメラはオフ、小さい音量の合成音声をマイクで拾う）と、Chrome 159（一時プロファイルで `fixture/meet.html` を開き、`documentPictureInPicture` で小窓を開く。`cdp/pip.mjs`）。どちらもアプリと同じ経路の `watch` で、200 ms ごとに読んだ。Dia は各1回なので、秒数は目安。

| 場面 | Dia（本物の Meet） | Chrome 159（模倣ページ） |
|---|---|---|
| 別タブ | 小窓で目印が動いた。移るまで約 1 秒 | 小窓で話者の交替を追えた |
| 最小化 | 同じ。移るまで約 2.5 秒 | 同じ |
| 別のウィンドウで完全に隠す | 同じ。移るまで約 3 秒 | 試していない |
| 元のページと小窓が両方見える | 小窓を読んだ | 小窓を読んだ |
| 別タブのまま小窓を閉じる | 答えを捨て続けた（約 6 秒、31 回） | 答えを捨て続けた（15 回） |
| 元のページに戻る | 自動で開いた小窓は、別タブと完全に隠した状態から戻ると閉じ、元のページを読んだ。最小化から戻したときと、メニューから手で開いたときは小窓が残り、小窓を読み続けた | 元のページを読んだ |

まだ確かめていないこと: **Chrome での本物の Meet**（自動で小窓が開くか、目印が動くか）、Arc、4人以上のとき小窓に全員のタイルが出るか。

### 3人の通話（2026-12-18 深夜、Dia）

1台の Mac の Dia に、オーナーの3つのアカウント（主催 A、B、C）をふつうに入れた。偽のマイクやカメラは使わず、話す人だけミュートを外し、合成音声を小さい音量で流して、A の画面を読んだ。前に断られたのはログインしていないゲストで、ログイン済みのアカウントなら参加をリクエストできた。

| 確かめたこと | 結果 |
|---|---|
| 小窓のタイル | 3人とも出た |
| 交代（話す人のカメラはオフ） | 元のページでも小窓でも、話した人が点灯した。交代の直後だけ、前の人の点灯が 1 秒ほど残る |
| カメラがオンの人が話す | 小窓でもインジケータが出ない。ミュートしていないので「判定できない」になり、画面からは誰の名前も付かない |
| 2つの声を同時に流す（小窓） | 2人とも点灯、1人だけ点灯、なし、が混ざった。同じマイクが両方の声を拾うので、別々の部屋の2人とは条件が違う |
| 待機室 | `通話から退出` のボタンと自分のタイルがあるので、通話中と読む。自分しかいないので名前は付かない |

**kikitori.app で通し**（97 秒を1回、清書まで。文字起こしは、いまは使っていない Groq の Whisper）。B と C が交代で話した8回に、付いた名前を数えた。

| 場面 | 正しい名前 | 「相手」のまま | 間違った名前 |
|---|---|---|---|
| 元のページが見える（4回） | 4（1回は途中の数語だけ「相手」） | 0 | 0 |
| 別タブで、小窓だけ（2回） | 2（1回は途中の1文字だけ「相手」） | 0 | 0 |
| 小窓も閉じ、声だけ（2回） | 1 | 1 | 0 |

声だけの1回が外れたのは、C の発話に2つの声が重なって検出され、同じ人とみなす基準に届かなかったためと見ている（推測）。この試験では、流した音そのものと、Meet を通って遅れて戻った音の両方が、相手の音声に入っていた。

**`kssMZb` の追加の手がかり。** タイルの直接の親（class `dkjMxf`）に付く `kssMZb` は、最後に話した1人だけに付き、カメラがオンの人にも付いた。A の画面では、B のカメラをオンにした交代を、元のページ（6回）でも小窓（2回）でも正しく指し、別の人を指した読み取りはなかった。ただし、次の理由で、まだ規則に入れていない。

- 話し始めてから付くまで 0〜5.8 秒とばらつく
- 黙っても外れない
- 付かないままのことがある。同時に記録した C の画面では B の発話2回で、B の画面では C の発話1回で付かず、A の小窓でも、2つの声を同時に流した間は誰にも付かなかった

タイルの中の `lH9pqf` に付く `kssMZb` は、2人に同時に付くので使えない。

## 隠れた Meet は小窓に移る（2026-12-18 夜、Dia）

条件: Dia の Meet に主催者1人だけで入り、カメラはオフ、マイクはオン。合成音声を小さい音量で流し続け、自分のタイルの目印（`DYfzY`）が動くかを 200 ms ごとに読んだ。別タブ、最小化、ほかのウィンドウで完全に隠す、を約12秒ずつ1回。

- **木は止まらなかった。** ページの時計は、3つの隠し方のどれでも、分の変わり目に更新された。下の「Chrome の扱い」の表（模倣ページ）とは違う結果
- **隠れて約1〜2秒で、Meet が自動でピクチャー イン ピクチャーの小窓を開き、タイルをそこへ移した。** 元のページからはタイルと目印が消え、「別のウィンドウで Meet 通話を開いています」と出る。点灯したまま残ることはなかった
- **小窓の中では、同じ目印が動き続けた。** 小窓は `AXSystemDialog` のウィンドウで、中に `AXWebArea` がある。その木を今の `Meet.extract` に渡すと、通話中、タイル1つ、話しているかどうかがそのまま取れた（別タブのとき）。`AXURL` にホスト名がないので、このときの `Finder.meetAreas` は小窓を見つけなかった（今は見つける。上の節）
- **「見えていない間は捨てる」は正しく働いた。** `MeetPage` は、隠れている間の 174 回の読み取りをすべて捨てた。見えるようになると、最小化と完全に隠した状態からはすぐ、別タブからは約 1.6 秒で読み取りに戻った

このときのアプリは、間違った名前は付けないが、会議中に別の作業をしている間の名前は取れていなかった。

## 実機の結果 2回目（2026-12-18 夜）

条件: Dia の Meet、日本語 UI、2人（Mac とスマホ）。案内パネルの合図でオーナーが話し、200 ms ごとに AX を読み、同時にウィンドウの画像を撮った。はじめの約 70 秒はカメラがオン、そのあと約 2 分 10 秒はカメラがオフ。画面共有の準備の途中で終えたので、後半の手順は記録していない。

### カメラがオンのタイルでは、話している目印が AX に出ない

音声インジケータ（`DYfzY`）はアバターのまわりに描かれる。カメラがオンだとアバターがないので、インジケータも AX の木にない。画像では、話しているあいだタイル右上の青いマイクの印が動いているが、AX ではその入れ物（`JHK7jb Nep7Ue`）が見えるだけで、話しても何も変わらなかった（合図2回とも）。参加者パネルを開いても、目印が出るのは自分の行だけで、相手の行は「マイクをミュート」のボタンになる（主催者の画面で確認）。

そのため、ミュートしていないのにインジケータがないタイルが1つでもあれば、AX では「判定できない」とし、次の経路に渡す（`canTellSpeaking` が false）。カメラがオフの人だけを見て名前を付けると、カメラがオンの人の声に別の人の名前が付くため。

### 確かめた項目

| 項目 | 結果 |
|---|---|
| タイル（カメラがオフ） | 取れた。話した合図2回とも、正しい1人だけが点灯した |
| スポットライト（カメラがオフ） | 話した合図1回で取れた。2人のときの見た目は自動レイアウトと同じで、切り替わったことは画像から確かめられなかった。2回目の合図では点灯しなかったが、画像の Meet の印も無音で、取りこぼしではない |
| 2人が同時に話す | 2人とも点灯した（8 秒の 40 回の読み取りのうち、2人 27、1人 4、なし 9）。2人の間は `unknown` になる |
| ほかのアプリが前面 | 更新され続けた（スポットライトの後半）。Meet のウィンドウがどこまで隠れていたかは記録していない |
| 点灯から名前が付くまで | 遅れは足されない。名前は同じタイルにあるので、点灯を読んだ回で付く。読み取りの間隔は 200 ms、1回の走査は p50 32 ms、p95 46 ms、最大 60 ms |
| 消灯 | 音量の class が最後に出てから `sxlEM` が外れるまで 0.6〜1.4 秒 |
| 取りこぼし | カメラがオフのとき、話した合図3回で 0。点灯中に音量の class が最大 0.6 秒途切れたが、`sxlEM` がつないだ。カメラがオンのときは、合図2回とも AX では取れない |
| 3人以上、画面共有、最小化、別タブ（本物の Meet） | 未確認 |

合図3回の結果なので、取りこぼしの割合としては目安にしかならない。

### Chrome の扱い

`AXManualAccessibility` が `-25205` になるのは、Chrome にこの属性がないため（Dia の実行ファイルには文字列があり、Chrome 159 にはない）。Chrome では `AXEnhancedUserInterface` を使う。**設定すると `-25208` が返るが、実際には効き、Web の木が数秒で出る。** 戻り値で成否を決めてはいけない。`--force-renderer-accessibility` でも同じ木が出るが、必要ない。Chrome の再起動も要らない。前回ウィンドウが見えなかったのは、Chrome がウィンドウなしで起動していたため。

Chrome で本物の Meet はまだ読んでいない（通話は Dia で開かれていた）。次の表は、`cdp/ax-latency.mjs` で一時プロファイルの Chrome 159 に `fixture/meet.html` を開き、話者を 0.9 秒ごとに切り替えて 100 ms ごとに読んだ結果（各3回の点灯と3回の消灯）。

| Chrome のウィンドウ | スイッチなし | `AXEnhancedUserInterface` | `--force-renderer-accessibility` |
|---|---|---|---|
| 見えている | 木が出ない（15 秒待った） | 毎回、次の読み取りで反映（100 ms 未満） | 同じ |
| 別のウィンドウに完全に隠れている | – | **更新が止まる** | 同じ |
| 別のタブを表示中 | – | 一覧からは消える。持っていた要素は読めるが、**更新が止まる** | 同じ |
| 最小化 | – | **更新が止まる** | 同じ |

止まった木は、最後の状態のまま読める。話している途中で隠れると、点灯したままに見える。アプリに組み込むときは、最小化、別タブ、完全に隠れた状態を見分けて、AX の答えを捨てる必要がある（`MeetPage` がそうしている）。模倣ページの結果で、Dia の本物の Meet では止まらなかった（上の「隠れた Meet は小窓に移る」）。

### 画面解析に使えそうか

- **使えそう: マイクの印。** カメラがオンの人のタイル右上にあり、位置は AX で取れる（`JHK7jb` の枠、28×28 pt）。無音なら点が3つ、話すと縦の棒になる。同じ配置の画像7枚で印の中の暗い画素がある行を数えると、無音に見える4枚は 4 行、棒が出ている3枚は 13〜16 行で、はっきり分かれた。AX に出ない場面をちょうど補える。実装した結果は、上の「画面の読み取り」にある
- **今の `HighlightDetector`（青い四角の枠）は、この2人の画面では使えない。** どの画像にもタイルを囲む枠がなかった。カメラがオフの人はアバターのまわりに丸い輪が出る。3人以上のタイル表示で枠が出るかは未確認
- 隠れたウィンドウや最小化では Chrome が描画を止めるので、画面解析でも救えない見込み（未確認）

### もう1つの候補: `kssMZb`

タイルのマイクの印の入れ物（`lH9pqf`）には、最後に話した人に `kssMZb` が付くように見える。カメラがオンでも出ていて、2人が同時に話したときは間を行き来した。黙っても外れないので、単独では「いま話しているか」は分からないが、相手側の音声に音がある間だけ使えば、カメラがオンでも名前を付けられるかもしれない。その後の3人の記録で確かめた結果は、上の「3人の通話」にある。

### この記録で直した規則

1. カメラがオフの人が1人だけだと、ページ全体をその人のタイルとみなし、時計の「19:47」を参加者名にしていた。タイルは class `oZRSLe` で見つけるようにした
2. 参加者パネルの自分の行のインジケータを3つ目のタイルと数え、見出しの「会議の参加者」を話者にしていた。Mac だけが話しても2つ点灯して `unknown` になっていた
3. ミュートしていないのにインジケータがないタイルがあれば、AX では判定しない（上の節）

## 実機の結果 1回目（2026-12-18 昼）

条件: Dia（Chromium）の Meet、日本語 UI、参加者2人（Mac はミュートで自分、スマホが相手）。オーナーが案内パネルの合図で、スマホのミュートを外して「あ」と言い、すぐミュートに戻す、を3回。200 ms ごとに AX を読んだ。Mac から音は出さず、録音もしていない。スクリーンショットは画面収録の許可がなく取れなかった。

- **話している目印は AX に出た。経路は `AXDOMClassList`。** 各タイルの中に、高さ 0 の `AXGroup`（subrole `AXEmptyGroup`）があり、class が `DYfzY cYKTje` の音声インジケータになっている。黙っているときは `gjg47c`、音が入ると `HX2H7`、`OgVli`、`wEsLMd`、`Oaajhc`（音量の段階と思われる）に変わる。話しているあいだは `sxlEM` が付いたままになり、音が止まって約 1 秒で外れる。`sxlEM` を使うと、音節の切れ目でちらつかない
- role、title、description、value には話している目印は出なかった（先行例 anarlog の結論と同じ）
- 通話前の画面では、自分のプレビューのマイクの目印が `IisKdb GF8M7d` の class で同じように変わった
- **名前**: タイルの中の `AXStaticText`。タイルのボタン（「その他の操作」など）は、マウスを載せたときしか出ず、AX にはなかった。そのため、タイルは「音声インジケータを1つだけ含むいちばん大きい部分木」として見つけ、その中の最初のテキストを名前にした
- **通話中の判定**: `通話から退出` のボタン（`AXButton`、AXTitle）
- **遅延と取りこぼし**: 合図から目印までは 4.2 秒と 5.8 秒（オーナーがミュートを外して話すまでの時間を含むので、Meet の遅延ではない）。3回目の合図では、どの属性も変わらなかった（話さなかったのか、取りこぼしなのかは区別できない）。話している区間の 200 ms ごとの読み取りでは、途切れはなかった
- **走査時間**: 1回の読み取りは p50 30 ms、p95 41 ms、最大 48 ms（約 150 ノード）。200 ms 間隔に収まる
- **AX の木を出す設定**: Dia は `AXManualAccessibility` を受け付けた（戻り値 0）。Chrome は起動していたがウィンドウがなかった
- 名前を伏せた実物の木を `Tests/MeetModelTests/Fixtures/real-ax/` に入れ、`testRealMeetAXSnapshots` で確かめている

実物の日本語ラベル（通話中）: `通話コントロール`（領域）、`マイクをオン`、`カメラをオン`、`オーディオ設定`、`ビデオの設定`、`画面を共有`、`リアクションを送信`、`字幕と翻訳`、`挙手する（ctrl+⌘+H）`、`その他のオプション`、`通話から退出`、`全員とチャット`、`会議ツール`、`主催者用ボタン`、`ミーティングの詳細`、`通話機能の通知とアクション`（領域）、`ユーザー`、`Gemini でメモを生成する`、`サイドパネル`、`左サイドパネル`、`マイクはオフになっています。`。通話前: `今すぐ参加`、`その他の参加方法`、`マイクをオフ`、`カメラをオン`、`背景のぼかしをオンにする`、`その他のオプション`、`ホーム画面に戻る`、`カメラ: オフ`、`あなた以外にまだ誰も参加していません`。

まだ確かめていないこと: 3人以上、スポットライト、画面共有中、背面、最小化、別タブ、参加者パネルを開いたとき、Chrome（今回は Dia）、英語 UI、長い発話。

## 構成

判定ロジックは OS に依存しません。木の取り方だけを OS ごとに分けています。

```
macOS: AXUIElement ──(MeetSpeaker: AX.swift → Node の一覧)──┐
                                                            ├─ TreeNode（共通の木）─ Meet.extract ─ Reading
Linux / CI: Chrome DevTools Protocol ──(cdp/capture.mjs → CDPSnapshot)─┘
```

`MeetModel`、`MeetAX`、`SpeakerCues` と `MeetModelTests` は `Packages/MeetingSpeakers` の `Sources/` と `Tests/` にあります。

| 場所 | 役割 |
|---|---|
| `Sources/MeetModel/Tree.swift` | 共通の木 `TreeNode`（role、name、description、DOM class、枠、children）と、正規化したロール `Role`。CDP のロール名と macOS の AX ロールの両方から作れる |
| `Sources/MeetModel/Meet.swift` | `Meet.extract`。木から参加者名、話している人、自分、通話中かを出す純粋な関数。目印は `MeetRules` に集めている |
| `Sources/MeetModel/Place.swift` | ウィンドウの中の Web 領域が Meet のページか小窓かを見分け、両方見えるときにどちらを信じるかを決める |
| `Sources/MeetModel/CDP.swift` | `Accessibility.getFullAXTree` の返り値と、DOM の class、計算後のスタイル（枠）を共通の木に変える。読み上げに出ないノード（ignored）は入れ子を保つため group として残す |
| `Sources/MeetModel/AXFlat.swift` | Mac の AX から読んだノードの一覧（記録ファイルの形）を共通の木に変える |
| `Sources/MeetAX/` | macOS の AX の読み取り（`AX`、`Finder`）と、アプリが使う `MeetPage`（ブラウザのスイッチ、見えているかの判定） |
| `Sources/SpeakerCues/` | 読み取りを時刻つきの手がかりにし（`CueTracker`）、単語に名前を付ける（`SpeakerNamer`）。見えているかの計算は `WindowSight` |
| `Sources/MeetScreen/` | 画面解析（下の「話者の判定の順番と画面解析」） |
| `Sources/MeetSpeaker/` | macOS だけで動く記録、案内パネル、分析。Linux ではビルドされるが何もしない |
| `Sources/MeetSpeaker/Stage.swift`、`MakeScene.swift`、`scene.sh`、`scenes/` | 台本どおりに通話を進めて録り、再生用の場面にする（[Scenes/README.md](../../Packages/MeetingSpeakers/Scenes/README.md)） |
| `fixture/meet.html` | Meet を真似たページ。JS で話している人を切り替えられる。英語と日本語の UI。名前は架空 |
| `cdp/capture.mjs` | headless Chrome（音声はミュート、画面に出さない）で `fixture/meet.html` を開き、状態ごとに CDP の木を JSON に保存する |
| `cdp/pip.mjs` | 一時プロファイルの Chrome で模倣ページの小窓を開き、アプリと同じ経路で読めるかを確かめる（Mac だけ） |
| `Sources/MeetModel/UpstreamMarkers.swift` | `upstream-map.json` から生成した目印の表（手で直さない）。`MeetRules.default` はここから読む |
| `upstream-map.json`、`upstream/` | Vexa と Anarlog の目印との対応表と、毎日の見張り（下の「上流の目印の見張り」） |
| `Tests/MeetModelTests/` | 保存した木（`Fixtures/`）で `Meet.extract` を確かめるテストと、CDP と macOS AX のロールの対応表のテスト（`RoleMapTests`）。`MEET_CDP_SNAPSHOTS` を付けると、その場で取った木で確かめる |

## 判定の規則（仮）

読み上げ向けの情報を先に使い、class 名は最後の手段にしています。

1. **参加者名**
   - 参加者パネルが開いていれば、名前が `Participants`／`参加者` などの `list` の各行の名前を使う。画面にタイルがない人も取れる。行に `(You)`／`（あなた）` があれば、その人が自分（`me`）
   - 通話中なら、class `oZRSLe` の要素をタイルとし、その中の最初のテキストを名前にする。カメラのオン、オフによらない。**実物で確かめたのはこれ**
   - それがなければ、タイルのボタンの名前（`More options for <名前>`、`Pin <名前> to your main screen`、日本語版の `<名前> のその他の操作`、`<名前> をメイン画面に固定`）から取る。1人の名前だけを含むいちばん大きい部分木を、その人のタイルとみなす（実物ではマウスを載せたときしか出ない）
   - それもなければ、通話中に限り、音声インジケータを1つだけ含むいちばん大きい部分木をタイルとする。参加者パネルの中は数えない
   - `Leave call`／`通話から退出` のボタンがあれば通話中（`inCall`）
2. **話している人**は、取れる経路ごとに分けて判定し、`Reading.bySignal` に経路ごとの結果を残します。`speaking` は、次の順で最初に誰かを指した経路の結果です。
   - `accessibleText`: タイルの中に `<名前> is speaking`／`<名前> が話しています`／`Speaking`／`発言中` などの名前か説明がある（本物の Meet にあるかは未確認。先行例では見つかっていない）
   - `frame`: タイルの中に、計算後のスタイルで 2 px 以上の色付きの枠（border か outline）がある。CDP だけで取れる。macOS の AX では取れない
   - `domClass`: タイルの中の音声インジケータ（class `DYfzY` か `IisKdb`）に、黙っているときの class（`gjg47c`）が付いていないか、話しているあいだの class（`sxlEM`）が付いている。Mac は `AXDOMClassList`、CDP は DOM.getDocument で取れる。**実物の Meet で確かめた経路はこれだけ**

## 話者の判定の順番と画面解析（最初の案、2026-12-18）

**アプリはこの形を使っていません。** その後の決定で、順番に聞くのをやめ、すべての手がかりを時刻つきで集めて1か所でまとめる形（`Packages/MeetingSpeakers` の `SpeakerCue` と `SpeakerNamer`）にしました。ここは画面解析の試作と一緒に残しています。

話者の判定は「AX 分析 → 画面解析」の順で使います。経路は差し替えられる形にしています。

```
SpeakerPipeline（設定で並びと ON/OFF を決める）
  ├─ AXSpeakerSource      木に話している目印があれば答える。なければ nil（次へ）
  └─ ScreenSpeakerSource  画面解析。設定で ON のときだけ聞く（既定は OFF）
どれも答えなければ → Attribution.meOrOther（いまと同じ me/other）
```

| 場所 | 役割 |
|---|---|
| `Sources/MeetScreen/Speakers.swift` | `SpeakerSource` プロトコル、`SpeakerSettings`（`screenAnalysis` は既定 false、`order` は既定 AX → 画面）、`SpeakerPipeline`、`AXSpeakerSource` |
| `Sources/MeetScreen/Highlight.swift` | `HighlightDetector`。取り込んだ画像から、タイルを囲む色付きの枠（青系、太さ 2〜16 px、四辺がそろった輪）を探す。塗りつぶしの図形、線、1 px の枠、ほかの色は無視する。OS に依存しない |
| `Sources/MeetScreen/ScreenSource.swift` | `ScreenSpeakerSource`。枠の位置を画面座標に直し、AX のタイルの位置と重なれば（IoU 0.5 以上）その名前、なければ文字認識で読んだ名前を使う。LLM は使わない |
| `Sources/MeetScreen/MacCapture.swift` | macOS だけ。ScreenCaptureKit で Meet のウィンドウを1枚取る `WindowCapture`、Vision で名前を読む `VisionTextRecognizer`（日本語と英語）。画像は本物の Meet で取れた。文字認識はまだ本物の画面で試していない |
| `Tests/MeetScreenTests/` | 合成画像の枠の判定テスト、AX の位置や文字認識での名前付けのテスト、判定の順番と設定のテスト |

決めごと:

- **名前を付けるのは、光っている（話している目印が立っている）タイルがちょうど1つのときだけ**（`BoundSpeaker.bind`）。0個のとき（無音や切り替わりの途中）と、2個以上のとき（同時に話していて、どちらの声か決められない）は名前を付けず、`unknown` にする。この考え方は Vexa の `pickBoundName`（github.com/Vexa-ai/vexa、`core/meetings/modules/gmeet-capture`、Apache-2.0）から借りた。コードは写しておらず、Swift で書き直している

- AX で判定できたら（`Reading.canTellSpeaking`: タイルに音声インジケータがあるか、どれかの経路が話している人を指していて、しかも、ミュートしていない（class `FTMc0c` がない）のにインジケータがないタイルが1つもない）、画面解析は呼ばない
- 画面解析が OFF のときは、AX で判定できなくても画面を取り込まない（`SpeakerPipeline.active` に入らない）。その場合は me/other に戻す
- 画面解析の負荷: いまの検出は全画素を見る。Retina の全画面（2880×1800）を毎秒数コマ見るなら、縮小してから探すか、AX のタイルの位置の周りだけを見る形にする（実測してから決める）

## fixture について（大事）

`fixture/meet.html` と `Tests/MeetModelTests/Fixtures/synthetic/` は、取得、木への変換、規則のつなぎ目が動くかを確かめるためのものです。**規則が本物の Meet で当たることは示しません。** 模倣ページは、こちらが想定した目印をそのまま持っているので、規則が外れていても緑になります。Vexa（Meet の話者を難読化 class の一覧で判定している）は、手で組んだ fixture でテストが緑のまま本番で外れました（Vexa-ai/vexa の issue 857）。

そのため、規則の正しさは本物の Meet から取った木で確かめる前提にしています。

- 本物から取った木は `Tests/MeetModelTests/Fixtures/real/` に置く。テストは `Fixtures/` の下をすべて読む
- `fixture/from-trace.mjs` で記録の一瞬を取り出して置く。名前は記録の時点で `Participant A` などになっている。会議コード、メールアドレス、ホームのパス、禁止リストの名前が残っていれば書き出さない
- すべての文字が `Packages/MeetingSpeakers/Scenes/allowed-texts.txt` にないと、テスト（`TestDataTests`）が失敗する
- 本物の木には、そのときの正解（誰が話していたか）を案内パネルの手順から付ける。`expected` のない木は、読めることだけを確かめる

## 先行例

- **fastrepl/anarlog の `tools/meeting-capture`**: ほぼ同じ構成。AX のノードの平たい配列を純粋な関数（`MeetingAXAdapter.project`）にかけ、実機の Chrome から取った木（2026年11月、名前は置き換え済み）でテストしている。参加者名は `Participants` の `AXList` の行（`AXGroup`、名前は `AXDescription`、自分の行には `(You)` のテキスト）から取れている。通話中かは `Call controls` と `Leave call` のボタンで見ている。一方、README には「No app has shown a speaking signal」とある。**読んでいる属性は role、title、description、value、identifier だけで、`AXDOMClassList` は読んでいない。** class の経路はまだ誰も試していないことになる。このリポジトリの `testMacPeoplePanelShape` は、この形を写したもの
- **Vexa-ai/vexa**（Apache-2.0）: 話者の点灯を難読化 class の一覧で判定している。上の issue 857 の教訓。光っているタイルがちょうど1つのときだけ名前を付ける `pickBoundName` の考え方を取り入れた（上の「決めごと」）
- Meet に CI で自動で入って確かめる公開例は見つかっていない

## Meet の目印の候補（公開拡張から。古い可能性が高い）

| 目印 | 出どころ | 意味 | AX／CDP で見えるか |
|---|---|---|---|
| `[data-self-name]` の要素と、その中のテキスト | streaver/whosnext（2019）、PaperCutSoftware/talk-o-meter（2024） | タイルの名前表示 | data 属性は見えない。中のテキストは StaticText として見える |
| `[aria-label="Participants"]` | talk-o-meter | 参加者パネルの一覧 | 見える（list の名前） |
| `div[data-initial-participant-id]`、`data-participant-id` | alessandrocaprarelli/meet-speaking-time（2021） | 参加者のタイル | data 属性は見えない |
| `jscontroller="J3CtX"`（以前は `HTP19d`） | meet-speaking-time | 参加者のタイル | 見えない |
| `jscontroller="GQnsGd"` | meet-speaking-time | タイルの名前の箱 | 見えない（中のテキストは見える） |
| `jscontroller="ES310d"` | meet-speaking-time | タイルのマイク（音声インジケータ）の箱 | 見えない |
| class `gjg47c` | meet-speaking-time（2021）。実機でも同じ値だった（2026-12-18） | 音声インジケータが黙っている状態 | macOS AX で見えた |
| class `sxlEM` | 実機で確認（2026-12-18） | 話しているあいだ付いたまま | macOS AX で見えた |
| class `IisKdb`（通話前のプレビュー）、`DYfzY cYKTje`（通話中のタイル） | 実機で確認（2026-12-18） | 音声インジケータ本体 | macOS AX で見えた |
| `jscontroller="gJYtNe"`（以前は `MJfjyf`） | meet-speaking-time | タイル全体の入れ物 | 見えない |
| 音量の値（`getVolume()` を呼ぶ関数を差し替える） | talk-o-meter | 話している人の音量。0.4 以上で話しているとみなす | 拡張の中でしか取れない |
| `AXList`（description `Participants`）の `AXGroup` 行、`(You)`、`Meeting host` のテキスト | fastrepl/anarlog（2026年11月、実機の Chrome） | 参加者パネルの行、自分、主催者 | macOS AX で見えている |
| `AXGroup`（description `Call controls`）の中の `AXButton`（`Leave call`、`Turn on microphone`） | fastrepl/anarlog | 通話中であること、自分のマイクの状態 | macOS AX で見えている |
| 話している人のタイルの色付きの枠 | Meet の画面の見た目（オーナー情報）。DOM の作りは未確認 | 話している人 | 計算後のスタイルは CDP で見える。macOS AX では見えない |

日本語 UI のラベルは、`参加者`、`通話から退出`、`（あなた）`、`<名前> のその他の操作`、`<名前> をメイン画面に固定` を規則に入れています。どれも実物の文言とは照らし合わせていません。

`jscontroller` と data 属性は、AX にも CDP の AX ツリーにも出ません。AX から使えるのは、読み上げ向けの名前（aria-label、テキスト）、ロール、class だけです。公開拡張はどれも話している状態を class で見ており、読み上げ向けの目印を使っているものはありませんでした。本物の Meet でも、話している目印は class にしかない可能性が高いと考えています。

## CI（Linux）

`.github/workflows/meet-speaker.yml` が、ubuntu ランナーで次を行います。`Packages/MeetingSpeakers/`、`experiments/meet-speaker/`、このワークフローのどれかを変える PR と、main への push で動きます。

1. `cdp/capture.mjs` で、headless Chrome から `fixture/meet.html` の木を状態ごとに取る
2. その木で `swift test` を流す（`MEET_CDP_SNAPSHOTS`）。保存済みの木でも流す
3. 3つの経路（`accessibleText`、`frame`、`domClass`）と英語・日本語の UI の組み合わせごとに、その経路だけが話している人を指し、ほかの経路は誰も指さないことを確かめる
4. 上流の見張りのスクリプトのテスト（`node --test upstream/watch.test.mjs`）と、`UpstreamMarkers.swift` が `upstream-map.json` から生成したままかの確認（`node upstream/watch.mjs generate --check`）

本物の Meet にテスト用の Google アカウントで入り、偽の音声（`--use-fake-device-for-media-stream --use-file-for-fake-audio-capture`）を流して確かめるジョブは、まだ作っていません。足すときは、秘密情報を使うので別のジョブにします。capture の手順（開く、待つ、`getFullAXTree`、DOM の class）はそのまま使えます。

## 上流の目印の見張り

Meet の UI が変わると目印が壊れます。Vexa（Apache-2.0）と Anarlog（MIT）は実際の会議で毎日のように確かめているので、その目印を正として毎日見比べます。判断はすべて機械的で、LLM は使いません。

- **対応表** `upstream-map.json`: 1行が上流の1つのキーです。`source`、追っているコミット `sha`、ファイル `path`、上流のキー `upstreamKey`、抜き出し方 `extract`（TypeScript の配列名か、正規表現）、その時点の値 `value`、変換の種類 `conversion`、kikitori のキー `target` を持ちます。`targets` には kikitori 側のキーごとに、kikitori だけが持つ値（日本語のラベルや、実機で見つけた `sxlEM` など）を書きます
- **変換の種類**: `class-token`（Meet の難読化 class。大文字か数字を含む英数字だけを取り、`speaking` のような汎用の語や、`.class` 以外のセレクタは捨てる）、`aria-label`（CSS の `[aria-label=…]` を AX の description の正規表現にする。`=` は全体一致、`*=` は部分一致）、`ax-label`（AX のラベルの全体一致）、`ax-text`（AX のテキストや identifier をそのまま）、`not-convertible`（チャットなど、kikitori にまだ対応する表がないもの。変化は Issue で人に回す）
- **生成**: `Sources/MeetModel/UpstreamMarkers.swift` は対応表から生成します。kikitori の値は「上流の値を変換したもの、続けて kikitori だけの値」です。Zoom と Teams の目印（Anarlog）も表に入れていますが、kikitori の規則はまだ使っていません
- **見張り** `.github/workflows/upstream-watch.yml`（毎日 06:23 JST と手動）: 上流の main のコミットを `git ls-remote` で取り、そのコミットのファイルを取って、表にあるキーの値だけを抜き出して比べます。表にないキーの変化は無視します
  - 変換できる変化 → ブランチ `upstream-watch/meet-markers` に、`node upstream/watch.mjs update` で直した対応表と `UpstreamMarkers.swift` を push します（毎日上書き）。PR は作りません。下の Issue に、PR を作るのに要る情報（上流の比較リンク、変わったキーと前後の値、変換の種類、kikitori の表で変わる値、push したブランチと比較リンク）を載せます。PR はこの Issue をもとに作り、そのとき既存の CI（実機フィクスチャの目印テストを含む）が `pull_request` で走ります
  - 変換できる変化、変換できない変化、ファイルの 404、キーが見つからない、見張り自体の失敗 → ラベル `upstream-watch` の Issue を1つ開くか、開いている Issue を更新します。確認が必要なものが無くなった日に閉じます
  - Issue を開いたか更新した回だけ、最後のステップ「Marker drift found」で実行を失敗にし、Issue の URL をエラーに出します。Issue は Actions のボットが立てるので Orca の issue_opened では気づけず、代わりに github.ci_failed で kikitori 太子を起こすためです。差分がない回は成功で終えます。見張り自体が壊れて Issue を立てた回も失敗になります。このワークフローは必須チェックではないので、失敗しても PR は止まりません
- **PR を自動で作らない理由**: GITHUB_TOKEN で作った PR では `pull_request` のワークフローが始まらず（試すと、実行は作られても承認待ち `action_required` で止まった）、必須チェックを満たすには別の起動が要ります。また、ルールセットで bot の変更には人の承認が要ります。そのため、見張りはブランチの push と Issue までにし、PR は Issue をもとに人か worker が作ります。ブランチの push に要る権限は `contents: write` だけです
- **手で使う**（`experiments/meet-speaker` で）:
  - `node upstream/watch.mjs check`: 上流の main と比べる
  - `node upstream/watch.mjs update [--accept 行の id,…]`: 変換できる変化と、確認して受け入れた行を対応表と Swift に書く
  - `node upstream/watch.mjs generate`: 対応表を手で直したあとに Swift を作り直す
  - `--from upstream/fixtures`: ネットワークの代わりに保存したファイルを読む
- **テスト** `upstream/watch.test.mjs`: `upstream/fixtures/` は上流のファイルを取ったままの写し（コミットは各 `SHA`）。差分なし、変換できる差分、変換できない差分、キーが無い／ファイルが無い、の場合を確かめます
- **ライセンス**: 写した値とファイルの出典は `THIRD_PARTY_NOTICES.md` にあります。Anarlog の `enterprise/` は商用ライセンスなので、読まず、表にも入れません（スクリプトも拒みます）

## macOS 27 での AX の許可

macOS 27.3 では、以前の「プライバシーとセキュリティ > アクセシビリティ」の一覧は、画面読み上げや音声コントロールなど Accessibility designation を持つアプリだけのものになりました。ふつうのアプリの AX の許可は、新しい「システムとアプリの保護の上書き」（System & App Protection Override）に移っています。

- `AXIsProcessTrustedWithOptions` に prompt を付けても、ダイアログは出ません。tccd のログには要求が残ります（`kTCCServiceAccessibility ... low friction entitlement: claims none`）。
- 許可するには、「システムとアプリの保護の上書き」で「+」を押し、「最近の要求」か「アプリを選択…」からアプリを足します。
- 許可は、制御できるアプリを1つずつ選べます（「常に許可」「最初に尋ねる」）。「このMac全体とすべてのアプリを制御」をオンにしなくても、Google Chrome だけを選べば足りる見込みです。
- システム設定の文言は、使用中の利用者には強い警告に見えます（「すべてのデータにアクセス」など）。製品に入れるなら、この画面への案内と、Chrome だけに絞れることの説明が要ります。Granola のように AX を使う製品も同じ画面を通ると考えられます（このマシンの Granola の entitlements に特別なものはありません）。

## ここまでの経過（2026-12-18）

1. MeetSpeaker が AX の許可を要求しても、ダイアログは出なかった（上の macOS 27 の節）。
2. オーナーが「システムとアプリの保護の上書き」で MeetSpeaker を許可し、制御できるアプリとして Google Chrome と Dia を選んだ。そのあと `AXIsProcessTrusted` は true になり、ブラウザの AX ツリーを読めた。
3. Meet の通話は Chrome ではなく Dia（`company.thebrowser.dia`、Chromium 系）で開かれていた。Chrome には AX から見えるウィンドウがなく、`AXManualAccessibility` を立てようとすると `-25205`（属性なし）が返った。Dia では `AXManualAccessibility` が通り（0）、前面タブの Web ツリー（数千ノード）が見えた。
4. このため、対象を Chrome、Dia、Arc に広げ、Meet タブが前面に出るまで最大15分待つようにした。ただし Meet タブが前面に出ないまま、オーナーの都合で中断した。この時点では Meet の AX ツリーを読めていなかった。

5. そのあと Dia で2回記録した（上の「実機の結果」）。

`./run.sh webareas` を使うと、各ブラウザのウィンドウで前面に出ている Web 領域を、ホスト名だけ（会議コードは出さない）で一覧できます。

## Mac の AX の読み取り（`Sources/MeetSpeaker/`）

| ファイル | 役割 |
|---|---|
| `AX.swift` | Chrome の AX ツリーを読む。`AXManualAccessibility`（必要なら `AXEnhancedUserInterface`）を立てて Web 部分のツリーを作らせ、Meet のページか小窓の `AXWebArea` を探して、その下を1回の IPC で属性ごとに読む |
| `Trace.swift` | 一定間隔（既定 200 ms）で読み、`trace.jsonl` に書く。10 秒ごとに全ノード、その間は変わったノードだけ。時刻は単調時計（`CLOCK_UPTIME_RAW`）と壁時計（ISO 8601 UTC）の両方 |
| `Guide.swift` | 案内パネル。「スマホに向かって6秒話す／6秒黙る」をレイアウトやウィンドウ状態を変えながら繰り返させ、いまの手順名を各行の `phase` に書く。これが正解データになる |
| `Analyze.swift` | 「話している手順のときだけある」AX の特徴（パスごとのクラス名、説明、存在）を点数順に出す。発話インジケータは +1 に近くなる。走査時間の分布とウィンドウ状態の変化も出す |
| `main.swift` | `replay` と `watch` は、読んだノードを共通の木に変えて `Meet.extract` に渡す |

読む属性は `AXRole`、`AXSubrole`、`AXTitle`、`AXDescription`、`AXValue`、`AXHelp`、`AXDOMIdentifier`、`AXDOMClassList`、位置と大きさです。Chromium は Mac で DOM の class を `AXDOMClassList` として出すので、Meet の難読化された class でもタイルの発話状態の切り替わりを見られます（カメラがオフのとき）。

## 使い方

```sh
cd experiments/meet-speaker
./build.sh                 # build.noindex/MeetSpeaker.app（kikitori と同じ選び方で安定した証明書で署名）
./run.sh check             # 許可の有無、Chrome、Meet タブのノード数と走査時間
./run.sh permit-screen --guide                 # 画面収録の許可を求める
./run.sh trace --guide --field                 # 案内つき約6分の記録 → out/<時刻>/trace.jsonl
./run.sh trace --guide --people --browser chrome   # 2つ目のブラウザから約2分（3人、カメラがオンの話者の交代）
node cdp/pip.mjs out/pip                       # Chrome の小窓をアプリと同じ経路で読めるか（Meet も音も不要、約 35 秒）
node cdp/ax-latency.mjs out/axlat enhanced     # Chrome の AX の遅れと、隠れたときの動き（Meet も音も不要）
swift run MeetSpeaker analyze out/<時刻>/trace.jsonl
swift run MeetSpeaker cues    out/<時刻>/trace.jsonl   # アプリが書くはずの speakers.jsonl
swift run MeetSpeaker replay  out/<時刻>/trace.jsonl   # extract を埋めたあと、JSON Lines で再生
./run.sh watch --seconds 60                            # アプリと同じ経路で読み、speakers.jsonl と readings.jsonl（毎回の読み取り）を書く

# OS に依存しない部分（Linux でも動く）
swift test --package-path ../../Packages/MeetingSpeakers   # 保存済みの木で規則を確かめる（Linux でも同じ）
node cdp/capture.mjs /tmp/snap                   # headless Chrome で木を取り直す（Node 22 以上）
MEET_CDP_SNAPSHOTS=/tmp/snap swift test --package-path ../../Packages/MeetingSpeakers   # 取り直した木で確かめる
```

`run.sh` は `open` 経由で起動します。端末から直接起動すると、許可が端末アプリに付くためです。`out/` と `*.jsonl` は `.gitignore` で除外しています。

`trace`、`watch`、`record-scene` は、名前を `Participant A` などに置き換えてから書きます。Meet の文言として `allowed-texts.txt` にない文字は伏せ、場所だけをログに出します。画面の画像には名前と顔が写るので、保存する機能（`--screenshots`）はなくしました（2026-12-19）。

出力の1行（`replay` と、`watch` の `readings.jsonl`。`watch` には `window` がない）:

```json
{"phase":"tile:phone-talk1","reading":{"participants":["…"],"speaking":["…"]},"t":{"mono":1234.5,"wall":"2026-12-18T01:20:00.200Z"},"walkMs":38,"window":{"chromeFront":true,"meetTabs":1,"minimized":false}}
```

`reading` が `null` の行は、Meet が見えなかった（`watch` では、信じられなかった）時刻です。

## 実機で確かめること（次回）

優先順です。1〜3 は `trace --guide --people --browser chrome`（約2分）、4 と 5 は `trace --guide --field`（約6分）で記録できます。

1. Chrome で本物の Meet の木が読めるか
2. 3人のときのタイルの見た目（青い枠が出るか）
3. タイルの親の `kssMZb` が付かない条件（上の「3人の通話」）。相手の音声に音がある間だけ使えば、カメラがオンの人にも名前を付けられるかもしれない
4. 画面共有中。共有のタイルにも `oZRSLe` が付いて、参加者に数えてしまわないか
5. ピクチャー イン ピクチャーの小窓。4人以上のときに全員のタイルが出るか。Chrome でも自動で開くか

参加者が多いとき（タイルに収まらず「ほか N 人」になる場合）は、3人以上で入れるときに別途確かめます。画面に出ていない参加者の発話は、AX でも取れない見込みです。

## AX がだめな場合: Chrome 拡張案の見積もり

Granola も代替として持っている方式です。

- **作り**: Manifest V3 の拡張。`meet.google.com/*` の content script が `MutationObserver` で参加者タイル（`data-participant-id` などの属性）と発話インジケータを見張り、変化があったときだけ `{t, participants, speaking}` を送る。送り先は kikitori が立てるローカルの口（Chrome の native messaging でアプリ同梱の小さな実行ファイルにつなぐのが素直。`localhost` の WebSocket は他のサイトからも叩けるので、使うなら合言葉が要る）
- **利点**: DOM を直接見るので、ウィンドウが背面でもタブの状態に左右されにくい（ただし背面タブは Chrome がタイマーを絞るので、`MutationObserver` で受ける作りにする）。AX の許可が要らない
- **欠点**: Meet の class 名は難読化されて頻繁に変わるので、セレクタの保守が続く。拡張のインストールと配布（Chrome Web Store か手動の読み込み）が要る。Chrome 以外（Arc などの Chromium 系は動く見込み、Safari は別物）
- **工数の見積もり**: 拡張本体と DOM のセレクタ 1〜2 日、native messaging ホストと kikitori 側の受け口 1〜2 日、Meet の UI 変更に追従する保守が月に数時間。合わせて初回 3〜4 日

## 会議フォルダへの足し方

`speakers.jsonl` と `transcript.json` の `name` として入れました。形式は [docs/meeting-folder.md](../../docs/meeting-folder.md) にあります。

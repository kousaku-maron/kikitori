# 場面: 実際の通話を再生して、名前の付き方を確かめる

Google Meet の本物の通話（Dia、3人、声は合成音声）を録ったものです。ブラウザ、画面、マイクの代わりにアプリへ流し、`transcript.json` の名前を正解と比べます。通話に入らずに、何度でも同じ条件で確かめられます。

| 場面 | 起きること | 画面だけ | アプリ全体 |
|---|---|---|---|
| `turns` | B と C と A が順に話す。カメラは全員オフ | 100 % | 100 % |
| `camera-on` | B が途中でカメラをオンにする（話している目印が消え、画面の読み取りに替わる） | 100 % | 100 % |
| `cameras` | B も C もカメラがオン。ページのあと、小窓に移る（目印がなく、画面だけで見分ける） | 100 % | 100 % |
| `together` | 途中で B と C が同時に話す | 97.5 %（違う名前 2.5 %） | 96.6 %（違う名前 2.5 %） |
| `other-tab` | A が別のタブを見て、Meet が小窓に移る。あとで戻る | 100 % | 100 % |
| `minimized` | A がウィンドウを最小化し、あとで戻す | 100 % | 100 % |
| `covered` | 別のウィンドウがページを完全に隠し、あとでどく | 100 % | 100 % |
| `small-window` | ページの横に小窓を開く。次に別のタブへ移り、小窓を閉じる（声だけが残る） | 61.3 % | 100 % |

数字は「正しい名前」が付いた文字の割合です（2026-12-23、Haas-ja-v1.5 が合成音声を文字にした結果で）。書いていない「違う名前」は 0 % で、残りは「相手」のままです。合成音声は人の声より聞き分けやすいので、本番の精度ではなく、変更で悪くなったことに気づくための値です。

画面の読み取りを外して同じ記録を流すと、`camera-on` は 64.2 %（アプリ全体 96.4 %）、`cameras` は 0 %（同 0 %）です。

## ミュートの記録

自分のマイクを入れ切りした通話の記録です（2026-12-22、Dia、主催者1人だけの通話）。音はなく、`ax.jsonl` と `mic.json` だけです。読み取ったミュートの時間を、実際に切り替えた時刻と比べます（`testRecordedSwitchesOfTheMicrophone`）。

| 記録 | 起きること |
|---|---|
| `mute-button` | 画面のボタンで 20 回切り替える |
| `mute-shortcut` | ⌘D で 20 回切り替える |
| `mute-hidden` | ミュートの前後に、別のタブへの移動と最小化で小窓に移る |
| `mute-out-of-sight` | 別のウィンドウの後ろに隠れ、小窓も閉じる |
| `mute-present` | 画面を共有しながら 20 回切り替える |
| `mute-leave` | ミュートしたまま退出する |
| `mute-english` | 英語の画面で 20 回切り替える |

ほかの人に消音される場面は、台本（`experiments/meet-speaker/scenes/mute-by-other.txt`）だけがあり、まだ録っていません。

## 流れ

```
ax.jsonl   ─ 画面が見えるか → ページか小窓か → 読み取り → 手がかり ─┐
other.m4a  ─ 声の見分け（macOS だけ）──────────────────────────────┼→ 名前の付いた行 ⇔ truth.json
haas.json  ─ 文字と単語の時刻 ────────────────────────────────────┘
```

| 実行 | 確かめる範囲 | テスト |
|---|---|---|
| `page`（Linux と macOS） | 見えるかの結果の使い方、小窓の見分け、Meet の規則、手がかり、名前付け | `Tests/SpeakerScenesTests/SceneTests.swift` |
| `voices`（macOS） | アプリ全体。`SpeakerCapture`、`speakers.jsonl`、本物のモデルでの声の見分け、清書、`transcript.json` | リポジトリ直下の `Tests/KikitoriTests/SceneReplayTests.swift` |

「正しい名前」が `scene.json` の `right` を下回るか、「違う名前」が `wrong` を上回ると失敗します。

```sh
swift test --package-path Packages/MeetingSpeakers --filter SceneTests    # 画面だけ
KIKITORI_SCENE_LINES=1 swift test --filter SceneReplayTests               # アプリ全体。行も出す
```

再生しないものもあります。ウィンドウが見えるかは、録ったときの `MeetPage.windowOnScreen` の答えを使います（計算そのものは `WindowSightTests` が確かめます）。A のマイクの側は無音です。同時に話している間は、どちらの名前でも正しいと数えます。

## ファイル

| ファイル | 中身 |
|---|---|
| `scene.json` | 説明、長さ、合格の線 |
| `ax.jsonl` | 0.2 秒ごとに、Meet のページと小窓のそれぞれについて、住所、見えているか、アクセシビリティの木。2回目からは変わったノードだけ。位置と大きさは規則が使わないので省く。`pictures` は、画面で見たマイクの印の円の中の画素（印のノードごと、変わったときだけ）。印が出ていなければ黒の1画素にする。カメラの映像の一部が入らないようにするため |
| `truth.json` | 相手側で、だれがいつ何を話したか |
| `haas.json` | 相手側の音声をモデルが文字にした結果（区間と単語の時刻）。時刻は場面の始めから |
| `mic.json` | ミュートの記録だけにある。説明、長さ、マイクを切り替えた時刻と、そのあとの状態 |
| `other.m4a` | 相手側の音声。`say` の合成音声を正解の時刻に並べたもの。マイクの音は入らない |

A はこの Mac の持ち主で、声は相手側に入りません。A が話している間は、`turns` の正解に何もありません。

## 場面を足す

1. Meet の通話に、この Mac から A、B、C の3つのウィンドウで入ります。全員のマイクとカメラを切り、B と C のウィンドウは最小化して、その小窓は閉じます（A の通話だけが見える状態にします）。A のウィンドウにはもう1つタブを開きます。

   カメラを使う場面では、次の3つも要ります。終わったら戻します。
   - 参加者パネルの自分の行の「その他の操作」で「付近のデバイスとの音声の結合を停止する」。同じ部屋の3人を Meet が1つにまとめると、マイクの印が出ません。この通話の間だけ効きます。
   - B と C の設定で「スタジオ サウンド」をオフ。スピーカーから流した小さい合成音声を雑音とみなして、2 秒ほどで消すためです。
   - MeetSpeaker に「画面収録とシステムオーディオ録音」の許可。ないと `pictures` が入りません。
2. `experiments/meet-speaker/scenes/` に台本を書きます。使える動作は下の表にあります。
   どの場面でも、録り始めるときは A、B、C のすべてのウィンドウで参加者パネルを開いておきます。記録の道具は「（あなた）」の付いた行から、そのウィンドウの人の名前を読みます。開いていなければ、録らずに止まります。
3. `experiments/meet-speaker/out/cast.json` に、だれがどのウィンドウかを書きます。名前は書きません。

   ```json
   {"meetTab": "通話のタブ名の一部", "otherTab": "もう1つのタブ名の一部", "people": {
     "A": {"window": "1490,60", "voice": "Eddy (Japanese (Japan))"},
     "B": {"window": "2760,30", "voice": "Grandpa (Japanese (Japan))"},
     "C": {"window": "2760,740", "voice": "Kyoko"}}}
   ```

   `window` はウィンドウの左上の位置です。

   名前は書き出す前に `Participant A` などへ置き換えます。だれがどの文字かは、メモリの中にしかありません。会議コードとアカウントの入る住所も消します。`allowed-texts.txt` の `[meet]` にない文字は、だれかの名前かもしれないので、中身の代わりに `[not on the list of allowed texts]` と書き、場所（役割とパス）だけをログに出します。Meet の新しい文言なら、画面で確かめて一覧に足し、録り直します。
4. 録ります。**スピーカーから小さい音が出ます。** 持ち主の同意を得てから、音量を 10〜15 % にしてください。マイクの音は保存しません。

   ```sh
   cd experiments/meet-speaker && ./build.sh && mkdir -p out/raw-turns
   open -W -n --stdout out/raw-turns/log.txt build.noindex/MeetSpeaker.app --args record-scene "$PWD/scenes/turns.txt" --cast "$PWD/out/cast.json" --out "$PWD/out/raw-turns"
   ```
5. **次の1つのコマンドで場面になります。** 先に `scripts/build-app.sh` で開発版のアプリを作り、その設定でモデルを入れておきます。

   ```sh
   ./scene.sh out/raw-turns turns
   ```

   相手側の音声を並べ、モデルで文字にし、今の結果から合格の線を決めます（「正しい名前」は 5 ポイント下、「違う名前」は 3 ポイント上）。禁止リスト（リポジトリ直下の README の「個人の情報を入れない」）の名前が残っているか、`allowed-texts.txt` にない文字があれば、場面を作らずに止まります。
6. 最後に、一覧にまだない文字（台本の文、モデルが聞き取った文、音声の SHA-256、場面の名前）が出ます。だれの名前でもないことを確かめて `allowed-texts.txt` に足し、理由をコメントに書きます。この README の表にも足します。

`Packages/MeetingCore/Tests/MeetingCoreTests/TestDataTests.swift` が、場面と fixture のすべての文字を `allowed-texts.txt` と照らし合わせます。1つでも一覧になければ失敗します。CI のログは公開なので、場所だけを出します。手元で文字を見るには次のようにします。

```sh
KIKITORI_SHOW_TEXTS=1 swift test --package-path Packages/MeetingCore --filter TestDataTests
```

| 動作 | 意味 |
|---|---|
| `note …` | 場面の説明 |
| `say B 文` | B のマイクを入れ、文を流し、切る。`say B 文 \| C 文` は同時に流す |
| `wait 3` | 3 秒待つ |
| `camera B` | B のカメラを入れ切りする |
| `mic`、`key` | A のマイクを、ボタンか ⌘D で入れ切りする |
| `muted-by B` | 主催者の B が、参加者パネルから A を消音する |
| `leave` | A が通話から退出する |
| `tab`、`back` | A が別のタブへ移る、通話のタブへ戻る |
| `minimize`、`restore` | A のウィンドウを最小化する、戻す |
| `cover`、`uncover` | A のウィンドウを別のウィンドウで完全に隠す、どける |
| `open-small`、`close-small` | 小窓をメニューから開く、閉じる |

声で名前を引き継ぐには、ページが見えている間に各人が 2 秒以上ひとりで話している必要があります。

アプリが良くなったら、`scripts/scene-limits.sh all` で合格の線を引き直します。線が下がる差分は、悪くなったという意味です。

# 場面: 実際の通話を再生して、名前の付き方を確かめる

Google Meet の本物の通話（Dia、3人）を録ったものです。ブラウザ、画面、Groq、マイクの代わりにアプリへ流し、`transcript.json` の名前を正解と比べます。通話に入らずに、何度でも同じ条件で確かめられます。

| 場面 | 起きること | 画面だけ | アプリ全体 |
|---|---|---|---|
| `turns` | B と C と A が順に話す。カメラは全員オフ | 94.7 % | 100 % |
| `camera-on` | B が途中でカメラをオンにする（話している目印が消える） | 58.8 % | 96.3 % |
| `together` | 途中で B と C が同時に話す | 91.7 %（違う名前 3.3 %） | 91.7 %（違う名前 3.3 %） |
| `other-tab` | A が別のタブを見て、Meet が小窓に移る。あとで戻る | 93.6 % | 100 % |
| `minimized` | A がウィンドウを最小化し、あとで戻す | 97.5 % | 100 % |
| `covered` | 別のウィンドウがページを完全に隠し、あとでどく | 88.8 % | 100 % |
| `small-window` | ページの横に小窓を開く。次に別のタブへ移り、小窓を閉じる（声だけが残る） | 58.7 % | 100 % |

数字は「正しい名前」が付いた文字の割合です（2026-12-18）。書いていない「違う名前」は 0 % で、残りは「相手」のままです。合成音声は人の声より聞き分けやすいので、本番の精度ではなく、変更で悪くなったことに気づくための値です。

## 流れ

```
ax.jsonl   ─ 画面が見えるか → ページか小窓か → 読み取り → 手がかり ─┐
other.m4a  ─ 声の見分け（macOS だけ）──────────────────────────────┼→ 名前の付いた行 ⇔ truth.json
groq.json  ─ 文字と単語の時刻 ────────────────────────────────────┘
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

再生しないものもあります。ウィンドウが見えるかは、録ったときの `MeetPage.isOnScreen` の答えを使います（計算そのものは `WindowSightTests` が確かめます）。A のマイクの側は無音です。同時に話している間は、どちらの名前でも正しいと数えます。

## ファイル

| ファイル | 中身 |
|---|---|
| `scene.json` | 説明、長さ、合格の線 |
| `ax.jsonl` | 0.2 秒ごとに、Meet のページと小窓のそれぞれについて、住所、見えているか、アクセシビリティの木。2回目からは変わったノードだけ。位置と大きさは規則が使わないので省く |
| `truth.json` | 相手側で、だれがいつ何を話したか |
| `groq.json` | 相手側の音声への Groq の返事（区間と単語の時刻）。時刻は場面の始めから |
| `other.m4a` | 相手側の音声。`say` の合成音声を正解の時刻に並べたもの。マイクの音は入らない |

A はこの Mac の持ち主で、声は相手側に入りません。A が話している間は、`turns` の正解に何もありません。

## 場面を足す

1. Meet の通話に、この Mac から A、B、C の3つのウィンドウで入ります。全員のマイクとカメラを切り、B と C のウィンドウは最小化して、その小窓は閉じます（A の通話だけが見える状態にします）。A のウィンドウにはもう1つタブを開きます。
2. `experiments/meet-speaker/scenes/` に台本を書きます。使える動作は下の表にあります。
3. `experiments/meet-speaker/out/cast.json` に、だれがどのウィンドウかを書きます。実名が入るので、`out/` は git に入りません。

   ```json
   {"meetTab": "通話のタブ名の一部", "otherTab": "もう1つのタブ名の一部", "people": {
     "A": {"name": "Meet に出る名前", "window": "1490,60", "voice": "Eddy (Japanese (Japan))"},
     "B": {"name": "…", "window": "2760,30", "voice": "Grandpa (Japanese (Japan))"},
     "C": {"name": "…", "window": "2760,740", "voice": "Kyoko"}}}
   ```

   `window` はウィンドウの左上の位置です。
4. 録ります。**スピーカーから小さい音が出ます。** 持ち主の同意を得てから、音量を 10〜15 % にしてください。マイクの音は保存しません。

   ```sh
   cd experiments/meet-speaker && ./build.sh && mkdir -p out/raw-turns
   open -W -n --stdout out/raw-turns/log.txt build/MeetSpeaker.app --args record-scene "$PWD/scenes/turns.txt" --cast "$PWD/out/cast.json" --out "$PWD/out/raw-turns"
   ```
5. **次の1つのコマンドで場面になります。** 先に `scripts/build-app.sh` でアプリを作り、Groq のキーを設定しておきます。

   ```sh
   ./scene.sh out/raw-turns turns
   ```

   名前を `Participant A` などに変え、会議コードと、ほかのタブの題名を消し、相手側の音声を並べ、Groq の返事を取り、今の結果から合格の線を決めます（「正しい名前」は 5 ポイント下、「違う名前」は 3 ポイント上）。実名、メールアドレス、ホームのパス、画像の住所が残っていれば止まります。
6. `out/raw-turns/texts.txt`（画面の文字の一覧）を読み、個人の情報がないことを確かめてからコミットします。この README の表にも足します。

| 動作 | 意味 |
|---|---|
| `note …` | 場面の説明 |
| `say B 文` | B のマイクを入れ、文を流し、切る。`say B 文 \| C 文` は同時に流す |
| `wait 3` | 3 秒待つ |
| `camera B` | B のカメラを入れ切りする |
| `tab`、`back` | A が別のタブへ移る、通話のタブへ戻る |
| `minimize`、`restore` | A のウィンドウを最小化する、戻す |
| `cover`、`uncover` | A のウィンドウを別のウィンドウで完全に隠す、どける |
| `open-small`、`close-small` | 小窓をメニューから開く、閉じる |

声で名前を引き継ぐには、ページが見えている間に各人が 2 秒以上ひとりで話している必要があります。

アプリが良くなったら、`scripts/scene-limits.sh all` で合格の線を引き直します。線が下がる差分は、悪くなったという意味です。

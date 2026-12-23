# テストの走らせ方

PR では、要るテストだけを Linux で走らせます。Mac の全部のテストは、main に入ったあとに走らせます。Mac の実行機は空くまで待つことがあり、PR のたびに待つと、小さな変更にも10分以上かかるためです。

| いつ | 何を | どこで | 落ちたら |
|---|---|---|---|
| PR の前（手元） | `./scripts/run-tests.py`：変更に要る組。画面、音声、許可、保存の形を変えたら `--all` も | 自分の Mac | 直してから PR を出す |
| PR | 変更に要る組のうち、アプリ以外 | Linux（`check.yml`） | マージできない（必須は `Tests (Linux)`） |
| main のコミットごとと、毎日 3:17 | 全部 | Linux と macOS 15（`main.yml`） | issue を1件開く |
| リリースの前 | そのコミットの Mac の全部。通った記録がなければ、その場で走らせる | macOS 15（`release.yml`） | 署名も公開もしない |

PR はアプリ（`Sources/`）を組み立てません。アプリの変更の失敗を PR の前に見つけるのは、手元のテストだけです。

## テストを選ぶ決まり

`scripts/select-tests.py` が、変えたファイルから組を選びます。組は、テストのある Swift の package、CLI（`cli`）、スクリプト（`scripts`）です。何を選んだかと理由を、いつも出します。

```sh
./scripts/select-tests.py                                  # 今のブランチ
echo Packages/KikitoriR2/Sources/KikitoriR2/R2Models.swift | ./scripts/select-tests.py --paths
```

- 変えたファイルの package と、それを使うすべての package を選びます。依存は `Package.swift` から読みます。テストだけの変更なら、その package だけです。
- そのファイルを読む組も選びます。コードの中に書かれたパス（`"cli/internal/auth/testdata/r2-key-rules.json"` など）から探します。**package の外のファイルを読むテストは、リポジトリの直下からのパスを1つの文字列で書いてください。**
- `Package.swift`、`Package.resolved`、`go.mod`、`.github/`、選ぶスクリプトと走らせるスクリプトが変わったら、全部です。どの package のものでもないファイルも、差分が読めないときも、全部です。
- 文書（`*.md`、`docs/`、`skills/`）だけなら、それを読む組のほかは選びません。

選び漏れは、main の全部のテストで見つかります。落ちた組が、直前のマージの差分から選ばれないものなら、issue にそう書きます。依存を見つけられなかったなら、上の決まりを直します。

## 走らせ方

`scripts/run-tests.py` は、選んだ組を組み立て、テストを1つずつ別の process で、長いものから順に並べて走らせます。待つだけのテストが、ほかを待たせません。

- macOS 15 では、Core ML のモデルを使うテストだけを1つずつ走らせます。声の見分けが、まれに Core ML の中でクラッシュするためです。5つ同時だと60回中3回、1つずつでもほかの処理で忙しいと75回中2回、静かなら60回中0回でした。1つずつにしても、なくなりません。アプリでも起きうるクラッシュなので、落ちたら流し直して済ませず、記録に出る場所を見てください。
- 走らせるはずの数と、走った数が合わなければ失敗です。XCTest は、知らない名前を渡されても「0件、失敗なし」で終わるためです。
- 終わりに、遅い順の時間、飛ばしたテストの名前と理由、組み立てとテストの時間を出します。時間は `.build/test-times.json` に残し、次の順番に使います。
- テストが音声を作る `say` の結果は `.deps/spoken/` に残し、同じ文と声なら使い回します。`say` は同時に動かすと固まるので、1つずつ呼びます。
- Go がないと、`cli` の組は失敗し、CLI を使うアプリのテストは飛びます。mise で入れているなら `mise x go@latest -- ./scripts/run-tests.py` とします。

## 新しいコードの置き場所

Mac の部品（AppKit、SwiftUI、AVFoundation、キーチェーンなど）が要らないものは、`Packages/` に置きます。そうすると PR で確かめられます。`Sources/Kikitori` に置いたものは、main に入るまで CI では確かめられません。

`Packages/MeetingCore` は、会議の保存の形、フォルダ、同期、Webhook の形、辞書、文字起こしの組み立てを持ちます。`MeetingFakes` は、テストだけに使う作り物の Mac と R2 です。

## main で落ちたとき

`main.yml` の `Report` が issue「main のテストが落ちています」を開きます。本文は、コミット、落ちたテストの名前、実行のリンクだけです。

- 開いている間に、また落ちたらコメントを足します。最新の main が全部通ったら閉じます。main が先に進んでいたら、古い実行は何もしません。
- 実行機が来なかった、ダウンロードに失敗した、など、テストが始まる前に終わったものは issue にせず、6回まで走らせ直します。GitHub は Mac を15分待って来なければ打ち切ります。人が止めたものは、走らせ直しません。
- 全部のテストが3日間一度も最後まで流れなければ、別の issue「main の全部のテストが流れていません」を開きます。

自動マージも、人の権限で予約したもの（`gh pr merge --auto`）なら、main への push として `main.yml` が動きます。workflow が `GITHUB_TOKEN` でマージすると、GitHub はほかの workflow を動かしません。そのときは毎日の実行が拾います。

手で走らせるには次のようにします。main 以外のブランチでも動き、issue には触りません。

```sh
gh workflow run main.yml --ref <ブランチ>                    # 全部
gh workflow run main.yml --ref <ブランチ> -f only=Keyboard   # 名前が合うものだけ、macOS 15 で
```

## CI で使い回すもの

| もの | 鍵 | 保存するとき |
|---|---|---|
| WebRTC AEC3 | `scripts/build-deps.sh` の中身 | 鍵が変わったあとの最初の main |
| 声のモデル | `scripts/voice-models.sha256` の中身。使うたびに SHA-256 も確かめる | 同上 |
| Mac の組み立て | コンパイラの版と、すべての `Package.swift` と `Package.resolved` | 毎日の実行が一から作ったもの |

保存できるのは main の実行だけです。PR は Mac の workflow を動かさず、GitHub も、あるブランチの保存をほかのブランチに見せません。毎日の実行とリリースの前のテストは、何も使い回さずに作ります。リリースのアプリは、いつも一から作ります。Linux の組み立ては、使い回しても速くならなかったので保存しません。

# 見た目の方向の案（第1段）

3案の見本です。画像はすべて描いた絵で、アプリの画面ではありません。名前、題名、発言は架空です。`directions-source/render.sh` で描き直せます（macOS だけで動き、アプリは使いません）。

**おすすめは A「紙」です。** 理由は最後に書きました。

## A. 紙：会議が、読みたくなる1枚のページになる

参考：Granola、Things

| | ライト | ダーク |
|---|---|---|
| 一覧 | ![](direction-a-paper/list-light.png) | ![](direction-a-paper/list-dark.png) |
| 録音中 | ![](direction-a-paper/recording-light.png) | ![](direction-a-paper/recording-dark.png) |
| 会議の詳細 | ![](direction-a-paper/detail-light.png) | ![](direction-a-paper/detail-dark.png) |
| 詳細（吹き出しを残す版） | ![](direction-a-paper/detail-bubbles-light.png) | ![](direction-a-paper/detail-bubbles-dark.png) |
| 設定（Groq） | ![](direction-a-paper/settings-light.png) | ![](direction-a-paper/settings-dark.png) |
| 設定（Haas） | ![](direction-a-paper/settings-haas-light.png) | ![](direction-a-paper/settings-haas-dark.png) |

- サイドバーをなくし、中央の1列だけにします。フォルダは題名の下に並べます。
- 題名は明朝（ヒラギノ明朝と New York）、ほかはゴシックです。色は少し暖かい黒と白で、鮮やかな色は録音の赤だけです。
- 浮くのは、下の「録音開始」だけです。録音が始まると、同じ場所が経過時間と「停止」に変わります。
- 録音中は、いま話している言葉だけを大きくします。
- 弱いところ：フォルダが10個を超えると横に並びきらず、別の見せ方が要ります。会議を行き来するには、一度一覧に戻ります。

## B. 操作盤：速く、密で、キーボードで全部できる

参考：Linear、Raycast、Superhuman

| | ライト | ダーク |
|---|---|---|
| 一覧 | ![](direction-b-console/list-light.png) | ![](direction-b-console/list-dark.png) |
| 録音中 | ![](direction-b-console/recording-light.png) | ![](direction-b-console/recording-dark.png) |
| 会議の詳細 | ![](direction-b-console/detail-light.png) | ![](direction-b-console/detail-dark.png) |
| 設定（Groq） | ![](direction-b-console/settings-light.png) | ![](direction-b-console/settings-dark.png) |
| 設定（Haas） | ![](direction-b-console/settings-haas-light.png) | ![](direction-b-console/settings-haas-dark.png) |

- 1行に1会議です。下の帯に、いまできる操作とキーを出します。
- 話している人は、色の点で見分けます。会議の情報は右の欄にまとめます。
- 角丸は 8〜12pt と、今より控えめです。
- 弱いところ：会議が少ないうちは、がらんとして見えます。道具に慣れた人向けで、ダークが主役です。

## C. 吹き出し：鮮やかな青で、親しみやすく

参考：Notion Calendar、Arc

| | ライト | ダーク |
|---|---|---|
| 一覧 | ![](direction-c-air/list-light.png) | ![](direction-c-air/list-dark.png) |
| 録音中 | ![](direction-c-air/recording-light.png) | ![](direction-c-air/recording-dark.png) |
| 会議の詳細 | ![](direction-c-air/detail-light.png) | ![](direction-c-air/detail-dark.png) |
| 設定（Groq） | ![](direction-c-air/settings-light.png) | ![](direction-c-air/settings-dark.png) |
| 設定（Haas） | ![](direction-c-air/settings-haas-light.png) | ![](direction-c-air/settings-haas-dark.png) |

- 今の吹き出しと強い角丸を残し、ウインドウの枠と自分の発言に青を使います。
- 話している人は、色の丸と頭文字で見分けます。
- 弱いところ：メッセージアプリに似て、kikitori らしさが薄くなります。黒いアイコンとも色が合いません。長い会議では、左右に目が動いて読み疲れます。

## 参考のツールが洗練されて見える理由

公式の記事と公開されている画面で確かめました。Arc と Craft の画面は今回は確かめておらず、知っている範囲で参考にしました。

1. **主役が1つで、残りは引いている。** Linear は2026年3月の見直しで、サイドバーを暗くし、アイコンを減らして小さくしました。「まだ得ていない注目を奪い合わない」という考え方です（[Linear](https://linear.app/now/behind-the-latest-design-refresh)）。
2. **線で区切らず、余白とそろえで区切る。** Linear は「構造は見せずに感じさせる」として、区切り線を減らし、線の濃さも弱めました（同じ記事）。
3. **文字の差がはっきりしている。** Things は大きな太い見出し、ふつうの太さの項目、灰色の補足の3段です（[画面](https://culturedcode.com/things/features/)）。Granola は題名だけ書体を変え、ほかは静かな書体です（[Granola](https://www.granola.ai/blog/a-new-look-for-granola)）。
4. **色は意味のあるところだけに、鮮やかに使う。** Things は白い面に、星と期限の色だけを置きます。
5. **灰色に少し温度がある。** Linear は青みのある灰色から、少し暖かい灰色へ寄せました。Granola の面も真っ白ではありません。
6. **アイコンの線の太さと角丸に、共通の決まりがある。** Raycast はアイコンを全部描き直し、両方をそろえました（[Raycast](https://www.raycast.com/blog/a-fresh-look-and-feel)）。
7. **キーをその場で教える。** Raycast は下の帯に、操作とキーを並べて出します（同じ記事）。Superhuman も、操作を探す画面にキーを添えます（[Superhuman](https://blog.superhuman.com/how-to-build-a-remarkable-command-palette/)）。

## 今の kikitori がやぼったく見えるところ

**全体**

- どの文字も太めで、大きさの差が小さく、見出しと中身の強さが同じに見えます。
- 黒いカプセルのボタンが「録音開始」「エクスポート」「オン」「中」と、どこにでもあります。いちばん大事な「録音開始」が目立ちません。
- 枠線のある大きなカードを、別の色の面に置き、さらに線で区切っています。枠が二重三重です。
- 灰色に温度がなく、色の個性もありません。ライトでは「録音開始」の赤い光が、黒いボタンのまわりで茶色くにごります。

**画面ごと**

- **一覧**：右の大きな面が、開いた直後は灰色の1文だけです。「12月17日 8:15 の会議」のような題名が並び、中身を思い出せません。ふつうの状態「完了」が全部の行に出て、代わりにフォルダ名が切れます。日付の区切りもありません。
- **会議の詳細**：自分の発言の黒い面が、相手の話より目立ちます。左右に行き来するので、長い会議を読み返しにくいです。
- **録音中**：「録音中」を、赤い点、「聞き取り中…」、停止の赤い四角の3か所で伝えています。上の帯に部品が5つ並び、主役の文字と競います。
- **清書中**：進み具合の「7/12」が左上と右上の2か所に出ます。右上は押せないボタンの形です。
- **設定**：オンとオフが、幅いっぱいの大きなボタン2つです。説明も長く、画面でいちばん目立つのが「オン」になっています。
- **最初の起動**：説明、状態、ボタンが5行分並び、いま何をすればよいかが埋もれます。キーの入力中は、題名が画面の外に出ます。
- **空の状態**：録音の初めも、一覧の右側も、広い面の真ん中に小さな灰色の文だけです。
- **エラー**：英語の詳細や番号がそのまま文に入ります。「録音は続いています」のような安心が先に来ません。

## 今の好みから変えたところ

| 今の好み | A | B | C | 変える理由 |
|---|---|---|---|---|
| 白黒が基調 | 残す（少し暖かく） | 残す（人の色の点を足す） | 変える（青） | |
| 強い角丸 | 残す | 弱める | 残す | B は行が密なので、強い角丸だと間のびします |
| 文字起こしは吹き出し | 変える（残す版もあり） | 変える | 残す | 読み返すときは、左端がそろうほうが速く目で追えるはずです（まだ試していません） |
| 「録音開始」が少し浮く | 残す（ここだけ浮く） | 弱く残す | 残す | |
| ボタンは平ら | 残す | 残す | 残す | |

## おすすめ：A「紙」

- 「会議にボットを入れず、静かに聞き取る」という kikitori の考えに、いちばん合います。白黒と、浮いた「録音開始」の好みもそのまま生きます。
- 明朝の題名は、海外のツールにはない日本語ならではの個性になります。スクリーンショット1枚で見分けがつきます。
- 部品がいちばん少ないので、細部を磨く時間を取れます。
- B からは、キーをその場で教えるところを取り入れるとよいです。`space` はもう A に入れました。

吹き出しを残したい場合は、「A の吹き出しを残す版」を選んでください。

## 見本に入っている、まだない機能

一覧の発言の1行、検索（A、B、C の虫眼鏡と ⌘F）、操作を探す画面（B の ⌘K）、B の絞り込みと右の情報の欄は、今のアプリにありません。第2段で、入れるか外すかを決めてください。最初の起動、空、エラーの見本は、方向が決まってから作ります。

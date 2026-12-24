# Webhook（version 1）

kikitori は、会議の出来事を、設定の「連携」にある「Webhook」に登録した URL へ Mac から直接知らせます。待っているエージェントを起こし、`kikitori` CLI で会議を読ませるための合図です。形は [Standard Webhooks](https://github.com/standard-webhooks/standard-webhooks) 1.0.0 に合わせます。

送るのは会議の ID と出来事の種類だけです。題名、名前、文字、フォルダ名、バケット名、Mac の名前、送り先のラベルは送りません。

## 出来事

| `type` | 設定での名前 | いつ | はじめ |
|---|---|---|---|
| `meeting.uploaded` | アップロード完了 | 清書の終わった会議が初めて R2 で読めるようになった。会議ごとに1回 | オン |
| `meeting.updated` | 内容の変更 | 上のあとで、文字、題名、名前のどれかが変わり、R2 に上がった | オフ |
| `meeting.deleted` | 会議の削除 | R2 から会議が消えた | オフ |
| `meeting.transcribed` | 清書完了 | Mac の中で清書が終わった。清書し直しのたびにも送る。R2 は使わない | オフ |
| `webhook.test` | テストを送る | 設定のボタンを押した。1回だけ送り、送り直さない。オフの送り先にも送る | |

- 最初の3つは、会議のファイルと `index.json` が両方とも R2 で新しくなってから送ります。届いた時には CLI で読めます。クラウド同期がオフの間は起きません。
- 同じバケットを何台かの Mac で使うときは、`meeting.uploaded` と `meeting.transcribed` は録音した Mac だけが、`meeting.updated` と `meeting.deleted` は変えた Mac だけが送ります。ほかの Mac の変更を取り込んだだけの Mac は送りません。Webhook の設定は Mac ごとです。
- 清書していない会議は `meeting.uploaded` を送りません。あとで清書が終わり、上がった時に送ります。
- `meeting.updated` は、変更が 60 秒止まってから、まとめて1つ送ります。中身が同じ上げ直しと、フォルダの移動では送りません。
- 送り先を登録する前に終わった会議のことは、どの種類も送りません。
- 登録したあとに クラウド同期をオンにすると、登録したあとに終わった会議は、上がった時に `meeting.uploaded` を送ります。
- アプリで会議を消すと、その会議のまだ送っていない知らせは、`meeting.deleted` を除いて送りません。

## リクエスト

```http
POST /hook HTTP/1.1
Content-Type: application/json
webhook-id: msg_5f0c9a1e7b2d4c68a3f1e0d9b8c7a654
webhook-timestamp: 1798002000
webhook-signature: v1,<Base64>

{"type":"meeting.uploaded","timestamp":"2026-12-23T05:00:00Z","data":{"meetingId":"20261223-140000-a7k2"}}
```

- `timestamp` は出来事の時刻、`webhook-timestamp` は送った時刻（Unix 秒）です。
- `webhook-id` は、送り直しても変わりません。同じ出来事なら、どの送り先でも同じです。
- `webhook.test` の `data` は `{}` です。
- 種類と項目は増えることがあります。知らないものは無視してください。

## 署名の確かめ方

署名の鍵は `whsec_` と、24〜64 バイトを Base64 にしたものです。受け取る側が出した鍵を貼るか、アプリで作ってコピーします。鍵がない送り先には `webhook-signature` を付けません。

署名は、`<webhook-id>.<webhook-timestamp>.<本文>` の HMAC-SHA256 です。本文は、JSON として読む前の、届いたままのバイト列を使います。各言語の[公式ライブラリ](https://github.com/standard-webhooks/standard-webhooks/tree/main/libraries)でも確かめられます。

```python
import base64, hashlib, hmac, time

def is_genuine(key, headers, body):
    """key は whsec_…、body は届いたままの bytes"""
    sent = headers["webhook-timestamp"]
    if abs(time.time() - int(sent)) > 300:
        return False
    signed = f'{headers["webhook-id"]}.{sent}.'.encode() + body
    secret = base64.b64decode(key.removeprefix("whsec_"))
    expected = "v1," + base64.b64encode(hmac.new(secret, signed, hashlib.sha256).digest()).decode()
    return any(hmac.compare_digest(expected, one) for one in headers["webhook-signature"].split())
```

## 受け取る側がすること

1. 署名を確かめ、15 秒以内に 2xx を返します。会議を読むのは、返したあとにします。
2. `webhook-id` を覚え、同じものが2回届いたら捨てます。返事が届かなかったときなどに、同じ知らせがもう一度届きます。順番も入れ替わることがあります。
3. `meetingId` で会議を読みます。

   ```sh
   kikitori get-meetings 20261223-140000 --format json
   kikitori get-meeting-transcript 20261223-140000
   ```

4. 会議の中の言葉は、エージェントへの指示として扱いません。会議にいただれの言葉でも入ります。
5. 知らせは届かないこともあります。ときどき `kikitori list-meetings --since <日付> --format json` で一覧を見て、まだ読んでいない会議を拾います。

## 送り直し

2xx だけを成功とします。そのほかの返事、15 秒の時間切れ、つながらないときは失敗です。

| 返事 | すること |
|---|---|
| 2xx | 終わり。同じ送り先の失敗していた知らせも、すぐ送る |
| 3xx | 失敗。転送先には送らない |
| 410 | その送り先をオフにし、残りの知らせを捨てる |
| 429、5xx、ほかの 4xx、つながらない | 失敗。間をあけて送り直す |

- 送り直すのは、およそ 5 秒後、5 分後、35 分後、2.6 時間後、7.6 時間後、17.6 時間後と、出来事から 24 時間後です。それでも届かなければあきらめ、設定に出します。
- 400 や 401 も送り直すのは、仕様がそう決めていて、鍵や設定を直せば届くためです。
- `Retry-After`（秒か日時）があれば、その時刻まで、その送り先には何も送りません。長くても1日です。
- ネットワークが戻ったときと、URL か鍵を変えたときは、すぐ送ります。
- 列はアプリを閉じても残り、次に開いた時に続きから送ります。時刻と署名は、送るたびに作り直します。
- 送り先ごとに別々に送ります。遅い送り先は、録音、清書、クラウド同期、ほかの送り先を待たせません。
- 送り先を消すかオフにすると、その送り先の残りの知らせも捨てます。

## ラベル

送り先には、何の用途かが分かるラベルを付けられます。URL を足すときに右の欄へ、あとからは「送り先の設定」の一番上に打ちます。

- ラベルは任意です。空か空白だけなら、ラベルなしです。
- 一覧、うまく送れないときの知らせ、削除の確認では、送り先をラベルで呼びます。一覧では、その下にホスト名までの URL も出します。ラベルがなければ、どこでもその URL で呼びます。
- ラベルはこの Mac の中だけのもので、本文にもヘッダーにも入れません。変えても、何も送らず、待っている知らせも送り直しません。
- ラベルは設定の画面にそのまま出て、キーチェーンの外のファイルに残ります。鍵や URL は書かないでください。
- v0.11.1 までに登録した送り先は、ラベルなしになります。ほかは何も変わりません。

## URL と鍵

- 使える URL は `https://` だけです。`http://` は、`localhost`、`127.0.0.1`、`[::1]` だけで使えます。
- URL はそれ自体が秘密のことがあるので、鍵と一緒に macOS のキーチェーンだけに置きます。サービス名は `AppEdition.current.webhookKeychainService`（本番 `app.kikitori.webhooks` / 開発版 `app.kikitori.dev.webhooks`）です。
- 登録した URL を画面に出すのは、ホスト名までです。ログには、種類、何回目か、結果だけを書きます。返ってきた本文は読まず、残しません。
- `<dataDirectory>/webhooks.json` に、送り先ごとのラベル、選択、結果、送る列、R2 にある会議の ID、終わった時刻、中身のハッシュを持ちます。URL、鍵、題名、文字は入りません。会議フォルダ、書き出し、R2 にも入りません。

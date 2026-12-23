# Cloudflare R2 同期仕様（version 1）

kikitori は、会議フォルダの軽量ファイル（JSON / Markdown / JSONL）を、ユーザー自身の Cloudflare R2 バケットを通して、同じバケットにつないだ Mac どうしで同期します。`kikitori` CLI と [skills/kikitori-r2/SKILL.md](../skills/kikitori-r2/SKILL.md) は、同じバケットを読むだけです。この文書が、書く側と読む側の約束です。

会議を録音した Mac を、その会議の「持ち主」と呼びます。音声は持ち主だけに置くので、清書し直しと音声の書き出しは持ち主でしかできません。ほかの Mac が持つのは「写し」で、音声とミュートの記録がないことだけが違います。

## バケット内の配置

```text
<bucket>/
  index.json                      会議一覧の軽量インデックス（version 1）
  folders.json                    フォルダ分け。全部の Mac で共通
  meetings/
    <id>/
      meeting.json                会議のメタデータ
      transcript.json             文字起こし（正本）
      transcript.md               人が読む写し
      speakers.jsonl              話者区間（あるときだけ）
      participants.json           通話にいた相手の名前。発言しなかった人も入る（あるときだけ）
  deleted/
    <id>.json                     消した印
```

### 上げるもの・上げないもの

- 上げるもの: `meeting.json`、`transcript.json`、`transcript.md`、`speakers.jsonl`、`participants.json`、`folders.json`、`index.json`、消した印
- 上げないもの: 音声ファイル（`*.caf`、`*.m4a`、`*.wav` 等）、`mic-state.jsonl`（ミュートの記録）、`.` で始まる一時ファイル、API キー・認証情報

設定の「辞書」（`terms.json`）と Webhook の設定も、Mac ごとのもので、上げません。

## `index.json`（version 1）

CLI の `list-meetings` / `search-meetings` / `get-meetings` が 1 回の GET で完結するための一覧です。会議のファイルから作り直せる写しなので、壊れても会議は失われません。

```json
{
  "version": 1,
  "updatedAt": "2026-12-23T06:00:00Z",
  "folders": [
    { "id": "6F1C2A3B-...", "name": "定例" }
  ],
  "macs": {
    "a7k2m9qx4r8t3w5z": "MacBook Air"
  },
  "foldersEtag": "0cc175b9c0f1b6a831c399e269772661",
  "meetings": [
    {
      "id": "20261223-140000-a7k2",
      "state": "done",
      "startedAt": "2026-12-23T05:00:00Z",
      "endedAt": "2026-12-23T05:30:00Z",
      "title": "週次定例",
      "folderId": "6F1C2A3B-...",
      "folderName": "定例",
      "participants": ["Participant A", "Participant B", "Participant C"],
      "hasTranscript": true,
      "pass": "final",
      "segmentCount": 42,
      "files": ["meeting.json", "transcript.json", "transcript.md", "speakers.jsonl", "participants.json"],
      "recordedBy": "a7k2m9qx4r8t3w5z",
      "etags": { "meeting.json": "5d41402abc4b2a76b9719d911017c592", "transcript.json": "..." }
    }
  ]
}
```

- `meetings` は `startedAt` の降順です。録音中の会議は入りません。清書し直している間は、前の内容のまま残ります。
- `participants` には、発言した人を話した順に並べ、そのあとに `participants.json` にだけいる、発言しなかった人を並べます。発言したかどうかは `transcript.json` の `name` で分かります。
- `participants.json` のない会議（古い会議、Meet ではない会議など）の `participants` は、発言した人だけです。
- `recordedBy` は録音した Mac の ID、`macs` はその ID と、画面に出す名前です。0.10 までの版が書いた会議には `recordedBy` がありません。
- `etags` は、この一覧が指すファイルの組です。値は R2 の ETag から引用符を除いたものです。**GET したファイルの ETag がこれと違えば、書いている途中です。** 組として使うときは、その会議を次の機会に回してください。0.10 までの版が書いた会議には `etags` がありません。
- `foldersEtag` は、この一覧の `folders` のもとになった `folders.json` の ETag です。
- `index.json` がない場合、CLI は `meetings/` 以下の `ListObjectsV2` にフォールバックします。`deleted/` に印のある会議は入れません。このときの参加者は `participants.json` の名前だけで、ファイルのない会議では空です。
- `recordedBy`、`macs`、`etags`、`foldersEtag` は version 1 のあとから足しました。知らない項目を無視する読み手はそのまま読めるので、`version` は上げていません。

## `folders.json`

形は [meeting-folder.md](meeting-folder.md) の `folders.json` と同じで、`"shared": true` が付きます。0.10 までの版が書くと `shared` が消えるので、ほかの Mac のフォルダを知らずに丸ごと書いたことが分かります。

## 消した印 `deleted/<id>.json`

```json
{ "version": 1, "id": "20261223-140000-a7k2", "deletedAt": "2026-12-23T06:00:00Z", "endedAt": "2026-12-23T05:30:00Z" }
```

- 題名も名前も入りません。印は消しません。
- 壊れた印、`id` の合わない印、新しい `version` の印では、何も消しません。
- `endedAt` は、消した会議の終わりの時刻です。前の版が付けた同じ ID の、別の会議を巻き込まないためにあります。前の形の ID では、`endedAt` の違う会議をこの印では消しません。片方にだけないときも、違うとみなします。
- **印がある会議は、だれも上げ直しません。** 印がないのに、一覧やファイルがないだけでは、手元の会議を消しません。

どの Mac も、消えたと知った会議を `<dataDirectory>/r2-base/deleted/<id>.json` に、1件1ファイルで覚えます。バケットをつなぎ直したり空にしたりして印がなくなっても、次の同期で書き直すので、会議は戻りません。

消したとき、ほかの Mac でも消えるかどうかは次のとおりです。

| 消したとき | 動き |
|---|---|
| 同期がオン | 印を書く。ほかの Mac からも消える |
| 同期がオフで、前に同期した会議 | 次にオンにした時に印を書く。確認の画面にもそう出す |
| 同期がオフで、一度も同期していない会議 | この Mac からだけ消える。印は書かない |

- 消したことを覚えられないとき（ディスクがいっぱいなど）は、会議を消しません。
- 印を送る前に会議のフォルダをバックアップから戻すと、削除は取りやめになります。送ったあとに戻しても、次の同期でまた消えます。残したいときは、「Finder で表示」などで別の場所に写してください。

## 書く順番

1. **条件付きで書く。** `index.json`、`folders.json`、会議のファイルは、読んだ時の ETag を `If-Match` に、まだないものは `If-None-Match: *` を付けて PUT します。412 なら読み直し、自分の変更だけを当て直して、もう一度書きます。
2. **会議のファイル、`index.json` の順に書く。** `index.json` の `etags` が新しくなった時が、変更が済んだ時です。途中で切れたら、次の同期で終わりまで書きます。
3. **消すときは、印、会議のファイル、`index.json` の順。** 会議を上げた側も、`index.json` を書いたあとで印を見直し、あれば片付けます。どちらが先でも、会議は残りません。

## 変更の合わせ方

手元を変える前に、最後に同期した時の写しを `<dataDirectory>/r2-base/` に残します。送るときに、その写し、手元、R2 の3つを比べ、手元で変えた項目だけを R2 の今の内容に当てます。写しは、送り終わったら消します。

| 項目 | 単位 |
|---|---|
| 題名 | 会議ごと |
| 話者と参加者の名前 | 人ごと。清書し直しと重なったら、新しい文字起こしに名前を付け直す |
| フォルダの名前、会議の入り先 | フォルダごと、会議ごと |

- 同じ項目を2台で変えたら、あとから R2 に届いたほうが残ります。
- 片方がフォルダを消し、もう片方が名前を変えたら、フォルダは消えます。会議は未分類になります。
- 送ったフォルダが届いたと分かる前に、ほかの Mac がそのフォルダを消したら、フォルダが戻ることがあります。届かなかった時と区別できないので、残すほうを選びます。
- 変更と削除が重なったら、会議は消えます。

## 取りに行くとき

- 起動時、アプリを前に出した時、ネットワークが戻った時と、開いている間の3分おきです。`index.json` を `If-None-Match` で確かめ、304 なら終わりです。
- 変わっていれば、`etags` が手元と違う会議だけを GET します。全部の ETag が合い、中身を読めたときだけ、手元に置いて画面に出します。
- 印のある会議は、手元からも消します。録音した Mac では音声も消えます。清書を待っている間、清書中、書き出し中なら、終わってから消します。録音は止まりません。
- 1日に1回と「今すぐ同期」では、`meetings/` と `deleted/` の一覧を取り、足りない会議と、消し残しを直します。
- 一覧の組とファイルが 10 分以上合わないままなら、書いた Mac が途中で止まったとみなし、どの Mac でも、今あるファイルに一覧を合わせます。

## R2 の値の扱い

- `<id>` は英数字と `-` だけ、64 字までです。ほかの ID は使いません。ファイル名は、上に挙げたものだけです。
- 壊れた JSON、`id` の合わない会議、大きすぎるファイル（会議のファイルは 32 MB まで）、新しい `version` は飛ばし、手元を変えません。新しい `version` の `index.json` と `folders.json` には書きません。
- 知らない項目は、書き直すときも残します。

手元のファイルも、壊れていれば送りません。空か、読めない形のファイルは、ないものとして R2 の内容に戻します。`folders.json` がないか壊れていれば、最後に同期したフォルダに戻します。アプリに読む権限のないファイルがあれば、その会議だけを飛ばし、設定の「クラウド同期」に出します。

## 0.10 までの版が混ざったとき

0.10 までの版は、手元の分だけで `index.json` と `folders.json` を丸ごと上書きします。

- ほかの Mac の会議は一覧から消えますが、新しい版のどれかが次に同期した時に戻します。CLI の一覧からは、それまで消えて見えます。
- フォルダも戻ります。ただし、0.10 までの版で消したフォルダも戻ることがあります。
- 0.10 までの版で会議を消すと、印が残りません。写しは手元に残ります。
- 0.10 までの版は印を知らないので、消した会議を上げ直すことがあります。新しい版は、それを見つけて片付け、画面には出しません。
- 0.10 までの版が書いた会議は `etags` がないので、書いている途中かどうかを確かめられません。
- 新しい版の Mac の会議を、その複製を持つ 0.10 までの版が上書きしたら、録音した Mac（`recordedBy`）だけが判断します。前に見た古い内容なら自分の内容に戻し、見たことのない内容なら変更として取り込みます。ほかの Mac は、それまで手元を変えません。
- 0.10 までの版で消して、まだ送っていなかった会議は、更新後の最初の同期で R2 から消します。その版の画面はほかの Mac のことを書いていなかったので、印は残さず、ほかの Mac の会議はそのままです。同期したことのない Mac の分は送りません。

**同じバケットを使う Mac は、全部を新しい版にしてください。**

### 新しい版にした最初の同期

- 手元の会議と R2 のファイルを ETag で比べ、同じなら上げ直さず、一覧に `recordedBy` と `etags` を足すだけです。
- 手元の会議は、この Mac が録音したものとみなします。一覧で先にほかの Mac のものになっていれば、そのままにします。
- 前の版の ID が、ほかの Mac の別の会議と同じだったときは、手元の会議の ID に Mac の符号を足し、両方を残します。

## 失敗したとき

- 変更は、送り終わるまで `<dataDirectory>/r2-sync.json` に残ります（本番は `kikitori/`、開発版は `kikitori-dev/`）。最後に見た一覧と会議の ETag も、ここにあります。
- `r2-sync.json` が壊れたら、R2 と手元を比べ直します。会議の送っていない変更と削除は `r2-base/` に残っているので、失われません。送っていなかったフォルダの削除は、取り消しになります。
- 会議フォルダだけをバックアップから戻すと、その内容が新しい変更として全部の Mac に届きます。
- 失敗したら、オンライン中は指数バックオフ（5 秒 → 15 秒 → 60 秒 → 300 秒）で送り直します。
- 別のバケットにつなぎ直したら、この Mac の会議は新しいバケットに上げ、写しは手元に残すだけです。前のバケットで最後に見た版は別に残し、戻った時に、その間に手元で変えた会議だけを変更として送ります。
- 比べるもとがないときは、文字起こしは録音した Mac のものを、題名と名前は R2 のものを残します。
- 音声だけを削除したときは、もともと音声を上げていないので、何も送りません。
- 会議のファイルと `index.json` の両方を上げ終えたあとに、登録した URL へ知らせられます（[webhooks.md](webhooks.md)）。R2 に出来事の記録は置きません。

## 認証方式（特定バケット限定の R2 API トークンのみ）

アカウント全体にアクセスできる一般の Cloudflare API トークンは使いません。アカウントの設定を読む権限も要りません。対象バケットを限定した R2 API トークンを、次の順に作ります（Cloudflare の画面の言葉は、[Cloudflare の文書](https://developers.cloudflare.com/r2/api/tokens/)のとおりです）。

1. Cloudflare の [R2 の画面](https://dash.cloudflare.com/?to=/:account/r2/overview)で、`API Tokens` の `Manage` を開く。バケットがなければ、先に `Create bucket` で作る。
2. `Create User API token` で、鍵を作る。バケットは `Apply to specific buckets only` で、使う1つだけを選ぶ。Permissions は、使う場所で違う。
   - **kikitori アプリ（読み書き）**：`Object Read & Write`
   - **`kikitori` CLI（読み取り専用）**：`Object Read only`
3. 出てきた `Access Key ID` と `Secret Access Key` を貼る。`Token value` は使わない。`Secret Access Key` は1回しか出ない。

同じ手順が、アプリの設定の「クラウド同期」（まだつないでいないときと「鍵を替える」のとき）と、端末での `kikitori auth login` に出ます。CLI の鍵とアプリの鍵は権限が違うので、別々に作ります。アプリの鍵でも CLI は動きますが、読むだけの鍵のほうが安全です。

### Endpoint URL の自動抽出

S3 Endpoint URL は、鍵ができた画面のいちばん下に、バケットなしで出ます（例: `https://<ACCOUNT_ID>.r2.cloudflarestorage.com`、`eu` / `us` / `fedramp` リージョン対応）。そのまま貼ると、アプリも CLI もバケット名を聞きます。後ろに `/<bucket>` を付けた URL なら、`Account ID`・リージョン・バケット名をそこから読み、バケット名は聞きません。

### 貼り間違い

アプリと CLI は、確かに違うと分かる値だけを、R2 に送る前に知らせます。アプリはその欄のそばに出し、CLI は、端末ならその値だけを聞き直し、パイプやオプションならエラーで止まります。

| 貼ったもの | 見分け方 |
|---|---|
| Token value | `cfut_` か `cfat_` で始まる（[トークンの形](https://developers.cloudflare.com/fundamentals/api/get-started/token-formats/)） |
| Access Key ID の欄に Secret Access Key | 16進の64文字 |
| Secret Access Key の欄に Access Key ID | 16進の32文字 |
| 途中で切れた値 | 鍵かバケット名の途中に、空白か改行がある |
| S3 Endpoint URL でないもの | URL でない、バケット名より後ろがある、`<ACCOUNT_ID>` などが例のまま、Cloudflare の画面の URL、公開用の `r2.dev` の URL |

前後の空白と改行は、黙って取ります。16進の見分けは、R2 でない S3 互換サーバーの URL が入っているときは使いません。CLI は鍵を先に聞くので、そのときは `--endpoint` を付けます。ほかの値は、R2 に確かめます。

例は `cli/internal/auth/testdata/r2-key-rules.json` にあり、アプリ（`R2KeyRulesTests`、`R2RefusalTests`）と CLI の両方のテストが読みます。決まりを変えるときは、まずこの例を変えます。

### 接続を外す

「接続を外す」は、この Mac に保存した鍵とつなぎ先を消し、同期を止めます。R2 にある会議も、この Mac にある会議も消えません。鍵そのものは Cloudflare に残るので、使わないときは Cloudflare の画面で消します。

### 接続検証

どちらも S3 互換エンドポイントへ SigV4 署名付きの要求を送り、通ったときだけ保存します。通らなければ、前に保存した鍵がそのまま残ります。

- **CLI**：`ListObjectsV2 (max-keys=1)` だけです。バケットには何も書きません。
- **アプリ**：一覧のあとに、確認用の小さなオブジェクト `kikitori-check/<毎回違う UUID>.txt` を `If-None-Match: *` 付きで書き、読み、消します。読み取り専用の鍵は、ここで断られます。中身は `kikitori` の1語だけです。

`kikitori-check/` の下は、同期も、CLI も、一覧の作り直しも見ません。途中で通信が切れて残ったものは、消してもかまいません。

R2 が 401 か 403 で断ったときは、返事の `Code` で原因を分けて出します。アプリは設定の「クラウド同期」に、同期中も同じ文を出します。CLI は `auth login`、`verify`、会議を読むコマンドのすべてで、同じ英語の文を出します。

| `Code` | 出す原因 |
|---|---|
| `AccessDenied` | 断られた操作（読む、書く、消す）の権限が鍵にない。読めないときは、バケットが違うことも含む |
| `Unauthorized`、`InvalidAccessKeyId` | 鍵が違うか、期限切れ |
| `SignatureDoesNotMatch` | Access Key ID と Secret Access Key が合わない |
| `RequestTimeTooSkewed`、`ExpiredRequest`、`RequestExpired` | その Mac やコンピューターの時計のずれ |
| そのほか | HTTP の番号と `Code` |

返事の本文は、画面にもログにも出しません。CLI は、通信できなかったときも、アカウント ID の入ったアドレスを出しません。

### CLI のインストール

Mac / Linux（WSL 含む）では、`scripts/install-cli.sh`（POSIX `sh`、SHA-256 検証付き）で `~/.local/bin/kikitori` に導入できます。

```sh
curl -fsSL https://raw.githubusercontent.com/kousaku-maron/kikitori/main/scripts/install-cli.sh | sh
```

`KIKITORI_VERSION`（例: `v0.6.0`、既定: `latest`）と `KIKITORI_INSTALL_DIR`（既定: `~/.local/bin`）で版と配置先を指定できます。Windows では GitHub Release から `kikitori-windows-amd64.exe` をダウンロードしてください。

### CLI の設定（`kikitori auth`）

接続先は、名前の付いた「プロファイル」で管理します。1つのプロファイルが、1つのバケットとその鍵です。

```sh
kikitori auth login --profile work    # 聞かれた値を入れて登録
kikitori auth list                    # 名前とバケットの一覧（鍵は出さない）
kikitori auth status --profile work   # どれを使うか、その理由、接続先
kikitori auth logout --profile work   # work だけ消す
kikitori list-meetings --profile work
```

`--profile` を省くと `default` です。`kikitori auth` は `kikitori auth login` と同じです。`auth list` と `auth status` は `--format text|json` を受け取ります。

`auth login` は、つながったときだけ保存します。書き込みは試しません。

- **端末**では、先に手順を出し、Access Key ID、Secret Access Key、S3 Endpoint URL、（URL にないときだけ）Bucket の順に聞きます。アプリと同じ順です。2つの鍵は、打っても貼っても見えません。途中で Ctrl-C を押すと、何も保存しません。
- **パイプ**では、手順を出しません。値の順は、前からの S3 Endpoint URL、（URL にないときだけ）Bucket、Access Key ID、Secret Access Key のままです。端末の順で渡すと、何も送らずに、正しい順を書いたエラーで止まります。スクリプトでは、オプションと `--secret-stdin` を使うと順を気にせずに済みます。

つないだあとの言葉は、アプリとこう対応します。

| アプリ | CLI |
|---|---|
| バケット名 | `Bucket: <名前>`、`auth list` の `BUCKET` |
| 接続済み | `Status: connected`（`auth login` と `verify`。R2 に確かめたとき） |
| （同じものなし） | `Status: set up`（`auth status` と `auth list`。値はそろっているが、R2 には確かめていない） |
| 同期できていません と、その理由 | `Error: <理由>` |

#### ファイル

`~/.config/kikitori/credentials`（`XDG_CONFIG_HOME` があれば `$XDG_CONFIG_HOME/kikitori/credentials`）です。権限はファイルが `0600`、ディレクトリが `0700` です。`--config <パス>` か `KIKITORI_CONFIG` で、別のファイルを使えます。

```ini
# 手で書いてもよい
[default]
endpoint = https://<ACCOUNT_ID>.r2.cloudflarestorage.com/meetings
access_key_id = <ACCESS_KEY_ID>
secret_access_key = <SECRET_ACCESS_KEY>

[work]
endpoint = https://<ACCOUNT_ID>.r2.cloudflarestorage.com/work-meetings
access_key_id = <ACCESS_KEY_ID>
secret_access_key = <SECRET_ACCESS_KEY>
```

- 名前に使えるのは、英数字と `-` `_` `.` です。
- `endpoint` がバケットで終わらないときだけ、`bucket = <バケット名>` を書きます。両方にあるとエラーです。
- コメントは、`#` か `;` で始まる行です。値の後ろには書けません。
- `auth login` と `auth logout` は、ほかのプロファイル、コメント、知らないキー、並びを残します。`auth logout` では、消すプロファイルの行の間と、すぐ下に続くコメントも消えます。消した鍵の写しを残さないためです。
- 壊れた行、同じ名前、同じキーは、行番号の付いたエラーです。行の中身は出しません。

#### どれを使うか

上にあるものほど優先します。

1. `--profile`
2. 環境変数の接続先と鍵（CI 用）
3. `KIKITORI_PROFILE`
4. `default`

登録していない名前はエラーで、登録済みの名前を出します。`default` には切り替えません。

環境変数は、必要なものがそろったときだけ使い、ファイルの値とは混ぜません。一部だけなら、足りない名前を出してエラーにします。0.8 までは、環境変数で一部の値だけを置き換えられました。

| 環境変数 | |
|---|---|
| `KIKITORI_R2_ENDPOINT` | バケット付きの S3 Endpoint URL |
| `KIKITORI_R2_ACCESS_KEY_ID` | Access Key ID |
| `KIKITORI_R2_SECRET_ACCESS_KEY` | Secret Access Key |
| `KIKITORI_R2_BUCKET` | URL にバケットがないとき |
| `KIKITORI_R2_ACCOUNT_ID` | URL の代わり。`KIKITORI_R2_BUCKET` も要る |
| `KIKITORI_R2_JURISDICTION` | Account ID を使うときのリージョン（`default` / `eu` / `us` / `fedramp`） |

#### 登録済みの名前にもう一度 `auth login` したとき

- 端末では、置き換えてよいかを聞きます。
- パイプやスクリプトでは、同じ値なら成功し、違う値なら止まります。置き換えるときは `--overwrite` を付けます。

#### 0.8 までの `config.json`

- `credentials` がない間は、`config.json` を `default` として読みます。
- 次に `auth login` したとき、どの名前でも、中身を `credentials` に移します。書いたファイルを読み直して確かめてから、`config.json` を消します。
- 両方あるときは `credentials` を使い、`config.json` が残っていることを標準エラー出力で知らせます。
- `config.json` しかないときの `auth logout` は、`config.json` を消します。
- `--config` か `KIKITORI_CONFIG` で古い形式のファイルを指定して `auth login` すると、同じ場所のまま新しい形式に書き直します。前の値は `default` に残ります。

### CLI の読み取りコマンド（Granola MCP 模倣）

- `kikitori list-meetings`: 会議一覧（`--range this-week|last-week|last-30-days` / `--since` / `--until` / `--folder` / `--participant` / `--limit` / `--format`）
- `kikitori get-meetings <id1> [id2 ...]`: 複数会議の軽量メタデータ取得（カンマ区切り可。生文字起こし全文は含めない）
- `kikitori get-meeting-transcript <id>`: 指定した 1 会議の生文字起こし全文取得（`--include-dropped` / `--format`）
- `kikitori search-meetings <query>`: `index.json` のみの高速メタデータ検索（題名・ID・参加者・フォルダ名。参加者には発言しなかった人も入る）
- `kikitori search-transcripts <query>`: 文字起こし本文の横断検索（`--context N` で前後発言付きスニペット、既定 1）
- `kikitori list-meeting-folders`: フォルダ一覧

旧短縮名（`folders` / `list` / `get` / `search`）は置き換えにより削除しました。

### セキュリティと開発版の分離

- macOS アプリ（`Packages/KikitoriR2`）は `URLSession` と `CryptoKit`、読み取り用 CLI（`cli/`）は Go 標準ライブラリのみ（外部依存ゼロ）で SigV4 署名を実装しています。
- macOS アプリの認証情報は macOS Keychain に保存します。サービス名は `AppEdition.current.r2KeychainService`（本番 `app.kikitori.r2` / 開発版 `app.kikitori.dev.r2`）で、本番と開発版は完全に分離されます。
- 旧バージョンの一般 Cloudflare API トークン設定が残っている場合、アプリと CLI はどちらも未接続扱いとして再設定を促します。
- トークンやシークレットはログ、`UserDefaults`、`r2-sync.json`、標準出力に一切書きません。


# Cloudflare R2 同期仕様（version 1）

kikitori は、会議フォルダ内の軽量ファイル（JSON / Markdown / JSONL）をユーザー自身の Cloudflare R2 バケットへ片道アップロード（Mac → R2）できます。別の Mac / Linux / WSL / Windows から Go 製単一バイナリの `kikitori` CLI と [skills/kikitori-r2/SKILL.md](../skills/kikitori-r2/SKILL.md) で読み取るための約束です。

## バケット内の配置

```text
<bucket>/
  index.json                      会議一覧の軽量インデックス（version 1）
  folders.json                    folders.json の写し（ないときは削除）
  meetings/
    <id>/
      meeting.json                会議のメタデータ
      transcript.json             文字起こし（正本）
      transcript.md               人が読む写し
      speakers.jsonl              話者区間（あるときだけ）
      participants.json           通話にいた相手の名前。発言しなかった人も入る（あるときだけ）
```

### 上げるもの・上げないもの

- 上げるもの: `meeting.json`、`transcript.json`、`transcript.md`、`speakers.jsonl`、`participants.json`、`folders.json`、`index.json`
- 上げないもの: 音声ファイル（`*.caf`、`*.m4a`、`*.wav` 等）、`mic-state.jsonl`（ミュートの記録）、`.` で始まる一時ファイル、API キー・認証情報

設定の「用語」の一覧（`terms.json`）も上げません。

## `index.json`（version 1）

CLI の `list-meetings` / `search-meetings` / `get-meetings` が 1 回の GET で完結するように、アプリがローカルの完了済み会議（`done` / `interrupted`）と `folders.json` から生成します。録音中・清書中の会議は含めません。

```json
{
  "version": 1,
  "updatedAt": "2026-12-20T14:00:00Z",
  "folders": [
    { "id": "6F1C2A3B-...", "name": "定例" }
  ],
  "meetings": [
    {
      "id": "20261218-102000",
      "state": "done",
      "startedAt": "2026-12-18T01:20:00Z",
      "endedAt": "2026-12-18T01:50:00Z",
      "title": "週次定例",
      "folderId": "6F1C2A3B-...",
      "folderName": "定例",
      "participants": ["Participant A", "Participant B", "Participant C"],
      "hasTranscript": true,
      "pass": "final",
      "segmentCount": 42,
      "files": ["meeting.json", "transcript.json", "transcript.md", "speakers.jsonl", "participants.json"]
    }
  ]
}
```

- `meetings` は `startedAt` の降順です。
- `participants` には、発言した人を話した順に並べ、そのあとに `participants.json` にだけいる、発言しなかった人を並べます。発言したかどうかは `transcript.json` の `name` で分かります。
- `participants.json` のない会議（古い会議、Meet ではない会議など）の `participants` は、発言した人だけです。
- `index.json` がない場合、CLI は `meetings/` 以下の `ListObjectsV2` にフォールバックします。このときの参加者は `participants.json` の名前だけで、ファイルのない会議では空です。

## 同期のタイミングと失敗時の扱い

| イベント | R2 への操作 |
|---|---|
| 録音停止・清書完了時（音声のみ保存や中断後を含む） | `meetings/<id>/` の軽量ファイルを PUT、`index.json` を更新 |
| 再清書完了時 | 同上 |
| 題名・話者名・参加者名の変更時（名前を消したときを含む） | `meetings/<id>/` の軽量ファイルを PUT、`index.json` を更新 |
| フォルダ作成・名前変更・削除・会議の移動時 | `folders.json` と `index.json` を更新 |
| 会議削除時 | `meetings/<id>/` 配下のオブジェクトを DELETE（404 は成功扱い）、`index.json` を更新 |
| 起動時・オフライン復帰時・アプリ復帰時 | 未同期キューがあれば再送 |

- 音声だけを削除したときは、もともと音声を上げていないため再アップロードしません。
- `participants.json` を上げなかった版で同期した会議は、新しい版の最初の起動で一度だけキューに入れ、次の同期で上げます。
- 送っている間に変わった会議は、キューに残して送り直します。
- 未同期キューは `<dataDirectory>/r2-sync.json` に原子的に保存します（本番は `kikitori/`、開発版は `kikitori-dev/`）。
- 同じ会議 ID に対する更新と削除は排他的にまとめます（削除が来たら未送信の更新を消し、更新が来たら削除を消す）。
- 会議のファイルと `index.json` の PUT が両方終わったあとに、登録した URL へ知らせられます（[webhooks.md](webhooks.md)）。R2 に出来事の記録は置きません。`index.json` がまだの分は、内容のハッシュと一緒に `r2-sync.json` に残し、次に上がった時に知らせます。
- 失敗したら失敗項目をキューに残し、オンライン中は指数バックオフ（5 秒 → 15 秒 → 60 秒 → 300 秒）で再送します。

## 認証方式（特定バケット限定の R2 API トークンのみ）

アカウント全体にアクセスできる一般の Cloudflare API トークンは使いません。Cloudflare ダッシュボードの **R2 → Manage R2 API Tokens** で、対象バケットを限定した R2 API トークンを発行します。

- **kikitori アプリ（macOS からの書き込み）**
  - Permissions: `Object Read & Write`
  - Specify bucket(s): `Apply to specific buckets only`（対象バケットのみ）
- **`kikitori` CLI（別 PC からの読み取り専用）**
  - Permissions: `Object Read only`
  - Specify bucket(s): `Apply to specific buckets only`（対象バケットのみ）

### Endpoint URL の自動抽出

R2 画面で発行されるバケット付き S3 Endpoint URL（例: `https://<ACCOUNT_ID>.r2.cloudflarestorage.com/<bucket>`、`eu` / `us` / `fedramp` リージョン対応）をそのまま貼り付けると、アプリも CLI も `Account ID`・リージョン・バケット名を自動で抽出します。バケットなしの URL を指定した場合は、バケット名を追加で入力できます。

接続検証はどちらも S3 互換エンドポイントへ SigV4 署名付きの `ListObjectsV2 (max-keys=1)` を送って行います。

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

`auth login` は Endpoint URL・（URL にない場合）バケット名・Access Key ID・Secret Access Key（端末では表示しない）を受け取り、接続できたときだけ保存します。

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
| `KIKITORI_R2_ENDPOINT` | バケット付きの Endpoint URL |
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

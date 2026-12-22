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

```sh
kikitori auth
```

対話式で S3 Endpoint URL・（URL にない場合）バケット名・Access Key ID・Secret Access Key（端末の伏せ字入力）を受け取り、接続検証に成功したときだけ `~/.config/kikitori/config.json` に権限 `0600`（ディレクトリ `0700`）で保存します。

- 状態確認: `kikitori auth status [--format text|json]`
- 設定削除: `kikitori auth logout`
- 環境変数（設定ファイルより優先）:
  - `KIKITORI_R2_ENDPOINT`（バケット付き可）
  - `KIKITORI_R2_ACCESS_KEY_ID`
  - `KIKITORI_R2_SECRET_ACCESS_KEY`
  - `KIKITORI_R2_BUCKET`（任意）
  - `KIKITORI_R2_ACCOUNT_ID`（任意）
  - `KIKITORI_R2_JURISDICTION`（任意: `default` | `eu` | `us` | `fedramp`）
  - `KIKITORI_CONFIG`（任意、既定: `~/.config/kikitori/config.json`）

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

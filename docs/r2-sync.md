# Cloudflare R2 同期仕様（version 1）

kikitori は、会議フォルダ内の軽量ファイル（JSON / Markdown / JSONL）をユーザー自身の Cloudflare R2 バケットへ片道アップロード（Mac → R2）できます。別の Mac や Linux PC から `kikitori-cli` と [skills/kikitori-r2/SKILL.md](../skills/kikitori-r2/SKILL.md) で読み取るための約束です。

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
```

### 上げるもの・上げないもの

- 上げるもの: `meeting.json`、`transcript.json`、`transcript.md`、`speakers.jsonl`、`folders.json`、`index.json`
- 上げないもの: 音声ファイル（`*.caf`、`*.m4a`、`*.wav` 等）、`.` で始まる一時ファイル、API キー・認証情報

## `index.json`（version 1）

CLI の `list` や `--title-only` 検索が 1 回の GET で完結するように、アプリがローカルの完了済み会議（`done` / `interrupted`）と `folders.json` から生成します。録音中・清書中の会議は含めません。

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
      "participants": ["Participant A", "Participant B"],
      "hasTranscript": true,
      "pass": "final",
      "segmentCount": 42,
      "files": ["meeting.json", "transcript.json", "transcript.md", "speakers.jsonl"]
    }
  ]
}
```

- `meetings` は `startedAt` の降順です。
- `index.json` がない場合、CLI は `meetings/` 以下の `ListObjectsV2` にフォールバックします。

## 同期のタイミングと失敗時の扱い

| イベント | R2 への操作 |
|---|---|
| 録音停止・清書完了時（音声のみ保存や中断後を含む） | `meetings/<id>/` の軽量ファイルを PUT、`index.json` を更新 |
| 再清書完了時 | 同上 |
| 題名・話者名の変更時 | `meetings/<id>/` の軽量ファイルを PUT、`index.json` を更新 |
| フォルダ作成・名前変更・削除・会議の移動時 | `folders.json` と `index.json` を更新 |
| 会議削除時 | `meetings/<id>/` 配下のオブジェクトを DELETE（404 は成功扱い）、`index.json` を更新 |
| 起動時・オフライン復帰時・アプリ復帰時 | 未同期キューがあれば再送 |

- 音声だけを削除したときは、もともと音声を上げていないため再アップロードしません。
- 未同期キューは `<dataDirectory>/r2-sync.json` に原子的に保存します（本番は `kikitori/`、開発版は `kikitori-dev/`）。
- 同じ会議 ID に対する更新と削除は排他的にまとめます（削除が来たら未送信の更新を消し、更新が来たら削除を消す）。
- 失敗したら失敗項目をキューに残し、オンライン中は指数バックオフ（5 秒 → 15 秒 → 60 秒 → 300 秒）で再送します。

## API トークン1本での自動解決と権限

Cloudflare API トークン1本から、次の順で S3 互換アクセス情報と接続先を解決します。

1. `GET https://api.cloudflare.com/client/v4/user/tokens/verify` で User API トークンの有効性と Token ID を取得します。
2. `GET https://api.cloudflare.com/client/v4/accounts?per_page=50` で Account ID とアカウント名を取得します。
   - 手順 1 が 401 等で失敗した場合（Account API トークンの可能性）、手順 2 で得た Account ID または手動入力した Account ID を使って `GET /accounts/{account_id}/tokens/verify` を試します。
3. Cloudflare R2 の仕様に基づき、S3 互換認証情報を導出します。
   - `Access Key ID` = Token ID
   - `Secret Access Key` = API トークン文字列の SHA-256（小文字 16 進文字列）
4. `GET /accounts/{account_id}/r2/buckets` でバケット一覧を取得します（権限がなければ警告を出して手動バケット名入力にフォールバック）。
5. バケットが決まっている場合は S3 互換エンドポイント（`https://<ACCOUNT_ID>.r2.cloudflarestorage.com`、EU / US / FedRAMP は各リージョンのホスト）へ SigV4 署名付きの `ListObjectsV2 (max-keys=1)` を送り、実際にデータプレーンへアクセスできるか検証します。

### 必要な Cloudflare 権限

- **kikitori アプリ（書き込み・一覧・バケット作成）**
  - User API トークン（推奨）:
    - `Account` → `Workers R2 Storage` → `Edit`
    - `Account` → `Account Settings` → `Read`（Account ID 自動取得のため推奨）
  - 上記を付けない場合や Account API トークンで `/accounts` が制限される場合は、設定画面に出る `Account ID` 欄、または詳細設定の S3 互換キー欄で指定します。
- **kikitori-cli（別 PC からの読み取り専用）**
  - User API トークン:
    - `Account` → `Workers R2 Storage` → `Read`
    - `Account` → `Account Settings` → `Read`（または `KIKITORI_R2_ACCOUNT_ID` を指定）

### セキュリティと開発版の分離

- 外部の巨大な S3 SDK は使わず、macOS 標準の `URLSession` と `CryptoKit`（Linux では `FoundationNetworking` と純 Swift の SHA-256 / HMAC-SHA256）で SigV4 署名を実装しています（`Packages/KikitoriR2`）。
- API トークンと S3 キーは macOS Keychain に保存します。サービス名は `AppEdition.current.r2KeychainService`（本番 `app.kikitori.r2` / 開発版 `app.kikitori.dev.r2`）で、本番と開発版は完全に分離されます。
- トークンやシークレットはログ、`UserDefaults`、`r2-sync.json` に一切書きません。

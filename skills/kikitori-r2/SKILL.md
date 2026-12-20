---
name: kikitori-r2
description: Fetch, list, and search kikitori meeting transcripts synced to Cloudflare R2 using the read-only Go CLI (`kikitori`). Use when asked to look up past meetings, search what was discussed, read a specific meeting transcript, or check meeting folders from another machine (macOS, Linux, WSL, or Windows).
---

# kikitori-r2

Cloudflare R2 に自動アップロードされた kikitori の会議ログ（`index.json`, `folders.json`, `meetings/<id>/meeting.json`, `transcript.json`, `transcript.md`）を、外部依存ゼロの Go 製単一バイナリ `kikitori` で取得するスキルです。音声ファイルは R2 に置かれていません。

## セットアップ（macOS / Linux / WSL / Windows 共通）

1. `kikitori` バイナリを入手します:

   - GitHub Release から OS・アーキテクチャに合ったバイナリ（`kikitori-darwin-arm64`, `kikitori-darwin-amd64`, `kikitori-linux-amd64`, `kikitori-linux-arm64`, `kikitori-windows-amd64.exe`）をダウンロードし、実行権限を付けて `PATH` に置きます（`checksums.txt` で SHA-256 を検証できます）。
   - ソースからビルドする場合（Go 1.24 以降、外部依存ゼロ）:

```sh
cd cli
CGO_ENABLED=0 go build -trimpath -o kikitori ./cmd/kikitori
```

2. **特定バケット限定の R2 API トークン**（`Object Read only` / `Apply to specific buckets only`）を発行し、`kikitori auth` で登録します:

```sh
kikitori auth
```

   - R2 画面の **バケット付き S3 Endpoint URL**（`https://<ACCOUNT_ID>.r2.cloudflarestorage.com/<bucket>`）を貼ると、Account ID とバケット名を自動抽出します（バケットなしの URL ならバケット名を追加で聞きます）。
   - Secret Access Key は端末上で伏せ字（エコーバックなし）で入力され、`ListObjectsV2 (max-keys=1)` による接続検証が通ったときだけ `~/.config/kikitori/config.json`（権限 `0600`）に保存されます。

   非対話（パイプ／フラグ）で設定する場合:

```sh
printf '%s' "$SECRET" | kikitori auth \
  --endpoint "https://<ACCOUNT_ID>.r2.cloudflarestorage.com/<bucket>" \
  --access-key-id "<ACCESS_KEY_ID>" \
  --secret-stdin
```

   環境変数で渡す場合（設定ファイルより優先）:

```sh
export KIKITORI_R2_ENDPOINT="https://<ACCOUNT_ID>.r2.cloudflarestorage.com/<bucket>"
export KIKITORI_R2_ACCESS_KEY_ID="<ACCESS_KEY_ID>"
export KIKITORI_R2_SECRET_ACCESS_KEY="<SECRET_ACCESS_KEY>"
# URL にバケットが含まれない場合のみ:
# export KIKITORI_R2_BUCKET="<BUCKET_NAME>"
```

3. 認証状態と接続を確認します:

```sh
kikitori auth status
kikitori verify
# 設定ファイルを消す場合:
# kikitori auth logout
```

## よく使うコマンド

エージェントが結果を読む場合は `--format json` を使うと安定します。人にそのまま見せる場合は `markdown` や `text` を使います。

```sh
# フォルダ一覧
kikitori folders --format json

# 会議一覧（新しい順、1回の index.json 取得で完了）
kikitori list --limit 20 --format json

# フォルダや期間で絞り込み
kikitori list --folder "定例" --since 2026-12-01 --until 2026-12-31 --format markdown

# 会議の詳細と文字起こしを取得（既定: markdown）
kikitori get 20261218-102000 --format markdown
kikitori get 20261218-102000 --format json

# 会議を横断検索（題名・話者・本文）
kikitori search "進捗" --limit 10 --format json

# 題名・参加者だけの高速検索（transcript.json を引かない）
kikitori search "定例" --title-only --format json
```

## 注意事項

- R2 の認証情報（Access Key ID / Secret Access Key）をログやチャット、ファイル出力に含めないでください。
- 旧方式の一般 Cloudflare API トークン設定は廃止されました。エラーが出た場合は `kikitori auth` で特定バケット限定の R2 API トークンを設定し直してください。
- `dropped` 付きの区間（無音・幻聴・フィラー・エコー除去）は既定で除外されます。含める場合のみ `--include-dropped` を付けます。
- `index.json` の `state` が `interrupted` の会議や、`pass` が `live` の会議は、文字起こしが未確定・部分的な可能性があります。回答するときはその旨を添えてください。
- 仕様の詳細はリポジトリの `docs/r2-sync.md` を参照してください。

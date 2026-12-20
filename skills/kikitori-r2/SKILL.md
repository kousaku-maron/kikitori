---
name: kikitori-r2
description: Fetch, list, and search kikitori meeting transcripts synced to Cloudflare R2 using the read-only kikitori-cli tool. Use when asked to look up past meetings, search what was discussed, read a specific meeting transcript, or check meeting folders from another machine (macOS or Linux).
---

# kikitori-r2

Cloudflare R2 に自動アップロードされた kikitori の会議ログ（`index.json`, `folders.json`, `meetings/<id>/meeting.json`, `transcript.json`, `transcript.md`）を、読み取り専用の `kikitori-cli` で取得するスキルです。音声ファイルは R2 に置かれていません。

## セットアップ（macOS / Linux 共通）

1. `kikitori-cli` をビルドします（外部依存ゼロ）:

```sh
swift build -c release --package-path Packages/KikitoriR2
# 生成物: Packages/KikitoriR2/.build/release/kikitori-cli
```

2. Cloudflare API トークン1本を設定します（読み取り専用権限で可）:

   - 必要な権限:
     - `Account` → `Workers R2 Storage` → `Read`
     - `Account` → `Account Settings` → `Read`（Account ID の自動取得に推奨。付けない場合は `KIKITORI_R2_ACCOUNT_ID` を指定）

   環境変数で渡す場合:

```sh
export KIKITORI_R2_TOKEN="<CLOUDFLARE_API_TOKEN>"
# 必要なら（複数アカウント・複数バケット・Account Settings: Read なしの場合）:
# export KIKITORI_R2_ACCOUNT_ID="<ACCOUNT_ID>"
# export KIKITORI_R2_BUCKET="<BUCKET_NAME>"
```

   設定ファイル `~/.config/kikitori/config.json` に置く場合（`chmod 600` 推奨）:

```json
{
  "token": "<CLOUDFLARE_API_TOKEN>",
  "bucket": "kikitori-meetings"
}
```

   S3 互換キーを直接使う場合は、`token` の代わりに `access_key_id`, `secret_access_key`, `account_id`, `bucket`（または対応する `KIKITORI_R2_*` 環境変数）を指定できます。

3. 接続を確認します:

```sh
kikitori-cli verify
```

## よく使うコマンド

エージェントが結果を読む場合は `--format json` を使うと安定します。人にそのまま見せる場合は `markdown` や `text` を使います。

```sh
# フォルダ一覧
kikitori-cli folders --format json

# 会議一覧（新しい順、1回の index.json 取得で完了）
kikitori-cli list --limit 20 --format json

# フォルダや期間で絞り込み
kikitori-cli list --folder "定例" --since 2026-12-01 --until 2026-12-31 --format markdown

# 会議の詳細と文字起こしを取得（既定: markdown）
kikitori-cli get 20261218-102000 --format markdown
kikitori-cli get 20261218-102000 --format json

# 会議を横断検索（題名・話者・本文）
kikitori-cli search "進捗" --limit 10 --format json

# 題名・参加者だけの高速検索（transcript.json を引かない）
kikitori-cli search "定例" --title-only --format json
```

## 注意事項

- API トークン・シークレットをログやチャット、ファイル出力に含めないでください。
- `dropped` 付きの区間（無音・幻聴・フィラー・エコー除去）は既定で除外されます。含める場合のみ `--include-dropped` を付けます。
- `index.json` の `state` が `interrupted` の会議や、`pass` が `live` の会議は、文字起こしが未確定・部分的な可能性があります。回答するときはその旨を添えてください。
- 仕様の詳細はリポジトリの `docs/r2-sync.md` を参照してください。

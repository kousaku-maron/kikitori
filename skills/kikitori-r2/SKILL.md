---
name: kikitori-r2
description: Fetch, list, and search kikitori meeting transcripts synced to Cloudflare R2 using the read-only Go CLI (`kikitori`) with Granola-style progressive commands. Use when asked to look up past meetings, search what was discussed, read a specific meeting transcript, or check meeting folders from another machine (macOS, Linux, WSL, or Windows).
---

# kikitori-r2

Cloudflare R2 に自動アップロードされた kikitori の会議ログ（`index.json`, `folders.json`, `meetings/<id>/meeting.json`, `transcript.json`, `transcript.md`, `participants.json`）を、外部依存ゼロの Go 製単一バイナリ `kikitori` で取得するスキルです。音声ファイルは R2 に置かれていません。

コマンド体系は Granola 公式 MCP を模倣しており、コンテキスト節約のために **軽い一覧・検索から始めて必要な会議だけ全文を取る** 使い方を基本とします。

## セットアップ（macOS / Linux / WSL / Windows 共通）

1. `kikitori` バイナリを入手します:

   - **Mac / Linux（WSL 含む）のワンライナー（推奨）** — GitHub Release から対象バイナリと `checksums.txt` を取得し、SHA-256 検証後に `~/.local/bin/kikitori` へ配置します:

```sh
curl -fsSL https://raw.githubusercontent.com/kousaku-maron/kikitori/main/scripts/install-cli.sh | sh
# 版やインストール先を指定する場合:
# curl -fsSL https://raw.githubusercontent.com/kousaku-maron/kikitori/main/scripts/install-cli.sh | KIKITORI_VERSION=v0.6.0 KIKITORI_INSTALL_DIR=/usr/local/bin sh
```

   - **Windows / 手動配置**: GitHub Release からバイナリ（`kikitori-windows-amd64.exe` 等）をダウンロードし、`checksums.txt` で SHA-256 を検証して `PATH` に置きます。
   - **ソースからビルドする場合**（Go 1.24 以降、外部依存ゼロ）:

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

## 推奨ワークフロー（段階的な取得）

エージェントが会議を調べるときは、最初から全会議の文字起こしを取らず、次の順で段階的に絞ってください。

1. **まず軽く一覧・検索する（`index.json` 1回の GET で完了）**
   - `list-meeting-folders` でフォルダ構成を確認する
   - `list-meetings`（`--range this-week|last-week|last-30-days` / `--participant` / `--folder` / `--since` / `--until`）で候補を絞る
   - `search-meetings <query>` で題名・参加者・フォルダ名を高速検索する
2. **候補の軽量メタデータをまとめて確認する**
   - `get-meetings <id1> <id2> ...`（カンマ区切り可）で生文字起こしを含めずに参加者・状態・発話数・ファイル一覧を確認する
3. **必要な会議だけ本文を検索／取得する**
   - 発言の中身から探したいときは `search-transcripts <query> --context 1`（前後コンテキスト付きスニペット）を使う
   - 対象会議が決まったら `get-meeting-transcript <id>` で全文を読む

## コマンド一覧と例

エージェントが結果を読む場合は `--format json` を使うと安定します。人にそのまま見せる場合は `markdown` や `text` を使います。

```sh
# フォルダ一覧
kikitori list-meeting-folders --format json

# 会議一覧（相対期間・参加者・フォルダで絞り込み）
kikitori list-meetings --range this-week --format json
kikitori list-meetings --range last-30-days --participant "Participant A" --folder "定例" --limit 20 --format markdown
kikitori list-meetings --since 2026-12-01 --until 2026-12-31 --format json

# 複数会議の軽量メタデータをまとめて取得（生文字起こし全文は含めない）
kikitori get-meetings 20261221-110000 20261218-102000 --format json
kikitori get-meetings 20261221-110000,20261218-102000 --format markdown

# メタデータ高速検索（題名・ID・参加者・フォルダ名。transcript.json を引かない）
kikitori search-meetings "定例" --range last-30-days --format json

# 文字起こし本文の横断検索（前後コンテキスト付きスニペット）
kikitori search-transcripts "進捗" --context 2 --limit 10 --format json
kikitori search-transcripts "R2 同期" --range last-week --context 1 --format markdown

# 特定会議の生文字起こし全文を取得（既定: markdown）
kikitori get-meeting-transcript 20261221-110000 --format markdown
kikitori get-meeting-transcript 20261221-110000 --format json
```

## 注意事項

- R2 の認証情報（Access Key ID / Secret Access Key）をログやチャット、ファイル出力に含めないでください。
- 旧コマンド名（`folders` / `list` / `get` / `search`）は廃止され、上記の Granola 模倣コマンドに置き換わっています。
- 旧方式の一般 Cloudflare API トークン設定は廃止されました。エラーが出た場合は `kikitori auth` で特定バケット限定の R2 API トークンを設定し直してください。
- `dropped` 付きの区間（無音・幻聴・フィラー・エコー除去）は既定で除外されます。含める場合のみ `--include-dropped` を付けます。
- `participants` と `--participant` には、発言しなかった参加者も入ります。発言したかどうかは `get-meeting-transcript` の話者名で確かめ、一覧に名前があるだけで発言したことにしないでください。Meet で全員が読めたとは限らず、古い会議には発言した人だけが入ります。
- `index.json` の `state` が `interrupted` の会議や、`pass` が `live` の会議は、文字起こしが未確定・部分的な可能性があります。回答するときはその旨を添えてください。
- 仕様の詳細はリポジトリの `docs/r2-sync.md` を参照してください。

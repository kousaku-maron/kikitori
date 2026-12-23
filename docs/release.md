# 更新とリリース

## 版の番号

| 項目 | 決め方 | 使うところ |
|---|---|---|
| `CFBundleShortVersionString` | 最新の `v*` タグから `v` を取ったもの（`0.2.0`） | 人に見せる番号 |
| `CFBundleVersion` | コミットの数（`git rev-list --count HEAD`） | Sparkle が新旧を比べる番号 |

どちらも `scripts/build-app.sh` がビルドのときに入れます。`Resources/Info.plist` の値は手で直しません。コミットの数は main で必ず増えるので、あとのリリースは必ず新しい版になります。開発版（`app.kikitori.dev`）は更新を確かめないので、本番に置き換わりません（README の「開発版と本番のアプリ」）。

番号は `主.副.修正` の3つです。直しだけなら修正を、機能が増えたら副を上げます。

## 更新の守り

- 更新の本体と `appcast.xml` の両方に、Sparkle の EdDSA 署名を付けます。アプリは `Info.plist` の `SUPublicEDKey` で確かめ、合わないものは展開しません。
- 秘密鍵は、オーナーの Mac のキーチェーン（アカウント名 `app.kikitori`）と、GitHub の Secrets にだけあります。
- 録音中と清書中は `UpdateGate`（`Sources/Kikitori/Updates.swift`）が更新を止めます。
- 署名の証明書と識別子 `app.kikitori` が変わらない限り、マイク、システム音声、画面収録、アクセシビリティの許可は更新のあとも残ります。

## 最初に1回だけの準備

値はチャット、Issue、PR に書きません。どれもオーナーが自分の Mac で行います。

### 1. 公証の API キー

1. App Store Connect の「ユーザとアクセス」→「統合」→「App Store Connect API」で、チームキーを「デベロッパ」の権限で作ります。
2. `.p8` ファイルをダウンロードします（1回しかできません）。Issuer ID と Key ID を控えます。
3. Mac のキーチェーンと Secrets に入れます。下の2行は、聞かれたら値を貼ります。

```sh
xcrun notarytool store-credentials kikitori --key <.p8 のファイル> --key-id <Key ID> --issuer <Issuer ID>
gh secret set NOTARY_KEY_P8 -R kousaku-maron/kikitori < <.p8 のファイル>
gh secret set NOTARY_KEY_ID -R kousaku-maron/kikitori
gh secret set NOTARY_ISSUER_ID -R kousaku-maron/kikitori
```

### 2. Developer ID の証明書

1. 「キーチェーンアクセス」の「ログイン」→「自分の証明書」で `Developer ID Application` を右クリックし、「書き出す」で `.p12` に保存します。新しいパスワードを決めて入れます。
2. Secrets に入れます。2行目は、聞かれたらそのパスワードを貼ります。
3. `.p12` のファイルを消します。

```sh
base64 -i <.p12 のファイル> | gh secret set DEVELOPER_ID_P12 -R kousaku-maron/kikitori
gh secret set DEVELOPER_ID_P12_PASSWORD -R kousaku-maron/kikitori
```

### 3. Sparkle の鍵

済んでいます（`SPARKLE_ED_PRIVATE_KEY`）。Secrets に入れ直すときは、キーチェーンから書き出し、すぐに消します。

```sh
umask 077; key="$(mktemp -d)/key"
.build/artifacts/sparkle/Sparkle/bin/generate_keys --account app.kikitori -x "$key"
gh secret set SPARKLE_ED_PRIVATE_KEY -R kousaku-maron/kikitori < "$key"; rm "$key"
```

## リリースする

1. `gh workflow run release.yml` を実行します。ビルド、署名、公証、appcast までを試し、何も公開しません。
2. main のコミットにタグを打って送ります。

   ```sh
   git switch main && git pull
   git tag v0.2.0 && git push origin v0.2.0
   ```

3. `.github/workflows/release.yml` が `kikitori.zip` と `appcast.xml` を作り、GitHub Release に載せます。公開した瞬間から、使っているアプリに届きます。

どちらの場合も、最初に、出すコミットそのものの Mac の全部のテストが通っているかを `main.yml` の記録で調べます。なければその場で走らせます（10分ほどと、Mac を待つ時間）。通らないとき、GitHub から答えがないときは、署名の前に止まります（[testing.md](testing.md)）。

Mac の実行機が15分来ないと、GitHub は job を打ち切ります。そのときは、同じタグで `release` を自動で流し直します（6回まで）。ほかの理由で止まったリリースは流し直しません。

足りない Secrets があると、ビルドの最初のステップが名前を書いて止まります。main にないコミットや、前のリリースより新しくないコミットのタグも止まります。

手元で同じものを作るには `scripts/release.sh 0.2.0` を使います。公証の準備がまだなら `KIKITORI_SKIP_NOTARIZATION=1` を付けます。できたものは `build.noindex/release/` に入り、公開はしません。

配るアプリは Apple シリコンと macOS 15 以降の Mac 用です。`generate_appcast` が、アプリの中身からこの2つを `appcast.xml` に書き（`sparkle:hardwareRequirements` と `sparkle:minimumSystemVersion`）、合わない Mac には更新が出ません。書かれていなければ `scripts/release.sh` が止まります。受け取った人は、zip を開いて `kikitori.app` を「アプリケーション」に移してから開きます。ダウンロードのフォルダに置いたままだと、macOS が読み取り専用の場所で動かすため、更新を入れられません。

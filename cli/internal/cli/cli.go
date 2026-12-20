package cli

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"strconv"
	"strings"
	"time"

	"github.com/kousaku-maron/kikitori/cli/internal/auth"
	"github.com/kousaku-maron/kikitori/cli/internal/r2"
)

const usage = `kikitori — Cloudflare R2 に同期された kikitori の会議ログを読む CLI

使い方:
  kikitori auth [--endpoint URL] [--bucket NAME] [--access-key-id ID] [--secret-access-key KEY | --secret-stdin] [--config PATH]
  kikitori auth status [--format text|json] [--config PATH]
  kikitori auth logout [--config PATH]
  kikitori verify [--format text|json] [--config PATH]
  kikitori list-meetings [--range this-week|last-week|last-30-days] [--since DATE] [--until DATE] [--folder NAME_OR_ID] [--participant NAME] [--limit N] [--format json|markdown|text] [--config PATH]
  kikitori get-meetings <id1> [id2 ...] [--format json|markdown|text] [--config PATH]
  kikitori get-meeting-transcript <id> [--include-dropped] [--format markdown|json|text] [--config PATH]
  kikitori search-meetings <query> [--range ...] [--since DATE] [--until DATE] [--folder NAME_OR_ID] [--participant NAME] [--limit N] [--format json|markdown|text] [--config PATH]
  kikitori search-transcripts <query> [--context N] [--range ...] [--since DATE] [--until DATE] [--folder NAME_OR_ID] [--participant NAME] [--limit N] [--include-dropped] [--format json|markdown|text] [--config PATH]
  kikitori list-meeting-folders [--format json|markdown|text] [--config PATH]
  kikitori version
  kikitori help

推奨ワークフロー（コンテキスト節約のため段階的に取得）:
  1. list-meetings / search-meetings / list-meeting-folders で候補を絞る（index.json 1回の GET で完了）
  2. get-meetings <id1> <id2> で軽量メタデータ（参加者・状態・発話数）を確認する
  3. 必要な会議だけ get-meeting-transcript <id> または search-transcripts <query> を呼ぶ

認証方式:
  特定バケット限定の R2 API トークン（Object Read only / Specific bucket(s) only）専用です。
  対話式で ` + "`kikitori auth`" + ` を実行すると、バケット付き S3 Endpoint URL から Account ID とバケット名を自動抽出し、
  Secret Access Key を伏せ字で入力して接続検証後に ~/.config/kikitori/config.json（権限 0600）へ保存します。

環境変数（設定ファイルより優先）:
  KIKITORI_R2_ENDPOINT           S3 Endpoint URL（バケット付き可）
  KIKITORI_R2_ACCESS_KEY_ID      R2 Access Key ID
  KIKITORI_R2_SECRET_ACCESS_KEY  R2 Secret Access Key
  KIKITORI_R2_BUCKET             （任意）URL にバケットが含まれない場合や上書き時に指定
  KIKITORI_R2_ACCOUNT_ID         （任意）Endpoint URL の代わりに指定
  KIKITORI_R2_JURISDICTION       （任意）default | eu | us | fedramp
  KIKITORI_CONFIG                （任意）設定ファイルパス（既定: ~/.config/kikitori/config.json）`

// Env bundles I/O and injectable dependencies for running the CLI and testing it.
type Env struct {
	Version    string
	Stdin      io.Reader
	Stdout     io.Writer
	Stderr     io.Writer
	Getenv     func(string) string
	HTTPClient *http.Client
	Now        func() time.Time
}

func (e *Env) normalize() {
	if e.Version == "" {
		e.Version = "dev"
	}
	if e.Stdin == nil {
		e.Stdin = os.Stdin
	}
	if e.Stdout == nil {
		e.Stdout = os.Stdout
	}
	if e.Stderr == nil {
		e.Stderr = os.Stderr
	}
	if e.Getenv == nil {
		e.Getenv = os.Getenv
	}
	if e.Now == nil {
		e.Now = time.Now
	}
}

func (e Env) newClient(cfg r2.Config) *r2.Client {
	hc := e.HTTPClient
	if hc == nil {
		hc = &http.Client{Timeout: 30 * time.Second}
	}
	return &r2.Client{
		HTTPClient: hc,
		Config:     cfg,
		Now:        e.Now,
	}
}

// Run executes the CLI command and returns a POSIX exit code.
func Run(args []string, env Env) int {
	env.normalize()
	if len(args) == 0 {
		_, _ = fmt.Fprintln(env.Stdout, usage)
		return 0
	}

	sub := args[0]
	rest := args[1:]
	switch sub {
	case "help", "-h", "--help":
		_, _ = fmt.Fprintln(env.Stdout, usage)
		return 0
	case "version", "--version":
		_, _ = fmt.Fprintf(env.Stdout, "kikitori %s\n", env.Version)
		return 0
	case "auth":
		return runAuth(rest, env)
	case "verify",
		"list-meetings",
		"get-meetings",
		"get-meeting-transcript",
		"search-meetings",
		"search-transcripts",
		"list-meeting-folders":
		return runDataCommand(sub, rest, env)
	default:
		_, _ = fmt.Fprintf(env.Stderr, "エラー: 未知のサブコマンド「%s」です。\n%s\n", sub, usage)
		return 2
	}
}

type parsedArgs struct {
	options     map[string]string
	flags       map[string]bool
	positionals []string
}

func (p parsedArgs) opt(name string) string { return p.options[name] }
func (p parsedArgs) flag(name string) bool  { return p.flags[name] }

func parseArgs(args []string, valueOpts, boolFlags map[string]bool) (parsedArgs, error) {
	p := parsedArgs{
		options: make(map[string]string),
		flags:   make(map[string]bool),
	}
	for i := 0; i < len(args); i++ {
		arg := args[i]
		if !strings.HasPrefix(arg, "--") || arg == "--" {
			if arg == "--" {
				p.positionals = append(p.positionals, args[i+1:]...)
				break
			}
			p.positionals = append(p.positionals, arg)
			continue
		}
		raw := strings.TrimPrefix(arg, "--")
		if eq := strings.IndexByte(raw, '='); eq >= 0 {
			name := raw[:eq]
			val := raw[eq+1:]
			if !valueOpts[name] {
				return p, fmt.Errorf("未知のオプション --%s です。", name)
			}
			p.options[name] = val
		} else if boolFlags[raw] {
			p.flags[raw] = true
		} else if valueOpts[raw] {
			if i+1 >= len(args) {
				return p, fmt.Errorf("オプション --%s の値がありません。", raw)
			}
			i++
			p.options[raw] = args[i]
		} else {
			return p, fmt.Errorf("未知のオプション --%s です。", raw)
		}
	}
	return p, nil
}

func resolveConfigPath(explicit string, getenv func(string) string) (string, error) {
	if s := strings.TrimSpace(explicit); s != "" {
		return s, nil
	}
	return auth.DefaultConfigPath(getenv)
}

func runAuth(args []string, env Env) int {
	if len(args) > 0 {
		switch args[0] {
		case "status":
			return runAuthStatus(args[1:], env)
		case "logout":
			return runAuthLogout(args[1:], env)
		case "help", "-h", "--help":
			_, _ = fmt.Fprintln(env.Stdout, usage)
			return 0
		}
	}

	parsed, err := parseArgs(args,
		map[string]bool{
			"endpoint":          true,
			"bucket":            true,
			"access-key-id":     true,
			"secret-access-key": true,
			"config":            true,
		},
		map[string]bool{
			"secret-stdin": true,
		},
	)
	if err != nil {
		_, _ = fmt.Fprintf(env.Stderr, "エラー: %v\n", err)
		return 2
	}
	if len(parsed.positionals) > 0 {
		_, _ = fmt.Fprintf(env.Stderr, "エラー: 未知の auth サブコマンド「%s」です（status / logout）。\n", parsed.positionals[0])
		return 2
	}

	cfgPath, err := resolveConfigPath(parsed.opt("config"), env.Getenv)
	if err != nil {
		_, _ = fmt.Fprintf(env.Stderr, "エラー: %v\n", err)
		return 1
	}

	prompter := auth.NewPrompter(env.Stdin, env.Stderr)
	endpointInput := strings.TrimSpace(parsed.opt("endpoint"))
	bucketInput := strings.TrimSpace(parsed.opt("bucket"))
	accessKeyInput := strings.TrimSpace(parsed.opt("access-key-id"))
	secretInput := strings.TrimSpace(parsed.opt("secret-access-key"))
	secretFromStdin := parsed.flag("secret-stdin")

	if endpointInput == "" {
		endpointInput, err = prompter.ReadLine("S3 Endpoint URL (例: https://<ACCOUNT_ID>.r2.cloudflarestorage.com/<bucket>): ")
		if err != nil {
			_, _ = fmt.Fprintf(env.Stderr, "エラー: %v\n", err)
			return 1
		}
	}

	ep, err := auth.ParseEndpointURL(endpointInput)
	if err != nil {
		_, _ = fmt.Fprintf(env.Stderr, "エラー: %v\n", err)
		return 1
	}

	bucket := ep.Bucket
	if bucketInput != "" {
		bucket = bucketInput
	}
	if bucket == "" {
		bucket, err = prompter.ReadLine("バケット名: ")
		if err != nil {
			_, _ = fmt.Fprintf(env.Stderr, "エラー: %v\n", err)
			return 1
		}
		if bucket == "" {
			_, _ = fmt.Fprintln(env.Stderr, "エラー: バケット名を入力してください。")
			return 1
		}
	}

	if accessKeyInput == "" {
		accessKeyInput, err = prompter.ReadLine("Access Key ID: ")
		if err != nil {
			_, _ = fmt.Fprintf(env.Stderr, "エラー: %v\n", err)
			return 1
		}
		if accessKeyInput == "" {
			_, _ = fmt.Fprintln(env.Stderr, "エラー: Access Key ID を入力してください。")
			return 1
		}
	}

	if secretInput == "" {
		if secretFromStdin {
			data, rErr := io.ReadAll(env.Stdin)
			if rErr != nil {
				_, _ = fmt.Fprintf(env.Stderr, "エラー: Secret Access Key を読み込めませんでした: %v\n", rErr)
				return 1
			}
			secretInput = strings.TrimSpace(string(data))
		} else {
			secretInput, err = prompter.ReadSecret("Secret Access Key (入力は表示されません): ")
			if err != nil {
				_, _ = fmt.Fprintf(env.Stderr, "エラー: %v\n", err)
				return 1
			}
		}
		if secretInput == "" {
			_, _ = fmt.Fprintln(env.Stderr, "エラー: Secret Access Key を入力してください。")
			return 1
		}
	}

	client := env.newClient(r2.Config{
		Endpoint:        ep.BaseEndpoint,
		Bucket:          bucket,
		AccessKeyID:     accessKeyInput,
		SecretAccessKey: secretInput,
	})
	if err := client.Verify(context.Background()); err != nil {
		_, _ = fmt.Fprintf(env.Stderr, "エラー: 接続検証に失敗したため、設定を保存しませんでした。\n%v\n", err)
		return 1
	}

	cfg := auth.Config{
		Endpoint:        ep.BaseEndpoint,
		AccountID:       ep.AccountID,
		Bucket:          bucket,
		AccessKeyID:     accessKeyInput,
		SecretAccessKey: secretInput,
		Jurisdiction:    ep.Jurisdiction,
	}
	if err := auth.Save(cfgPath, cfg); err != nil {
		_, _ = fmt.Fprintf(env.Stderr, "エラー: %v\n", err)
		return 1
	}

	_, _ = fmt.Fprintf(env.Stdout, "接続確認 OK — 設定を保存しました: %s (権限 0600)\n", cfgPath)
	_, _ = fmt.Fprintf(env.Stdout, "エンドポイント: %s\n", ep.BaseEndpoint)
	if ep.AccountID != "" {
		_, _ = fmt.Fprintf(env.Stdout, "Account ID: %s\n", ep.AccountID)
	}
	_, _ = fmt.Fprintf(env.Stdout, "バケット: %s\n", bucket)
	_, _ = fmt.Fprintf(env.Stdout, "Access Key ID: %s\n", auth.MaskKey(accessKeyInput))
	return 0
}

func runAuthStatus(args []string, env Env) int {
	parsed, err := parseArgs(args,
		map[string]bool{"format": true, "config": true},
		map[string]bool{},
	)
	if err != nil {
		_, _ = fmt.Fprintf(env.Stderr, "エラー: %v\n", err)
		return 2
	}
	format, err := parseFormat(parsed.opt("format"), "text")
	if err != nil {
		_, _ = fmt.Fprintf(env.Stderr, "エラー: %v\n", err)
		return 2
	}
	cfgPath, err := resolveConfigPath(parsed.opt("config"), env.Getenv)
	if err != nil {
		_, _ = fmt.Fprintf(env.Stderr, "エラー: %v\n", err)
		return 1
	}
	resolved, err := auth.Load(cfgPath, env.Getenv)
	if err != nil {
		_, _ = fmt.Fprintf(env.Stderr, "エラー: %v\n", err)
		return 1
	}

	configured := resolved.Validate() == nil
	var perm string
	if resolved.ConfigExists {
		perm = fmt.Sprintf("%04o", resolved.ConfigMode)
	}

	if format == "json" {
		payload := struct {
			Configured         bool   `json:"configured"`
			ConfigPath         string `json:"configPath"`
			ConfigExists       bool   `json:"configExists"`
			ConfigMode         string `json:"configMode,omitempty"`
			ConfigPermInsecure bool   `json:"configPermInsecure"`
			Endpoint           string `json:"endpoint,omitempty"`
			AccountID          string `json:"accountId,omitempty"`
			Bucket             string `json:"bucket,omitempty"`
			AccessKeyIDMasked  string `json:"accessKeyIdMasked,omitempty"`
			LegacyTokenFound   bool   `json:"legacyTokenFound"`
			Sources            struct {
				Endpoint        string `json:"endpoint,omitempty"`
				Bucket          string `json:"bucket,omitempty"`
				AccessKeyID     string `json:"accessKeyId,omitempty"`
				SecretAccessKey string `json:"secretAccessKey,omitempty"`
			} `json:"sources"`
		}{
			Configured:         configured,
			ConfigPath:         resolved.ConfigPath,
			ConfigExists:       resolved.ConfigExists,
			ConfigMode:         perm,
			ConfigPermInsecure: resolved.ConfigPermInsecure,
			Endpoint:           resolved.Endpoint,
			AccountID:          resolved.AccountID,
			Bucket:             resolved.Bucket,
			AccessKeyIDMasked:  auth.MaskKey(resolved.AccessKeyID),
			LegacyTokenFound:   resolved.LegacyTokenFound,
		}
		payload.Sources.Endpoint = resolved.SourceEndpoint
		payload.Sources.Bucket = resolved.SourceBucket
		payload.Sources.AccessKeyID = resolved.SourceAccessKeyID
		payload.Sources.SecretAccessKey = resolved.SourceSecretKey
		_, _ = fmt.Fprintln(env.Stdout, encodeJSON(payload))
		return 0
	}

	if configured {
		_, _ = fmt.Fprintln(env.Stdout, "状態: 設定済み")
	} else {
		_, _ = fmt.Fprintln(env.Stdout, "状態: 未設定")
	}
	if resolved.ConfigExists {
		_, _ = fmt.Fprintf(env.Stdout, "設定ファイル: %s (権限 %s)\n", resolved.ConfigPath, perm)
		if resolved.ConfigPermInsecure {
			_, _ = fmt.Fprintf(env.Stdout, "注意: %s の権限が広すぎます。`chmod 600` を実行してください。\n", resolved.ConfigPath)
		}
	} else {
		_, _ = fmt.Fprintf(env.Stdout, "設定ファイル: %s (未作成)\n", resolved.ConfigPath)
	}
	if resolved.LegacyTokenFound {
		_, _ = fmt.Fprintln(env.Stdout, "注意: 旧方式の Cloudflare API トークン設定が残っています。`kikitori auth` で再設定してください。")
	}
	if resolved.Endpoint != "" {
		_, _ = fmt.Fprintf(env.Stdout, "エンドポイント: %s (%s)\n", resolved.Endpoint, sourceLabel(resolved.SourceEndpoint))
	}
	if resolved.AccountID != "" {
		_, _ = fmt.Fprintf(env.Stdout, "Account ID: %s\n", resolved.AccountID)
	}
	if resolved.Bucket != "" {
		_, _ = fmt.Fprintf(env.Stdout, "バケット: %s (%s)\n", resolved.Bucket, sourceLabel(resolved.SourceBucket))
	}
	if resolved.AccessKeyID != "" {
		_, _ = fmt.Fprintf(env.Stdout, "Access Key ID: %s (%s)\n", auth.MaskKey(resolved.AccessKeyID), sourceLabel(resolved.SourceAccessKeyID))
	}
	if resolved.SecretAccessKey != "" {
		_, _ = fmt.Fprintf(env.Stdout, "Secret Access Key: 設定済み (%s)\n", sourceLabel(resolved.SourceSecretKey))
	}
	return 0
}

func sourceLabel(src string) string {
	switch src {
	case "env":
		return "環境変数"
	case "file":
		return "設定ファイル"
	default:
		return "-"
	}
}

func runAuthLogout(args []string, env Env) int {
	parsed, err := parseArgs(args,
		map[string]bool{"config": true},
		map[string]bool{},
	)
	if err != nil {
		_, _ = fmt.Fprintf(env.Stderr, "エラー: %v\n", err)
		return 2
	}
	cfgPath, err := resolveConfigPath(parsed.opt("config"), env.Getenv)
	if err != nil {
		_, _ = fmt.Fprintf(env.Stderr, "エラー: %v\n", err)
		return 1
	}
	removed, err := auth.Delete(cfgPath)
	if err != nil {
		_, _ = fmt.Fprintf(env.Stderr, "エラー: %v\n", err)
		return 1
	}
	if removed {
		_, _ = fmt.Fprintf(env.Stdout, "設定ファイルを削除しました: %s\n", cfgPath)
	} else {
		_, _ = fmt.Fprintf(env.Stdout, "設定ファイルは存在しませんでした: %s\n", cfgPath)
	}
	return 0
}

func commandOptionSpecs(sub string) (valueOpts, boolFlags map[string]bool) {
	switch sub {
	case "verify", "list-meeting-folders", "get-meetings":
		return map[string]bool{"format": true, "config": true}, map[string]bool{}
	case "get-meeting-transcript":
		return map[string]bool{"format": true, "config": true}, map[string]bool{"include-dropped": true}
	case "list-meetings", "search-meetings":
		return map[string]bool{
			"format":      true,
			"range":       true,
			"since":       true,
			"until":       true,
			"folder":      true,
			"participant": true,
			"limit":       true,
			"config":      true,
		}, map[string]bool{}
	case "search-transcripts":
		return map[string]bool{
			"format":      true,
			"range":       true,
			"since":       true,
			"until":       true,
			"folder":      true,
			"participant": true,
			"limit":       true,
			"context":     true,
			"config":      true,
		}, map[string]bool{"include-dropped": true}
	default:
		return map[string]bool{"config": true}, map[string]bool{}
	}
}

func runDataCommand(sub string, args []string, env Env) int {
	valOpts, boolFlags := commandOptionSpecs(sub)
	parsed, err := parseArgs(args, valOpts, boolFlags)
	if err != nil {
		_, _ = fmt.Fprintf(env.Stderr, "エラー: %v\n", err)
		return 2
	}

	cfgPath, err := resolveConfigPath(parsed.opt("config"), env.Getenv)
	if err != nil {
		_, _ = fmt.Fprintf(env.Stderr, "エラー: %v\n", err)
		return 1
	}
	resolved, err := auth.Load(cfgPath, env.Getenv)
	if err != nil {
		_, _ = fmt.Fprintf(env.Stderr, "エラー: %v\n", err)
		return 1
	}
	if err := resolved.Validate(); err != nil {
		_, _ = fmt.Fprintf(env.Stderr, "エラー: %v\n", err)
		return 1
	}

	client := env.newClient(r2.Config{
		Endpoint:        resolved.Endpoint,
		Bucket:          resolved.Bucket,
		AccessKeyID:     resolved.AccessKeyID,
		SecretAccessKey: resolved.SecretAccessKey,
	})
	store := r2.NewStore(client)
	ctx := context.Background()

	switch sub {
	case "verify":
		format, fErr := parseFormat(parsed.opt("format"), "text")
		if fErr != nil {
			_, _ = fmt.Fprintf(env.Stderr, "エラー: %v\n", fErr)
			return 2
		}
		if err := client.Verify(ctx); err != nil {
			_, _ = fmt.Fprintf(env.Stderr, "エラー: %v\n", err)
			return 1
		}
		_, _ = fmt.Fprintln(env.Stdout, renderVerify(resolved, format))
		return 0

	case "list-meeting-folders":
		format, fErr := parseFormat(parsed.opt("format"), "text")
		if fErr != nil {
			_, _ = fmt.Fprintf(env.Stderr, "エラー: %v\n", fErr)
			return 2
		}
		folders, err := store.ListFolders(ctx)
		if err != nil {
			_, _ = fmt.Fprintf(env.Stderr, "エラー: %v\n", err)
			return 1
		}
		_, _ = fmt.Fprintln(env.Stdout, renderFolders(folders, format))
		return 0

	case "list-meetings":
		format, fErr := parseFormat(parsed.opt("format"), "text")
		if fErr != nil {
			_, _ = fmt.Fprintf(env.Stderr, "エラー: %v\n", fErr)
			return 2
		}
		filter, pErr := parseListFilter(parsed, env.Now())
		if pErr != nil {
			_, _ = fmt.Fprintf(env.Stderr, "エラー: %v\n", pErr)
			return 2
		}
		items, err := store.ListMeetings(ctx, filter)
		if err != nil {
			_, _ = fmt.Fprintf(env.Stderr, "エラー: %v\n", err)
			return 1
		}
		_, _ = fmt.Fprintln(env.Stdout, renderList(items, format))
		return 0

	case "get-meetings":
		ids := splitMeetingIDs(parsed.positionals)
		if len(ids) == 0 {
			_, _ = fmt.Fprintln(env.Stderr, "エラー: 会議 ID を1つ以上指定してください（スペース区切りまたはカンマ区切り）。")
			return 2
		}
		format, fErr := parseFormat(parsed.opt("format"), "json")
		if fErr != nil {
			_, _ = fmt.Fprintf(env.Stderr, "エラー: %v\n", fErr)
			return 2
		}
		items, missing, err := store.GetMeetings(ctx, ids)
		if err != nil {
			_, _ = fmt.Fprintf(env.Stderr, "エラー: %v\n", err)
			return 1
		}
		if len(items) == 0 && len(missing) > 0 {
			_, _ = fmt.Fprintf(env.Stderr, "エラー: 指定された会議が見つかりません: %s\n", strings.Join(missing, ", "))
			return 1
		}
		if len(missing) > 0 {
			_, _ = fmt.Fprintf(env.Stderr, "注意: 見つからなかった会議 ID: %s\n", strings.Join(missing, ", "))
		}
		_, _ = fmt.Fprintln(env.Stdout, renderMeetingsMeta(items, format))
		return 0

	case "get-meeting-transcript":
		if len(parsed.positionals) == 0 || strings.TrimSpace(parsed.positionals[0]) == "" {
			_, _ = fmt.Fprintln(env.Stderr, "エラー: meeting-id を指定してください。")
			return 2
		}
		meetingID := parsed.positionals[0]
		format, fErr := parseFormat(parsed.opt("format"), "markdown")
		if fErr != nil {
			_, _ = fmt.Fprintf(env.Stderr, "エラー: %v\n", fErr)
			return 2
		}
		includeDropped := parsed.flag("include-dropped")
		detail, err := store.GetMeetingTranscript(ctx, meetingID, format == "markdown")
		if err != nil {
			_, _ = fmt.Fprintf(env.Stderr, "エラー: %v\n", err)
			return 1
		}
		_, _ = fmt.Fprintln(env.Stdout, renderDetail(detail, format, includeDropped))
		return 0

	case "search-meetings":
		if len(parsed.positionals) == 0 {
			_, _ = fmt.Fprintln(env.Stderr, "エラー: 検索語を指定してください。")
			return 2
		}
		query := strings.Join(parsed.positionals, " ")
		format, fErr := parseFormat(parsed.opt("format"), "text")
		if fErr != nil {
			_, _ = fmt.Fprintf(env.Stderr, "エラー: %v\n", fErr)
			return 2
		}
		filter, pErr := parseListFilter(parsed, env.Now())
		if pErr != nil {
			_, _ = fmt.Fprintf(env.Stderr, "エラー: %v\n", pErr)
			return 2
		}
		hits, err := store.SearchMeetingsMetadata(ctx, query, filter)
		if err != nil {
			_, _ = fmt.Fprintf(env.Stderr, "エラー: %v\n", err)
			return 1
		}
		_, _ = fmt.Fprintln(env.Stdout, renderMetadataSearch(hits, query, format))
		return 0

	case "search-transcripts":
		if len(parsed.positionals) == 0 {
			_, _ = fmt.Fprintln(env.Stderr, "エラー: 検索語を指定してください。")
			return 2
		}
		query := strings.Join(parsed.positionals, " ")
		format, fErr := parseFormat(parsed.opt("format"), "text")
		if fErr != nil {
			_, _ = fmt.Fprintf(env.Stderr, "エラー: %v\n", fErr)
			return 2
		}
		filter, pErr := parseListFilter(parsed, env.Now())
		if pErr != nil {
			_, _ = fmt.Fprintf(env.Stderr, "エラー: %v\n", pErr)
			return 2
		}
		contextLines := 1
		if raw := parsed.opt("context"); raw != "" {
			n, cErr := strconv.Atoi(raw)
			if cErr != nil || n < 0 {
				_, _ = fmt.Fprintln(env.Stderr, "エラー: --context は 0 以上の整数で指定してください。")
				return 2
			}
			contextLines = n
		}
		hits, err := store.SearchTranscripts(ctx, query, r2.TranscriptSearchOptions{
			ListFilter:     filter,
			ContextLines:   contextLines,
			IncludeDropped: parsed.flag("include-dropped"),
		})
		if err != nil {
			_, _ = fmt.Fprintf(env.Stderr, "エラー: %v\n", err)
			return 1
		}
		_, _ = fmt.Fprintln(env.Stdout, renderTranscriptSearch(hits, query, format))
		return 0
	}
	return 2
}

func splitMeetingIDs(positionals []string) []string {
	var ids []string
	for _, raw := range positionals {
		for _, part := range strings.Split(raw, ",") {
			if trimmed := strings.TrimSpace(part); trimmed != "" {
				ids = append(ids, trimmed)
			}
		}
	}
	return ids
}

func parseFormat(raw, def string) (string, error) {
	if raw == "" {
		return def, nil
	}
	switch strings.ToLower(raw) {
	case "text", "json", "markdown":
		return strings.ToLower(raw), nil
	default:
		return "", fmt.Errorf("未知の形式「%s」です（text / json / markdown）。", raw)
	}
}

func parseListFilter(p parsedArgs, now time.Time) (r2.ListFilter, error) {
	var f r2.ListFilter
	f.Folder = p.opt("folder")
	f.Participant = p.opt("participant")
	if raw := p.opt("range"); raw != "" {
		since, until, err := r2.ResolveRangeFilter(raw, now)
		if err != nil {
			return f, err
		}
		f.Since = &since
		f.Until = &until
	}
	if raw := p.opt("since"); raw != "" {
		t, err := r2.ParseDateFilter(raw, false)
		if err != nil {
			return f, fmt.Errorf("--since の%v", err)
		}
		f.Since = &t
	}
	if raw := p.opt("until"); raw != "" {
		t, err := r2.ParseDateFilter(raw, true)
		if err != nil {
			return f, fmt.Errorf("--until の%v", err)
		}
		f.Until = &t
	}
	if raw := p.opt("limit"); raw != "" {
		n, err := strconv.Atoi(raw)
		if err != nil || n < 0 {
			return f, fmt.Errorf("--limit は 0 以上の整数で指定してください。")
		}
		f.Limit = &n
	}
	return f, nil
}

// Rendering helpers

func renderVerify(resolved auth.Resolved, format string) string {
	if format == "json" {
		payload := struct {
			OK         bool   `json:"ok"`
			Endpoint   string `json:"endpoint"`
			AccountID  string `json:"accountId,omitempty"`
			Bucket     string `json:"bucket"`
			S3Verified bool   `json:"s3Verified"`
		}{
			OK:         true,
			Endpoint:   resolved.Endpoint,
			AccountID:  resolved.AccountID,
			Bucket:     resolved.Bucket,
			S3Verified: true,
		}
		return encodeJSON(payload)
	}
	lines := []string{
		"接続確認: OK",
		"認証方式: R2 API トークン（特定バケット限定）",
		"エンドポイント: " + resolved.Endpoint,
	}
	if resolved.AccountID != "" {
		lines = append(lines, "Account ID: "+resolved.AccountID)
	}
	lines = append(lines, "バケット: "+resolved.Bucket)
	return strings.Join(lines, "\n")
}

func renderFolders(folders []r2.Folder, format string) string {
	if format == "json" {
		if folders == nil {
			folders = []r2.Folder{}
		}
		return encodeJSON(folders)
	}
	if len(folders) == 0 {
		return "フォルダはありません。"
	}
	if format == "markdown" {
		lines := []string{
			"| フォルダ名 | ID |",
			"|---|---|",
		}
		for _, f := range folders {
			lines = append(lines, fmt.Sprintf("| %s | `%s` |", f.Name, f.ID))
		}
		return strings.Join(lines, "\n")
	}
	lines := make([]string, len(folders))
	for i, f := range folders {
		lines[i] = f.Name + "\t" + f.ID
	}
	return strings.Join(lines, "\n")
}

func renderList(items []r2.MeetingSummary, format string) string {
	if format == "json" {
		if items == nil {
			items = []r2.MeetingSummary{}
		}
		return encodeJSON(items)
	}
	if len(items) == 0 {
		return "会議はありません。"
	}
	if format == "markdown" {
		lines := []string{
			"| ID | 開始時刻 | 題名 | フォルダ | 参加者 | 状態 | 文字起こし |",
			"|---|---|---|---|---|---|---|",
		}
		for _, item := range items {
			folder := "-"
			if item.FolderName != nil && *item.FolderName != "" {
				folder = *item.FolderName
			}
			participants := "-"
			if len(item.Participants) > 0 {
				participants = strings.Join(item.Participants, "、")
			}
			transcript := "なし"
			if item.HasTranscript {
				if item.Pass != nil && *item.Pass != "" {
					transcript = *item.Pass
				} else {
					transcript = "あり"
				}
			}
			lines = append(lines, fmt.Sprintf("| %s | %s | %s | %s | %s | %s | %s |",
				item.ID, r2.FormatISO8601(item.StartedAt), item.DisplayTitle(), folder, participants, item.State, transcript))
		}
		return strings.Join(lines, "\n")
	}

	lines := make([]string, len(items))
	for i, item := range items {
		folder := ""
		if item.FolderName != nil && *item.FolderName != "" {
			folder = "[" + *item.FolderName + "] "
		}
		participants := ""
		if len(item.Participants) > 0 {
			participants = "  {" + strings.Join(item.Participants, ", ") + "}"
		}
		pass := "no-transcript"
		if item.HasTranscript {
			if item.Pass != nil && *item.Pass != "" {
				pass = *item.Pass
			} else {
				pass = "transcript"
			}
		}
		lines[i] = fmt.Sprintf("%s  %s  %s%s%s  (%s/%s)", item.ID, r2.FormatISO8601(item.StartedAt), folder, item.DisplayTitle(), participants, item.State, pass)
	}
	return strings.Join(lines, "\n")
}

func renderMeetingsMeta(items []r2.MeetingSummary, format string) string {
	if format == "json" {
		if items == nil {
			items = []r2.MeetingSummary{}
		}
		return encodeJSON(items)
	}
	if len(items) == 0 {
		return "会議はありません。"
	}
	var blocks []string
	for _, item := range items {
		folder := "-"
		if item.FolderName != nil && *item.FolderName != "" {
			folder = *item.FolderName
		}
		participants := "-"
		if len(item.Participants) > 0 {
			participants = strings.Join(item.Participants, "、")
		}
		pass := "-"
		if item.Pass != nil && *item.Pass != "" {
			pass = *item.Pass
		}
		files := "-"
		if len(item.Files) > 0 {
			files = strings.Join(item.Files, ", ")
		}
		if format == "markdown" {
			lines := []string{
				fmt.Sprintf("## %s (`%s`)", item.DisplayTitle(), item.ID),
				"- 開始: " + r2.FormatISO8601(item.StartedAt),
			}
			if item.EndedAt != nil {
				lines = append(lines, "- 終了: "+r2.FormatISO8601(*item.EndedAt))
			}
			lines = append(lines,
				"- 状態: "+item.State,
				"- フォルダ: "+folder,
				"- 参加者: "+participants,
				fmt.Sprintf("- 文字起こし: %v (pass: %s, 発話数: %d)", item.HasTranscript, pass, item.SegmentCount),
				"- ファイル: "+files,
			)
			blocks = append(blocks, strings.Join(lines, "\n"))
		} else {
			lines := []string{
				fmt.Sprintf("%s (%s)", item.DisplayTitle(), item.ID),
				"  開始: " + r2.FormatISO8601(item.StartedAt),
			}
			if item.EndedAt != nil {
				lines = append(lines, "  終了: "+r2.FormatISO8601(*item.EndedAt))
			}
			lines = append(lines,
				"  状態: "+item.State,
				"  フォルダ: "+folder,
				"  参加者: "+participants,
				fmt.Sprintf("  文字起こし: %v (pass: %s, 発話数: %d)", item.HasTranscript, pass, item.SegmentCount),
				"  ファイル: "+files,
			)
			blocks = append(blocks, strings.Join(lines, "\n"))
		}
	}
	if format == "markdown" {
		return strings.Join(blocks, "\n\n")
	}
	return strings.Join(blocks, "\n")
}

func renderDetail(detail r2.MeetingDetail, format string, includeDropped bool) string {
	switch format {
	case "json":
		out := detail
		if !includeDropped && out.Transcript != nil {
			t := *out.Transcript
			t.Segments = t.VisibleSegments()
			out.Transcript = &t
		}
		return encodeJSON(out)

	case "markdown":
		if !includeDropped && detail.Markdown != nil && strings.TrimSpace(*detail.Markdown) != "" {
			return strings.TrimRight(*detail.Markdown, "\r\n")
		}
		lines := []string{"# " + detail.Record.DisplayTitle()}
		lines = append(lines, "- ID: "+detail.Record.ID)
		lines = append(lines, "- 開始: "+r2.FormatISO8601(detail.Record.StartedAt))
		if detail.Record.EndedAt != nil {
			lines = append(lines, "- 終了: "+r2.FormatISO8601(*detail.Record.EndedAt))
		}
		if detail.Summary != nil && detail.Summary.FolderName != nil && *detail.Summary.FolderName != "" {
			lines = append(lines, "- フォルダ: "+*detail.Summary.FolderName)
		}
		lines = append(lines, "")
		if detail.Transcript != nil {
			segs := detail.Transcript.Segments
			if !includeDropped {
				segs = detail.Transcript.VisibleSegments()
			}
			if len(segs) == 0 {
				lines = append(lines, "（発言がありません）")
			} else {
				for _, seg := range segs {
					dropped := ""
					if seg.Dropped != nil && *seg.Dropped != "" {
						dropped = " [dropped:" + *seg.Dropped + "]"
					}
					lines = append(lines, fmt.Sprintf("**%s** (%s)%s: %s", seg.SpeakerDisplayName(), r2.FormatTimestamp(seg.Start), dropped, seg.Text))
					lines = append(lines, "")
				}
			}
		} else {
			lines = append(lines, "（文字起こしがありません）")
		}
		return strings.TrimRight(strings.Join(lines, "\n"), "\n")

	default: // text
		lines := []string{fmt.Sprintf("%s (%s)", detail.Record.DisplayTitle(), detail.Record.ID)}
		if detail.Transcript != nil {
			segs := detail.Transcript.Segments
			if !includeDropped {
				segs = detail.Transcript.VisibleSegments()
			}
			for _, seg := range segs {
				lines = append(lines, fmt.Sprintf("[%s] %s: %s", r2.FormatTimestamp(seg.Start), seg.SpeakerDisplayName(), seg.Text))
			}
		} else {
			lines = append(lines, "（文字起こしがありません）")
		}
		return strings.Join(lines, "\n")
	}
}

func renderMetadataSearch(hits []r2.MetadataSearchHit, query, format string) string {
	if format == "json" {
		if hits == nil {
			hits = []r2.MetadataSearchHit{}
		}
		return encodeJSON(hits)
	}
	if len(hits) == 0 {
		return fmt.Sprintf("「%s」に一致する会議はありません。", query)
	}
	if format == "markdown" {
		lines := []string{
			"| ID | 開始時刻 | 題名 | フォルダ | 参加者 | 一致項目 |",
			"|---|---|---|---|---|---|",
		}
		for _, h := range hits {
			folder := "-"
			if h.FolderName != nil && *h.FolderName != "" {
				folder = *h.FolderName
			}
			participants := "-"
			if len(h.Participants) > 0 {
				participants = strings.Join(h.Participants, "、")
			}
			lines = append(lines, fmt.Sprintf("| %s | %s | %s | %s | %s | %s |",
				h.ID, r2.FormatISO8601(h.StartedAt), h.DisplayTitle(), folder, participants, strings.Join(h.MatchedFields, ", ")))
		}
		return strings.Join(lines, "\n")
	}
	lines := make([]string, len(hits))
	for i, h := range hits {
		folder := ""
		if h.FolderName != nil && *h.FolderName != "" {
			folder = "[" + *h.FolderName + "] "
		}
		lines[i] = fmt.Sprintf("%s  %s  %s%s  (match: %s)", h.ID, r2.FormatISO8601(h.StartedAt), folder, h.DisplayTitle(), strings.Join(h.MatchedFields, ","))
	}
	return strings.Join(lines, "\n")
}

func renderTranscriptSearch(hits []r2.TranscriptSearchHit, query, format string) string {
	if format == "json" {
		if hits == nil {
			hits = []r2.TranscriptSearchHit{}
		}
		return encodeJSON(hits)
	}
	if len(hits) == 0 {
		return fmt.Sprintf("「%s」に一致する発言はありません。", query)
	}
	if format == "markdown" {
		var lines []string
		for _, hit := range hits {
			title := hit.MeetingID
			if hit.Title != nil && *hit.Title != "" {
				title = *hit.Title
			}
			lines = append(lines, fmt.Sprintf("## %s (`%s`, %d 件一致)", title, hit.MeetingID, hit.MatchCount))
			for idx, snippet := range hit.Snippets {
				if idx > 0 {
					lines = append(lines, "---")
				}
				for _, seg := range snippet.Segments {
					prefix := "  "
					if seg.Match {
						prefix = "> "
					}
					dropped := ""
					if seg.Dropped != nil && *seg.Dropped != "" {
						dropped = " [dropped:" + *seg.Dropped + "]"
					}
					lines = append(lines, fmt.Sprintf("%s[%s] **%s**%s: %s", prefix, r2.FormatTimestamp(seg.Start), seg.Speaker, dropped, seg.Text))
				}
			}
			lines = append(lines, "")
		}
		return strings.TrimRight(strings.Join(lines, "\n"), "\n")
	}

	var lines []string
	for _, hit := range hits {
		folder := ""
		if hit.FolderName != nil && *hit.FolderName != "" {
			folder = "[" + *hit.FolderName + "] "
		}
		title := hit.MeetingID
		if hit.Title != nil && *hit.Title != "" {
			title = *hit.Title
		}
		lines = append(lines, fmt.Sprintf("%s  %s%s (%d 件一致)", hit.MeetingID, folder, title, hit.MatchCount))
		for idx, snippet := range hit.Snippets {
			if idx > 0 {
				lines = append(lines, "  ---")
			}
			for _, seg := range snippet.Segments {
				marker := "  "
				if seg.Match {
					marker = "* "
				}
				lines = append(lines, fmt.Sprintf("  %s[%s] %s: %s", marker, r2.FormatTimestamp(seg.Start), seg.Speaker, seg.Text))
			}
		}
	}
	return strings.Join(lines, "\n")
}

func encodeJSON(v any) string {
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	enc.SetIndent("", "  ")
	if err := enc.Encode(v); err != nil {
		return "{}"
	}
	return strings.TrimRight(buf.String(), "\n")
}

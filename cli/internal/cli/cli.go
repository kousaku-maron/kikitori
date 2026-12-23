package cli

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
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

const usage = `kikitori reads the meetings that the kikitori app syncs to Cloudflare R2.

Usage:
  kikitori auth login [--profile NAME] [--endpoint URL] [--bucket NAME] [--access-key-id ID] [--secret-access-key KEY | --secret-stdin] [--overwrite]
  kikitori auth list [--format text|json]
  kikitori auth status [--profile NAME] [--format text|json]
  kikitori auth logout [--profile NAME]
  kikitori verify [--format text|json]
  kikitori list-meetings [FILTERS] [--format text|json|markdown]
  kikitori get-meetings <id1> [id2 ...] [--format json|markdown|text]
  kikitori get-meeting-transcript <id> [--include-dropped] [--format markdown|json|text]
  kikitori search-meetings <query> [FILTERS] [--format text|json|markdown]
  kikitori search-transcripts <query> [--context N] [--include-dropped] [FILTERS] [--format text|json|markdown]
  kikitori list-meeting-folders [--format text|json|markdown]
  kikitori version
  kikitori help

FILTERS:
  --range this-week|last-week|last-30-days   --since DATE   --until DATE
  --folder NAME_OR_ID   --participant NAME   --limit N

Every command that reads meetings, and verify, also takes:
  --profile NAME   Use this saved profile
  --config PATH    Use this credentials file (the auth commands take it too)

Start small, and read a whole transcript only when you need it:
  1. Find meetings with list-meetings, search-meetings, or list-meeting-folders.
  2. Check who was there with get-meetings <id1> <id2>.
  3. Read one with get-meeting-transcript <id>, or find words with search-transcripts <query>.

Profiles:
  A profile is one bucket and its key. ` + "`kikitori auth login --profile NAME`" + ` shows how to create an R2
  API token with "Object Read only" for that bucket, and asks for its values. The profile is saved
  only after R2 accepts it.
  Without --profile, the name is "default". ` + "`kikitori auth`" + ` is the same as ` + "`kikitori auth login`" + `.

  Profiles are in ~/.config/kikitori/credentials (mode 0600), which you can edit:
    [work]
    endpoint = https://<ACCOUNT_ID>.r2.cloudflarestorage.com/<BUCKET>
    access_key_id = ...
    secret_access_key = ...

Which one is used, first match wins:
  1. --profile NAME
  2. The KIKITORI_R2_... variables. Set all that are needed. They are never mixed with a profile.
  3. KIKITORI_PROFILE
  4. The profile "default"

Environment variables:
  KIKITORI_R2_ENDPOINT           S3 Endpoint URL that ends with the bucket
  KIKITORI_R2_ACCESS_KEY_ID      Access Key ID
  KIKITORI_R2_SECRET_ACCESS_KEY  Secret Access Key
  KIKITORI_R2_BUCKET             Bucket, when the URL has none
  KIKITORI_R2_ACCOUNT_ID         Account ID, instead of the URL
  KIKITORI_R2_JURISDICTION       With the account ID: default, eu, us, or fedramp
  KIKITORI_PROFILE               Name of the profile to use
  KIKITORI_CONFIG                Path of the credentials file`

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

// fail prints what went wrong, and returns the exit code.
func (e Env) fail(code int, format string, args ...any) int {
	_, _ = fmt.Fprintf(e.Stderr, "Error: "+format+"\n", args...)
	return code
}

func (e Env) print(format string, args ...any) {
	_, _ = fmt.Fprintf(e.Stdout, format+"\n", args...)
}

// note prints something the user should know. It goes to stderr, so that JSON stays JSON.
func (e Env) note(format string, args ...any) {
	_, _ = fmt.Fprintf(e.Stderr, "Note: "+format+"\n", args...)
}

func (e Env) newClient(conn auth.Connection) *r2.Client {
	hc := e.HTTPClient
	if hc == nil {
		hc = &http.Client{Timeout: 30 * time.Second}
	}
	return &r2.Client{
		HTTPClient: hc,
		Config: r2.Config{
			Endpoint:        conn.Endpoint,
			Bucket:          conn.Bucket,
			AccessKeyID:     conn.AccessKeyID,
			SecretAccessKey: conn.SecretAccessKey,
		},
		Now: e.Now,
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
		return env.fail(2, "unknown command %q. Run `kikitori help` to see the commands", sub)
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
				return p, fmt.Errorf("unknown option --%s. Run `kikitori help` to see the options", name)
			}
			p.options[name] = val
		} else if boolFlags[raw] {
			p.flags[raw] = true
		} else if valueOpts[raw] {
			if i+1 >= len(args) {
				return p, fmt.Errorf("--%s needs a value", raw)
			}
			i++
			p.options[raw] = args[i]
		} else {
			return p, fmt.Errorf("unknown option --%s. Run `kikitori help` to see the options", raw)
		}
	}
	return p, nil
}

func commandOptionSpecs(sub string) (valueOpts, boolFlags map[string]bool) {
	names := []string{"format", "profile", "config"}
	boolFlags = map[string]bool{}
	switch sub {
	case "list-meetings", "search-meetings", "search-transcripts":
		names = append(names, "range", "since", "until", "folder", "participant", "limit")
	}
	switch sub {
	case "search-transcripts":
		names = append(names, "context")
		boolFlags["include-dropped"] = true
	case "get-meeting-transcript":
		boolFlags["include-dropped"] = true
	}
	valueOpts = make(map[string]bool, len(names))
	for _, name := range names {
		valueOpts[name] = true
	}
	return valueOpts, boolFlags
}

func runDataCommand(sub string, args []string, env Env) int {
	valOpts, boolFlags := commandOptionSpecs(sub)
	parsed, err := parseArgs(args, valOpts, boolFlags)
	if err != nil {
		return env.fail(2, "%v", err)
	}

	resolved, err := resolve(parsed, env)
	if err != nil {
		return env.fail(1, "%v", err)
	}
	if err := resolved.Validate(); err != nil {
		return env.fail(1, "%v", err)
	}
	client := env.newClient(resolved.Connection)
	store := r2.NewStore(client)
	ctx := context.Background()

	switch sub {
	case "verify":
		format, fErr := parseFormat(parsed.opt("format"), "text")
		if fErr != nil {
			return env.fail(2, "%v", fErr)
		}
		if err := client.Verify(ctx); err != nil {
			return env.fail(1, "%v", err)
		}
		_, _ = fmt.Fprintln(env.Stdout, renderVerify(resolved, format))
		return 0

	case "list-meeting-folders":
		format, fErr := parseFormat(parsed.opt("format"), "text")
		if fErr != nil {
			return env.fail(2, "%v", fErr)
		}
		folders, err := store.ListFolders(ctx)
		if err != nil {
			return env.fail(1, "%v", err)
		}
		_, _ = fmt.Fprintln(env.Stdout, renderFolders(folders, format))
		return 0

	case "list-meetings":
		format, fErr := parseFormat(parsed.opt("format"), "text")
		if fErr != nil {
			return env.fail(2, "%v", fErr)
		}
		filter, pErr := parseListFilter(parsed, env.Now())
		if pErr != nil {
			return env.fail(2, "%v", pErr)
		}
		items, err := store.ListMeetings(ctx, filter)
		if err != nil {
			return env.fail(1, "%v", err)
		}
		_, _ = fmt.Fprintln(env.Stdout, renderList(items, format))
		return 0

	case "get-meetings":
		ids := splitMeetingIDs(parsed.positionals)
		if len(ids) == 0 {
			return env.fail(2, "give one or more meeting IDs, separated by spaces or commas")
		}
		format, fErr := parseFormat(parsed.opt("format"), "json")
		if fErr != nil {
			return env.fail(2, "%v", fErr)
		}
		items, missing, err := store.GetMeetings(ctx, ids)
		if err != nil {
			return env.fail(1, "%v", err)
		}
		if len(items) == 0 && len(missing) > 0 {
			return env.fail(1, "no such meeting: %s. Find the IDs with `kikitori list-meetings`", strings.Join(missing, ", "))
		}
		if len(missing) > 0 {
			env.note("no such meeting: %s", strings.Join(missing, ", "))
		}
		_, _ = fmt.Fprintln(env.Stdout, renderMeetingsMeta(items, format))
		return 0

	case "get-meeting-transcript":
		if len(parsed.positionals) == 0 || strings.TrimSpace(parsed.positionals[0]) == "" {
			return env.fail(2, "give a meeting ID. Find it with `kikitori list-meetings`")
		}
		meetingID := parsed.positionals[0]
		format, fErr := parseFormat(parsed.opt("format"), "markdown")
		if fErr != nil {
			return env.fail(2, "%v", fErr)
		}
		includeDropped := parsed.flag("include-dropped")
		detail, err := store.GetMeetingTranscript(ctx, meetingID, format == "markdown")
		if err != nil {
			return env.fail(1, "%v", err)
		}
		_, _ = fmt.Fprintln(env.Stdout, renderDetail(detail, format, includeDropped))
		return 0

	case "search-meetings":
		if len(parsed.positionals) == 0 {
			return env.fail(2, "give the words to search for")
		}
		query := strings.Join(parsed.positionals, " ")
		format, fErr := parseFormat(parsed.opt("format"), "text")
		if fErr != nil {
			return env.fail(2, "%v", fErr)
		}
		filter, pErr := parseListFilter(parsed, env.Now())
		if pErr != nil {
			return env.fail(2, "%v", pErr)
		}
		hits, err := store.SearchMeetingsMetadata(ctx, query, filter)
		if err != nil {
			return env.fail(1, "%v", err)
		}
		_, _ = fmt.Fprintln(env.Stdout, renderMetadataSearch(hits, query, format))
		return 0

	case "search-transcripts":
		if len(parsed.positionals) == 0 {
			return env.fail(2, "give the words to search for")
		}
		query := strings.Join(parsed.positionals, " ")
		format, fErr := parseFormat(parsed.opt("format"), "text")
		if fErr != nil {
			return env.fail(2, "%v", fErr)
		}
		filter, pErr := parseListFilter(parsed, env.Now())
		if pErr != nil {
			return env.fail(2, "%v", pErr)
		}
		contextLines := 1
		if raw := parsed.opt("context"); raw != "" {
			n, cErr := strconv.Atoi(raw)
			if cErr != nil || n < 0 {
				return env.fail(2, "--context must be 0 or a larger whole number")
			}
			contextLines = n
		}
		hits, err := store.SearchTranscripts(ctx, query, r2.TranscriptSearchOptions{
			ListFilter:     filter,
			ContextLines:   contextLines,
			IncludeDropped: parsed.flag("include-dropped"),
		})
		if err != nil {
			return env.fail(1, "%v", err)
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
		return "", fmt.Errorf("unknown --format %q. Use text, json, or markdown", raw)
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
			return f, fmt.Errorf("--since: %w", err)
		}
		f.Since = &t
	}
	if raw := p.opt("until"); raw != "" {
		t, err := r2.ParseDateFilter(raw, true)
		if err != nil {
			return f, fmt.Errorf("--until: %w", err)
		}
		f.Until = &t
	}
	if raw := p.opt("limit"); raw != "" {
		n, err := strconv.Atoi(raw)
		if err != nil || n < 0 {
			return f, errors.New("--limit must be 0 or a larger whole number")
		}
		f.Limit = &n
	}
	return f, nil
}

// Rendering helpers

func renderVerify(resolved auth.Resolved, format string) string {
	if format == "json" {
		payload := struct {
			OK            bool        `json:"ok"`
			Endpoint      string      `json:"endpoint"`
			AccountID     string      `json:"accountId,omitempty"`
			Bucket        string      `json:"bucket"`
			S3Verified    bool        `json:"s3Verified"`
			Profile       string      `json:"profile,omitempty"`
			ProfileSource auth.Reason `json:"profileSource"`
		}{
			OK:            true,
			Endpoint:      resolved.Endpoint,
			AccountID:     resolved.AccountID,
			Bucket:        resolved.Bucket,
			S3Verified:    true,
			Profile:       resolved.Profile,
			ProfileSource: resolved.Reason,
		}
		return encodeJSON(payload)
	}
	return strings.Join(append([]string{"Bucket: " + resolved.Bucket, "Status: connected", profileLine(resolved)}, serverLines(resolved.Connection)...), "\n")
}

func renderFolders(folders []r2.Folder, format string) string {
	if format == "json" {
		if folders == nil {
			folders = []r2.Folder{}
		}
		return encodeJSON(folders)
	}
	if len(folders) == 0 {
		return "No folders."
	}
	if format == "markdown" {
		lines := []string{
			"| Folder | ID |",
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
		return "No meetings."
	}
	if format == "markdown" {
		lines := []string{
			"| ID | Started | Title | Folder | Participants | State | Transcript |",
			"|---|---|---|---|---|---|---|",
		}
		for _, item := range items {
			folder := "-"
			if item.FolderName != nil && *item.FolderName != "" {
				folder = *item.FolderName
			}
			participants := "-"
			if len(item.Participants) > 0 {
				participants = strings.Join(item.Participants, ", ")
			}
			transcript := "no"
			if item.HasTranscript {
				if item.Pass != nil && *item.Pass != "" {
					transcript = *item.Pass
				} else {
					transcript = "yes"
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
		return "No meetings."
	}
	var blocks []string
	for _, item := range items {
		folder := "-"
		if item.FolderName != nil && *item.FolderName != "" {
			folder = *item.FolderName
		}
		participants := "-"
		if len(item.Participants) > 0 {
			participants = strings.Join(item.Participants, ", ")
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
				"- Started: " + r2.FormatISO8601(item.StartedAt),
			}
			if item.EndedAt != nil {
				lines = append(lines, "- Ended: "+r2.FormatISO8601(*item.EndedAt))
			}
			lines = append(lines,
				"- State: "+item.State,
				"- Folder: "+folder,
				"- Participants: "+participants,
				fmt.Sprintf("- Transcript: %v (pass: %s, segments: %d)", item.HasTranscript, pass, item.SegmentCount),
				"- Files: "+files,
			)
			blocks = append(blocks, strings.Join(lines, "\n"))
		} else {
			lines := []string{
				fmt.Sprintf("%s (%s)", item.DisplayTitle(), item.ID),
				"  Started: " + r2.FormatISO8601(item.StartedAt),
			}
			if item.EndedAt != nil {
				lines = append(lines, "  Ended: "+r2.FormatISO8601(*item.EndedAt))
			}
			lines = append(lines,
				"  State: "+item.State,
				"  Folder: "+folder,
				"  Participants: "+participants,
				fmt.Sprintf("  Transcript: %v (pass: %s, segments: %d)", item.HasTranscript, pass, item.SegmentCount),
				"  Files: "+files,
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
		lines = append(lines, "- Started: "+r2.FormatISO8601(detail.Record.StartedAt))
		if detail.Record.EndedAt != nil {
			lines = append(lines, "- Ended: "+r2.FormatISO8601(*detail.Record.EndedAt))
		}
		if detail.Summary != nil && detail.Summary.FolderName != nil && *detail.Summary.FolderName != "" {
			lines = append(lines, "- Folder: "+*detail.Summary.FolderName)
		}
		lines = append(lines, "")
		if detail.Transcript != nil {
			segs := detail.Transcript.Segments
			if !includeDropped {
				segs = detail.Transcript.VisibleSegments()
			}
			if len(segs) == 0 {
				lines = append(lines, "(No one said anything.)")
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
			lines = append(lines, "(No transcript.)")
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
			lines = append(lines, "(No transcript.)")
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
		return fmt.Sprintf("No meetings match %q.", query)
	}
	if format == "markdown" {
		lines := []string{
			"| ID | Started | Title | Folder | Participants | Matched |",
			"|---|---|---|---|---|---|",
		}
		for _, h := range hits {
			folder := "-"
			if h.FolderName != nil && *h.FolderName != "" {
				folder = *h.FolderName
			}
			participants := "-"
			if len(h.Participants) > 0 {
				participants = strings.Join(h.Participants, ", ")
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
		return fmt.Sprintf("No transcript has %q.", query)
	}
	if format == "markdown" {
		var lines []string
		for _, hit := range hits {
			title := hit.MeetingID
			if hit.Title != nil && *hit.Title != "" {
				title = *hit.Title
			}
			lines = append(lines, fmt.Sprintf("## %s (`%s`, matches: %d)", title, hit.MeetingID, hit.MatchCount))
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
		lines = append(lines, fmt.Sprintf("%s  %s%s (matches: %d)", hit.MeetingID, folder, title, hit.MatchCount))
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

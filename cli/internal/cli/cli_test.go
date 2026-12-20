package cli

import (
	"bytes"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"testing"
	"time"

	"github.com/kousaku-maron/kikitori/cli/internal/r2"
)

func strPtr(s string) *string { return &s }

func buildMockObjects(t *testing.T, includeIndex bool) map[string][]byte {
	t.Helper()
	t1 := time.Date(2026, 12, 18, 1, 20, 0, 0, time.UTC)
	t2 := time.Date(2026, 12, 19, 2, 0, 0, 0, time.UTC)

	mustJSON := func(v any) []byte {
		b, err := json.Marshal(v)
		if err != nil {
			t.Fatal(err)
		}
		return b
	}

	objects := map[string][]byte{
		"folders.json": mustJSON(r2.FoldersDocument{
			Version:  1,
			Folders:  []r2.Folder{{ID: "f-1", Name: "定例"}},
			Meetings: map[string]string{"20261219-110000": "f-1"},
		}),
		"meetings/20261219-110000/meeting.json": mustJSON(r2.MeetingRecord{
			Version:   1,
			ID:        "20261219-110000",
			State:     "done",
			StartedAt: t2,
			Title:     strPtr("設計レビュー"),
		}),
		"meetings/20261219-110000/transcript.json": mustJSON(r2.Transcript{
			Version:   1,
			MeetingID: "20261219-110000",
			Pass:      "final",
			Model:     "whisper-large-v3-turbo",
			Language:  "ja",
			Segments: []r2.TranscriptSegment{
				{Speaker: "other", Start: 5, End: 9, Text: "R2 同期の設計を確認します。", Name: strPtr("Participant A")},
				{Speaker: "me", Start: 10, End: 12, Text: "えー", Dropped: strPtr("filler")},
				{Speaker: "me", Start: 13, End: 16, Text: "はい、お願いします。"},
			},
		}),
		"meetings/20261219-110000/transcript.md": []byte("# 設計レビュー\n\n**Participant A**: R2 同期の設計を確認します。\n"),
		"meetings/20261218-102000/meeting.json": mustJSON(r2.MeetingRecord{
			Version:   1,
			ID:        "20261218-102000",
			State:     "done",
			StartedAt: t1,
			Title:     strPtr("週次定例"),
		}),
		"meetings/20261218-102000/transcript.json": mustJSON(r2.Transcript{
			Version:   1,
			MeetingID: "20261218-102000",
			Pass:      "final",
			Model:     "whisper-large-v3-turbo",
			Language:  "ja",
			Segments: []r2.TranscriptSegment{
				{Speaker: "other", Start: 1, End: 4, Text: "先週の進捗を共有します。", Name: strPtr("Participant B")},
			},
		}),
	}

	if includeIndex {
		objects["index.json"] = mustJSON(r2.Index{
			Version:   1,
			UpdatedAt: t2,
			Folders:   []r2.Folder{{ID: "f-1", Name: "定例"}},
			Meetings: []r2.MeetingSummary{
				{
					ID:            "20261219-110000",
					State:         "done",
					StartedAt:     t2,
					Title:         strPtr("設計レビュー"),
					FolderID:      strPtr("f-1"),
					FolderName:    strPtr("定例"),
					Participants:  []string{"Participant A"},
					HasTranscript: true,
					Pass:          strPtr("final"),
					SegmentCount:  2,
					Files:         []string{"meeting.json", "transcript.json", "transcript.md"},
				},
				{
					ID:            "20261218-102000",
					State:         "done",
					StartedAt:     t1,
					Title:         strPtr("週次定例"),
					Participants:  []string{"Participant B"},
					HasTranscript: true,
					Pass:          strPtr("final"),
					SegmentCount:  1,
					Files:         []string{"meeting.json", "transcript.json"},
				},
			},
		})
	}
	return objects
}

func startMockR2Server(t *testing.T, objects map[string][]byte, expectBucket, expectAK string) *httptest.Server {
	t.Helper()
	return httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		authHdr := r.Header.Get("Authorization")
		if !strings.HasPrefix(authHdr, "AWS4-HMAC-SHA256 Credential="+expectAK+"/") {
			w.WriteHeader(http.StatusForbidden)
			_, _ = fmt.Fprint(w, `<Error><Code>InvalidAccessKeyId</Code></Error>`)
			return
		}
		bucketPath := "/" + expectBucket
		if r.URL.Path == bucketPath && r.URL.Query().Get("list-type") == "2" {
			prefix := r.URL.Query().Get("prefix")
			keys := make([]string, 0, len(objects))
			for k := range objects {
				if prefix == "" || strings.HasPrefix(k, prefix) {
					keys = append(keys, k)
				}
			}
			sort.Strings(keys)
			var sb strings.Builder
			sb.WriteString(`<ListBucketResult><IsTruncated>false</IsTruncated>`)
			for _, k := range keys {
				fmt.Fprintf(&sb, `<Contents><Key>%s</Key><Size>%d</Size></Contents>`, k, len(objects[k]))
			}
			sb.WriteString(`</ListBucketResult>`)
			w.Header().Set("Content-Type", "application/xml")
			_, _ = fmt.Fprint(w, sb.String())
			return
		}
		objPrefix := bucketPath + "/"
		if strings.HasPrefix(r.URL.Path, objPrefix) {
			key := strings.TrimPrefix(r.URL.Path, objPrefix)
			if data, ok := objects[key]; ok {
				_, _ = w.Write(data)
				return
			}
			w.WriteHeader(http.StatusNotFound)
			return
		}
		w.WriteHeader(http.StatusNotFound)
	}))
}

func runCLI(t *testing.T, args []string, stdin string, envMap map[string]string) (code int, stdout, stderr string) {
	t.Helper()
	var outBuf, errBuf bytes.Buffer
	code = Run(args, Env{
		Version: "test",
		Stdin:   strings.NewReader(stdin),
		Stdout:  &outBuf,
		Stderr:  &errBuf,
		Getenv:  func(k string) string { return envMap[k] },
	})
	return code, outBuf.String(), errBuf.String()
}

func TestAuthPipeStatusLogoutAndCommands(t *testing.T) {
	objects := buildMockObjects(t, true)
	srv := startMockR2Server(t, objects, "kikitori-meetings", "test-ak-12345")
	defer srv.Close()

	cfgPath := filepath.Join(t.TempDir(), "kikitori", "config.json")
	baseEnv := map[string]string{"KIKITORI_CONFIG": cfgPath}

	// 1. Failing verification must not save config.
	code, _, stderr := runCLI(t, []string{
		"auth",
		"--endpoint", srv.URL + "/kikitori-meetings",
		"--access-key-id", "wrong-ak",
		"--secret-stdin",
	}, "test-sk\n", baseEnv)
	if code == 0 {
		t.Fatalf("expected failure for wrong access key")
	}
	if _, err := os.Stat(cfgPath); !os.IsNotExist(err) {
		t.Fatalf("config file must not be saved when verification fails")
	}
	if strings.Contains(stderr, "test-sk") {
		t.Fatalf("secret leaked in stderr: %s", stderr)
	}

	// 2. Auth with bucket-scoped endpoint and secret via stdin saves 0600 config.
	code, stdout, stderr := runCLI(t, []string{
		"auth",
		"--endpoint", srv.URL + "/kikitori-meetings",
		"--access-key-id", "test-ak-12345",
		"--secret-stdin",
	}, "test-sk-secret-value\n", baseEnv)
	if code != 0 {
		t.Fatalf("auth failed (code %d): %s", code, stderr)
	}
	if strings.Contains(stdout, "test-sk-secret-value") || strings.Contains(stderr, "test-sk-secret-value") {
		t.Fatalf("secret leaked in output")
	}
	if runtime.GOOS != "windows" {
		info, err := os.Stat(cfgPath)
		if err != nil {
			t.Fatal(err)
		}
		if info.Mode().Perm() != 0o600 {
			t.Fatalf("got perm %o, want 0600", info.Mode().Perm())
		}
	}

	// 3. auth status
	code, stdout, stderr = runCLI(t, []string{"auth", "status", "--format", "json"}, "", baseEnv)
	if code != 0 {
		t.Fatalf("auth status failed: %s", stderr)
	}
	if !strings.Contains(stdout, `"configured": true`) || strings.Contains(stdout, "test-sk-secret-value") {
		t.Fatalf("unexpected auth status output: %s", stdout)
	}

	// 4. verify
	code, stdout, stderr = runCLI(t, []string{"verify", "--format", "json"}, "", baseEnv)
	if code != 0 {
		t.Fatalf("verify failed: %s", stderr)
	}
	if !strings.Contains(stdout, `"ok": true`) || !strings.Contains(stdout, `"kikitori-meetings"`) {
		t.Fatalf("unexpected verify output: %s", stdout)
	}

	// 5. folders
	code, stdout, stderr = runCLI(t, []string{"folders"}, "", baseEnv)
	if code != 0 || !strings.Contains(stdout, "定例") {
		t.Fatalf("folders failed (code %d): out=%q err=%q", code, stdout, stderr)
	}

	// 6. list with folder filter and date filter (--until is inclusive of whole day)
	code, stdout, stderr = runCLI(t, []string{"list", "--folder", "定例", "--format", "json"}, "", baseEnv)
	if code != 0 {
		t.Fatalf("list failed: %s", stderr)
	}
	var listed []r2.MeetingSummary
	if err := json.Unmarshal([]byte(stdout), &listed); err != nil {
		t.Fatalf("unmarshal list: %v (%s)", err, stdout)
	}
	if len(listed) != 1 || listed[0].ID != "20261219-110000" {
		t.Fatalf("unexpected list result: %+v", listed)
	}

	code, stdout, stderr = runCLI(t, []string{"list", "--since", "2026-12-18", "--until", "2026-12-18", "--format", "json"}, "", baseEnv)
	if code != 0 {
		t.Fatalf("list date filter failed: %s", stderr)
	}
	if err := json.Unmarshal([]byte(stdout), &listed); err != nil {
		t.Fatal(err)
	}
	if len(listed) != 1 || listed[0].ID != "20261218-102000" {
		t.Fatalf("unexpected date filtered list: %+v", listed)
	}

	// 7. list markdown
	code, stdout, stderr = runCLI(t, []string{"list", "--limit", "1", "--format", "markdown"}, "", baseEnv)
	if code != 0 || !strings.Contains(stdout, "| 20261219-110000 |") {
		t.Fatalf("list markdown failed: out=%q err=%q", stdout, stderr)
	}

	// 8. get (dropped excluded by default, included with --include-dropped)
	code, stdout, stderr = runCLI(t, []string{"get", "20261219-110000", "--format", "json"}, "", baseEnv)
	if code != 0 {
		t.Fatalf("get json failed: %s", stderr)
	}
	if strings.Contains(stdout, "えー") {
		t.Fatalf("dropped segment should be excluded by default: %s", stdout)
	}

	code, stdout, stderr = runCLI(t, []string{"get", "20261219-110000", "--format", "json", "--include-dropped"}, "", baseEnv)
	if code != 0 || !strings.Contains(stdout, "えー") {
		t.Fatalf("get --include-dropped failed: out=%q err=%q", stdout, stderr)
	}

	code, stdout, stderr = runCLI(t, []string{"get", "20261219-110000", "--format", "markdown"}, "", baseEnv)
	if code != 0 || !strings.Contains(stdout, "# 設計レビュー") {
		t.Fatalf("get markdown failed: out=%q err=%q", stdout, stderr)
	}

	// 9. search (full text & title-only)
	code, stdout, stderr = runCLI(t, []string{"search", "R2 同期", "--format", "json"}, "", baseEnv)
	if code != 0 {
		t.Fatalf("search failed: %s", stderr)
	}
	var hits []r2.SearchHit
	if err := json.Unmarshal([]byte(stdout), &hits); err != nil {
		t.Fatal(err)
	}
	if len(hits) != 1 || hits[0].MeetingID != "20261219-110000" || len(hits[0].Snippets) != 1 {
		t.Fatalf("unexpected search hits: %+v", hits)
	}

	code, stdout, stderr = runCLI(t, []string{"search", "週次", "--title-only", "--format", "text"}, "", baseEnv)
	if code != 0 || !strings.Contains(stdout, "20261218-102000") {
		t.Fatalf("search --title-only failed: out=%q err=%q", stdout, stderr)
	}

	// 10. auth logout
	code, _, stderr = runCLI(t, []string{"auth", "logout"}, "", baseEnv)
	if code != 0 {
		t.Fatalf("auth logout failed: %s", stderr)
	}
	if _, err := os.Stat(cfgPath); !os.IsNotExist(err) {
		t.Fatalf("expected config file to be deleted")
	}
}

func TestListFallsBackWhenIndexMissing(t *testing.T) {
	objects := buildMockObjects(t, false)
	srv := startMockR2Server(t, objects, "fallback-bucket", "ak-fb")
	defer srv.Close()

	env := map[string]string{
		"KIKITORI_CONFIG":               filepath.Join(t.TempDir(), "none.json"),
		"KIKITORI_R2_ENDPOINT":          srv.URL + "/fallback-bucket",
		"KIKITORI_R2_ACCESS_KEY_ID":     "ak-fb",
		"KIKITORI_R2_SECRET_ACCESS_KEY": "sk-fb",
	}

	code, stdout, stderr := runCLI(t, []string{"list", "--format", "json"}, "", env)
	if code != 0 {
		t.Fatalf("list fallback failed: %s", stderr)
	}
	var items []r2.MeetingSummary
	if err := json.Unmarshal([]byte(stdout), &items); err != nil {
		t.Fatalf("unmarshal failed: %v (%s)", err, stdout)
	}
	if len(items) != 2 || items[0].ID != "20261219-110000" || items[1].ID != "20261218-102000" {
		t.Fatalf("unexpected fallback items: %+v", items)
	}
	if items[0].FolderName == nil || *items[0].FolderName != "定例" {
		t.Fatalf("expected folderName from folders.json fallback, got %+v", items[0].FolderName)
	}
}

func TestAuthInteractivePipeMultiLine(t *testing.T) {
	objects := buildMockObjects(t, true)
	srv := startMockR2Server(t, objects, "pipe-bucket", "ak-pipe")
	defer srv.Close()

	cfgPath := filepath.Join(t.TempDir(), "config.json")
	input := strings.Join([]string{
		srv.URL,
		"pipe-bucket",
		"ak-pipe",
		"sk-pipe",
	}, "\n") + "\n"

	code, _, stderr := runCLI(t, []string{"auth"}, input, map[string]string{"KIKITORI_CONFIG": cfgPath})
	if code != 0 {
		t.Fatalf("piped interactive auth failed: %s", stderr)
	}
	if _, err := os.Stat(cfgPath); err != nil {
		t.Fatalf("expected config saved: %v", err)
	}
}

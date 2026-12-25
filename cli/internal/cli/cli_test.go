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
	"sync/atomic"
	"testing"
	"time"

	"github.com/kousaku-maron/kikitori/cli/internal/r2"
)

func strPtr(s string) *string { return &s }

// Fixed "now": Monday 2026-12-21 12:00 UTC.
//   - this-week:    2026-12-21 .. 2026-12-27
//   - last-week:    2026-12-14 .. 2026-12-20
//   - last-30-days: 2026-11-21 .. 2026-12-21
var fixedNow = time.Date(2026, 12, 21, 12, 0, 0, 0, time.UTC)

func buildMockObjects(t *testing.T, includeIndex bool) map[string][]byte {
	t.Helper()
	t1 := time.Date(2026, 12, 18, 1, 20, 0, 0, time.UTC)  // last-week
	t2 := time.Date(2026, 12, 21, 2, 0, 0, 0, time.UTC)   // this-week
	tOld := time.Date(2026, 11, 1, 3, 0, 0, 0, time.UTC)  // older than 30 days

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
			Meetings: map[string]string{"20261221-110000": "f-1"},
		}),
		"meetings/20261221-110000/meeting.json": mustJSON(r2.MeetingRecord{
			Version:   1,
			ID:        "20261221-110000",
			State:     "done",
			StartedAt: t2,
			Title:     strPtr("設計レビュー"),
		}),
		"meetings/20261221-110000/transcript.json": mustJSON(r2.Transcript{
			Version:   1,
			MeetingID: "20261221-110000",
			Pass:      "final",
			Model:     "whisper-large-v3-turbo",
			Language:  "ja",
			Segments: []r2.TranscriptSegment{
				{Speaker: "other", Start: 1, End: 4, Text: "冒頭のあいさつです。", Name: strPtr("Participant A")},
				{Speaker: "other", Start: 5, End: 9, Text: "R2 同期の設計を確認します。", Name: strPtr("Participant A")},
				{Speaker: "me", Start: 10, End: 12, Text: "えー", Dropped: strPtr("filler")},
				{Speaker: "me", Start: 13, End: 16, Text: "はい、お願いします。"},
				{Speaker: "other", Start: 17, End: 19, Text: "別件を少し挟みます。", Name: strPtr("Participant A")},
				{Speaker: "other", Start: 20, End: 24, Text: "次の話題に移ります。", Name: strPtr("Participant A")},
				{Speaker: "me", Start: 25, End: 28, Text: "R2 権限はバケット限定です。"},
				{Speaker: "other", Start: 30, End: 33, Text: "了解しました。", Name: strPtr("Participant A")},
			},
		}),
		"meetings/20261221-110000/transcript.md": []byte("# 設計レビュー\n\n**Participant A**: R2 同期の設計を確認します。\n"),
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
		"meetings/20261101-120000/meeting.json": mustJSON(r2.MeetingRecord{
			Version:   1,
			ID:        "20261101-120000",
			State:     "done",
			StartedAt: tOld,
			Title:     strPtr("キックオフ"),
		}),
	}

	if includeIndex {
		objects["index.json"] = mustJSON(r2.Index{
			Version:   1,
			UpdatedAt: t2,
			Folders:   []r2.Folder{{ID: "f-1", Name: "定例"}},
			Meetings: []r2.MeetingSummary{
				{
					ID:            "20261221-110000",
					State:         "done",
					StartedAt:     t2,
					Title:         strPtr("設計レビュー"),
					FolderID:      strPtr("f-1"),
					FolderName:    strPtr("定例"),
					Participants:  []string{"Participant A"},
					HasTranscript: true,
					Pass:          strPtr("final"),
					SegmentCount:  6,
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
				{
					ID:            "20261101-120000",
					State:         "done",
					StartedAt:     tOld,
					Title:         strPtr("キックオフ"),
					Participants:  []string{"Participant A", "Participant C"},
					HasTranscript: false,
					SegmentCount:  0,
					Files:         []string{"meeting.json"},
				},
			},
		})
	}
	return objects
}

func startMockR2Server(t *testing.T, objects map[string][]byte, expectBucket, expectAK string, transcriptGets *atomic.Int64) *httptest.Server {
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
			if transcriptGets != nil && strings.HasSuffix(key, "/transcript.json") {
				transcriptGets.Add(1)
			}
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
		Now:     func() time.Time { return fixedNow },
	})
	return code, outBuf.String(), errBuf.String()
}

func TestAuthPipeStatusLogoutAndGranolaCommands(t *testing.T) {
	objects := buildMockObjects(t, true)
	var transcriptGets atomic.Int64
	srv := startMockR2Server(t, objects, "kikitori-meetings", "test-ak-12345", &transcriptGets)
	defer srv.Close()

	cfgPath := filepath.Join(t.TempDir(), "kikitori", "credentials")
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

	// 3. auth status & verify
	code, stdout, stderr = runCLI(t, []string{"auth", "status", "--format", "json"}, "", baseEnv)
	if code != 0 || !strings.Contains(stdout, `"configured": true`) || strings.Contains(stdout, "test-sk-secret-value") {
		t.Fatalf("unexpected auth status output (code %d): out=%s err=%s", code, stdout, stderr)
	}
	code, stdout, stderr = runCLI(t, []string{"verify", "--format", "json"}, "", baseEnv)
	if code != 0 || !strings.Contains(stdout, `"ok": true`) {
		t.Fatalf("unexpected verify output (code %d): out=%s err=%s", code, stdout, stderr)
	}

	// 4. list-meeting-folders
	code, stdout, stderr = runCLI(t, []string{"list-meeting-folders", "--format", "markdown"}, "", baseEnv)
	if code != 0 || !strings.Contains(stdout, "| 定例 | `f-1` |") {
		t.Fatalf("list-meeting-folders failed (code %d): out=%q err=%q", code, stdout, stderr)
	}

	// 5. list-meetings with --range, --participant, --folder, --limit
	cases := []struct {
		args    []string
		wantIDs []string
	}{
		{[]string{"list-meetings", "--range", "this-week", "--format", "json"}, []string{"20261221-110000"}},
		{[]string{"list-meetings", "--range", "last-week", "--format", "json"}, []string{"20261218-102000"}},
		{[]string{"list-meetings", "--range", "last-30-days", "--format", "json"}, []string{"20261221-110000", "20261218-102000"}},
		{[]string{"list-meetings", "--participant", "participant a", "--format", "json"}, []string{"20261221-110000", "20261101-120000"}},
		{[]string{"list-meetings", "--folder", "定例", "--format", "json"}, []string{"20261221-110000"}},
		{[]string{"list-meetings", "--folder", "f-1", "--format", "json"}, []string{"20261221-110000"}},
		{[]string{"list-meetings", "--limit", "1", "--format", "json"}, []string{"20261221-110000"}},
	}
	for _, tc := range cases {
		code, stdout, stderr = runCLI(t, tc.args, "", baseEnv)
		if code != 0 {
			t.Fatalf("args %v failed (code %d): %s", tc.args, code, stderr)
		}
		var items []r2.MeetingSummary
		if err := json.Unmarshal([]byte(stdout), &items); err != nil {
			t.Fatalf("unmarshal %v: %v (%s)", tc.args, err, stdout)
		}
		gotIDs := make([]string, len(items))
		for i, it := range items {
			gotIDs[i] = it.ID
		}
		if strings.Join(gotIDs, ",") != strings.Join(tc.wantIDs, ",") {
			t.Fatalf("args %v: got %v, want %v", tc.args, gotIDs, tc.wantIDs)
		}
	}

	// 6. get-meetings (multiple IDs via args & comma, no transcript.json fetch!)
	transcriptGets.Store(0)
	code, stdout, stderr = runCLI(t, []string{"get-meetings", "20261221-110000,20261218-102000", "missing-id", "--format", "json"}, "", baseEnv)
	if code != 0 {
		t.Fatalf("get-meetings partial failed (code %d): %s", code, stderr)
	}
	if !strings.Contains(stderr, "missing-id") {
		t.Fatalf("expected stderr warning for missing-id, got %q", stderr)
	}
	if transcriptGets.Load() != 0 {
		t.Fatalf("get-meetings must not fetch transcript.json, got %d fetches", transcriptGets.Load())
	}
	if strings.Contains(stdout, "R2 同期の設計を確認します") {
		t.Fatalf("get-meetings must not include raw transcript text: %s", stdout)
	}
	var batch []r2.MeetingSummary
	if err := json.Unmarshal([]byte(stdout), &batch); err != nil {
		t.Fatalf("unmarshal get-meetings: %v", err)
	}
	if len(batch) != 2 || batch[0].ID != "20261221-110000" || batch[1].ID != "20261218-102000" {
		t.Fatalf("unexpected get-meetings batch: %+v", batch)
	}
	// Receivers of webhooks compare the folder with that of the message.
	if strings.Count(stdout, `"folderId"`) != 1 || batch[0].FolderID == nil || *batch[0].FolderID != "f-1" {
		t.Fatalf("get-meetings must name the folder by its ID, and none for a meeting without one: %s", stdout)
	}

	// get-meetings with only missing ID returns exit 1
	code, _, _ = runCLI(t, []string{"get-meetings", "no-such-id"}, "", baseEnv)
	if code != 1 {
		t.Fatalf("expected exit 1 for all-missing get-meetings, got %d", code)
	}

	// 7. search-meetings (metadata only, zero transcript.json fetches!)
	transcriptGets.Store(0)
	code, stdout, stderr = runCLI(t, []string{"search-meetings", "定例", "--format", "json"}, "", baseEnv)
	if code != 0 {
		t.Fatalf("search-meetings failed: %s", stderr)
	}
	if transcriptGets.Load() != 0 {
		t.Fatalf("search-meetings must not fetch transcript.json, got %d fetches", transcriptGets.Load())
	}
	var metaHits []r2.MetadataSearchHit
	if err := json.Unmarshal([]byte(stdout), &metaHits); err != nil {
		t.Fatal(err)
	}
	// Matches both 20261221-110000 (folder=定例) and 20261218-102000 (title=週次定例).
	if len(metaHits) != 2 {
		t.Fatalf("expected 2 metadata hits, got %+v", metaHits)
	}

	// 8. search-transcripts with context windows (dropped excluded by default)
	code, stdout, stderr = runCLI(t, []string{"search-transcripts", "R2", "--context", "1", "--format", "json"}, "", baseEnv)
	if code != 0 {
		t.Fatalf("search-transcripts failed: %s", stderr)
	}
	var tHits []r2.TranscriptSearchHit
	if err := json.Unmarshal([]byte(stdout), &tHits); err != nil {
		t.Fatalf("unmarshal search-transcripts: %v (%s)", err, stdout)
	}
	if len(tHits) != 1 || tHits[0].MeetingID != "20261221-110000" || tHits[0].MatchCount != 2 {
		t.Fatalf("unexpected transcript hits: %+v", tHits)
	}
	if len(tHits[0].Snippets) != 2 {
		t.Fatalf("expected 2 separate context windows, got %d", len(tHits[0].Snippets))
	}
	firstWindow := tHits[0].Snippets[0].Segments
	// Context=1 around index 1 (dropped filler "えー" skipped) => indices [0, 1, 2(はい、お願いします。)]
	if len(firstWindow) != 3 || !firstWindow[1].Match || firstWindow[0].Match || firstWindow[2].Match {
		t.Fatalf("unexpected context window: %+v", firstWindow)
	}
	if strings.Contains(stdout, "えー") {
		t.Fatalf("dropped filler must be excluded by default")
	}

	// Markdown rendering marks matching lines with '> '.
	code, stdout, stderr = runCLI(t, []string{"search-transcripts", "R2 同期", "--context", "1", "--format", "markdown"}, "", baseEnv)
	if code != 0 || !strings.Contains(stdout, "> [00:05] **Participant A**: R2 同期の設計を確認します。") {
		t.Fatalf("search-transcripts markdown failed: out=%q err=%q", stdout, stderr)
	}

	// Larger context merges adjacent/overlapping windows into a single snippet.
	code, stdout, stderr = runCLI(t, []string{"search-transcripts", "R2", "--context", "2", "--format", "json"}, "", baseEnv)
	if code != 0 {
		t.Fatalf("search-transcripts --context 2 failed: %s", stderr)
	}
	if err := json.Unmarshal([]byte(stdout), &tHits); err != nil {
		t.Fatal(err)
	}
	if len(tHits) != 1 || len(tHits[0].Snippets) != 1 || len(tHits[0].Snippets[0].Segments) != 7 {
		t.Fatalf("expected 1 merged window of 7 visible segments, got %+v", tHits)
	}

	// 9. get-meeting-transcript (--include-dropped toggles dropped segment)
	code, stdout, stderr = runCLI(t, []string{"get-meeting-transcript", "20261221-110000", "--format", "json"}, "", baseEnv)
	if code != 0 || strings.Contains(stdout, "えー") {
		t.Fatalf("get-meeting-transcript failed or leaked dropped: code=%d err=%s", code, stderr)
	}
	code, stdout, stderr = runCLI(t, []string{"get-meeting-transcript", "20261221-110000", "--format", "json", "--include-dropped"}, "", baseEnv)
	if code != 0 || !strings.Contains(stdout, "えー") {
		t.Fatalf("get-meeting-transcript --include-dropped failed: code=%d err=%s", code, stderr)
	}
	code, stdout, stderr = runCLI(t, []string{"get-meeting-transcript", "20261221-110000", "--format", "markdown"}, "", baseEnv)
	if code != 0 || !strings.Contains(stdout, "# 設計レビュー") {
		t.Fatalf("get-meeting-transcript markdown failed: out=%q err=%q", stdout, stderr)
	}

	// 10. Old short command names are removed and exit 2.
	for _, oldCmd := range []string{"folders", "list", "get", "search"} {
		code, _, _ = runCLI(t, []string{oldCmd}, "", baseEnv)
		if code != 2 {
			t.Fatalf("old command %q should exit 2, got %d", oldCmd, code)
		}
	}

	// 11. auth logout
	code, _, stderr = runCLI(t, []string{"auth", "logout"}, "", baseEnv)
	if code != 0 {
		t.Fatalf("auth logout failed: %s", stderr)
	}
	if _, err := os.Stat(cfgPath); !os.IsNotExist(err) {
		t.Fatalf("expected config file to be deleted")
	}
}

func TestListMeetingsFallsBackWhenIndexMissing(t *testing.T) {
	objects := buildMockObjects(t, false)
	srv := startMockR2Server(t, objects, "fallback-bucket", "ak-fb", nil)
	defer srv.Close()

	env := map[string]string{
		"KIKITORI_CONFIG":               filepath.Join(t.TempDir(), "none.json"),
		"KIKITORI_R2_ENDPOINT":          srv.URL + "/fallback-bucket",
		"KIKITORI_R2_ACCESS_KEY_ID":     "ak-fb",
		"KIKITORI_R2_SECRET_ACCESS_KEY": "sk-fb",
	}

	code, stdout, stderr := runCLI(t, []string{"list-meetings", "--format", "json"}, "", env)
	if code != 0 {
		t.Fatalf("list-meetings fallback failed: %s", stderr)
	}
	var items []r2.MeetingSummary
	if err := json.Unmarshal([]byte(stdout), &items); err != nil {
		t.Fatalf("unmarshal failed: %v (%s)", err, stdout)
	}
	if len(items) != 3 || items[0].ID != "20261221-110000" || items[1].ID != "20261218-102000" || items[2].ID != "20261101-120000" {
		t.Fatalf("unexpected fallback items: %+v", items)
	}
	if items[0].FolderName == nil || *items[0].FolderName != "定例" {
		t.Fatalf("expected folderName from folders.json fallback, got %+v", items[0].FolderName)
	}
}

// Participant S said nothing: the name is in participants.json, and in index.json when there is one.
func TestTheFallbackLeavesOutDeletedMeetings(t *testing.T) {
	objects := buildMockObjects(t, false)
	objects["deleted/20261218-102000.json"] = []byte(`{"version":1,"id":"20261218-102000","deletedAt":"2026-12-21T06:00:00Z"}`)
	if ids := listedIDs(t, objects); strings.Join(ids, " ") != "20261221-110000 20261101-120000" {
		t.Fatalf("got %v", ids)
	}
}

// The app writes one object there to check a new key, and deletes it unless the connection breaks.
func TestWhatACheckOfAKeyLeftBehindIsNoMeeting(t *testing.T) {
	for _, hasIndex := range []bool{true, false} {
		objects := buildMockObjects(t, hasIndex)
		before := listedIDs(t, objects)
		objects["kikitori-check/0b8f6a52-6c1e-4b0e-9a55-0d6f2f1f7c11.txt"] = []byte("kikitori\n")
		if after := listedIDs(t, objects); len(before) != 3 || strings.Join(after, " ") != strings.Join(before, " ") {
			t.Fatalf("index %v: %v became %v", hasIndex, before, after)
		}
	}
}

// index.json as the app writes it for several Macs (docs/r2-sync.md).
func TestTheIndexOfSeveralMacsIsReadAsBefore(t *testing.T) {
	objects := map[string][]byte{"index.json": []byte(`{
	  "version": 1, "updatedAt": "2026-12-21T06:00:00Z", "foldersEtag": "0cc175b9c0f1b6a831c399e269772661",
	  "folders": [{"id": "f-1", "name": "定例"}], "macs": {"a7k2m9qx4r8t3w5z": "MacBook Air"},
	  "meetings": [
	    {"id": "20261221-140000-a7k2", "state": "done", "startedAt": "2026-12-21T05:00:00Z", "title": "設計", "participants": ["Participant A"],
	     "hasTranscript": true, "pass": "final", "segmentCount": 1, "files": ["meeting.json", "transcript.json"],
	     "recordedBy": "a7k2m9qx4r8t3w5z", "etags": {"meeting.json": "5d41402abc4b2a76b9719d911017c592"}},
	    {"id": "20261218-102000", "state": "done", "startedAt": "2026-12-18T01:20:00Z", "participants": [], "hasTranscript": false, "segmentCount": 0, "files": ["meeting.json"]}
	  ]}`)}
	if ids := listedIDs(t, objects); strings.Join(ids, " ") != "20261221-140000-a7k2 20261218-102000" {
		t.Fatalf("got %v", ids)
	}
}

func listedIDs(t *testing.T, objects map[string][]byte) []string {
	t.Helper()
	srv := startMockR2Server(t, objects, "b", "ak", nil)
	defer srv.Close()
	code, stdout, stderr := runCLI(t, []string{"list-meetings", "--format", "json"}, "", map[string]string{
		"KIKITORI_CONFIG": filepath.Join(t.TempDir(), "credentials"), "KIKITORI_R2_ENDPOINT": srv.URL + "/b",
		"KIKITORI_R2_ACCESS_KEY_ID": "ak", "KIKITORI_R2_SECRET_ACCESS_KEY": "sk",
	})
	var meetings []r2.MeetingSummary
	if err := json.Unmarshal([]byte(stdout), &meetings); code != 0 || err != nil {
		t.Fatalf("code %d, %v: %s %s", code, err, stdout, stderr)
	}
	ids := make([]string, 0, len(meetings))
	for _, m := range meetings {
		ids = append(ids, m.ID)
	}
	return ids
}

func TestSilentParticipantsAreListedAndFound(t *testing.T) {
	for _, withIndex := range []bool{true, false} {
		t.Run(fmt.Sprintf("index=%v", withIndex), func(t *testing.T) {
			objects := buildMockObjects(t, withIndex)
			objects["meetings/20261218-102000/participants.json"] = []byte(`{"names":["Participant S","Participant B"],"version":1}`)
			if withIndex {
				var idx r2.Index
				if err := json.Unmarshal(objects["index.json"], &idx); err != nil {
					t.Fatal(err)
				}
				idx.Meetings[1].Participants = append(idx.Meetings[1].Participants, "Participant S")
				data, err := json.Marshal(idx)
				if err != nil {
					t.Fatal(err)
				}
				objects["index.json"] = data
			}
			srv := startMockR2Server(t, objects, "silent-bucket", "ak-s", nil)
			defer srv.Close()
			env := map[string]string{
				"KIKITORI_CONFIG":               filepath.Join(t.TempDir(), "none.json"),
				"KIKITORI_R2_ENDPOINT":          srv.URL + "/silent-bucket",
				"KIKITORI_R2_ACCESS_KEY_ID":     "ak-s",
				"KIKITORI_R2_SECRET_ACCESS_KEY": "sk-s",
			}
			for _, args := range [][]string{
				{"list-meetings", "--participant", "participant s"},
				{"search-meetings", "participant s"},
				{"get-meetings", "20261218-102000"},
			} {
				for _, format := range []string{"json", "markdown", "text"} {
					code, stdout, stderr := runCLI(t, append(args, "--format", format), "", env)
					// The text of search-meetings names no participants, only what matched.
					shows := strings.Contains(stdout, "Participant S") || (args[0] == "search-meetings" && format == "text")
					if code != 0 || !shows || !strings.Contains(stdout, "20261218-102000") {
						t.Fatalf("%v %s (code %d): out=%s err=%s", args, format, code, stdout, stderr)
					}
					if strings.Contains(stdout, "20261221-110000") {
						t.Fatalf("%v %s: a meeting without that person was found: %s", args, format, stdout)
					}
				}
			}
			// The other meetings have no participants.json.
			code, stdout, stderr := runCLI(t, []string{"list-meetings", "--format", "json"}, "", env)
			var items []r2.MeetingSummary
			if err := json.Unmarshal([]byte(stdout), &items); code != 0 || err != nil || len(items) != 3 {
				t.Fatalf("list-meetings (code %d): out=%s err=%s", code, stdout, stderr)
			}
		})
	}
}

// A meeting that index.json does not know yet is read from its own files.
func TestGetMeetingsReadsParticipantsOutsideTheIndex(t *testing.T) {
	objects := buildMockObjects(t, true)
	objects["index.json"] = []byte(`{"version":1,"updatedAt":"2026-12-21T02:00:00Z","folders":[],"meetings":[]}`)
	objects["meetings/20261218-102000/participants.json"] = []byte(`{"names":["Participant S"],"version":1}`)
	srv := startMockR2Server(t, objects, "b", "ak", nil)
	defer srv.Close()
	env := map[string]string{
		"KIKITORI_CONFIG":               filepath.Join(t.TempDir(), "none.json"),
		"KIKITORI_R2_ENDPOINT":          srv.URL + "/b",
		"KIKITORI_R2_ACCESS_KEY_ID":     "ak",
		"KIKITORI_R2_SECRET_ACCESS_KEY": "sk",
	}
	code, stdout, stderr := runCLI(t, []string{"get-meetings", "20261218-102000", "20261221-110000", "--format", "json"}, "", env)
	var items []r2.MeetingSummary
	if err := json.Unmarshal([]byte(stdout), &items); code != 0 || err != nil || len(items) != 2 {
		t.Fatalf("get-meetings (code %d): out=%s err=%s", code, stdout, stderr)
	}
	if strings.Join(items[0].Participants, ",") != "Participant S" || len(items[1].Participants) != 0 {
		t.Fatalf("unexpected participants: %v, %v", items[0].Participants, items[1].Participants)
	}
}

func TestAuthInteractivePipeMultiLine(t *testing.T) {
	objects := buildMockObjects(t, true)
	srv := startMockR2Server(t, objects, "pipe-bucket", "ak-pipe", nil)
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

// A speaker without a name keeps the word of the app in the JSON, and is found by it.
func TestUnnamedSpeakersKeepTheWordOfTheApp(t *testing.T) {
	srv := startMockR2Server(t, buildMockObjects(t, true), "b", "ak", nil)
	defer srv.Close()
	env := map[string]string{
		"KIKITORI_CONFIG":               filepath.Join(t.TempDir(), "none"),
		"KIKITORI_R2_ENDPOINT":          srv.URL + "/b",
		"KIKITORI_R2_ACCESS_KEY_ID":     "ak",
		"KIKITORI_R2_SECRET_ACCESS_KEY": "sk",
	}
	code, stdout, stderr := runCLI(t, []string{"search-transcripts", "自分", "--context", "0", "--format", "json"}, "", env)
	if code != 0 || strings.Count(stdout, `"speaker": "自分"`) != 2 {
		t.Fatalf("exit %d: out=%s err=%s", code, stdout, stderr)
	}
}

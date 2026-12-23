package r2

import (
	"fmt"
	"math"
	"strings"
	"time"
)

const (
	// IndexKey is the bucket-root lightweight index object (docs/r2-sync.md v1).
	IndexKey = "index.json"
	// FoldersKey is the copy of folders.json at the bucket root.
	FoldersKey = "folders.json"
	// MeetingsPrefix is the prefix under which each meeting directory lives.
	MeetingsPrefix = "meetings/"
	// DeletedPrefix holds one mark, <id>.json, for each meeting that was deleted.
	DeletedPrefix = "deleted/"
	// CurrentIndexVersion is the supported index.json schema version.
	CurrentIndexVersion = 1
)

// ObjectKey returns the R2 object key for a meeting file.
func ObjectKey(meetingID, fileName string) string {
	return MeetingsPrefix + meetingID + "/" + fileName
}

// Index matches index.json version 1 from docs/r2-sync.md.
type Index struct {
	Version   int              `json:"version"`
	UpdatedAt time.Time        `json:"updatedAt"`
	Folders   []Folder         `json:"folders"`
	Meetings  []MeetingSummary `json:"meetings"`
}

// Folder describes a meeting folder.
type Folder struct {
	ID   string `json:"id"`
	Name string `json:"name"`
}

// FoldersDocument mirrors folders.json.
type FoldersDocument struct {
	Version  int               `json:"version"`
	Folders  []Folder          `json:"folders"`
	Meetings map[string]string `json:"meetings"`
}

// MeetingSummary is a single entry inside index.json.
type MeetingSummary struct {
	ID            string     `json:"id"`
	State         string     `json:"state"`
	StartedAt     time.Time  `json:"startedAt"`
	EndedAt       *time.Time `json:"endedAt,omitempty"`
	Title         *string    `json:"title,omitempty"`
	FolderID      *string    `json:"folderId,omitempty"`
	FolderName    *string    `json:"folderName,omitempty"`
	Participants  []string   `json:"participants"`
	HasTranscript bool       `json:"hasTranscript"`
	Pass          *string    `json:"pass,omitempty"`
	SegmentCount  int        `json:"segmentCount"`
	Files         []string   `json:"files"`
}

// DisplayTitle returns the meeting title or falls back to its ID.
func (m MeetingSummary) DisplayTitle() string {
	if m.Title != nil && *m.Title != "" {
		return *m.Title
	}
	return m.ID
}

// MeetingRecord matches meetings/<id>/meeting.json.
type MeetingRecord struct {
	Version    int        `json:"version"`
	ID         string     `json:"id"`
	State      string     `json:"state"`
	StartedAt  time.Time  `json:"startedAt"`
	EndedAt    *time.Time `json:"endedAt,omitempty"`
	Title      *string    `json:"title,omitempty"`
	SampleRate *float64   `json:"sampleRate,omitempty"`
}

// DisplayTitle returns the record title or falls back to its ID.
func (r MeetingRecord) DisplayTitle() string {
	if r.Title != nil && *r.Title != "" {
		return *r.Title
	}
	return r.ID
}

// Transcript matches meetings/<id>/transcript.json.
type Transcript struct {
	Version   int                 `json:"version"`
	MeetingID string              `json:"meetingId"`
	Pass      string              `json:"pass"`
	Model     string              `json:"model"`
	Language  string              `json:"language"`
	Segments  []TranscriptSegment `json:"segments"`
	Missing   []TranscriptGap     `json:"missing,omitempty"`
}

// VisibleSegments returns segments without a dropped reason.
func (t Transcript) VisibleSegments() []TranscriptSegment {
	out := make([]TranscriptSegment, 0, len(t.Segments))
	for _, seg := range t.Segments {
		if seg.Dropped == nil || *seg.Dropped == "" {
			out = append(out, seg)
		}
	}
	return out
}

// TranscriptSegment is one utterance inside transcript.json.
type TranscriptSegment struct {
	Speaker string  `json:"speaker"`
	Start   float64 `json:"start"`
	End     float64 `json:"end"`
	Text    string  `json:"text"`
	Dropped *string `json:"dropped,omitempty"`
	Name    *string `json:"name,omitempty"`
}

// SpeakerDisplayName returns the name of the speaker, or the word that the app writes into
// transcript.md. That word stays Japanese: it is in the JSON of `search-transcripts`, which finds it too.
func (s TranscriptSegment) SpeakerDisplayName() string {
	if s.Name != nil && *s.Name != "" {
		return *s.Name
	}
	if s.Speaker == "me" {
		return "自分"
	}
	return "相手"
}

// CallParticipants matches meetings/<id>/participants.json: the others in the call, also those who
// said nothing. A meeting without a readable call has no such file.
type CallParticipants struct {
	Version int      `json:"version"`
	Names   []string `json:"names"`
}

// TranscriptGap marks a missing region in transcript.json.
type TranscriptGap struct {
	Speaker string  `json:"speaker"`
	Start   float64 `json:"start"`
	End     float64 `json:"end"`
}

// MeetingDetail is the full payload for `get-meeting-transcript`.
type MeetingDetail struct {
	Summary    *MeetingSummary `json:"summary,omitempty"`
	Record     MeetingRecord   `json:"record"`
	Transcript *Transcript     `json:"transcript,omitempty"`
	Markdown   *string         `json:"markdown,omitempty"`
}

// MetadataSearchHit is one meeting matched by `search-meetings` (index-only, no transcript download).
type MetadataSearchHit struct {
	MeetingSummary
	MatchedFields []string `json:"matchedFields"`
}

// TranscriptContextSegment is a single utterance inside a context window returned by `search-transcripts`.
type TranscriptContextSegment struct {
	Speaker string  `json:"speaker"`
	Start   float64 `json:"start"`
	End     float64 `json:"end"`
	Text    string  `json:"text"`
	Match   bool    `json:"match"`
	Dropped *string `json:"dropped,omitempty"`
}

// TranscriptSearchSnippet holds one or more merged matching utterances with surrounding context.
type TranscriptSearchSnippet struct {
	Start    float64                    `json:"start"`
	End      float64                    `json:"end"`
	Segments []TranscriptContextSegment `json:"segments"`
}

// TranscriptSearchHit is one meeting matched by `search-transcripts`.
type TranscriptSearchHit struct {
	MeetingID    string                    `json:"meetingId"`
	Title        *string                   `json:"title,omitempty"`
	StartedAt    time.Time                 `json:"startedAt"`
	FolderName   *string                   `json:"folderName,omitempty"`
	Participants []string                  `json:"participants"`
	MatchCount   int                       `json:"matchCount"`
	Snippets     []TranscriptSearchSnippet `json:"snippets"`
}

// FormatISO8601 formats t in UTC RFC3339 without fractional seconds.
func FormatISO8601(t time.Time) string {
	return t.UTC().Format(time.RFC3339)
}

// FormatTimestamp formats seconds as MM:SS or H:MM:SS.
func FormatTimestamp(seconds float64) string {
	total := int(math.Floor(seconds))
	if total < 0 {
		total = 0
	}
	h := total / 3600
	m := (total % 3600) / 60
	s := total % 60
	if h > 0 {
		return fmt.Sprintf("%d:%02d:%02d", h, m, s)
	}
	return fmt.Sprintf("%02d:%02d", m, s)
}

// ParseDateFilter parses RFC3339 / RFC3339Nano / YYYY-MM-DD (UTC).
// When endOfDay is true and s is YYYY-MM-DD, the returned time is 23:59:59.999999999Z.
func ParseDateFilter(s string, endOfDay bool) (time.Time, error) {
	if t, err := time.Parse(time.RFC3339, s); err == nil {
		return t, nil
	}
	if t, err := time.Parse(time.RFC3339Nano, s); err == nil {
		return t, nil
	}
	if t, err := time.Parse("2006-01-02", s); err == nil {
		t = t.UTC()
		if endOfDay {
			return t.Add(24*time.Hour - time.Nanosecond), nil
		}
		return t, nil
	}
	return time.Time{}, fmt.Errorf("the date must look like 2026-12-18 or 2026-12-18T09:00:00Z")
}

// ResolveRangeFilter converts a Granola-style relative range name into [since, until] bounds
// relative to now (weeks start on Monday 00:00:00 in now's location).
func ResolveRangeFilter(rangeName string, now time.Time) (since, until time.Time, err error) {
	loc := now.Location()
	today := time.Date(now.Year(), now.Month(), now.Day(), 0, 0, 0, 0, loc)
	// Convert time.Weekday (Sun=0..Sat=6) to days since Monday (Mon=0..Sun=6).
	daysSinceMonday := (int(today.Weekday()) + 6) % 7
	monday := today.AddDate(0, 0, -daysSinceMonday)

	switch strings.ToLower(strings.TrimSpace(rangeName)) {
	case "this-week":
		since = monday
		until = monday.AddDate(0, 0, 7).Add(-time.Nanosecond)
		return since, until, nil
	case "last-week":
		since = monday.AddDate(0, 0, -7)
		until = monday.Add(-time.Nanosecond)
		return since, until, nil
	case "last-30-days":
		since = today.AddDate(0, 0, -30)
		until = today.AddDate(0, 0, 1).Add(-time.Nanosecond)
		return since, until, nil
	default:
		return time.Time{}, time.Time{}, fmt.Errorf("unknown --range %q. Use this-week, last-week, or last-30-days", rangeName)
	}
}

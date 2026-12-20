package r2

import (
	"fmt"
	"math"
	"time"
)

const (
	// IndexKey is the bucket-root lightweight index object (docs/r2-sync.md v1).
	IndexKey = "index.json"
	// FoldersKey is the copy of folders.json at the bucket root.
	FoldersKey = "folders.json"
	// MeetingsPrefix is the prefix under which each meeting directory lives.
	MeetingsPrefix = "meetings/"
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

// SpeakerDisplayName returns the resolved speaker name or localized fallback.
func (s TranscriptSegment) SpeakerDisplayName() string {
	if s.Name != nil && *s.Name != "" {
		return *s.Name
	}
	if s.Speaker == "me" {
		return "自分"
	}
	return "相手"
}

// TranscriptGap marks a missing region in transcript.json.
type TranscriptGap struct {
	Speaker string  `json:"speaker"`
	Start   float64 `json:"start"`
	End     float64 `json:"end"`
}

// MeetingDetail is the combined payload for `kikitori get`.
type MeetingDetail struct {
	Summary    *MeetingSummary `json:"summary,omitempty"`
	Record     MeetingRecord   `json:"record"`
	Transcript *Transcript     `json:"transcript,omitempty"`
	Markdown   *string         `json:"markdown,omitempty"`
}

// SearchHit is one meeting matched by `kikitori search`.
type SearchHit struct {
	MeetingID      string          `json:"meetingId"`
	Title          *string         `json:"title,omitempty"`
	StartedAt      time.Time       `json:"startedAt"`
	FolderName     *string         `json:"folderName,omitempty"`
	MatchedInTitle bool            `json:"matchedInTitle"`
	Snippets       []SearchSnippet `json:"snippets"`
}

// SearchSnippet is a matching transcript utterance inside a SearchHit.
type SearchSnippet struct {
	Speaker string  `json:"speaker"`
	Start   float64 `json:"start"`
	End     float64 `json:"end"`
	Text    string  `json:"text"`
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
	return time.Time{}, fmt.Errorf("日付形式が正しくありません（例: 2026-12-18 または ISO 8601）")
}

package r2

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"sort"
	"strings"
	"time"
)

// Store provides read-only high-level operations on kikitori meetings in R2.
type Store struct {
	Client *Client
}

// NewStore wraps a read-only R2 client.
func NewStore(client *Client) *Store {
	return &Store{Client: client}
}

// LoadIndex fetches index.json (version 1) or falls back to ListObjectsV2 under meetings/.
func (s *Store) LoadIndex(ctx context.Context) (Index, error) {
	data, err := s.Client.GetObject(ctx, IndexKey)
	if err == nil {
		var idx Index
		if jsonErr := json.Unmarshal(data, &idx); jsonErr == nil && idx.Version == CurrentIndexVersion {
			if idx.Folders == nil {
				idx.Folders = []Folder{}
			}
			if idx.Meetings == nil {
				idx.Meetings = []MeetingSummary{}
			}
			for i := range idx.Meetings {
				normalizeSummary(&idx.Meetings[i])
			}
			return idx, nil
		}
		return s.rebuildIndexFromObjects(ctx)
	}
	if errors.Is(err, ErrNotFound) {
		return s.rebuildIndexFromObjects(ctx)
	}
	return Index{}, err
}

func normalizeSummary(m *MeetingSummary) {
	if m.Participants == nil {
		m.Participants = []string{}
	}
	if m.Files == nil {
		m.Files = []string{}
	}
}

// ListFolders returns folders from index.json, falling back to folders.json.
func (s *Store) ListFolders(ctx context.Context) ([]Folder, error) {
	idx, err := s.LoadIndex(ctx)
	if err != nil {
		return nil, err
	}
	if len(idx.Folders) > 0 {
		return idx.Folders, nil
	}
	data, err := s.Client.GetObject(ctx, FoldersKey)
	if errors.Is(err, ErrNotFound) {
		return []Folder{}, nil
	}
	if err != nil {
		return nil, err
	}
	var doc FoldersDocument
	if err := json.Unmarshal(data, &doc); err != nil {
		return []Folder{}, nil
	}
	if doc.Folders == nil {
		return []Folder{}, nil
	}
	return doc.Folders, nil
}

// ListFilter filters meetings returned by ListMeetings, SearchMeetingsMetadata, and SearchTranscripts.
type ListFilter struct {
	Folder      string
	Participant string
	Since       *time.Time
	Until       *time.Time
	Limit       *int
}

// ListMeetings returns meetings sorted by startedAt descending.
func (s *Store) ListMeetings(ctx context.Context, filter ListFilter) ([]MeetingSummary, error) {
	idx, err := s.LoadIndex(ctx)
	if err != nil {
		return nil, err
	}
	items := make([]MeetingSummary, len(idx.Meetings))
	copy(items, idx.Meetings)
	sort.SliceStable(items, func(i, j int) bool {
		return items[i].StartedAt.After(items[j].StartedAt)
	})

	if f := strings.ToLower(strings.TrimSpace(filter.Folder)); f != "" {
		filtered := make([]MeetingSummary, 0, len(items))
		for _, item := range items {
			idMatch := item.FolderID != nil && strings.ToLower(*item.FolderID) == f
			nameMatch := item.FolderName != nil && strings.ToLower(*item.FolderName) == f
			if idMatch || nameMatch {
				filtered = append(filtered, item)
			}
		}
		items = filtered
	}
	if p := strings.ToLower(strings.TrimSpace(filter.Participant)); p != "" {
		filtered := make([]MeetingSummary, 0, len(items))
		for _, item := range items {
			for _, name := range item.Participants {
				if strings.Contains(strings.ToLower(name), p) {
					filtered = append(filtered, item)
					break
				}
			}
		}
		items = filtered
	}
	if filter.Since != nil {
		filtered := make([]MeetingSummary, 0, len(items))
		for _, item := range items {
			if !item.StartedAt.Before(*filter.Since) {
				filtered = append(filtered, item)
			}
		}
		items = filtered
	}
	if filter.Until != nil {
		filtered := make([]MeetingSummary, 0, len(items))
		for _, item := range items {
			if !item.StartedAt.After(*filter.Until) {
				filtered = append(filtered, item)
			}
		}
		items = filtered
	}
	if filter.Limit != nil && *filter.Limit >= 0 && len(items) > *filter.Limit {
		items = items[:*filter.Limit]
	}
	return items, nil
}

// GetMeetings returns lightweight metadata for multiple meeting IDs without fetching transcripts.
// IDs not found in index.json fall back to meetings/<id>/meeting.json.
func (s *Store) GetMeetings(ctx context.Context, ids []string) (found []MeetingSummary, missing []string, err error) {
	idx, err := s.LoadIndex(ctx)
	if err != nil {
		return nil, nil, err
	}
	byID := make(map[string]MeetingSummary, len(idx.Meetings))
	for _, m := range idx.Meetings {
		byID[m.ID] = m
	}

	seen := make(map[string]bool, len(ids))
	found = make([]MeetingSummary, 0, len(ids))
	missing = make([]string, 0)
	for _, rawID := range ids {
		id := strings.TrimSpace(rawID)
		if id == "" || seen[id] {
			continue
		}
		seen[id] = true
		if summary, ok := byID[id]; ok {
			found = append(found, summary)
			continue
		}
		recordData, rErr := s.Client.GetObject(ctx, ObjectKey(id, "meeting.json"))
		if rErr != nil {
			if errors.Is(rErr, ErrNotFound) {
				missing = append(missing, id)
				continue
			}
			return nil, nil, rErr
		}
		var record MeetingRecord
		if uErr := json.Unmarshal(recordData, &record); uErr != nil {
			missing = append(missing, id)
			continue
		}
		summary := MeetingSummary{
			ID:           record.ID,
			State:        record.State,
			StartedAt:    record.StartedAt,
			EndedAt:      record.EndedAt,
			Title:        record.Title,
			Participants: s.callParticipants(ctx, id),
			Files:        []string{"meeting.json"},
		}
		found = append(found, summary)
	}
	return found, missing, nil
}

const participantsFile = "participants.json"

// callParticipants reads participants.json for a meeting that index.json does not describe. It is
// empty for a meeting without one, such as those of older versions.
func (s *Store) callParticipants(ctx context.Context, id string) []string {
	data, err := s.Client.GetObject(ctx, ObjectKey(id, participantsFile))
	if err != nil {
		return []string{}
	}
	var doc CallParticipants
	if json.Unmarshal(data, &doc) != nil || doc.Names == nil {
		return []string{}
	}
	return doc.Names
}

// GetMeetingTranscript fetches meeting.json and the full transcript (plus optional transcript.md).
func (s *Store) GetMeetingTranscript(ctx context.Context, id string, includeMarkdown bool) (MeetingDetail, error) {
	var summary *MeetingSummary
	if idx, err := s.LoadIndex(ctx); err == nil {
		for i := range idx.Meetings {
			if idx.Meetings[i].ID == id {
				copySummary := idx.Meetings[i]
				summary = &copySummary
				break
			}
		}
	}

	recordKey := ObjectKey(id, "meeting.json")
	recordData, err := s.Client.GetObject(ctx, recordKey)
	if err != nil {
		if errors.Is(err, ErrNotFound) {
			return MeetingDetail{}, fmt.Errorf("%s is not in R2. Find the meeting ID with `kikitori list-meetings`", recordKey)
		}
		return MeetingDetail{}, err
	}
	var record MeetingRecord
	if err := json.Unmarshal(recordData, &record); err != nil {
		return MeetingDetail{}, err
	}

	var transcript *Transcript
	if tData, tErr := s.Client.GetObject(ctx, ObjectKey(id, "transcript.json")); tErr == nil {
		var t Transcript
		if json.Unmarshal(tData, &t) == nil {
			transcript = &t
		}
	}

	var md *string
	if includeMarkdown {
		if mdData, mdErr := s.Client.GetObject(ctx, ObjectKey(id, "transcript.md")); mdErr == nil {
			str := string(mdData)
			md = &str
		}
	}

	return MeetingDetail{
		Summary:    summary,
		Record:     record,
		Transcript: transcript,
		Markdown:   md,
	}, nil
}

// SearchMeetingsMetadata performs fast metadata-only search over index.json (title, ID,
// participants, folder name) without downloading transcript.json.
func (s *Store) SearchMeetingsMetadata(ctx context.Context, query string, filter ListFilter) ([]MetadataSearchHit, error) {
	needle := strings.ToLower(strings.TrimSpace(query))
	if needle == "" {
		return []MetadataSearchHit{}, nil
	}
	limit := 20
	if filter.Limit != nil {
		limit = *filter.Limit
	}
	if limit == 0 {
		return []MetadataSearchHit{}, nil
	}

	meetings, err := s.ListMeetings(ctx, ListFilter{
		Folder:      filter.Folder,
		Participant: filter.Participant,
		Since:       filter.Since,
		Until:       filter.Until,
	})
	if err != nil {
		return nil, err
	}

	hits := make([]MetadataSearchHit, 0)
	for _, m := range meetings {
		if len(hits) >= limit {
			break
		}
		var matched []string
		if m.Title != nil && strings.Contains(strings.ToLower(*m.Title), needle) {
			matched = append(matched, "title")
		}
		if strings.Contains(strings.ToLower(m.ID), needle) {
			matched = append(matched, "id")
		}
		for _, p := range m.Participants {
			if strings.Contains(strings.ToLower(p), needle) {
				matched = append(matched, "participants")
				break
			}
		}
		if m.FolderName != nil && strings.Contains(strings.ToLower(*m.FolderName), needle) {
			matched = append(matched, "folder")
		}
		if len(matched) > 0 {
			hits = append(hits, MetadataSearchHit{
				MeetingSummary: m,
				MatchedFields:  matched,
			})
		}
	}
	return hits, nil
}

// TranscriptSearchOptions configures SearchTranscripts.
type TranscriptSearchOptions struct {
	ListFilter
	ContextLines   int
	IncludeDropped bool
}

const maxSnippetsPerMeeting = 5

// SearchTranscripts searches transcript bodies across meetings and returns merged
// context windows containing up to ContextLines utterances before and after each match.
func (s *Store) SearchTranscripts(ctx context.Context, query string, opts TranscriptSearchOptions) ([]TranscriptSearchHit, error) {
	needle := strings.ToLower(strings.TrimSpace(query))
	if needle == "" {
		return []TranscriptSearchHit{}, nil
	}
	limit := 20
	if opts.Limit != nil {
		limit = *opts.Limit
	}
	if limit == 0 {
		return []TranscriptSearchHit{}, nil
	}
	contextLines := opts.ContextLines
	if contextLines < 0 {
		contextLines = 0
	}

	meetings, err := s.ListMeetings(ctx, ListFilter{
		Folder:      opts.Folder,
		Participant: opts.Participant,
		Since:       opts.Since,
		Until:       opts.Until,
	})
	if err != nil {
		return nil, err
	}

	hits := make([]TranscriptSearchHit, 0)
	for _, meeting := range meetings {
		if len(hits) >= limit {
			break
		}
		if !meeting.HasTranscript {
			continue
		}
		data, gErr := s.Client.GetObject(ctx, ObjectKey(meeting.ID, "transcript.json"))
		if gErr != nil {
			continue
		}
		var transcript Transcript
		if json.Unmarshal(data, &transcript) != nil {
			continue
		}
		segments := transcript.Segments
		if !opts.IncludeDropped {
			segments = transcript.VisibleSegments()
		}
		matchIndices := make([]int, 0)
		isMatch := make(map[int]bool)
		for i, seg := range segments {
			speaker := seg.SpeakerDisplayName()
			if strings.Contains(strings.ToLower(seg.Text), needle) || strings.Contains(strings.ToLower(speaker), needle) {
				matchIndices = append(matchIndices, i)
				isMatch[i] = true
			}
		}
		if len(matchIndices) == 0 {
			continue
		}

		// Build merged context windows around match indices.
		type span struct{ start, end int }
		windows := make([]span, 0, len(matchIndices))
		for _, idx := range matchIndices {
			ws := idx - contextLines
			if ws < 0 {
				ws = 0
			}
			we := idx + contextLines
			if we >= len(segments) {
				we = len(segments) - 1
			}
			if len(windows) > 0 && ws <= windows[len(windows)-1].end+1 {
				if we > windows[len(windows)-1].end {
					windows[len(windows)-1].end = we
				}
			} else {
				if len(windows) >= maxSnippetsPerMeeting {
					break
				}
				windows = append(windows, span{start: ws, end: we})
			}
		}

		snippets := make([]TranscriptSearchSnippet, 0, len(windows))
		for _, w := range windows {
			ctxSegs := make([]TranscriptContextSegment, 0, w.end-w.start+1)
			for i := w.start; i <= w.end; i++ {
				seg := segments[i]
				ctxSegs = append(ctxSegs, TranscriptContextSegment{
					Speaker: seg.SpeakerDisplayName(),
					Start:   seg.Start,
					End:     seg.End,
					Text:    seg.Text,
					Match:   isMatch[i],
					Dropped: seg.Dropped,
				})
			}
			snippets = append(snippets, TranscriptSearchSnippet{
				Start:    segments[w.start].Start,
				End:      segments[w.end].End,
				Segments: ctxSegs,
			})
		}

		hits = append(hits, TranscriptSearchHit{
			MeetingID:    meeting.ID,
			Title:        meeting.Title,
			StartedAt:    meeting.StartedAt,
			FolderName:   meeting.FolderName,
			Participants: meeting.Participants,
			MatchCount:   len(matchIndices),
			Snippets:     snippets,
		})
	}
	return hits, nil
}

func (s *Store) rebuildIndexFromObjects(ctx context.Context) (Index, error) {
	objects, err := s.Client.ListAllObjects(ctx, MeetingsPrefix)
	if err != nil {
		return Index{}, err
	}
	filesByMeeting := make(map[string][]string)
	for _, obj := range objects {
		if !strings.HasPrefix(obj.Key, MeetingsPrefix) {
			continue
		}
		rest := strings.TrimPrefix(obj.Key, MeetingsPrefix)
		parts := strings.SplitN(rest, "/", 2)
		if len(parts) != 2 || parts[0] == "" || parts[1] == "" {
			continue
		}
		filesByMeeting[parts[0]] = append(filesByMeeting[parts[0]], parts[1])
	}

	// Files can be left of a meeting that is being deleted, or that an old version of the app
	// uploaded again.
	marks, err := s.Client.ListAllObjects(ctx, DeletedPrefix)
	if err != nil {
		return Index{}, err
	}
	for _, mark := range marks {
		delete(filesByMeeting, strings.TrimSuffix(strings.TrimPrefix(mark.Key, DeletedPrefix), ".json"))
	}

	var foldersDoc *FoldersDocument
	if fData, fErr := s.Client.GetObject(ctx, FoldersKey); fErr == nil {
		var doc FoldersDocument
		if json.Unmarshal(fData, &doc) == nil {
			foldersDoc = &doc
		}
	}
	folderMap := make(map[string]string)
	folders := []Folder{}
	if foldersDoc != nil {
		folders = foldersDoc.Folders
		if folders == nil {
			folders = []Folder{}
		}
		for _, f := range foldersDoc.Folders {
			folderMap[f.ID] = f.Name
		}
	}

	ids := make([]string, 0, len(filesByMeeting))
	for id := range filesByMeeting {
		ids = append(ids, id)
	}
	sort.Strings(ids)

	summaries := make([]MeetingSummary, 0, len(ids))
	for _, id := range ids {
		files := filesByMeeting[id]
		hasMeeting := false
		hasTranscript := false
		participants := []string{}
		for _, f := range files {
			if f == "meeting.json" {
				hasMeeting = true
			}
			if f == "transcript.json" {
				hasTranscript = true
			}
			if f == participantsFile {
				participants = s.callParticipants(ctx, id)
			}
		}
		if !hasMeeting {
			continue
		}
		recordData, rErr := s.Client.GetObject(ctx, ObjectKey(id, "meeting.json"))
		if rErr != nil {
			continue
		}
		var record MeetingRecord
		if json.Unmarshal(recordData, &record) != nil {
			continue
		}
		sort.Strings(files)

		var folderID *string
		var folderName *string
		if foldersDoc != nil {
			if fid, ok := foldersDoc.Meetings[id]; ok && fid != "" {
				fidCopy := fid
				folderID = &fidCopy
				if name, ok := folderMap[fid]; ok {
					nameCopy := name
					folderName = &nameCopy
				}
			}
		}
		summaries = append(summaries, MeetingSummary{
			ID:            record.ID,
			State:         record.State,
			StartedAt:     record.StartedAt,
			EndedAt:       record.EndedAt,
			Title:         record.Title,
			FolderID:      folderID,
			FolderName:    folderName,
			Participants:  participants,
			HasTranscript: hasTranscript,
			SegmentCount:  0,
			Files:         files,
		})
	}

	sort.SliceStable(summaries, func(i, j int) bool {
		return summaries[i].StartedAt.After(summaries[j].StartedAt)
	})
	return Index{
		Version:   CurrentIndexVersion,
		UpdatedAt: s.Client.now().UTC(),
		Folders:   folders,
		Meetings:  summaries,
	}, nil
}

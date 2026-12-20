package r2

import (
	"context"
	"encoding/json"
	"errors"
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
			return idx, nil
		}
		return s.rebuildIndexFromObjects(ctx)
	}
	if errors.Is(err, ErrNotFound) {
		return s.rebuildIndexFromObjects(ctx)
	}
	return Index{}, err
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

// ListFilter filters meetings returned by ListMeetings and SearchMeetings.
type ListFilter struct {
	Folder string
	Since  *time.Time
	Until  *time.Time
	Limit  *int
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

	if f := strings.TrimSpace(filter.Folder); f != "" {
		needle := strings.ToLower(f)
		filtered := make([]MeetingSummary, 0, len(items))
		for _, item := range items {
			idMatch := item.FolderID != nil && strings.ToLower(*item.FolderID) == needle
			nameMatch := item.FolderName != nil && strings.ToLower(*item.FolderName) == needle
			if idMatch || nameMatch {
				filtered = append(filtered, item)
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

// GetMeeting fetches meeting.json and optional transcript.json / transcript.md.
func (s *Store) GetMeeting(ctx context.Context, id string, includeMarkdown bool) (MeetingDetail, error) {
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
			return MeetingDetail{}, errors.New("R2 にファイルが見つかりません（" + recordKey + "）")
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

// SearchOptions configures SearchMeetings.
type SearchOptions struct {
	ListFilter
	IncludeDropped bool
	TitleOnly      bool
}

// SearchMeetings searches across meeting titles, IDs, participants, and (unless TitleOnly) transcripts.
func (s *Store) SearchMeetings(ctx context.Context, query string, opts SearchOptions) ([]SearchHit, error) {
	needle := strings.ToLower(strings.TrimSpace(query))
	if needle == "" {
		return []SearchHit{}, nil
	}
	limit := 20
	if opts.Limit != nil {
		limit = *opts.Limit
	}
	if limit == 0 {
		return []SearchHit{}, nil
	}

	meetings, err := s.ListMeetings(ctx, ListFilter{
		Folder: opts.Folder,
		Since:  opts.Since,
		Until:  opts.Until,
	})
	if err != nil {
		return nil, err
	}

	hits := make([]SearchHit, 0)
	for _, meeting := range meetings {
		if len(hits) >= limit {
			break
		}
		titleMatch := (meeting.Title != nil && strings.Contains(strings.ToLower(*meeting.Title), needle)) ||
			strings.Contains(strings.ToLower(meeting.ID), needle)
		if !titleMatch {
			for _, p := range meeting.Participants {
				if strings.Contains(strings.ToLower(p), needle) {
					titleMatch = true
					break
				}
			}
		}

		snippets := make([]SearchSnippet, 0)
		if !opts.TitleOnly && meeting.HasTranscript {
			if data, gErr := s.Client.GetObject(ctx, ObjectKey(meeting.ID, "transcript.json")); gErr == nil {
				var transcript Transcript
				if json.Unmarshal(data, &transcript) == nil {
					segments := transcript.Segments
					if !opts.IncludeDropped {
						segments = transcript.VisibleSegments()
					}
					for _, seg := range segments {
						speaker := seg.SpeakerDisplayName()
						if strings.Contains(strings.ToLower(seg.Text), needle) || strings.Contains(strings.ToLower(speaker), needle) {
							snippets = append(snippets, SearchSnippet{
								Speaker: speaker,
								Start:   seg.Start,
								End:     seg.End,
								Text:    seg.Text,
							})
							if len(snippets) >= 5 {
								break
							}
						}
					}
				}
			}
		}

		if titleMatch || len(snippets) > 0 {
			hits = append(hits, SearchHit{
				MeetingID:      meeting.ID,
				Title:          meeting.Title,
				StartedAt:      meeting.StartedAt,
				FolderName:     meeting.FolderName,
				MatchedInTitle: titleMatch,
				Snippets:       snippets,
			})
		}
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
		for _, f := range files {
			if f == "meeting.json" {
				hasMeeting = true
			}
			if f == "transcript.json" {
				hasTranscript = true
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
			Participants:  []string{},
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

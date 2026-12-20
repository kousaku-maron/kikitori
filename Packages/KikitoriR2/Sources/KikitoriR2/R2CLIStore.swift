import Foundation

public struct R2MeetingDetail: Codable, Equatable, Sendable {
    public var summary: R2MeetingSummary?
    public var record: R2MeetingRecord
    public var transcript: R2Transcript?
    public var markdown: String?

    public init(summary: R2MeetingSummary? = nil, record: R2MeetingRecord, transcript: R2Transcript? = nil, markdown: String? = nil) {
        self.summary = summary
        self.record = record
        self.transcript = transcript
        self.markdown = markdown
    }
}

public struct R2SearchHit: Codable, Equatable, Sendable {
    public var meetingId: String
    public var title: String?
    public var startedAt: Date
    public var folderName: String?
    public var matchedInTitle: Bool
    public var snippets: [R2SearchSnippet]

    public init(
        meetingId: String,
        title: String? = nil,
        startedAt: Date,
        folderName: String? = nil,
        matchedInTitle: Bool = false,
        snippets: [R2SearchSnippet] = []
    ) {
        self.meetingId = meetingId
        self.title = title
        self.startedAt = startedAt
        self.folderName = folderName
        self.matchedInTitle = matchedInTitle
        self.snippets = snippets
    }
}

public struct R2SearchSnippet: Codable, Equatable, Sendable {
    public var speaker: String
    public var start: Double
    public var end: Double
    public var text: String

    public init(speaker: String, start: Double, end: Double, text: String) {
        self.speaker = speaker
        self.start = start
        self.end = end
        self.text = text
    }
}

/// Read-only access to kikitori meeting logs stored in Cloudflare R2.
public struct R2CLIStore: Sendable {
    public let client: CloudflareR2Client
    public let config: R2ConnectionConfig

    public init(client: CloudflareR2Client, config: R2ConnectionConfig) {
        self.client = client
        self.config = config
    }

    /// Loads `index.json` when available, otherwise reconstructs the list from S3 `ListObjectsV2`.
    public func loadIndex() async throws -> R2Index {
        if let data = try await client.getObject(config: config, key: R2Layout.indexKey),
           let index = try? R2JSON.makeDecoder().decode(R2Index.self, from: data),
           index.version == R2Index.currentVersion {
            return index
        }
        return try await rebuildIndexFromObjects()
    }

    public func listMeetings(
        folder: String? = nil,
        since: Date? = nil,
        until: Date? = nil,
        limit: Int? = nil
    ) async throws -> [R2MeetingSummary] {
        let index = try await loadIndex()
        var items = index.meetings.sorted { $0.startedAt > $1.startedAt }
        if let folder, !folder.isEmpty {
            let needle = folder.lowercased()
            items = items.filter {
                $0.folderId?.lowercased() == needle || $0.folderName?.lowercased() == needle
            }
        }
        if let since {
            items = items.filter { $0.startedAt >= since }
        }
        if let until {
            items = items.filter { $0.startedAt <= until }
        }
        if let limit, limit >= 0 {
            items = Array(items.prefix(limit))
        }
        return items
    }

    public func listFolders() async throws -> [R2Folder] {
        let index = try await loadIndex()
        if !index.folders.isEmpty { return index.folders }
        if let data = try await client.getObject(config: config, key: R2Layout.foldersKey),
           let doc = try? R2JSON.makeDecoder().decode(R2FoldersDocument.self, from: data) {
            return doc.folders
        }
        return []
    }

    public func getMeeting(id: String, includeMarkdown: Bool = false) async throws -> R2MeetingDetail {
        let index = try? await loadIndex()
        let summary = index?.meetings.first { $0.id == id }
        guard let recordData = try await client.getObject(config: config, key: R2Layout.objectKey(meetingId: id, fileName: "meeting.json")) else {
            throw R2Error.s3NotFound(key: R2Layout.objectKey(meetingId: id, fileName: "meeting.json"))
        }
        let record = try R2JSON.makeDecoder().decode(R2MeetingRecord.self, from: recordData)
        var transcript: R2Transcript?
        if let transcriptData = try await client.getObject(config: config, key: R2Layout.objectKey(meetingId: id, fileName: "transcript.json")) {
            transcript = try? R2JSON.makeDecoder().decode(R2Transcript.self, from: transcriptData)
        }
        var markdown: String?
        if includeMarkdown,
           let mdData = try await client.getObject(config: config, key: R2Layout.objectKey(meetingId: id, fileName: "transcript.md")) {
            markdown = String(decoding: mdData, as: UTF8.self)
        }
        return R2MeetingDetail(summary: summary, record: record, transcript: transcript, markdown: markdown)
    }

    public func searchMeetings(
        query: String,
        folder: String? = nil,
        since: Date? = nil,
        until: Date? = nil,
        limit: Int = 20,
        includeDropped: Bool = false,
        titleOnly: Bool = false
    ) async throws -> [R2SearchHit] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return [] }
        let meetings = try await listMeetings(folder: folder, since: since, until: until, limit: nil)
        var hits: [R2SearchHit] = []
        for meeting in meetings {
            if hits.count >= limit { break }
            let titleMatch = (meeting.title?.lowercased().contains(needle) ?? false)
                || meeting.id.lowercased().contains(needle)
                || meeting.participants.contains { $0.lowercased().contains(needle) }

            var snippets: [R2SearchSnippet] = []
            if !titleOnly && meeting.hasTranscript {
                if let data = try await client.getObject(config: config, key: R2Layout.objectKey(meetingId: meeting.id, fileName: "transcript.json")),
                   let transcript = try? R2JSON.makeDecoder().decode(R2Transcript.self, from: data) {
                    let segments = includeDropped ? transcript.segments : transcript.visibleSegments
                    for seg in segments where seg.text.lowercased().contains(needle) || seg.speakerDisplayName.lowercased().contains(needle) {
                        snippets.append(R2SearchSnippet(
                            speaker: seg.speakerDisplayName,
                            start: seg.start,
                            end: seg.end,
                            text: seg.text
                        ))
                        if snippets.count >= 5 { break }
                    }
                }
            }
            if titleMatch || !snippets.isEmpty {
                hits.append(R2SearchHit(
                    meetingId: meeting.id,
                    title: meeting.title,
                    startedAt: meeting.startedAt,
                    folderName: meeting.folderName,
                    matchedInTitle: titleMatch,
                    snippets: snippets
                ))
            }
        }
        return hits
    }

    private func rebuildIndexFromObjects() async throws -> R2Index {
        let objects = try await client.listAllObjects(config: config, prefix: R2Layout.meetingsPrefix)
        var filesByMeeting: [String: [String]] = [:]
        for obj in objects {
            let rest = obj.key.dropFirst(R2Layout.meetingsPrefix.count)
            let parts = rest.split(separator: "/", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            filesByMeeting[parts[0], default: []].append(parts[1])
        }

        let foldersDoc: R2FoldersDocument?
        if let data = try await client.getObject(config: config, key: R2Layout.foldersKey) {
            foldersDoc = try? R2JSON.makeDecoder().decode(R2FoldersDocument.self, from: data)
        } else {
            foldersDoc = nil
        }
        let folderMap = Dictionary(uniqueKeysWithValues: (foldersDoc?.folders ?? []).map { ($0.id, $0.name) })

        var summaries: [R2MeetingSummary] = []
        for (id, files) in filesByMeeting where files.contains("meeting.json") {
            guard let recordData = try await client.getObject(config: config, key: R2Layout.objectKey(meetingId: id, fileName: "meeting.json")),
                  let record = try? R2JSON.makeDecoder().decode(R2MeetingRecord.self, from: recordData) else {
                continue
            }
            let folderId = foldersDoc?.meetings[id]
            summaries.append(R2MeetingSummary(
                id: record.id,
                state: record.state,
                startedAt: record.startedAt,
                endedAt: record.endedAt,
                title: record.title,
                folderId: folderId,
                folderName: folderId.flatMap { folderMap[$0] },
                participants: [],
                hasTranscript: files.contains("transcript.json"),
                pass: nil,
                segmentCount: 0,
                files: files.sorted()
            ))
        }
        summaries.sort { $0.startedAt > $1.startedAt }
        return R2Index(updatedAt: Date(), folders: foldersDoc?.folders ?? [], meetings: summaries)
    }
}

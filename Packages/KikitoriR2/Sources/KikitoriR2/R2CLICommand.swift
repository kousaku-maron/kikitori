import Foundation

public enum OutputFormat: String, Sendable {
    case text
    case json
    case markdown
}

public struct CLIOutput: Equatable, Sendable {
    public var stdout: String
    public var stderr: String
    public var exitCode: Int32

    public init(stdout: String = "", stderr: String = "", exitCode: Int32 = 0) {
        self.stdout = stdout
        self.stderr = stderr
        self.exitCode = exitCode
    }
}

/// Cross-platform read-only CLI for fetching kikitori meeting logs from Cloudflare R2.
public enum R2CLICommand {
    public static let usage = """
    kikitori-cli — Cloudflare R2 に同期された kikitori の会議ログを読む CLI

    使い方:
      kikitori-cli verify [--format text|json]
      kikitori-cli folders [--format text|json]
      kikitori-cli list [--folder NAME_OR_ID] [--since DATE] [--until DATE] [--limit N] [--format text|json|markdown]
      kikitori-cli get <meeting-id> [--format markdown|json|text] [--include-dropped]
      kikitori-cli search <query> [--folder NAME_OR_ID] [--since DATE] [--until DATE] [--limit N] [--title-only] [--include-dropped] [--format text|json|markdown]
      kikitori-cli help

    設定（環境変数が設定ファイルより優先）:
      KIKITORI_R2_TOKEN             Cloudflare API トークン1本（読み取り専用で可）
      KIKITORI_R2_ACCOUNT_ID        （任意）Account ID を自動取得できない場合に指定
      KIKITORI_R2_BUCKET            （任意）複数バケットがある場合に指定
      KIKITORI_R2_ACCESS_KEY_ID     （任意）S3 互換キーを手動指定する場合
      KIKITORI_R2_SECRET_ACCESS_KEY （任意）S3 互換シークレットを手動指定する場合
      KIKITORI_R2_JURISDICTION      （任意）default | eu | us | fedramp
      KIKITORI_R2_ENDPOINT          （任意）カスタム S3 エンドポイント URL
      KIKITORI_CONFIG               （任意）設定ファイルパス（既定: ~/.config/kikitori/config.json）
    """

    public static func run(
        arguments: [String],
        environment: [String: String] = ProcessInfo.processInfo.environment,
        client: CloudflareR2Client = CloudflareR2Client(),
        now: Date = Date()
    ) async -> CLIOutput {
        guard let subcommand = arguments.first else {
            return CLIOutput(stdout: usage + "\n", exitCode: 0)
        }
        if subcommand == "help" || subcommand == "-h" || subcommand == "--help" {
            return CLIOutput(stdout: usage + "\n", exitCode: 0)
        }

        let rest = Array(arguments.dropFirst())
        let parsed: ParsedArgs
        do {
            parsed = try parseArgs(rest)
        } catch {
            return CLIOutput(stderr: "エラー: \(error)\n", exitCode: 2)
        }

        let configURL = parsed.option("config").map { URL(fileURLWithPath: $0) }
        let cliConfig = R2CLIConfig.load(from: configURL, environment: environment)

        do {
            let (connection, verifyResult) = try await cliConfig.resolveConnection(client: client, now: now)
            let store = R2CLIStore(client: client, config: connection)

            switch subcommand {
            case "verify":
                let format = try parseFormat(parsed.option("format"), default: .text)
                return CLIOutput(stdout: renderVerify(verifyResult, connection: connection, format: format) + "\n")

            case "folders":
                let format = try parseFormat(parsed.option("format"), default: .text)
                let folders = try await store.listFolders()
                return CLIOutput(stdout: renderFolders(folders, format: format) + "\n")

            case "list":
                let format = try parseFormat(parsed.option("format"), default: .text)
                let since = try parseDateOption(parsed.option("since"), name: "--since")
                let until = try parseDateOption(parsed.option("until"), name: "--until")
                let limit = try parseIntOption(parsed.option("limit"), name: "--limit")
                let items = try await store.listMeetings(folder: parsed.option("folder"), since: since, until: until, limit: limit)
                return CLIOutput(stdout: renderList(items, format: format) + "\n")

            case "get":
                guard let meetingId = parsed.positionals.first, !meetingId.isEmpty else {
                    return CLIOutput(stderr: "エラー: meeting-id を指定してください。\n", exitCode: 2)
                }
                let format = try parseFormat(parsed.option("format"), default: .markdown)
                let includeDropped = parsed.flag("include-dropped")
                let detail = try await store.getMeeting(id: meetingId, includeMarkdown: format == .markdown)
                return CLIOutput(stdout: renderDetail(detail, format: format, includeDropped: includeDropped) + "\n")

            case "search":
                guard !parsed.positionals.isEmpty else {
                    return CLIOutput(stderr: "エラー: 検索語を指定してください。\n", exitCode: 2)
                }
                let query = parsed.positionals.joined(separator: " ")
                let format = try parseFormat(parsed.option("format"), default: .text)
                let since = try parseDateOption(parsed.option("since"), name: "--since")
                let until = try parseDateOption(parsed.option("until"), name: "--until")
                let limit = try parseIntOption(parsed.option("limit"), name: "--limit") ?? 20
                let hits = try await store.searchMeetings(
                    query: query,
                    folder: parsed.option("folder"),
                    since: since,
                    until: until,
                    limit: limit,
                    includeDropped: parsed.flag("include-dropped"),
                    titleOnly: parsed.flag("title-only")
                )
                return CLIOutput(stdout: renderSearch(hits, query: query, format: format) + "\n")

            default:
                return CLIOutput(stderr: "エラー: 未知のサブコマンド「\(subcommand)」です。\n\(usage)\n", exitCode: 2)
            }
        } catch {
            return CLIOutput(stderr: "エラー: \(error)\n", exitCode: 1)
        }
    }

    // MARK: - Rendering

    private static func renderVerify(_ result: R2ConnectionResult, connection: R2ConnectionConfig, format: OutputFormat) -> String {
        switch format {
        case .json:
            struct Payload: Encodable {
                var ok: Bool
                var tokenKind: String
                var accountId: String
                var accountName: String?
                var bucket: String
                var buckets: [String]
                var s3Verified: Bool
                var warning: String?
            }
            let payload = Payload(
                ok: result.s3Verified,
                tokenKind: result.tokenKind.rawValue,
                accountId: connection.accountId,
                accountName: result.selectedAccount?.name,
                bucket: connection.bucket,
                buckets: result.buckets.map(\.name),
                s3Verified: result.s3Verified,
                warning: result.warning
            )
            return encodeJSON(payload)
        case .text, .markdown:
            var lines = [
                "接続確認: OK",
                "認証方式: \(result.tokenKind.displayName)",
                "アカウント: \(result.selectedAccount?.name ?? connection.accountId) (\(connection.accountId))",
                "バケット: \(connection.bucket)",
            ]
            if let warning = result.warning {
                lines.append("注意: \(warning)")
            }
            return lines.joined(separator: "\n")
        }
    }

    private static func renderFolders(_ folders: [R2Folder], format: OutputFormat) -> String {
        switch format {
        case .json:
            return encodeJSON(folders)
        case .text, .markdown:
            if folders.isEmpty { return "フォルダはありません。" }
            return folders.map { "\($0.name)\t\($0.id)" }.joined(separator: "\n")
        }
    }

    private static func renderList(_ items: [R2MeetingSummary], format: OutputFormat) -> String {
        switch format {
        case .json:
            return encodeJSON(items)
        case .markdown:
            if items.isEmpty { return "会議はありません。" }
            var lines = ["| ID | 開始時刻 | 題名 | フォルダ | 話者 | 文字起こし |", "|---|---|---|---|---|---|"]
            for item in items {
                let folder = item.folderName ?? "-"
                let participants = item.participants.isEmpty ? "-" : item.participants.joined(separator: "、")
                let transcript = item.hasTranscript ? (item.pass ?? "あり") : "なし"
                lines.append("| \(item.id) | \(R2Formatting.iso8601(item.startedAt)) | \(item.displayTitle) | \(folder) | \(participants) | \(transcript) |")
            }
            return lines.joined(separator: "\n")
        case .text:
            if items.isEmpty { return "会議はありません。" }
            return items.map { item in
                let folder = item.folderName.map { "[\($0)] " } ?? ""
                let pass = item.hasTranscript ? (item.pass ?? "transcript") : "no-transcript"
                return "\(item.id)  \(R2Formatting.iso8601(item.startedAt))  \(folder)\(item.displayTitle)  (\(pass))"
            }.joined(separator: "\n")
        }
    }

    private static func renderDetail(_ detail: R2MeetingDetail, format: OutputFormat, includeDropped: Bool) -> String {
        switch format {
        case .json:
            var copy = detail
            if !includeDropped, let transcript = copy.transcript {
                var filtered = transcript
                filtered.segments = transcript.visibleSegments
                copy.transcript = filtered
            }
            return encodeJSON(copy)
        case .markdown:
            if !includeDropped, let md = detail.markdown, !md.isEmpty {
                return md.trimmingCharacters(in: .newlines)
            }
            var lines = ["# \(detail.record.title ?? detail.record.id)"]
            lines.append("- ID: \(detail.record.id)")
            lines.append("- 開始: \(R2Formatting.iso8601(detail.record.startedAt))")
            if let ended = detail.record.endedAt {
                lines.append("- 終了: \(R2Formatting.iso8601(ended))")
            }
            if let folder = detail.summary?.folderName {
                lines.append("- フォルダ: \(folder)")
            }
            lines.append("")
            if let transcript = detail.transcript {
                let segments = includeDropped ? transcript.segments : transcript.visibleSegments
                if segments.isEmpty {
                    lines.append("（発言がありません）")
                } else {
                    for seg in segments {
                        let dropped = seg.dropped.map { " [dropped:\($0)]" } ?? ""
                        lines.append("**\(seg.speakerDisplayName)** (\(R2Formatting.timestamp(seg.start)))\(dropped): \(seg.text)")
                        lines.append("")
                    }
                }
            } else {
                lines.append("（文字起こしがありません）")
            }
            return lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
        case .text:
            var lines = ["\(detail.record.title ?? detail.record.id) (\(detail.record.id))"]
            if let transcript = detail.transcript {
                let segments = includeDropped ? transcript.segments : transcript.visibleSegments
                for seg in segments {
                    lines.append("[\(R2Formatting.timestamp(seg.start))] \(seg.speakerDisplayName): \(seg.text)")
                }
            } else {
                lines.append("（文字起こしがありません）")
            }
            return lines.joined(separator: "\n")
        }
    }

    private static func renderSearch(_ hits: [R2SearchHit], query: String, format: OutputFormat) -> String {
        switch format {
        case .json:
            return encodeJSON(hits)
        case .markdown:
            if hits.isEmpty { return "「\(query)」に一致する会議はありません。" }
            var lines: [String] = []
            for hit in hits {
                lines.append("## \(hit.title ?? hit.meetingId) (`\(hit.meetingId)`)")
                for snippet in hit.snippets {
                    lines.append("- [\(R2Formatting.timestamp(snippet.start))] **\(snippet.speaker)**: \(snippet.text)")
                }
                lines.append("")
            }
            return lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
        case .text:
            if hits.isEmpty { return "「\(query)」に一致する会議はありません。" }
            var lines: [String] = []
            for hit in hits {
                let folder = hit.folderName.map { "[\($0)] " } ?? ""
                lines.append("\(hit.meetingId)  \(folder)\(hit.title ?? hit.meetingId)")
                for snippet in hit.snippets {
                    lines.append("  [\(R2Formatting.timestamp(snippet.start))] \(snippet.speaker): \(snippet.text)")
                }
            }
            return lines.joined(separator: "\n")
        }
    }

    private static func encodeJSON<T: Encodable>(_ value: T) -> String {
        guard let data = try? R2JSON.makeEncoder(pretty: true).encode(value) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Argument parsing

    private struct ParsedArgs {
        var options: [String: String] = [:]
        var flags: Set<String> = []
        var positionals: [String] = []

        func option(_ name: String) -> String? { options[name] }
        func flag(_ name: String) -> Bool { flags.contains(name) }
    }

    private static let valueOptions: Set<String> = ["format", "folder", "since", "until", "limit", "config"]
    private static let booleanFlags: Set<String> = ["include-dropped", "title-only"]

    private static func parseArgs(_ args: [String]) throws -> ParsedArgs {
        var parsed = ParsedArgs()
        var index = 0
        while index < args.count {
            let arg = args[index]
            if arg.hasPrefix("--") {
                let raw = String(arg.dropFirst(2))
                if let eq = raw.firstIndex(of: "=") {
                    let name = String(raw[..<eq])
                    let value = String(raw[raw.index(after: eq)...])
                    parsed.options[name] = value
                } else if booleanFlags.contains(raw) {
                    parsed.flags.insert(raw)
                } else if valueOptions.contains(raw) {
                    guard index + 1 < args.count else {
                        throw CLIError("オプション --\(raw) の値がありません。")
                    }
                    index += 1
                    parsed.options[raw] = args[index]
                } else {
                    throw CLIError("未知のオプション --\(raw) です。")
                }
            } else {
                parsed.positionals.append(arg)
            }
            index += 1
        }
        return parsed
    }

    private static func parseFormat(_ raw: String?, default defaultFormat: OutputFormat) throws -> OutputFormat {
        guard let raw else { return defaultFormat }
        guard let format = OutputFormat(rawValue: raw.lowercased()) else {
            throw CLIError("未知の形式「\(raw)」です（text / json / markdown）。")
        }
        return format
    }

    private static func parseDateOption(_ raw: String?, name: String) throws -> Date? {
        guard let raw else { return nil }
        guard let date = R2Formatting.parseDateFilter(raw) else {
            throw CLIError("\(name) の日付形式が正しくありません（例: 2026-12-18 または ISO 8601）。")
        }
        return date
    }

    private static func parseIntOption(_ raw: String?, name: String) throws -> Int? {
        guard let raw else { return nil }
        guard let value = Int(raw), value >= 0 else {
            throw CLIError("\(name) は 0 以上の整数で指定してください。")
        }
        return value
    }

    private struct CLIError: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }
}

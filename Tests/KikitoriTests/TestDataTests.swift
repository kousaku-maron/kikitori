import CryptoKit
import Foundation
import MeetModel
import SpeakerScenes
import XCTest

/// The repository is public, so its test data may hold only the texts of
/// Packages/MeetingSpeakers/Scenes/allowed-texts.txt. This says where another text is, and not what it
/// is, because the log of CI is public too. KIKITORI_SHOW_TEXTS=1 shows it, on your own machine.
final class TestDataTests: XCTestCase {
    func testTestDataHoldsOnlyAllowedTexts() throws {
        let environment = ProcessInfo.processInfo.environment
        // Another checkout, to look at old commits.
        let root = environment["KIKITORI_TEST_DATA_ROOT"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = TestData(root: root, allowed: try .ofRepository(), showsTexts: environment["KIKITORI_SHOW_TEXTS"] != nil)
        let files = try data.files()
        if environment["KIKITORI_TEST_DATA_ROOT"] == nil {
            XCTAssertTrue(files.contains { $0.hasPrefix("Packages/MeetingSpeakers/Scenes/") } && files.contains { $0.contains("/Fixtures/") }
                && files.contains { $0.hasPrefix("experiments/meet-speaker/scenes/") } && files.contains { $0.contains("/fixture/") }, "the data moved")
        }
        for file in files { for problem in try data.problems(in: file) { XCTFail(problem) } }
    }

    /// A name fails wherever it is put, and is not in the message.
    func testANameAnywhereFails() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-data-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let data = TestData(root: root, allowed: try .ofRepository(), showsTexts: false)
        func problems(_ path: String, _ text: String) throws -> [String] {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
            return try data.problems(in: path)
        }
        let scene = "Packages/MeetingSpeakers/Scenes/turns/"
        for (path, text) in [(scene + "ax.jsonl", #"{"title":"Participant A"}"# + "\n" + #"{"classes":["DYfzY"],"domId":"c180","path":"0.1","value":"23:46"}"#),
                             (scene + "truth.json", #"[{"who":"Participant B","text":"はい、六人です。名簿は今日の夕方に送ります。"}]"#),
                             (scene + "groq.json", #"{"segments":[{"text":"お願いします"}],"words":[{"word":"お願い"},{"word":"します"}]}"#),
                             ("experiments/meet-speaker/scenes/turns.txt", "wait 2\nsay B はい、六人です。名簿は今日の夕方に送ります。\ncamera B\n")] {
            XCTAssertEqual(try problems(path, text), [], path)
        }
        let name = "高橋 ナオ"
        for (path, text) in [(scene + "ax.jsonl", "{}\n{\"title\":\"\(name)\"}"), (scene + "ax.jsonl", "{\"desc\":\"\(name) さんのマイクをミュート\"}"),
                             (scene + "ax.jsonl", "{\"classes\":[\"\(name)\"]}"), (scene + "ax.jsonl", "{\"\(name)\":1}"),
                             (scene + "ax.jsonl", "{\"url\":\"https://meet.google.com/xxx-xxxx-xxx?authuser=\(name)\"}"),
                             (scene + "truth.json", "[{\"text\":\"はい、\(name)です。\"}]"), (scene + "scene.json", "{\"note\":\"\(name)\"}"),
                             (scene + "groq.json", "{\"segments\":[{\"text\":\"お願いします\"}],\"words\":[{\"word\":\"\(name)\"}]}"),
                             (scene + "new.json", "{\"label\":\"Participant A\"}"), (scene + "notes.txt", name), (scene + "broken.json", name),
                             (scene + "other.m4a", name), ("experiments/meet-speaker/scenes/turns.txt", "say B \(name)です。"),
                             ("experiments/meet-speaker/scenes/turns.txt", "# \(name)"), ("experiments/meet-speaker/scenes/turns.txt", "tab \(name)"),
                             ("Tests/KikitoriTests/Fixtures/\(name).json", "{}")] {
            let found = try problems(path, text)
            XCTAssertFalse(found.isEmpty, "\(path) \(text)")
            XCTAssertFalse(found.contains { $0.contains(name) }, "the message shows the name")
        }
    }
}

/// The scenes and fixtures of a checkout.
private struct TestData {
    let root: URL
    let allowed: AllowedTexts
    let showsTexts: Bool

    /// What these keys hold is for machines, and has a shape that text does not. The classes and ids
    /// of Meet are too many and change too often to list.
    private static let shapes: [String: String] = [
        "classes": "[A-Za-z0-9_-]*", "domId": "[A-Za-z0-9_-]*", "role": "AX[A-Za-z]+", "subrole": "AX[A-Za-z]+",
        "path": "[0-9.]*", "removed": "[0-9.]*", "nodeId": "-?[0-9]+", "parentId": "-?[0-9]+", "childIds": "-?[0-9]+",
        "rgb": "[A-Za-z0-9+/=]*", "border-top-width": "[0-9.]+px", "outline-width": "[0-9.]+px",
        "border-top-color": #"rgba?\([0-9., ]+\)"#, "outline-color": #"rgba?\([0-9., ]+\)"#,
    ]
    private static let keys: Set<String> = [
        // ax.jsonl and the trees of fixtures
        "t", "windows", "full", "isVisible", "labels", "nodes", "url", "title", "desc", "value", "help", "pictures", "x", "y", "w", "h",
        "axNodes", "ignored", "name", "description", "backendDOMNodeId", "styles",
        // scene.json, truth.json, and what a fixture expects
        "note", "seconds", "limits", "page", "voices", "right", "wrong", "start", "end", "who", "text", "label", "expected", "participants",
        "speaking", "signal", "me", "inCall", "canTellSpeaking", "place", "tiles", "muted", "micMuted", "unreadable",
        // groq.json
        "segments", "words", "word", "no_speech_prob", "avg_logprob", "compression_ratio", "task", "language", "duration", "id", "seek",
        "tokens", "temperature",
        // mic.json
        "switches", "time",
    ]

    /// What git has or would add in the folders of test data.
    func files() throws -> [String] {
        let git = Process(), pipe = Pipe()
        git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        git.arguments = ["-C", root.path, "ls-files", "-z", "--cached", "--others", "--exclude-standard"]
        git.standardOutput = pipe
        try git.run()
        let paths = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\0").map(String.init)
        git.waitUntilExit()
        guard git.terminationStatus == 0 else { throw CocoaError(.fileReadUnknown) }
        return paths.filter { path in
            // Copies of the public files of other projects, for the watch script.
            if path.hasPrefix("experiments/meet-speaker/upstream/") { return false }
            // Prose and code, which people read in review. The list itself is one of them.
            if path.hasSuffix(".md") || path.hasSuffix(".mjs") || path == "Packages/MeetingSpeakers/Scenes/allowed-texts.txt" { return false }
            let folders = path.split(separator: "/").dropLast().map { $0.lowercased() }
            return folders.contains { ["scenes", "fixtures", "fixture"].contains($0) } && FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
        }
    }

    func problems(in path: String) throws -> [String] {
        let data = try Data(contentsOf: root.appendingPathComponent(path))
        var problems: [String] = []
        let parts = path.split(separator: "/").map(String.init)
        let start = parts.lastIndex { ["scenes", "fixtures", "fixture"].contains($0.lowercased()) } ?? 0
        var shown = path
        for part in parts[(start + 1)...] where !allowed.holds((part as NSString).deletingPathExtension, in: .data) {
            shown = showsTexts ? path : parts[...start].joined(separator: "/") + "/(a new name)"
            problems.append("\(shown): this name of a file or folder is not in allowed-texts.txt")
        }
        func report(_ place: String, _ text: String) {
            problems.append("\(shown):\(place): a text that is not in allowed-texts.txt" + (showsTexts ? ": \(text)" : ""))
        }
        switch (path as NSString).pathExtension {
        case "json", "jsonl":
            let pieces = path.hasSuffix("l") ? data.split(separator: 0x0A, omittingEmptySubsequences: false).map { Data($0) } : [data]
            for (i, piece) in pieces.enumerated() where !piece.isEmpty {
                let line = pieces.count > 1 ? "\(i + 1):" : ""
                guard let json = try? JSONSerialization.jsonObject(with: piece, options: .fragmentsAllowed) else { report(line, "not JSON"); continue }
                read(json, key: "") { report(line + $0, $1) }
            }
        case "txt":
            for (i, line) in String(decoding: data, as: UTF8.self).components(separatedBy: "\n").enumerated() {
                unknown(inStep: line).forEach { report("\(i + 1)", $0) }
            }
        default:
            let sum = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            if !allowed.holds("\(sum)  \(path)", in: .files) {
                problems.append("\(shown): its SHA-256 is not in allowed-texts.txt" + (showsTexts ? ": \(sum)" : ""))
            }
        }
        return problems
    }

    private func read(_ json: Any, key: String, report: (String, String) -> Void) {
        switch json {
        case let object as [String: Any]:
            // The words are pieces of the segments, so together they must be the same text.
            var object = object
            if let words = object["words"] as? [[String: Any]], let segments = object["segments"] as? [[String: Any]] {
                func joined(_ parts: [[String: Any]], _ key: String) -> String {
                    parts.compactMap { $0[key] as? String }.joined().filter { !$0.isWhitespace }
                }
                if joined(words, "word") != joined(segments, "text") { report("words", "the words are not those of the segments") }
                object["words"] = words.map { word in word.filter { $0.key != "word" } }
            }
            for (name, value) in object.sorted(by: { $0.key < $1.key }) {
                let known = Self.keys.contains(name) || Self.shapes[name] != nil || matches(name, "[0-9.]*")
                if !known { report("(a new key)", name) }
                // Where the keys are ids or paths of nodes, the key above says what they hold.
                read(value, key: matches(name, "[0-9.]*") ? key : name, report: report)
            }
        case let list as [Any]:
            for value in list { read(value, key: key, report: report) }
        case let text as String:
            let fits = Self.shapes[key].map { matches(text, $0) } ?? (allowed.allows(text) || allowed.holds(text, in: .speech, .data))
            if !fits { report(Self.keys.contains(key) || Self.shapes[key] != nil ? key : "(a new key)", text) }
        default: break
        }
    }

    /// The texts of one line of a script that are not on the list.
    private func unknown(inStep line: String) -> [String] {
        if line.isEmpty { return [] }
        if line.hasPrefix("#") { return allowed.holds(String(line.dropFirst()), in: .data) ? [] : [line] }
        if line.hasPrefix("note ") { return allowed.holds(String(line.dropFirst(5)), in: .data) ? [] : [line] }
        if line.hasPrefix("say ") {
            return line.dropFirst(4).components(separatedBy: " | ").filter {
                !matches(String($0.prefix(2)), "[A-Z] ") || !allowed.holds(String($0.dropFirst(2)), in: .speech)
            }
        }
        return matches(line, "(wait [0-9.]+|camera [A-Z]|tab|back|minimize|restore|cover|uncover|open-small|close-small|mic|key|muted-by [A-Z]|leave)") ? [] : [line]
    }

    private func matches(_ text: String, _ pattern: String) -> Bool { text.range(of: #"\A(?:\#(pattern))\z"#, options: .regularExpression) != nil }
}

import AppKit
import SwiftUI
import XCTest
@testable import Kikitori
@testable import MeetingCore

/// Renders every page of the settings in every state, light and dark, in the three text sizes.
/// Runs only when asked: `KIKITORI_SETTINGS_SNAPSHOT_DIR=/tmp/kikitori-settings swift test --filter SettingsSnapshots`
@MainActor
final class SettingsSnapshots: XCTestCase {
    func testRenderSettings() throws {
        guard let path = ProcessInfo.processInfo.environment["KIKITORI_SETTINGS_SNAPSHOT_DIR"] else {
            throw XCTSkip("set KIKITORI_SETTINGS_SNAPSHOT_DIR to render the settings")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-settings-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let stage = try SettingsStage(in: scratch)
        defer { stage.end() }

        let few = try DesignSnapshots.sampleTerms(3, in: scratch.appendingPathComponent("few"))
        let many = try DesignSnapshots.sampleTerms(300, in: scratch.appendingPathComponent("many"))
        let unsavedPlace = scratch.appendingPathComponent("kikitori-dev/terms")
        let unsaved = try DesignSnapshots.sampleTerms(3, in: unsavedPlace)
        try FileManager.default.removeItem(at: unsavedPlace)
        try Data().write(to: unsavedPlace)
        unsaved.update { _ in }
        let receivers = try DesignSnapshots.sampleWebhooks(in: scratch.appendingPathComponent("receivers"), [nil, nil])
        let failing = try DesignSnapshots.sampleWebhooks(in: scratch.appendingPathComponent("failing"), [.status(503), .status(410), .status(401)])
        let labelled = try DesignSnapshots.sampleWebhooks(in: scratch.appendingPathComponent("labelled"), [.status(401), nil, nil],
                                                          labels: ["議事録を要約するエージェント", String(repeating: "とても長いラベル、", count: 8)])
        // Receivers of these folders only. "gone" is one that was deleted.
        func limited(_ name: String, _ folders: [Set<String>]) throws -> WebhookService {
            let webhooks = try DesignSnapshots.sampleWebhooks(in: scratch.appendingPathComponent(name), folders.map { _ in nil }, labels: ["議事録の要約", "社内の Bot"])
            for (endpoint, chosen) in zip(webhooks.state.endpoints, folders) {
                webhooks.setEvents(Set(WebhookEvent.allCases), endpoint.id)
                webhooks.setFolders(chosen, endpoint.id)
            }
            return webhooks
        }
        let folder = stage.library.folders.folders[0].id
        let inFolders = try limited("in-folders", [[folder], [folder, "gone"]]), withoutFolder = try limited("without-folder", [["gone"], []])
        let syncing = try DesignSnapshots.sampleSync(in: scratch.appendingPathComponent("sync"))
        let readOnly = try DesignSnapshots.sampleSync(in: scratch.appendingPathComponent("read-only"), failing: .notAllowed(.write))
        let first = receivers.state.endpoints[0].id, second = receivers.state.endpoints[1].id
        func installer(_ state: HaasModelInstaller.State, _ received: Int = 0) -> HaasModelInstaller { HaasModelInstaller(state: state, receivedBytes: received) }
        let broken = "ダウンロードが途切れました。つながっているか確かめて、再開してください。"

        var pages: [(String, SettingsPage, SettingsStage.Setup)] = [
            ("1-general", .category(.general), .init()),
            ("1-general-recording", .category(.general), .init(updates: Updates(isReady: true, isBusy: true, version: "0.2.0（260）"))),
            ("1-general-development", .category(.general), .init(edition: .development)),
            ("2-transcription", .category(.transcription), .init()),
            ("2-transcription-cannot-read-meet", .category(.transcription), .init(access: MeetAccess(canReadPage: false, canCapture: false))),
            ("2-transcription-cannot-capture", .category(.transcription), .init(access: MeetAccess(canCapture: false))),
            ("2-transcription-declined", .category(.transcription), .init(access: MeetAccess(canReadPage: false, isDeclined: true, canCapture: false))),
            ("2-transcription-one-browser", .category(.transcription), .init(access: MeetAccess(refusedBrowsers: ["Google Chrome"]))),
            ("2-transcription-no-model", .category(.transcription), .init(installer: installer(.absent))),
            ("3-model", .model, .init()),
            ("3-model-absent", .model, .init(installer: installer(.absent))),
            ("3-model-downloading", .model, .init(installer: installer(.downloading, 312_000_000))),
            ("3-model-paused", .model, .init(installer: installer(.paused, 312_000_000))),
            ("3-model-preparing", .model, .init(installer: installer(.preparing, 717_000_000))),
            ("3-model-failed", .model, .init(installer: installer(.failed(broken), 312_000_000))),
            ("4-dictionary", .category(.dictionary), .init(terms: few)),
            ("4-dictionary-empty", .category(.dictionary), .init()),
            ("4-dictionary-many", .category(.dictionary), .init(terms: many)),
            ("4-dictionary-unsaved", .category(.dictionary), .init(terms: unsaved)),
            ("5-storage", .category(.storage), .init()),
            ("6-connections-none", .category(.connections), .init()),
            ("6-connections", .category(.connections), .init(sync: syncing, webhooks: receivers)),
            ("6-connections-failing", .category(.connections), .init(sync: readOnly, webhooks: failing)),
            ("7-sync", .sync, .init(sync: syncing)),
            ("7-sync-none", .sync, .init()),
            ("7-sync-read-only", .sync, .init(sync: readOnly)),
            ("8-webhooks", .webhooks, .init(sync: syncing, webhooks: receivers)),
            ("8-webhooks-none", .webhooks, .init()),
            ("8-webhooks-failing", .webhooks, .init(sync: syncing, webhooks: failing)),
            ("8-webhooks-without-sync", .webhooks, .init(webhooks: receivers)),
            ("8-webhooks-labelled", .webhooks, .init(sync: syncing, webhooks: labelled)),
            ("9-webhook-labelled", .webhook(labelled.state.endpoints[0].id), .init(sync: syncing, webhooks: labelled)),
            ("9-webhook", .webhook(first), .init(sync: syncing, webhooks: receivers)),
            ("8-webhooks-folders", .webhooks, .init(sync: syncing, webhooks: inFolders)),
            ("8-webhooks-folders-gone", .webhooks, .init(sync: syncing, webhooks: withoutFolder)),
            ("9-webhook-folders", .webhook(inFolders.state.endpoints[0].id), .init(sync: syncing, webhooks: inFolders)),
            ("9-webhook-folders-one-gone", .webhook(inFolders.state.endpoints[1].id), .init(sync: syncing, webhooks: inFolders)),
            ("9-webhook-folders-gone", .webhook(withoutFolder.state.endpoints[0].id), .init(sync: syncing, webhooks: withoutFolder)),
            ("9-webhook-folders-none", .webhook(withoutFolder.state.endpoints[1].id), .init(sync: syncing, webhooks: withoutFolder)),
            ("9-webhook-without-key-or-sync", .webhook(second), .init(webhooks: receivers)),
        ]
        if let only = ProcessInfo.processInfo.environment["KIKITORI_SETTINGS_SNAPSHOT_ONLY"] { pages.removeAll { !$0.0.contains(only) } }
        for size in TextSize.allCases {
            for dark in [false, true] {
                let windows = pages.map { DesignSnapshots.host(stage.view(at: $0.1, $0.2).environment(\.textSize, size), size: SettingsStage.window, dark: dark) }
                RunLoop.main.run(until: Date().addingTimeInterval(1))
                for (window, page) in zip(windows, pages) {
                    try DesignSnapshots.draw(window, to: output.appendingPathComponent("\(page.0)-\(dark ? "dark" : "light")-\(size.rawValue).png"))
                }
            }
        }
    }
}

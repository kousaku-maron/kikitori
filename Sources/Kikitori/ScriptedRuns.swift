import AppKit
import Foundation

/// Unattended test modes that act on an existing meeting folder, then quit:
///   --export <meeting folder> <zip path>
///   --retranscribe <meeting folder>
@MainActor
enum ScriptedRuns {
    static func runIfRequested(library: MeetingLibrary) async {
        let args = CommandLine.arguments
        func value(after flag: String, offset: Int = 1) -> String? {
            guard let index = args.firstIndex(of: flag), index + offset < args.count else { return nil }
            return args[index + offset]
        }
        guard let folder = value(after: "--export") ?? value(after: "--retranscribe") else { return }
        library.refresh()
        let id = URL(fileURLWithPath: folder).lastPathComponent
        guard let item = library.items.first(where: { $0.id == id }) else {
            log.error("scripted run: no meeting \(id, privacy: .public)")
            NSApplication.shared.terminate(nil)
            return
        }
        if let zip = value(after: "--export", offset: 2) {
            await library.export(item, to: URL(fileURLWithPath: zip))
        } else {
            let started = ContinuousClock.now
            await library.retranscribe(item)
            log.info("retranscribe took \((ContinuousClock.now - started) / .seconds(1), format: .fixed(precision: 1)) s")
        }
        log.info("scripted run: \(library.messages[id] ?? "ok", privacy: .public)")
        NSApplication.shared.terminate(nil)
    }
}

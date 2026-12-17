import AppKit
import SwiftUI

@main
struct KikitoriApp: App {
    @StateObject private var recorder = Recorder()

    var body: some Scene {
        WindowGroup("kikitori") {
            ContentView(recorder: recorder)
                .frame(width: 320)
                .padding(20)
                .task { await recorder.runScriptedRecordingIfRequested() }
        }
        .windowResizability(.contentSize)
    }
}

struct ContentView: View {
    @ObservedObject var recorder: Recorder

    var body: some View {
        VStack(spacing: 16) {
            switch recorder.phase {
            case .recording(let session):
                TimelineView(.periodic(from: .now, by: 1 / 20)) { context in
                    VStack(spacing: 12) {
                        Text(elapsed(from: session.record.startedAt, to: context.date))
                            .font(.system(size: 36, weight: .medium, design: .monospaced))
                        MeterRow(label: "自分", peak: session.source.micMeter.peak)
                        MeterRow(label: "相手", peak: session.source.systemMeter.peak)
                    }
                }
            default:
                Text("00:00:00")
                    .font(.system(size: 36, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                MeterRow(label: "自分", peak: 0)
                MeterRow(label: "相手", peak: 0)
            }

            Button(action: { Task { await recorder.toggle() } }) {
                Text(buttonTitle).frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .keyboardShortcut(.space, modifiers: [])
            .disabled(isStarting)

            if case .failed(let message) = recorder.phase {
                Text(message).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            if let folder = recorder.lastFolder {
                Button("フォルダを開く") { NSWorkspace.shared.open(folder) }
                    .buttonStyle(.link)
                    .font(.caption)
            }
        }
    }

    private var isStarting: Bool {
        if case .starting = recorder.phase { return true }
        return false
    }

    private var buttonTitle: String {
        if case .recording = recorder.phase { return "停止" }
        return "録音"
    }
}

private struct MeterRow: View {
    let label: String
    let peak: Float

    var body: some View {
        HStack {
            Text(label).font(.callout).frame(width: 36, alignment: .leading)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(.green).frame(width: geometry.size.width * CGFloat(level))
                }
            }
            .frame(height: 8)
        }
    }

    /// Maps peak amplitude to 0...1 on a -60...0 dBFS scale.
    private var level: Float {
        guard peak > 0 else { return 0 }
        return min(max((20 * log10(peak) + 60) / 60, 0), 1)
    }
}

private func elapsed(from start: Date, to now: Date) -> String {
    let seconds = max(Int(now.timeIntervalSince(start)), 0)
    return String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
}

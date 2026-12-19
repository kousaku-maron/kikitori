import AppKit
import SwiftUI

/// Writes every picture under the folder given as the first argument, after checking the text contrast.
@MainActor func renderAll(to root: URL) throws {
    func save(_ view: some View, _ folder: String, _ name: String) throws {
        let renderer = ImageRenderer(content: view.environment(\.locale, Locale(identifier: "ja_JP")))
        renderer.scale = 2
        let dir = root.appending(path: folder)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let png = NSBitmapImageRep(cgImage: renderer.cgImage!).representation(using: .png, properties: [:])!
        try png.write(to: dir.appending(path: "\(name).png"))
    }
    let sets: [(String, (Palette) -> [(String, AnyView)], [Palette])] = [
        ("direction-a-paper", { let d = Paper(p: $0); return [("list", AnyView(d.list)), ("recording", AnyView(d.recording)), ("detail", AnyView(d.detail)), ("detail-bubbles", AnyView(d.bubbles)), ("settings", AnyView(d.settings(haas: false))), ("settings-haas", AnyView(d.settings(haas: true)))] }, [Paper.light, Paper.dark]),
        ("direction-b-console", { let d = Console(p: $0); return [("list", AnyView(d.list)), ("recording", AnyView(d.recording)), ("detail", AnyView(d.detail)), ("settings", AnyView(d.settings(haas: false))), ("settings-haas", AnyView(d.settings(haas: true)))] }, [Console.light, Console.dark]),
        ("direction-c-air", { let d = Air(p: $0); return [("list", AnyView(d.list)), ("recording", AnyView(d.recording)), ("detail", AnyView(d.detail)), ("settings", AnyView(d.settings(haas: false))), ("settings-haas", AnyView(d.settings(haas: true)))] }, [Air.light, Air.dark]),
    ]
    for (folder, screens, palettes) in sets {
        for p in palettes {
            let mode = p.dark ? "dark" : "light"
            for (name, text) in [("ink", p.ink), ("second", p.second), ("faint", p.faint)] {
                let worst = [p.panel, p.fill, p.hover, p.raised].map { contrast(text, $0) }.min()!
                if worst < 4.5 { print("LOW \(folder) \(mode) \(name) \(String(format: "%.2f", worst))") }
            }
            if contrast(p.onStrong, p.strong) < 4.5 { print("LOW \(folder) \(mode) button") }
            for (name, view) in screens(p) { try save(view, folder, "\(name)-\(mode)") }
        }
    }
}

try MainActor.assumeIsolated { try renderAll(to: URL(filePath: CommandLine.arguments[1])) }

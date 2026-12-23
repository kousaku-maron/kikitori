import CryptoKit
import Foundation
import MeetingCore

/// The speech model that runs on this Mac: Haas-ja-v1.5 by Third Intelligence (Apache 2.0), the
/// INT8 Core ML build. The app holds the hash of every file, so what it runs is exactly this.
struct HaasModel {
    struct File: Equatable {
        let path: String
        let bytes: Int
        let sha256: String
    }

    let revision: String
    let source: URL
    let files: [File]

    var downloadBytes: Int { files.map(\.bytes).reduce(0, +) }

    /// What people call it.
    static let title = "Haas-ja-v1.5"
    /// What transcript.json calls it.
    static let name = "haas-ja-v1.5-int8"

    static let current = HaasModel(revision: revision, source: source, files: [
        File(path: "config.json", bytes: 916, sha256: "22737bb36eca13f11ef4b123a3c15fe663ce24e397ae503cb0600ccbc7044013"),
        File(path: "decoder.bin", bytes: 25_019_004, sha256: "204b6001f3b2e7b7bd0e1092f74b2ce65eac72ba6fb7016ea93a9c59aa74a02a"),
        File(path: "encoder.mlpackage/Data/com.apple.CoreML/model.mlmodel", bytes: 4_522_092, sha256: "05536687edd6169dc6dc263e6e1ec9db129a6dc62a6e07a5e4c35a4f29c00c52"),
        File(path: "encoder.mlpackage/Data/com.apple.CoreML/weights/weight.bin", bytes: 635_690_510, sha256: "b45ac06e13e2e069ece599b3d7843116289e23652cb005340ef5b84886963420"),
        File(path: "encoder.mlpackage/Manifest.json", bytes: 617, sha256: "1c975d88700f7a8e5c8da44ff991174a18965684f75346c3c2a593cc8b8aa7b6"),
        File(path: "mel_filterbank.f32", bytes: 131_584, sha256: "eb5cf9eb93b8038062ebc849b14ec85098abe1c915bc22262be8ad336bcf563a"),
        File(path: "mel_window.f32", bytes: 1_600, sha256: "6a66c2c694505b41b8987c4885a618e1a32612b43a4935a208a3c9c956b22d02"),
        File(path: "speaker.mlpackage/Data/com.apple.CoreML/model.mlmodel", bytes: 439_541, sha256: "a7dcf44e354f716258b2173b34988292e579df5144d865e7123b7ba75e202b00"),
        File(path: "speaker.mlpackage/Data/com.apple.CoreML/weights/weight.bin", bytes: 50_800_064, sha256: "13a78a7d6f35498948a22c42b857093723566f12e0dbc90566a7abb5ec9c2fe8"),
        File(path: "speaker.mlpackage/Manifest.json", bytes: 617, sha256: "395a8d90764c2cdd295ed10062abe1e2e4c34d3991db6a55884a19a176651a80"),
        File(path: "tokenizer.json", bytes: 405_686, sha256: "84b89b105a1fad5df41331da14326f3edb80ecb9970a9bda5f1892b5c278a832"),
        File(path: "vocab.json", bytes: 23_661, sha256: "156c91933e9297a962ace483cf6a82af744e973c68ed6087b9b283ea0ed5c0d0"),
    ])

    private static let revision = "d94a9ea278fe0b23d2e4fcc3c4d5e11d547ee061"
    private static let source = URL(string: "https://huggingface.co/third-intelligence/Haas-ja-v1.5-CoreML/resolve/\(revision)/Haas-ja-v1.5-int8/")!
}

/// Where the model lives. Files arrive in `partial`; `installed` appears only once all of them are
/// there and checked.
struct HaasModelFolder {
    let model: HaasModel
    /// Holds only models, so deleting the model deletes all of it.
    let root: URL
    /// Where macOS keeps what it compiled for the Neural Engine, for this app.
    let systemCache: URL
    /// Another app's copy of the model. It is only read.
    var otherApp: URL?

    static let current = HaasModelFolder(
        model: .current,
        root: root(of: .current),
        systemCache: AppEdition.current.cacheDirectory.appendingPathComponent("com.apple.e5rt.e5bundlecache", isDirectory: true),
        otherApp: AppEdition.current == .development
            ? root(of: .release).appendingPathComponent(HaasModel.current.revision, isDirectory: true) : nil)

    private static func root(of edition: AppEdition) -> URL {
        edition.dataDirectory.appendingPathComponent("models", isDirectory: true)
    }

    var installed: URL { root.appendingPathComponent(model.revision, isDirectory: true) }
    var partial: URL { root.appendingPathComponent(model.revision + ".partial", isDirectory: true) }

    var isInstalled: Bool { FileManager.default.fileExists(atPath: installed.path) }

    /// How much of the download is on disk.
    var receivedBytes: Int { model.files.map { Self.size(of: partial.appendingPathComponent($0.path)) }.reduce(0, +) }

    /// Creates `partial`, out of reach of backups: the model can always be downloaded again.
    func makePartial() throws {
        try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: true)
        var (root, values) = (root, URLResourceValues())
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
    }

    /// Installs the other app's model if it has one, and returns whether it did. APFS copies no
    /// data, so this takes neither time nor disk, and either app can delete its own afterwards.
    func installFromOtherApp() -> Bool {
        guard let otherApp, FileManager.default.fileExists(atPath: otherApp.path) else { return false }
        let copy = root.appendingPathComponent(model.revision + ".copy", isDirectory: true)
        do {
            try? FileManager.default.removeItem(at: copy)
            try FileManager.default.copyItem(at: otherApp, to: copy)
            try FileManager.default.moveItem(at: copy, to: installed)
            try? FileManager.default.removeItem(at: partial)
            return true
        } catch {
            log.error("could not copy the other app's model: \(String(describing: error), privacy: .public)")
            try? FileManager.default.removeItem(at: copy)
            return false
        }
    }

    /// The first file that is not what it should be. It is deleted, so that the next try gets it anew.
    func firstBadFile() throws -> HaasModel.File? {
        for file in model.files {
            let url = partial.appendingPathComponent(file.path)
            guard try Self.sha256(of: url) != file.sha256 else { continue }
            try? FileManager.default.removeItem(at: url)
            return file
        }
        return nil
    }

    func remove() throws {
        for url in [root, systemCache] where FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    static func size(of url: URL) -> Int {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
    }

    private static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while try autoreleasepool(invoking: {
            guard let data = try handle.read(upToCount: 4 << 20), !data.isEmpty else { return false }
            hash.update(data: data)
            return true
        }) { try Task.checkCancellation() }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

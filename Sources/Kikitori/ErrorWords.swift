import CoreAudio
import Foundation
import HaasCoreML
import os

/// Short Japanese for the errors that come from below the app. macOS words them in the language of
/// the Mac, at length and with the name of a file that the user never sees; Core Audio and Core ML
/// give a number and a call in English. The log keeps what they said.
enum ErrorWords {
    /// Without a full stop. nil for an error that already says it in the app's own words.
    static func phrase(for error: Error) -> String? {
        guard let words = words(for: error) else { return nil }
        log.error("shown as \(words, privacy: .public): \(String(describing: error), privacy: .public)")
        return words
    }

    private static func words(for error: Error) -> String? {
        switch error {
        case let error as HaasError: model(error)
        case let error as CoreAudioError: sound(error.status)
        case is DecodingError: "ファイルの中身を読めません"
        case is EncodingError: "ファイルの中身を作れません"
        case is CustomNSError: system(error as NSError)
        default: type(of: error) is NSError.Type ? system(error as NSError) : nil
        }
    }

    private static func system(_ error: NSError) -> String {
        // Cocoa often gives a general code, and the cause under it.
        let chain = Array(sequence(first: error) { $0.userInfo[NSUnderlyingErrorKey] as? NSError }.prefix(4))
        return chain.lazy.compactMap(known).first ?? "macOS のエラーです。\(error.domain) \(error.code)"
    }

    private static func known(_ error: NSError) -> String? {
        switch error.domain {
        case NSCocoaErrorDomain: file(CocoaError.Code(rawValue: error.code))
        case NSPOSIXErrorDomain: POSIXErrorCode(rawValue: Int32(error.code)).flatMap(file)
        case NSURLErrorDomain: "通信できませんでした"
        default: nil
        }
    }

    private static let (full, denied, readOnly) = ("ディスクの空きが足りません", "ファイルを読み書きする許可がありません", "書き込めないディスクです")
    private static let (missing, taken, broken) = ("ファイルかフォルダが見つかりません", "同じ名前のファイルがあります", "ファイルの中身を読めません")

    private static func file(_ code: CocoaError.Code) -> String? {
        switch code {
        case .fileWriteOutOfSpace: full
        case .fileReadNoPermission, .fileWriteNoPermission: denied
        case .fileWriteVolumeReadOnly: readOnly
        case .fileNoSuchFile, .fileReadNoSuchFile: missing
        case .fileWriteFileExists: taken
        case .fileReadCorruptFile, .fileReadInapplicableStringEncoding, .propertyListReadCorrupt, .coderReadCorrupt: broken
        default: nil
        }
    }

    private static func file(_ code: POSIXErrorCode) -> String? {
        switch code {
        case .ENOSPC, .EDQUOT: full
        case .EACCES, .EPERM: denied
        case .EROFS: readOnly
        case .ENOENT, .ENOTDIR: missing
        case .EEXIST: taken
        default: nil
        }
    }

    private static func sound(_ status: OSStatus) -> String {
        status == kAudioHardwareBadDeviceError ? "マイクが見つかりません" : "macOS の音の機能がエラーを返しました。番号は \(status) です"
    }

    private static func model(_ error: HaasError) -> String {
        switch error {
        case .missingFile: "モデルのファイルが足りません"
        case .loadFailed: "モデルを読み込めません。ディスクの空きが少ないと起きることがあります"
        case .unsupported: "モデルのファイルが、この版の kikitori に合いません"
        case .invalidInput: "モデルが音声を読めませんでした"
        }
    }
}

#if canImport(os)
import os

let log = Logger(subsystem: AppEdition.current.identifier, category: "capture")
#else
/// The app logs only on a Mac. This takes the same messages where the tests run without one.
struct Logger {
    struct Message: ExpressibleByStringInterpolation {
        struct StringInterpolation: StringInterpolationProtocol {
            enum Privacy { case `public` }
            init(literalCapacity: Int, interpolationCount: Int) {}
            mutating func appendLiteral(_ literal: String) {}
            mutating func appendInterpolation(_ value: String, privacy: Privacy) {}
        }
        init(stringLiteral value: String) {}
        init(stringInterpolation: StringInterpolation) {}
    }
    func error(_ message: Message) {}
}

let log = Logger()
#endif

import Foundation

/// Real logs captured with Xcode 27.2 and Swift 6.4.2, bundled so the demo app and the tests
/// read the same bytes. Machine paths, the Mac's device id, a per-user cache folder, the time-zone
/// offset and a run-script phase's environment dump were replaced (see the README).
public enum SampleLog: String, CaseIterable, Sendable, Identifiable {
    case compileError = "xcodebuild-compile-error"
    case linkerError = "xcodebuild-linker-error"
    case scriptFailure = "xcodebuild-script-failure"
    case testFailure = "xcodebuild-test-failure"
    case swiftTestFailure = "swift-test-failure"
    case success = "xcodebuild-success"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .compileError: "Compile errors (xcodebuild)"
        case .linkerError: "Linker error (xcodebuild)"
        case .scriptFailure: "Run-script failure (xcodebuild)"
        case .testFailure: "Failing tests (xcodebuild test)"
        case .swiftTestFailure: "Failing tests (swift test)"
        case .success: "Clean build (xcodebuild)"
        }
    }

    /// The full log text, or nil if the resource is missing from the bundle.
    public func load() -> String? {
        guard let url = Bundle.module.url(forResource: rawValue, withExtension: "log", subdirectory: "Samples") else {
            return nil
        }
        return try? String(contentsOf: url, encoding: .utf8)
    }
}

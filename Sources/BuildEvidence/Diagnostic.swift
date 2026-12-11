/// One compiler or linker diagnostic found in a build log.
public struct Diagnostic: Equatable, Hashable, Codable, Sendable {
    public enum Severity: String, Codable, Sendable {
        case error
        case warning
    }

    public let severity: Severity
    /// Source file, if the line carried a location. Linker and driver errors usually do not.
    public let file: String?
    public let line: Int?
    public let column: Int?
    public let message: String

    public init(severity: Severity, file: String?, line: Int?, column: Int?, message: String) {
        self.severity = severity
        self.file = file
        self.line = line
        self.column = column
        self.message = message
    }
}

/// One failing test assertion (XCTest) or recorded issue (Swift Testing).
public struct TestFailure: Equatable, Hashable, Codable, Sendable {
    public let testName: String
    public let file: String?
    public let line: Int?
    public let message: String

    public init(testName: String, file: String?, line: Int?, message: String) {
        self.testName = testName
        self.file = file
        self.line = line
        self.message = message
    }
}

/// What the log says happened.
///
/// `unknown` is deliberate: a log with no success marker is never reported as a success,
/// because a truncated or crashed run looks exactly like that.
public enum Outcome: String, Codable, Sendable {
    case succeeded
    case failed
    case unknown
}

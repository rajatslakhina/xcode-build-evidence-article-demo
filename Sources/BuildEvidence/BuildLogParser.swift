import Foundation

/// The structured content of one `xcodebuild` or `swift build` / `swift test` log.
public struct ParsedLog: Equatable, Codable, Sendable {
    public let outcome: Outcome
    /// Unique errors, in the order they first appear.
    public let errors: [Diagnostic]
    /// Unique failing tests, in the order they first appear.
    public let testFailures: [TestFailure]
    /// Number of unique warnings. Warnings are counted, never listed.
    public let warningCount: Int
    /// Size of the raw log in UTF-8 bytes.
    public let rawLogBytes: Int
    /// The lines that best explain a failure with no error line: the first
    /// `Command … failed with a nonzero exit code` line and the two lines before it (usually the
    /// failing script's own output). If there is no such line, the last non-empty lines before the
    /// first failure marker.
    public let tail: [String]
    /// The commands `xcodebuild` lists under "The following build commands failed:".
    public let failedCommands: [String]

    /// Build one yourself to pack evidence from another source (an `.xcresult` export, a CI API).
    public init(
        outcome: Outcome, errors: [Diagnostic], testFailures: [TestFailure], warningCount: Int,
        rawLogBytes: Int, tail: [String], failedCommands: [String]
    ) {
        self.outcome = outcome
        self.errors = errors
        self.testFailures = testFailures
        self.warningCount = warningCount
        self.rawLogBytes = rawLogBytes
        self.tail = tail
        self.failedCommands = failedCommands
    }

    /// True when the log says the run failed but the parser found nothing to show.
    /// The packet then says so out loud instead of looking clean.
    public var isUnexplainedFailure: Bool {
        outcome == .failed && errors.isEmpty && testFailures.isEmpty
    }
}

/// Turns raw build and test output into a `ParsedLog`.
///
/// It reads the line formats that `swiftc`, `clang`, `ld`, XCTest and Swift Testing print.
/// It does not read `.xcresult` bundles; for those, use `xcresulttool`.
public enum BuildLogParser {
    /// How many non-empty lines to keep for the unexplained-failure fallback.
    public static let tailLineCount = 3
    /// How many failed commands to keep from xcodebuild's summary block.
    public static let failedCommandCount = 3

    public static func parse(_ log: String) -> ParsedLog {
        var errors: [Diagnostic] = []
        var seenErrors = Set<Diagnostic>()
        var failures: [TestFailure] = []
        var seenFailures = Set<TestFailure>()
        var warnings = Set<Diagnostic>()
        var outcome = OutcomeTracker()
        var tail: [String] = []
        var commandFailure: [String]?
        var recent: [String] = []
        var failedCommands: [String] = []
        var inFailedCommands = false
        var inUndefinedSymbols = false

        func addError(_ diagnostic: Diagnostic) {
            if seenErrors.insert(diagnostic).inserted { errors.append(diagnostic) }
        }
        func addFailure(_ failure: TestFailure) {
            if seenFailures.insert(failure).inserted { failures.append(failure) }
        }

        for rawLine in log.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
            let line = String(rawLine).trimmingSpaces()
            guard !line.isEmpty else { continue }

            outcome.read(line)
            // The tail stops at the first failure marker, so it shows what led up to the failure
            // rather than xcodebuild's closing summary.
            if !outcome.sawFailureMarker {
                tail.append(line)
                if tail.count > tailLineCount { tail.removeFirst() }
            }
            if commandFailure == nil, isCommandFailure(line) {
                commandFailure = recent + [line]
            }
            recent.append(line)
            if recent.count > tailLineCount - 1 { recent.removeFirst() }

            // xcodebuild's closing summary: an indented list of the commands that failed,
            // ended by a "(N failures)" line.
            if line == "The following build commands failed:" {
                inFailedCommands = true
                continue
            }
            if inFailedCommands {
                if line.hasPrefix("(") && line.hasSuffix(")") {
                    inFailedCommands = false
                } else if failedCommands.count < failedCommandCount, !failedCommands.contains(line) {
                    failedCommands.append(line)
                }
                continue
            }

            // The linker's useful line is the symbol name, and it is not an error line.
            // `clang: error: linker command failed` alone would hide it.
            if line.hasPrefix("Undefined symbols for architecture") || line.hasSuffix("Undefined symbols:") {
                inUndefinedSymbols = true
                continue
            }
            if inUndefinedSymbols {
                if let symbol = undefinedSymbol(in: line) {
                    addError(Diagnostic(severity: .error, file: nil, line: nil, column: nil, message: "undefined symbol: \(symbol)"))
                    continue
                }
                if line.hasPrefix("ld:") || line.contains("linker command failed") {
                    inUndefinedSymbols = false
                }
            }

            if let failure = swiftTestingIssue(in: line) ?? parallelCloneFailure(in: line) {
                addFailure(failure)
                continue
            }

            guard let diagnostic = diagnostic(in: line) else { continue }
            if let failure = xcTestFailure(from: diagnostic) {
                addFailure(failure)
                continue
            }
            switch diagnostic.severity {
            case .error: addError(diagnostic)
            case .warning: warnings.insert(diagnostic)
            }
        }

        let failed = outcome.sawFailureMarker || !errors.isEmpty || !failures.isEmpty
        return ParsedLog(
            outcome: failed ? .failed : (outcome.isCompleteSuccess ? .succeeded : .unknown),
            errors: errors,
            testFailures: failures,
            warningCount: warnings.count,
            rawLogBytes: log.utf8.count,
            tail: commandFailure ?? tail,
            failedCommands: failedCommands
        )
    }

    /// xcodebuild's line for a build step that exited non-zero, such as a run-script phase.
    static func isCommandFailure(_ line: String) -> Bool {
        line.hasPrefix("Command ") && line.contains(" failed with a nonzero exit code")
    }

    // MARK: - Outcome

    /// Decides the outcome from the markers, in order.
    ///
    /// A failure anywhere is final. A success needs a success marker and no test run left open:
    /// `Build complete!` followed by a test run that never printed its summary is `unknown`,
    /// because a hung or killed test run looks exactly like that.
    ///
    /// An `xcodebuild` log (it starts with "Command line invocation:") is held to its own
    /// markers: only `** … SUCCEEDED **` counts as success, `Build complete!` printed by a
    /// run-script phase is ignored, and if the invocation asked for `test`, a
    /// `** TEST SUCCEEDED **` (or `TEST EXECUTE SUCCEEDED`) marker is required.
    ///
    /// Without that header, a log cut between `** BUILD SUCCEEDED **` and the first test line reads as
    /// a success: in that gap xcodebuild builds the test bundle and launches the test host, and
    /// nothing says a test run has started (its "Testing started" line comes after the verdict). The same goes for a
    /// `swift test` log cut between XCTest's summary and Swift Testing's `Test run started.`.
    struct OutcomeTracker {
        private(set) var sawFailureMarker = false
        private var sawSuccess = false
        private var sawTestSuccess = false
        private var openTestRuns = 0
        /// `swift test --parallel` prints "[3/7] Testing Suite/test" as tests finish, and no
        /// XCTest suite lines when they pass. A run that stopped short of "[7/7]" is still open.
        private var parallelProgressOpen = false
        private var isXcodebuild = false
        private var expectingInvocation = false
        private var requiresTestMarker = false

        var isCompleteSuccess: Bool {
            sawSuccess && openTestRuns == 0 && !parallelProgressOpen && (!requiresTestMarker || sawTestSuccess)
        }

        static let testActions: Set<String> = ["test", "test-without-building"]

        static let failureMarkers = [
            "** BUILD FAILED **", "** TEST FAILED **", "** TEST EXECUTE FAILED **", "** TEST BUILD FAILED **",
            "** ARCHIVE FAILED **", "** CLEAN FAILED **", "** ANALYZE FAILED **", "** INSTALL FAILED **",
            "** EXPORT FAILED **"
        ]
        static let buildSuccessMarkers = [
            "** BUILD SUCCEEDED **", "** TEST BUILD SUCCEEDED **", "** ARCHIVE SUCCEEDED **",
            "** CLEAN SUCCEEDED **", "** ANALYZE SUCCEEDED **", "** INSTALL SUCCEEDED **",
            "** EXPORT SUCCEEDED **"
        ]
        static let testSuccessMarkers = ["** TEST SUCCEEDED **", "** TEST EXECUTE SUCCEEDED **"]

        mutating func read(_ line: String) {
            if expectingInvocation {
                expectingInvocation = false
                let words = line.split(whereSeparator: \.isWhitespace).map(String.init)
                requiresTestMarker = words.contains { Self.testActions.contains($0) }
                return
            }
            if line == "Command line invocation:" {
                isXcodebuild = true
                expectingInvocation = true
                return
            }
            // xcodebuild prints its `** … **` verdicts on a line of their own, so only a whole line
            // counts: a test that prints "** TEST SUCCEEDED **" mid-line can't fake a verdict.
            if Self.failureMarkers.contains(line) || BuildLogParser.isCommandFailure(line) {
                sawFailureMarker = true
                return
            }
            if Self.testSuccessMarkers.contains(line) {
                sawSuccess = true
                sawTestSuccess = true
                openTestRuns = 0
                return
            }
            if Self.buildSuccessMarkers.contains(line) {
                sawSuccess = true
                return
            }
            // SwiftPM: "Build complete! (2.31s)". In an xcodebuild log it comes from a script phase
            // running `swift build`, not from xcodebuild itself, so it doesn't count there.
            if line.hasPrefix("Build complete!") {
                if !isXcodebuild { sawSuccess = true }
                return
            }

            // XCTest: the top-level suite opens and closes a run. Inner suites are ignored.
            if line.hasPrefix("Test Suite 'All tests' ") || line.hasPrefix("Test Suite 'Selected tests' ") {
                if line.contains("' started at ") { openTestRuns += 1 }
                if line.contains("' passed at ") { close(passed: true) }
                if line.contains("' failed at ") { close(passed: false) }
                return
            }
            // A suite summary with failures, at any level, is a failure. A passing one proves
            // nothing on its own: later suites may still be running.
            if line.hasPrefix("Executed ") {
                if let failures = Self.xcTestFailureCount(in: line), failures > 0 { sawFailureMarker = true }
                return
            }
            if let progress = Self.parallelProgress(in: line) {
                parallelProgressOpen = progress.done < progress.total
                return
            }
            // Swift Testing: "Test run started." … "Test run with 9 tests in 2 suites passed after 0.01 seconds."
            if line.hasSuffix("Test run started.") {
                openTestRuns += 1
                return
            }
            if line.contains("Test run with ") {
                if line.contains(" failed after ") { close(passed: false) }
                if line.contains(" passed after ") { close(passed: true) }
            }
        }

        /// The failure count in "Executed 3 tests, with 1 failure (0 unexpected) …" and in
        /// "Executed 3 tests, with 1 test skipped and 0 failures (0 unexpected) …": the number
        /// right before " failure", not the first number after "with".
        static func xcTestFailureCount(in line: String) -> Int? {
            guard let with = line.range(of: ", with "),
                  let failure = line.range(of: " failure", range: with.upperBound..<line.endIndex) else { return nil }
            let digits = line[with.upperBound..<failure.lowerBound].reversed().prefix(while: \.isNumber)
            return digits.isEmpty ? nil : Int(String(digits.reversed()))
        }

        /// "[3/7] Testing CartTests.CartXCTests/testSubtotal" → (3, 7).
        static func parallelProgress(in line: String) -> (done: Int, total: Int)? {
            guard line.hasPrefix("["), let close = line.firstIndex(of: "]"),
                  line[close...].hasPrefix("] Testing ") else { return nil }
            let parts = line[line.index(after: line.startIndex)..<close].split(separator: "/")
            guard parts.count == 2, let done = Int(parts[0]), let total = Int(parts[1]), total > 0 else { return nil }
            return (done, total)
        }

        private mutating func close(passed: Bool) {
            openTestRuns = max(0, openTestRuns - 1)
            if !passed {
                sawFailureMarker = true
            } else if !isXcodebuild {
                // xcodebuild prints its own `** TEST SUCCEEDED **` after the test summaries.
                sawSuccess = true
            }
        }
    }

    // MARK: - Diagnostics

    /// Reads `path:line:col: error: message`, `path:line: error: message`, `tool: error: message`,
    /// `error: message`, clang's `fatal error:` and a Swift runtime trap's `Fatal error:`
    /// (`CartTests.swift:12: Fatal error: Index out of range`) in the same positions.
    static func diagnostic(in line: String) -> Diagnostic? {
        let candidates: [(String, Diagnostic.Severity)] = [
            ("fatal error: ", .error), ("Fatal error: ", .error), ("error: ", .error), ("warning: ", .warning)
        ]
        // `error: message` at the very start of the line.
        for (token, severity) in candidates where line.hasPrefix(token) {
            let message = String(line.dropFirst(token.count)).trimmingSpaces()
            return Diagnostic(severity: severity, file: nil, line: nil, column: nil, message: message)
        }
        // Otherwise the earliest `: <severity>: ` decides, so a warning whose message mentions
        // "error:" stays a warning.
        var earliest: (range: Range<String.Index>, severity: Diagnostic.Severity)?
        for (token, severity) in candidates {
            guard let range = line.range(of: ": " + token) else { continue }
            if let current = earliest, current.range.lowerBound <= range.lowerBound { continue }
            earliest = (range, severity)
        }
        guard let match = earliest else { return nil }
        let prefix = String(line[..<match.range.lowerBound])
        let message = String(line[match.range.upperBound...]).trimmingSpaces()
        let location = parseLocation(prefix)
        return Diagnostic(
            severity: match.severity,
            file: location?.file,
            line: location?.line,
            column: location?.column,
            message: location == nil && !prefix.isEmpty ? "\(prefix): \(message)" : message
        )
    }

    /// Splits `/path/File.swift:12:5` or `/path/File.swift:12` into its parts.
    /// Returns nil when the prefix is not a location (for example `clang` or `ld`).
    static func parseLocation(_ prefix: String) -> (file: String, line: Int, column: Int?)? {
        let parts = prefix.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2 else { return nil }
        let last = parts[parts.count - 1]
        let secondLast = parts[parts.count - 2]
        if parts.count >= 3, let line = Int(secondLast), let column = Int(last) {
            let file = parts.dropLast(2).joined(separator: ":")
            return file.isEmpty ? nil : (file, line, column)
        }
        if let line = Int(last) {
            let file = parts.dropLast().joined(separator: ":")
            return file.isEmpty ? nil : (file, line, nil)
        }
        return nil
    }

    /// Reads `"_symbol", referenced from:` (ld64) and `_symbol, referenced from:` (newer ld).
    static func undefinedSymbol(in line: String) -> String? {
        let suffix = ", referenced from:"
        guard line.hasSuffix(suffix) else { return nil }
        var symbol = String(line.dropLast(suffix.count)).trimmingSpaces()
        if symbol.hasPrefix("\""), symbol.hasSuffix("\""), symbol.count >= 2 {
            symbol = String(symbol.dropFirst().dropLast())
        }
        return symbol.isEmpty ? nil : symbol
    }

    // MARK: - Tests

    /// XCTest prints a failing assertion as an error line whose message names the test:
    /// `-[Module.Suite testName] : XCTAssertEqual failed: ...` (Darwin) or
    /// `Suite.testName : XCTAssertEqual failed: ...` (Linux).
    static func xcTestFailure(from diagnostic: Diagnostic) -> TestFailure? {
        guard diagnostic.severity == .error, diagnostic.file != nil else { return nil }
        let message = diagnostic.message
        guard let separator = message.range(of: " : ") else { return nil }
        let head = String(message[..<separator.lowerBound])
        let body = String(message[separator.upperBound...])

        if head.hasPrefix("-["), head.hasSuffix("]") {
            let inner = head.dropFirst(2).dropLast()
            let pieces = inner.split(separator: " ")
            guard pieces.count == 2, let suite = pieces.first?.split(separator: ".").last, let test = pieces.last else {
                return nil
            }
            return TestFailure(testName: "\(suite).\(test)", file: diagnostic.file, line: diagnostic.line, message: body)
        }
        let isQualifiedName = !head.contains(" ") && head.contains(".")
        if isQualifiedName {
            return TestFailure(testName: head, file: diagnostic.file, line: diagnostic.line, message: body)
        }
        return nil
    }

    /// With parallel testing, xcodebuild prints one summary line per test and no assertion message:
    /// `Test case 'CartXCTests.testDiscountTenPercent()' failed on 'Clone 1 of be-par-test - xctest (70472)' (1.114 seconds)`
    /// (the clone is named after the simulator). The line doesn't name a parameterized test's argument,
    /// so failing arguments of one test merge. The assertion itself is only in the result bundle.
    static func parallelCloneFailure(in line: String) -> TestFailure? {
        let start = "Test case '"
        guard line.hasPrefix(start) else { return nil }
        // Search after the prefix: its own closing quote could otherwise start the match and
        // give a reversed range, which traps.
        let nameStart = line.index(line.startIndex, offsetBy: start.count)
        guard let failed = line.range(of: "' failed on '", range: nameStart..<line.endIndex) else { return nil }
        let name = String(line[nameStart..<failed.lowerBound])
        guard !name.isEmpty else { return nil }
        return TestFailure(
            testName: name, file: nil, line: nil,
            message: "failed on a parallel test clone (no assertion message in the log)"
        )
    }

    /// Swift Testing prints a status glyph (a private-use SF Symbols character in Xcode 27.2), then
    /// `Test totalIncludesTax() recorded an issue at CartTests.swift:14:5: Expectation failed: ...`
    /// and, for a parameterized test,
    /// `Test discount(pence:) recorded an issue with 1 argument pence → 100 at CartTests.swift:6:71: ...`.
    /// The location is a bare file name; the packet keeps its file and line.
    static func swiftTestingIssue(in line: String) -> TestFailure? {
        guard let issue = line.range(of: " recorded an issue "),
              let testWord = line.range(of: "Test ", range: line.startIndex..<issue.lowerBound) else {
            return nil
        }
        var name = String(line[testWord.upperBound..<issue.lowerBound])
        var rest = line[issue.upperBound...]

        if rest.hasPrefix("with ") {
            // The arguments run up to the first " at " that is followed by a parsable location.
            var search = rest.startIndex
            var match: (arguments: Substring, after: Substring)?
            while let at = rest.range(of: " at ", range: search..<rest.endIndex) {
                let after = rest[at.upperBound...]
                if let colon = after.range(of: ": ") {
                    let candidate = String(after[..<colon.lowerBound])
                    // Swift Testing prints a bare file name here, so a candidate with a space is
                    // part of an argument value, not the location.
                    if !candidate.contains(" "), parseLocation(candidate) != nil {
                        match = (rest[rest.startIndex..<at.lowerBound], after)
                        break
                    }
                }
                search = at.upperBound
            }
            guard let found = match else { return nil }
            name += " " + found.arguments
            rest = found.after
        } else if rest.hasPrefix("at ") {
            rest = rest.dropFirst(3)
        } else {
            return nil
        }

        guard let messageStart = rest.range(of: ": ") else {
            return TestFailure(testName: name, file: nil, line: nil, message: String(rest))
        }
        let location = parseLocation(String(rest[..<messageStart.lowerBound]))
        let message = String(rest[messageStart.upperBound...])
        return TestFailure(testName: name, file: location?.file, line: location?.line, message: message)
    }
}

extension String {
    func trimmingSpaces() -> String {
        var view = Substring(self)
        while let first = view.first, first.isWhitespace { view = view.dropFirst() }
        while let last = view.last, last.isWhitespace { view = view.dropLast() }
        return String(view)
    }
}

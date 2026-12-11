import Foundation

/// What an agent gets instead of the raw log: a short, typed summary under a hard byte ceiling,
/// with exact counts of everything it left out and a pointer to the full log.
public struct EvidencePacket: Equatable, Codable, Sendable {
    public let outcome: Outcome
    public let totalErrors: Int
    public let shownErrors: Int
    public let totalTestFailures: Int
    public let shownTestFailures: Int
    public let warningCount: Int
    public let rawLogBytes: Int
    /// True when the run failed but no error line was recognised. The packet then carries the
    /// failed commands and the last lines before the failure, and tells the agent to read the full log.
    public let isUnexplainedFailure: Bool
    /// True when the full log's path was written in full. It is never shortened, because a
    /// shortened path cannot be opened.
    public let includesFullLogPath: Bool
    /// The text to hand the agent. Always at most `budget.maxBytes` UTF-8 bytes.
    public let rendered: String

    public var omittedErrors: Int { totalErrors - shownErrors }
    public var omittedTestFailures: Int { totalTestFailures - shownTestFailures }
    public var renderedBytes: Int { rendered.utf8.count }
}

/// Packs a `ParsedLog` into an `EvidencePacket` that fits a budget.
///
/// Order: header (outcome, counts, sizes) → unexplained-failure notice → full-log path →
/// log tail and failed commands (unexplained failures only) → errors → test failures →
/// a line saying exactly what was left out.
public struct EvidencePacker: Sendable {
    public let budget: EvidenceBudget
    /// Stripped from the front of file paths and from messages, so `/Users/me/App/Sources/Cart.swift`
    /// is shown as `Sources/Cart.swift`. Saves bytes. Paths outside this root (DerivedData, the
    /// toolchain) are left as they are, so it is not a privacy filter.
    public let sourceRoot: String?

    public init(budget: EvidenceBudget, sourceRoot: String? = nil) {
        self.budget = budget
        self.sourceRoot = sourceRoot
    }

    public func pack(_ log: ParsedLog, fullLogPath: String? = nil) -> EvidencePacket {
        let maxBytes = budget.maxBytes
        let lineLimit = budget.maxLineBytes
        var lines: [String] = []
        var used = 0

        func cost(_ line: String) -> Int { line.utf8.count + (lines.isEmpty ? 0 : 1) }
        func fits(_ line: String, keeping reserve: Int) -> Bool { used + cost(line) + reserve <= maxBytes }
        func append(_ line: String) { used += cost(line); lines.append(line) }

        // The "left out" line is reserved up front so it can always be written. Omitted counts
        // never have more digits than the totals, so this is an exact upper bound. With nothing
        // to list there is nothing to leave out, so nothing is reserved.
        let hasItems = !log.errors.isEmpty || !log.testFailures.isEmpty
        let reserve = hasItems
            ? Self.omissionLine(errors: log.errors.count, testFailures: log.testFailures.count).utf8.count + 1
            : 0

        // 1. Header. Bounded in size (about 140 bytes), so it always fits the 256-byte minimum
        //    together with the reserve.
        append("outcome: \(log.outcome.rawValue)")
        append("errors \(log.errors.count) · test failures \(log.testFailures.count) · warnings \(log.warningCount) (counted, not listed)")
        append("raw log \(log.rawLogBytes) B · packet limit \(maxBytes) B")

        // 2. Unexplained failure: say it before anything optional.
        let notice = "! failed, but no error line was recognised. Read the full log."
        if log.isUnexplainedFailure, fits(notice, keeping: reserve) { append(notice) }

        // 3. The full log's path, whole or not at all.
        var includesPath = false
        if let path = fullLogPath {
            let line = "full log: " + display(path)
            if fits(line, keeping: reserve) {
                append(line)
                includesPath = true
            } else {
                let note = "full log: path not shown (\(line.utf8.count) B does not fit this budget)"
                if fits(note, keeping: reserve) { append(note) }
            }
        }

        // 4. Only when nothing else explains the failure: the lines around it (often the
        //    failing script's own output), then the commands xcodebuild says failed.
        if log.isUnexplainedFailure {
            let context = log.tail.map { "> " + stripRoot($0) }
                + log.failedCommands.map { "! failed command: " + stripRoot($0) }
            for item in context {
                let line = item.truncatedToUTF8(lineLimit)
                guard fits(line, keeping: reserve) else { break }
                append(line)
            }
        }

        // 5. Errors, then test failures, in log order, while they fit. Test failures wait until
        //    every error is shown: a build error usually explains them.
        var shownErrors = 0
        for error in log.errors {
            let line = render(error).truncatedToUTF8(lineLimit)
            guard fits(line, keeping: reserve) else { break }
            append(line)
            shownErrors += 1
        }
        var shownFailures = 0
        if shownErrors == log.errors.count {
            for failure in log.testFailures {
                let line = render(failure).truncatedToUTF8(lineLimit)
                guard fits(line, keeping: reserve) else { break }
                append(line)
                shownFailures += 1
            }
        }

        // 6. Exactly what was left out. The reserve guarantees it fits.
        let omittedErrors = log.errors.count - shownErrors
        let omittedFailures = log.testFailures.count - shownFailures
        if omittedErrors > 0 || omittedFailures > 0 {
            append(Self.omissionLine(errors: omittedErrors, testFailures: omittedFailures))
        }

        return EvidencePacket(
            outcome: log.outcome,
            totalErrors: log.errors.count,
            shownErrors: shownErrors,
            totalTestFailures: log.testFailures.count,
            shownTestFailures: shownFailures,
            warningCount: log.warningCount,
            rawLogBytes: log.rawLogBytes,
            isUnexplainedFailure: log.isUnexplainedFailure,
            includesFullLogPath: includesPath,
            rendered: lines.joined(separator: "\n")
        )
    }

    // MARK: - Rendering

    static func omissionLine(errors: Int, testFailures: Int) -> String {
        "… not shown (budget): \(errors) errors, \(testFailures) test failures. See full log."
    }

    func render(_ error: Diagnostic) -> String {
        var location = ""
        if let file = error.file {
            location = display(file)
            if let line = error.line { location += ":\(line)" }
            if let column = error.column { location += ":\(column)" }
            location += " "
        }
        return "E \(location)\(stripRoot(error.message))"
    }

    func render(_ failure: TestFailure) -> String {
        var location = ""
        if let file = failure.file {
            location = " " + display(file)
            if let line = failure.line { location += ":\(line)" }
        }
        return "T \(failure.testName)\(location) \(stripRoot(failure.message))"
    }

    /// The root as a path prefix ending in "/", or nil when there is nothing safe to strip
    /// (no root, or the file-system root itself).
    var rootPrefix: String? {
        guard var root = sourceRoot else { return nil }
        while root.hasSuffix("/") { root.removeLast() }
        return root.isEmpty ? nil : root + "/"
    }

    /// Linker and driver errors carry paths inside the message; strip the root there too, but
    /// only where a path starts: at the beginning, or after a space, quote, bracket, `=` or `:`.
    func stripRoot(_ message: String) -> String {
        guard let prefix = rootPrefix else { return message }
        let boundaries: Set<Character> = [" ", "\t", "\"", "'", "(", "[", "=", ":"]
        var result = ""
        var index = message.startIndex
        while index < message.endIndex {
            let atBoundary = index == message.startIndex || boundaries.contains(message[message.index(before: index)])
            if atBoundary, message[index...].hasPrefix(prefix) {
                index = message.index(index, offsetBy: prefix.count)
                continue
            }
            result.append(message[index])
            index = message.index(after: index)
        }
        return result
    }

    func display(_ path: String) -> String {
        guard let prefix = rootPrefix, path.hasPrefix(prefix) else { return path }
        return String(path.dropFirst(prefix.count))
    }
}

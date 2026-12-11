/// Options for the `build-evidence` command-line tool. `package` access: shared with the tool and
/// the tests, not part of the library's public API.
package struct CommandOptions: Equatable, Sendable {
    package enum Problem: Error, Equatable {
        case missingLogPath
        case missingValue(String)
        case notANumber(String)
        case unknownOption(String)
    }

    /// Path to the log, or `-` for standard input.
    package var logPath: String
    package var budgetBytes: Int = 1_024
    package var sourceRoot: String?

    package static let usage = "usage: build-evidence <log-file | -> [--budget BYTES] [--root SOURCE_ROOT]"

    package init(logPath: String, budgetBytes: Int = 1_024, sourceRoot: String? = nil) {
        self.logPath = logPath
        self.budgetBytes = budgetBytes
        self.sourceRoot = sourceRoot
    }

    /// Parses arguments without the program name.
    package static func parse(_ arguments: [String]) throws(Problem) -> CommandOptions {
        var path: String?
        var budget = 1_024
        var root: String?
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "--budget", "--root":
                guard index + 1 < arguments.count else { throw .missingValue(argument) }
                let value = arguments[index + 1]
                if argument == "--budget" {
                    guard let number = Int(value) else { throw .notANumber(value) }
                    budget = number
                } else {
                    root = value
                }
                index += 2
            default:
                if argument.hasPrefix("--") || path != nil { throw .unknownOption(argument) }
                path = argument
                index += 1
            }
        }
        guard let logPath = path else { throw .missingLogPath }
        return CommandOptions(logPath: logPath, budgetBytes: budget, sourceRoot: root)
    }

    /// Exit status mirrors the outcome, so a script can branch without reading the text.
    package static func exitCode(for outcome: Outcome) -> Int32 {
        switch outcome {
        case .succeeded: 0
        case .failed: 1
        case .unknown: 2
        }
    }
}

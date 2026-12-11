import Foundation
import Testing
import BuildEvidenceSamples
@testable import BuildEvidence

private func parsed(_ log: SampleLog) throws -> ParsedLog {
    BuildLogParser.parse(try sample(log))
}

private func packer(_ bytes: Int, root: String? = "/src") throws -> EvidencePacker {
    EvidencePacker(budget: try EvidenceBudget(maxBytes: bytes), sourceRoot: root)
}

/// The full-log path the demo app passes, so the numbers below match its screenshots.
private func demoPath(_ log: SampleLog) -> String { "/src/build/logs/\(log.rawValue).log" }

@Suite("Budget")
struct BudgetTests {
    @Test func rejectsBudgetsBelowTheHeader() {
        #expect(throws: EvidenceBudget.Problem.belowMinimum(255)) { try EvidenceBudget(maxBytes: 255) }
        #expect(throws: EvidenceBudget.Problem.lineLimitOutOfRange(39)) { try EvidenceBudget(maxBytes: 1_024, maxLineBytes: 39) }
        #expect(throws: EvidenceBudget.Problem.lineLimitOutOfRange(1_001)) { try EvidenceBudget(maxBytes: 4_096, maxLineBytes: 1_001) }
    }

    @Test func acceptsTheMinimum() throws {
        #expect(try EvidenceBudget(maxBytes: EvidenceBudget.minimumBytes).maxBytes == 256)
    }
}

@Suite("Packing")
struct PackerTests {
    /// The one promise that matters: the packet never exceeds its budget, for any budget and any
    /// sample, and its counts always add up. Nothing truncates the packet after it is built, so
    /// this checks the packing logic itself.
    @Test(arguments: SampleLog.allCases)
    func neverExceedsBudgetAndCountsAddUp(log: SampleLog) throws {
        let input = try parsed(log)
        for bytes in stride(from: EvidenceBudget.minimumBytes, through: 4_096, by: 1) {
            let packet = try packer(bytes).pack(input, fullLogPath: demoPath(log))
            #expect(packet.renderedBytes <= bytes, "budget \(bytes)")
            #expect(packet.shownErrors + packet.omittedErrors == input.errors.count)
            #expect(packet.shownTestFailures + packet.omittedTestFailures == input.testFailures.count)
            // Shown counts match what was actually rendered, and the omission line states the omitted counts.
            let rendered = packet.rendered.split(separator: "\n")
            #expect(rendered.filter { $0.hasPrefix("E ") }.count == packet.shownErrors, "budget \(bytes)")
            #expect(rendered.filter { $0.hasPrefix("T ") }.count == packet.shownTestFailures, "budget \(bytes)")
            if packet.omittedErrors + packet.omittedTestFailures > 0 {
                let line = EvidencePacker.omissionLine(errors: packet.omittedErrors, testFailures: packet.omittedTestFailures)
                #expect(packet.rendered.hasSuffix(line), "budget \(bytes)")
            }
            let saysOmitted = packet.rendered.contains("not shown (budget)")
            #expect(saysOmitted == (packet.omittedErrors + packet.omittedTestFailures > 0), "budget \(bytes)")
            #expect(packet.rendered.hasPrefix("outcome: \(input.outcome.rawValue)\n"))
        }
    }

    /// The numbers the article, README and screenshots quote.
    @Test func publishedNumbers() throws {
        let compile = try packer(1_024).pack(try parsed(.compileError), fullLogPath: demoPath(.compileError))
        #expect(compile.rawLogBytes == 138_659)
        #expect(compile.renderedBytes == 461)
        let linker = try packer(1_024).pack(try parsed(.linkerError), fullLogPath: demoPath(.linkerError))
        #expect(linker.rawLogBytes == 138_739)
        #expect(linker.renderedBytes == 313)
        let script = try packer(1_024).pack(try parsed(.scriptFailure), fullLogPath: demoPath(.scriptFailure))
        #expect(script.rawLogBytes == 84_112)
        #expect(script.renderedBytes == 669)
        #expect(try parsed(.success).rawLogBytes == 149_313)
        // 1 KB holds every failure captured: the six bundled logs and both test fixtures.
        for log in SampleLog.allCases {
            let packet = try packer(1_024).pack(try parsed(log), fullLogPath: demoPath(log))
            #expect(packet.omittedErrors == 0 && packet.omittedTestFailures == 0, "\(log.rawValue)")
            #expect(packet.includesFullLogPath)
        }
        let fixtureURL = try #require(Bundle.module.url(forResource: "xcodebuild-build-test-failure", withExtension: "log", subdirectory: "Fixtures"))
        let fixture = BuildLogParser.parse(try String(contentsOf: fixtureURL, encoding: .utf8))
        let fixturePacket = try packer(1_024).pack(fixture, fullLogPath: "/src/build/logs/xcodebuild-build-test-failure.log")
        #expect(fixture.testFailures.count == 4)
        #expect(fixturePacket.omittedTestFailures == 0)
        #expect(fixturePacket.includesFullLogPath)
        let parallelURL = try #require(Bundle.module.url(forResource: "xcodebuild-ios-parallel-test-failure", withExtension: "log", subdirectory: "Fixtures"))
        let parallel = BuildLogParser.parse(try String(contentsOf: parallelURL, encoding: .utf8))
        let parallelPacket = try packer(1_024).pack(parallel, fullLogPath: "/src/build/logs/xcodebuild-ios-parallel-test-failure.log")
        #expect(parallel.testFailures.count == 3)
        #expect(parallelPacket.omittedTestFailures == 0)
        #expect(parallelPacket.includesFullLogPath)
        let tight = try packer(256).pack(try parsed(.compileError), fullLogPath: demoPath(.compileError))
        #expect(tight.shownErrors == 0)
        #expect(tight.renderedBytes == 233)
        #expect(tight.includesFullLogPath)
    }

    @Test func compileErrorsFitInOneKilobyte() throws {
        let packet = try packer(1_024).pack(try parsed(.compileError), fullLogPath: demoPath(.compileError))
        #expect(packet.shownErrors == 3)
        #expect(packet.rendered.contains("E Demo/EvidenceDemoView.swift:161:49 value of type 'CartLine' has no member 'quantty'"))
        #expect(packet.rendered.contains("full log: build/logs/xcodebuild-compile-error.log"))
        #expect(!packet.rendered.contains("/src/"), "source root should be stripped")
    }

    @Test func tightBudgetSaysExactlyWhatItDropped() throws {
        let packet = try packer(EvidenceBudget.minimumBytes).pack(try parsed(.compileError), fullLogPath: demoPath(.compileError))
        #expect(packet.omittedErrors == 3)
        #expect(packet.rendered.hasSuffix("… not shown (budget): 3 errors, 0 test failures. See full log."))
    }

    @Test func linkerPacketNamesTheMissingSymbol() throws {
        let packet = try packer(512).pack(try parsed(.linkerError))
        #expect(packet.rendered.contains("E undefined symbol: _be_missing_checkout_symbol"))
        #expect(packet.rendered.contains("E Demo.xcodeproj: Demo: clang: linker command failed"))
        #expect(packet.warningCount == 3)
    }

    @Test func scriptFailurePacketShowsTheScriptOutput() throws {
        let packet = try packer(1_024).pack(try parsed(.scriptFailure), fullLogPath: demoPath(.scriptFailure))
        #expect(packet.isUnexplainedFailure)
        let lines = packet.rendered.split(separator: "\n").map(String.init)
        #expect(lines.contains("! failed, but no error line was recognised. Read the full log."))
        #expect(lines.contains("> KeyError: checkout.title has no English value"))
        #expect(lines.contains("> Command PhaseScriptExecution failed with a nonzero exit code"))
        #expect(lines.contains { $0.hasPrefix("! failed command: PhaseScriptExecution Generate\\ Strings DerivedData/") })
    }

    @Test func errorsComeBeforeTestFailures() throws {
        let log = """
        /src/Tests/CartTests.swift:9: error: -[CartTests.CartTests testTotal] : XCTAssertEqual failed: ("1") is not equal to ("2")
        /src/Sources/Cart.swift:3:7: error: cannot find 'tax' in scope
        ** TEST FAILED **
        """
        let lines = try packer(1_024).pack(BuildLogParser.parse(log)).rendered.split(separator: "\n")
        let errorIndex = try #require(lines.firstIndex { $0.hasPrefix("E ") })
        let failureIndex = try #require(lines.firstIndex { $0.hasPrefix("T ") })
        #expect(errorIndex < failureIndex)
    }

    @Test func testFailuresWaitUntilEveryErrorIsShown() throws {
        let errors = (1...40).map { "/src/A.swift:\($0):1: error: problem number \($0) with a long enough message to matter" }
        let log = (errors + ["/src/T.swift:1: error: -[M.S testX] : XCTFail", "** BUILD FAILED **"]).joined(separator: "\n")
        let packet = try packer(512).pack(BuildLogParser.parse(log))
        #expect(packet.omittedErrors > 0)
        #expect(packet.totalTestFailures == 1)
        #expect(packet.shownTestFailures == 0)
        #expect(!packet.rendered.contains("\nT "))
    }

    @Test func unexplainedFailureIsLoudEvenAtTheMinimumBudget() throws {
        let packet = try packer(EvidenceBudget.minimumBytes).pack(try parsed(.scriptFailure), fullLogPath: demoPath(.scriptFailure))
        #expect(packet.outcome == .failed)
        #expect(packet.rendered.contains("! failed, but no error line was recognised. Read the full log."))
        #expect(packet.renderedBytes <= EvidenceBudget.minimumBytes)
    }

    @Test func fullLogPathIsWholeOrMissingNeverCut() throws {
        let longPath = "/ci/" + String(repeating: "very-long-folder-name/", count: 30) + "build.log"
        let small = try packer(512).pack(try parsed(.compileError), fullLogPath: longPath)
        #expect(!small.includesFullLogPath)
        #expect(!small.rendered.contains("very-long-folder-name"))
        #expect(small.rendered.contains("full log: path not shown ("))
        let large = try packer(2_048).pack(try parsed(.compileError), fullLogPath: longPath)
        #expect(large.includesFullLogPath)
        #expect(large.rendered.contains("full log: " + longPath))
    }

    @Test func rootIsStrippedOnlyWherePathsStart() throws {
        let log = "error: cannot open /src/a.swift (copied from /backup/src/a.swift)\n** BUILD FAILED **"
        let packet = try packer(1_024, root: "/src").pack(BuildLogParser.parse(log))
        #expect(packet.rendered.contains("E cannot open a.swift (copied from /backup/src/a.swift)"))
        let slashRoot = try packer(1_024, root: "/").pack(BuildLogParser.parse(log))
        #expect(slashRoot.rendered.contains("E cannot open /src/a.swift (copied from /backup/src/a.swift)"))
    }

    @Test func successPacketHasNoItems() throws {
        let packet = try packer(512).pack(try parsed(.success))
        #expect(packet.outcome == .succeeded)
        #expect(!packet.rendered.contains("\nE "))
        #expect(!packet.rendered.contains("\nT "))
    }

    @Test func oneHugeMessageCannotEatTheBudget() throws {
        let huge = String(repeating: "Generic parameter 'Element' could not be inferred → ", count: 50)
        let log = "/src/A.swift:1:1: error: \(huge)\n/src/B.swift:2:2: error: second error\n** BUILD FAILED **"
        let packet = EvidencePacker(budget: try EvidenceBudget(maxBytes: 1_024, maxLineBytes: 200), sourceRoot: "/src")
            .pack(BuildLogParser.parse(log))
        #expect(packet.shownErrors == 2)
        for line in packet.rendered.split(separator: "\n") {
            #expect(line.utf8.count <= 200)
        }
    }

    @Test func packetIsCodable() throws {
        let packet = try packer(1_024).pack(try parsed(.linkerError))
        let data = try JSONEncoder().encode(packet)
        #expect(try JSONDecoder().decode(EvidencePacket.self, from: data) == packet)
    }
}

@Suite("Scale")
struct ScaleTests {
    @Test func thousandsOfErrorsStillFitTheMinimum() throws {
        let log = (1...5_000).map { "/src/A.swift:\($0):1: error: e\($0)" }.joined(separator: "\n")
        let packet = EvidencePacker(budget: try EvidenceBudget(maxBytes: 256)).pack(BuildLogParser.parse(log))
        #expect(packet.renderedBytes <= 256)
        #expect(packet.shownErrors + packet.omittedErrors == 5_000)
        #expect(packet.rendered.contains("not shown (budget): \(packet.omittedErrors) errors"))
    }

    @Test func extremeHeaderValuesStillFitTheMinimum() throws {
        let errors = (1...99_999).map { Diagnostic(severity: .error, file: nil, line: nil, column: nil, message: "e\($0)") }
        let log = ParsedLog(
            outcome: .failed, errors: errors, testFailures: [], warningCount: Int.max,
            rawLogBytes: Int.max, tail: [], failedCommands: []
        )
        let packet = EvidencePacker(budget: try EvidenceBudget(maxBytes: 256)).pack(log)
        #expect(packet.renderedBytes <= 256)
        #expect(packet.omittedErrors > 0)
        #expect(packet.rendered.hasSuffix("… not shown (budget): \(packet.omittedErrors) errors, 0 test failures. See full log."))
    }
}

@Suite("UTF-8 truncation")
struct TruncationTests {
    @Test func cutsOnCharacterBoundariesAndUsesTheRoom() {
        let text = "Expectation failed: (total → 990) == 900 ✘ 🧾 naïve café"
        for limit in 0...text.utf8.count + 2 {
            let cut = text.truncatedToUTF8(limit)
            #expect(cut.utf8.count <= limit)
            if limit >= text.utf8.count {
                #expect(cut == text)
            } else if limit > 3 {
                #expect(cut.hasSuffix("…"))
                #expect(text.hasPrefix(String(cut.dropLast())))
                // Only a character wider than the leftover room may go unused (the emoji is 4 bytes).
                #expect(cut.utf8.count > limit - 4, "limit \(limit) wasted room")
            }
        }
    }
}

@Suite("Command options")
struct CommandOptionsTests {
    @Test func parsesAllOptions() throws {
        let options = try CommandOptions.parse(["build.log", "--budget", "2048", "--root", "/Users/me/App"])
        #expect(options == CommandOptions(logPath: "build.log", budgetBytes: 2_048, sourceRoot: "/Users/me/App"))
    }

    @Test func defaults() throws {
        #expect(try CommandOptions.parse(["-"]) == CommandOptions(logPath: "-", budgetBytes: 1_024, sourceRoot: nil))
    }

    @Test func rejectsBadInput() {
        #expect(throws: CommandOptions.Problem.missingLogPath) { try CommandOptions.parse([]) }
        #expect(throws: CommandOptions.Problem.missingValue("--budget")) { try CommandOptions.parse(["a.log", "--budget"]) }
        #expect(throws: CommandOptions.Problem.notANumber("lots")) { try CommandOptions.parse(["a.log", "--budget", "lots"]) }
        #expect(throws: CommandOptions.Problem.unknownOption("--verbose")) { try CommandOptions.parse(["a.log", "--verbose"]) }
        #expect(throws: CommandOptions.Problem.unknownOption("b.log")) { try CommandOptions.parse(["a.log", "b.log"]) }
    }

    @Test func exitCodesMirrorOutcome() {
        #expect(CommandOptions.exitCode(for: .succeeded) == 0)
        #expect(CommandOptions.exitCode(for: .failed) == 1)
        #expect(CommandOptions.exitCode(for: .unknown) == 2)
    }
}

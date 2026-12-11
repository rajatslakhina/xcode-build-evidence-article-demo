import Foundation
import Testing
import BuildEvidenceSamples
@testable import BuildEvidence

func sample(_ log: SampleLog) throws -> String {
    try #require(log.load(), "sample \(log.rawValue) missing from bundle")
}

@Suite("Parsing real Xcode 27.2 logs")
struct RealLogTests {
    @Test func compileErrorsAreFoundOnceEach() throws {
        let parsed = BuildLogParser.parse(try sample(.compileError))
        #expect(parsed.outcome == .failed)
        // xcodebuild printed each error twice (x86_64 and arm64), each with a caret line under it.
        #expect(parsed.errors.count == 3)
        #expect(parsed.errors.map(\.line) == [160, 161, 165])
        #expect(parsed.errors.map(\.column) == [31, 49, 20])
        #expect(parsed.errors.allSatisfy { $0.file == "/src/Demo/EvidenceDemoView.swift" })
        #expect(parsed.errors[1].message == "value of type 'CartLine' has no member 'quantty'")
        #expect(parsed.testFailures.isEmpty)
        #expect(!parsed.isUnexplainedFailure)
    }

    @Test func linkerErrorKeepsTheSymbolName() throws {
        let parsed = BuildLogParser.parse(try sample(.linkerError))
        #expect(parsed.outcome == .failed)
        #expect(parsed.errors.map(\.message) == [
            "undefined symbol: _be_missing_checkout_symbol",
            "/src/Demo.xcodeproj: Demo: clang: linker command failed with exit code 1 (use -v to see invocation)"
        ])
        #expect(parsed.warningCount == 3)
    }

    @Test func scriptFailureIsUnexplainedButKeepsTheScriptOutput() throws {
        let parsed = BuildLogParser.parse(try sample(.scriptFailure))
        #expect(parsed.outcome == .failed)
        #expect(parsed.isUnexplainedFailure)
        #expect(parsed.tail == [
            "Generating Strings.swift from Localizable.xcstrings",
            "KeyError: checkout.title has no English value",
            "Command PhaseScriptExecution failed with a nonzero exit code"
        ])
        #expect(parsed.failedCommands.count == 2)
        #expect(parsed.failedCommands.first?.hasPrefix("PhaseScriptExecution Generate\\ Strings ") == true)
        #expect(parsed.failedCommands.last == "Building project Demo with scheme Demo")
    }

    @Test func xcodebuildTestFailuresFromBothFrameworks() throws {
        let parsed = BuildLogParser.parse(try sample(.testFailure))
        #expect(parsed.outcome == .failed)
        #expect(parsed.errors.isEmpty)
        #expect(parsed.testFailures == [
            TestFailure(
                testName: "CartXCTests.testDiscountTenPercent",
                file: "/src/Tests/CartTests/CartXCTests.swift", line: 5,
                message: "XCTAssertEqual failed: (\"990\") is not equal to (\"900\")"
            ),
            TestFailure(
                testName: "discountRoundsDown()",
                file: "CartSwiftTests.swift", line: 4,
                message: "Expectation failed: discounted(999, percent: 10) == 900"
            ),
            TestFailure(
                testName: "discountNeverNegative(pence:) with 1 argument pence → 999",
                file: "CartSwiftTests.swift", line: 6,
                message: "Expectation failed: discounted(pence, percent: 10) == pence - pence / 10"
            ),
            TestFailure(
                testName: "discountNeverNegative(pence:) with 1 argument pence → 100",
                file: "CartSwiftTests.swift", line: 6,
                message: "Expectation failed: discounted(pence, percent: 10) == pence - pence / 10"
            )
        ])
    }

    @Test func swiftTestFailuresMatchXcodebuild() throws {
        let xcodebuild = BuildLogParser.parse(try sample(.testFailure))
        let swiftTest = BuildLogParser.parse(try sample(.swiftTestFailure))
        #expect(swiftTest.outcome == .failed)
        #expect(swiftTest.testFailures == xcodebuild.testFailures)
    }

    @Test func cleanBuildSucceeds() throws {
        let parsed = BuildLogParser.parse(try sample(.success))
        #expect(parsed.outcome == .succeeded)
        #expect(parsed.errors.isEmpty)
        #expect(parsed.testFailures.isEmpty)
    }

    /// Cutting an xcodebuild log anywhere before its final marker must never read as success.
    /// (`swift test` is left out on purpose: cut right after `Build complete!`, it is
    /// indistinguishable from a finished `swift build`. The README lists this limit.)
    @Test(arguments: SampleLog.allCases.filter { $0 != .swiftTestFailure })
    func cuttingALogShortNeverReportsSuccess(log: SampleLog) throws {
        let lines = try sample(log).split(separator: "\n", omittingEmptySubsequences: false)
        let lastMarker = try #require(lines.lastIndex { $0.hasPrefix("** ") })
        for cut in 0..<lastMarker {
            let outcome = BuildLogParser.parse(lines[0..<cut].joined(separator: "\n")).outcome
            #expect(outcome != .succeeded, "\(log.rawValue) cut at line \(cut)")
        }
    }
}

@Suite("Outcome")
struct OutcomeTests {
    @Test func noMarkerIsUnknownNotSuccess() {
        let parsed = BuildLogParser.parse("CompileSwift normal arm64 /src/A.swift\nCompileSwift normal arm64 /src/B.swift\n")
        #expect(parsed.outcome == .unknown)
    }

    @Test func buildSucceededThenTestsThatNeverFinishedIsUnknown() {
        let swiftTest = """
        Build complete! (1.02s)
        Test Suite 'All tests' started at 2026-12-11 10:00:00.000.
        Test Case '-[CartTests.CartTests testTotal]' started.
        """
        #expect(BuildLogParser.parse(swiftTest).outcome == .unknown)

        let xcodebuild = """
        ** BUILD SUCCEEDED **
        Test Suite 'All tests' started at 2026-12-11 10:00:00.000.
        """
        #expect(BuildLogParser.parse(xcodebuild).outcome == .unknown)
    }

    @Test func passingInnerSuiteIsNotSuccess() {
        let log = """
        Build complete! (1.02s)
        Test Suite 'All tests' started at 2026-12-11 10:00:00.000.
        Test Suite 'CartTests' passed at 2026-12-11 10:00:01.000.
        \t Executed 2 tests, with 0 failures (0 unexpected) in 0.1 seconds
        """
        #expect(BuildLogParser.parse(log).outcome == .unknown)
    }

    @Test func swiftTestingRunThatNeverFinishedIsUnknown() {
        let log = """
        Test Suite 'All tests' started at 2026-12-11 10:00:00.000.
        Test Suite 'All tests' passed at 2026-12-11 10:00:00.100.
        Test run started.
        Test totalIncludesVAT() started.
        """
        #expect(BuildLogParser.parse(log).outcome == .unknown)
    }

    @Test func completeSwiftTestRunSucceeds() {
        let log = """
        Build complete! (1.02s)
        Test Suite 'All tests' started at 2026-12-11 10:00:00.000.
        Test Suite 'All tests' passed at 2026-12-11 10:00:00.100.
        \t Executed 2 tests, with 0 failures (0 unexpected) in 0.1 seconds
        Test run started.
        Test run with 3 tests in 1 suite passed after 0.001 seconds.
        """
        #expect(BuildLogParser.parse(log).outcome == .succeeded)
    }

    @Test func xcodebuildBuildAndTestKilledBeforeTestsIsUnknown() {
        let log = """
        Command line invocation:
            /Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild -scheme Demo -destination "platform=iOS Simulator,name=iPhone 17" build test

        ** BUILD SUCCEEDED **
        Testing started
        """
        #expect(BuildLogParser.parse(log).outcome == .unknown)
        #expect(BuildLogParser.parse(log + "\n** TEST SUCCEEDED **").outcome == .succeeded)

        // Killed before xcodebuild printed anything about tests: the header alone says tests were due.
        let beforeTesting = """
        Command line invocation:
            /Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild -scheme Demo build test

        ** BUILD SUCCEEDED **
        """
        #expect(BuildLogParser.parse(beforeTesting).outcome == .unknown)
    }

    @Test func buildCompleteFromAScriptPhaseIsNotXcodebuildSuccess() {
        let log = """
        Command line invocation:
            /Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild -scheme Demo build

        PhaseScriptExecution Run\\ SwiftGen /src/DerivedData/Script.sh
        Build complete! (0.41s)
        CompileSwift normal arm64 /src/A.swift
        """
        #expect(BuildLogParser.parse(log).outcome == .unknown)
        #expect(BuildLogParser.parse(log + "\n** BUILD SUCCEEDED **").outcome == .succeeded)
    }

    @Test func xcodebuildTestSummaryAloneIsNotSuccess() {
        let log = """
        Command line invocation:
            /Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild test -scheme Cart-Package

        Test Suite 'All tests' started at 2026-12-11 10:00:00.000.
        Test Suite 'All tests' passed at 2026-12-11 10:00:00.100.
        Test run started.
        Test run with 3 tests in 0 suites passed after 0.001 seconds.
        """
        #expect(BuildLogParser.parse(log).outcome == .unknown)
        #expect(BuildLogParser.parse(log + "\n** TEST SUCCEEDED **").outcome == .succeeded)

        // Even without a test action, test summaries in an xcodebuild log are not xcodebuild's verdict.
        let buildOnly = """
        Command line invocation:
            /Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild -scheme Demo build

        Test run started.
        Test run with 3 tests in 0 suites passed after 0.001 seconds.
        """
        #expect(BuildLogParser.parse(buildOnly).outcome == .unknown)
    }

    /// A real `xcodebuild build test` log (Cart package, Xcode 27.2). After `** BUILD SUCCEEDED **`
    /// at line 199 come 308 lines of test-bundle build steps and then the test host launching; none
    /// says a test run has started until XCTest's first line at 508. xcodebuild's own "Testing started" comes last, after the verdict.
    @Test func realBuildTestLogCutAfterTheBuildIsUnknown() throws {
        let url = try #require(Bundle.module.url(forResource: "xcodebuild-build-test-failure", withExtension: "log", subdirectory: "Fixtures"))
        let text = try String(contentsOf: url, encoding: .utf8)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let buildMarker = try #require(lines.firstIndex { $0 == "** BUILD SUCCEEDED **" })
        let testsStart = try #require(lines.firstIndex { $0.hasPrefix("Test Suite 'All tests' started") })
        #expect(testsStart > buildMarker)
        #expect(lines.firstIndex { $0 == "Testing started" }.map { $0 > testsStart } == true)

        #expect(BuildLogParser.parse(text).outcome == .failed)
        // Killed anywhere between the build verdict and the first test line: the header says tests were due.
        for cut in (buildMarker + 1)..<testsStart {
            #expect(BuildLogParser.parse(lines[0..<cut].joined(separator: "\n")).outcome == .unknown, "cut at \(cut)")
        }
        // The documented limit: without the header (a formatter or `tail` dropped it), the same cut reads as success.
        let headerless = lines[3..<(buildMarker + 1)].joined(separator: "\n")
        #expect(!headerless.contains("Command line invocation:"))
        #expect(BuildLogParser.parse(headerless).outcome == .succeeded)
    }

    @Test(arguments: ["** TEST BUILD SUCCEEDED **", "** ANALYZE SUCCEEDED **", "** INSTALL SUCCEEDED **", "** EXPORT SUCCEEDED **"])
    func otherXcodebuildSuccessMarkers(marker: String) {
        #expect(BuildLogParser.parse(marker).outcome == .succeeded)
    }

    @Test(arguments: ["** TEST BUILD FAILED **", "** ANALYZE FAILED **", "** INSTALL FAILED **", "** EXPORT FAILED **"])
    func otherXcodebuildFailureMarkers(marker: String) {
        #expect(BuildLogParser.parse(marker).outcome == .failed)
    }

    @Test func buildForTestingNeedsNoTestVerdict() {
        let log = """
        Command line invocation:
            /Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild -scheme Demo build-for-testing

        ** TEST BUILD SUCCEEDED **
        """
        #expect(BuildLogParser.parse(log).outcome == .succeeded)
    }

    @Test func filteredXCTestRunUsesSelectedTests() {
        // `swift test --filter` names the top-level suite "Selected tests".
        let cut = "Build complete! (1.0s)\nTest Suite 'Selected tests' started at 2026-12-11 10:00:00.000."
        #expect(BuildLogParser.parse(cut).outcome == .unknown)
        let finished = cut + "\nTest Suite 'Selected tests' passed at 2026-12-11 10:00:00.100."
        #expect(BuildLogParser.parse(finished).outcome == .succeeded)
    }

    @Test func testWithoutBuildingNeedsTheExecuteVerdict() {
        let log = """
        Command line invocation:
            /Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild -scheme Demo test-without-building

        ** BUILD SUCCEEDED **
        """
        #expect(BuildLogParser.parse(log).outcome == .unknown)
        #expect(BuildLogParser.parse(log + "\n** TEST EXECUTE SUCCEEDED **").outcome == .succeeded)
    }

    /// Summary lines copied from a real `swift test` run with an XCTSkip (Xcode 27.2).
    @Test func skippedTestsAreNotFailures() {
        let log = """
        Build complete! (7.54 secs)
        Test Suite 'All tests' started at 2026-12-11 20:16:52.850.
        \t Executed 3 tests, with 1 test skipped and 0 failures (0 unexpected) in 0.002 (0.003) seconds
        Test Suite 'All tests' passed at 2026-12-11 20:16:52.853.
        \t Executed 3 tests, with 1 test skipped and 0 failures (0 unexpected) in 0.002 (0.003) seconds
        """
        #expect(BuildLogParser.parse(log).outcome == .succeeded)
        #expect(BuildLogParser.parse("Executed 5 tests, with 2 tests skipped and 0 failures (0 unexpected) in 0.1 seconds").outcome != .failed)
        #expect(BuildLogParser.parse("Executed 3 tests, with 1 test skipped and 1 failure (0 unexpected) in 0.1 seconds").outcome == .failed)
        #expect(BuildLogParser.OutcomeTracker.xcTestFailureCount(in: "Executed 3 tests, with 1 test skipped and 2 failures (0 unexpected)") == 2)
        #expect(BuildLogParser.OutcomeTracker.xcTestFailureCount(in: "Executed 12 tests, with 0 failures (0 unexpected)") == 0)
    }

    /// Progress lines copied from a real `swift test --parallel` run (Xcode 27.2): passing tests
    /// print only "[n/m] Testing …", no XCTest suite lines.
    @Test func parallelSwiftTestStoppedShortIsUnknown() {
        let cut = "Build complete! (0.22 secs)\n[1/3] Testing STests.STests/testA\n[2/3] Testing STests.STests/testB"
        #expect(BuildLogParser.parse(cut).outcome == .unknown)
        let finished = cut + "\n[3/3] Testing STests.STests/testC\nTest run started.\nTest run with 0 tests in 0 suites passed after 0.001 seconds."
        #expect(BuildLogParser.parse(finished).outcome == .succeeded)
        #expect(BuildLogParser.parse("[24/36] Compiling BuildEvidence Diagnostic.swift\nBuild complete! (1s)").outcome == .succeeded)
    }

    @Test func singularXCTestSummaryWithAFailure() {
        #expect(BuildLogParser.parse("Executed 1 test, with 1 failure (0 unexpected) in 0.1 seconds").outcome == .failed)
    }

    @Test func markersMustBeWholeLines() {
        // A test that prints xcodebuild's verdict mid-line, then hangs, must not read as success.
        let log = """
        Command line invocation:
            /Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild -scheme Demo test

        Test Suite 'All tests' started at 2026-12-11 10:00:00.000.
        CheckoutTests: fake ** TEST SUCCEEDED ** banner from a print
        """
        #expect(BuildLogParser.parse(log).outcome == .unknown)
        #expect(BuildLogParser.parse("echo ** BUILD SUCCEEDED ** from a script").outcome == .unknown)
        #expect(BuildLogParser.parse("note: ** BUILD FAILED ** appears in a message").outcome == .unknown)
    }

    @Test func testSucceededMarkerClosesEverything() {
        let log = "Test Suite 'All tests' started at 2026-12-11 10:00:00.000.\n** TEST SUCCEEDED **"
        #expect(BuildLogParser.parse(log).outcome == .succeeded)
    }

    @Test func failureAnywhereWins() {
        #expect(BuildLogParser.parse("** BUILD SUCCEEDED **\n** TEST FAILED **\n").outcome == .failed)
        #expect(BuildLogParser.parse("Executed 12 tests, with 2 failures (0 unexpected) in 0.1 seconds").outcome == .failed)
        #expect(BuildLogParser.parse("Test run with 4 tests in 1 suite failed after 0.003 seconds with 1 issue.").outcome == .failed)
        #expect(BuildLogParser.parse("Command PhaseScriptExecution failed with a nonzero exit code").outcome == .failed)
        let mixed = """
        Test Suite 'All tests' started at 2026-12-11 10:00:00.000.
        Test Suite 'All tests' failed at 2026-12-11 10:00:00.100.
        Test run started.
        Test run with 3 tests in 0 suites passed after 0.001 seconds.
        """
        #expect(BuildLogParser.parse(mixed).outcome == .failed)
    }

    @Test(arguments: ["Build complete! (2.31s)", "** BUILD SUCCEEDED **", "Test run with 4 tests in 1 suite passed after 0.003 seconds."])
    func singleSuccessMarkers(line: String) {
        #expect(BuildLogParser.parse(line).outcome == .succeeded)
    }
}

@Suite("Parsing edge cases")
struct EdgeCaseTests {
    @Test func tailFallsBackToTheLinesBeforeTheFailureMarker() {
        let log = """
        CompileSwift normal arm64 /src/A.swift
        CompileSwift normal arm64 /src/B.swift
        ProcessInfoPlistFile /src/Info.plist

        Signing Demo.app
        ** BUILD FAILED **
        The following build commands failed:
        \tCodeSign /src/DerivedData/Demo.app (in target 'Demo' from project 'Demo')
        \tBuilding project Demo with scheme Demo
        (2 failures)
        """
        let parsed = BuildLogParser.parse(log)
        #expect(parsed.isUnexplainedFailure)
        #expect(parsed.tail == ["CompileSwift normal arm64 /src/B.swift", "ProcessInfoPlistFile /src/Info.plist", "Signing Demo.app"])
        #expect(parsed.failedCommands == [
            "CodeSign /src/DerivedData/Demo.app (in target 'Demo' from project 'Demo')",
            "Building project Demo with scheme Demo"
        ])
    }

    @Test func linuxXCTestFormat() {
        let log = "/src/Tests/CartTests.swift:9: error: CartTests.testTotal : XCTAssertTrue failed"
        let parsed = BuildLogParser.parse(log)
        #expect(parsed.testFailures == [
            TestFailure(testName: "CartTests.testTotal", file: "/src/Tests/CartTests.swift", line: 9, message: "XCTAssertTrue failed")
        ])
        #expect(parsed.errors.isEmpty)
    }

    @Test func newLinkerUndefinedSymbolFormat() {
        let log = """
        ld: Undefined symbols:
          _payments_capture, referenced from:
              Checkout.pay() in Checkout.o
        clang: error: linker command failed with exit code 1 (use -v to see invocation)
        """
        let parsed = BuildLogParser.parse(log)
        #expect(parsed.errors.map(\.message) == [
            "undefined symbol: _payments_capture",
            "clang: linker command failed with exit code 1 (use -v to see invocation)"
        ])
    }

    @Test func referencedFromOutsideALinkerBlockIsNotAnError() {
        let parsed = BuildLogParser.parse("\"x\", referenced from:\n** BUILD SUCCEEDED **")
        #expect(parsed.errors.isEmpty)
        #expect(parsed.outcome == .succeeded)
    }

    @Test func caretLinesUnderSwiftDiagnosticsAreIgnored() {
        let log = """
        /src/A.swift:3:9: error: cannot find 'x' in scope
          |         `- error: cannot find 'x' in scope
        """
        #expect(BuildLogParser.parse(log).errors.count == 1)
    }

    @Test func clangFatalError() {
        let parsed = BuildLogParser.parse("/src/Bridge.h:1:10: fatal error: 'Payments/Payments.h' file not found")
        #expect(parsed.errors == [
            Diagnostic(severity: .error, file: "/src/Bridge.h", line: 1, column: 10, message: "'Payments/Payments.h' file not found")
        ])
        #expect(parsed.outcome == .failed)
    }

    @Test func swiftRuntimeTrap() {
        let parsed = BuildLogParser.parse("/src/Tests/CartTests/CartTests.swift:12: Fatal error: Index out of range")
        #expect(parsed.errors == [
            Diagnostic(severity: .error, file: "/src/Tests/CartTests/CartTests.swift", line: 12, column: nil, message: "Index out of range")
        ])
    }

    /// Signing failures, in the shapes xcodebuild prints them (not captured from a real build here).
    @Test func signingErrorsKeepTheirMessage() {
        let log = """
        /src/Demo.xcodeproj: error: Signing for "Demo" requires a development team. Select a development team in the Signing & Capabilities editor. (in target 'Demo' from project 'Demo')
        error: No profiles for 'com.example.demo' were found: Xcode couldn't find any iOS App Development provisioning profiles matching 'com.example.demo'.
        ** BUILD FAILED **
        """
        let parsed = BuildLogParser.parse(log)
        #expect(parsed.outcome == .failed)
        #expect(parsed.errors.map(\.message) == [
            "/src/Demo.xcodeproj: Signing for \"Demo\" requires a development team. Select a development team in the Signing & Capabilities editor. (in target 'Demo' from project 'Demo')",
            "No profiles for 'com.example.demo' were found: Xcode couldn't find any iOS App Development provisioning profiles matching 'com.example.demo'."
        ])
    }

    /// A real parallel run on an iPhone 17 Pro / iOS 27.2 Simulator (Cart package, Xcode 27.2):
    /// xcodebuild prints "Test case '…' failed on 'Clone 1 of …'" lines after the verdict, and no
    /// assertion messages.
    @Test func realParallelSimulatorRunListsTheFailingTests() throws {
        let url = try #require(Bundle.module.url(forResource: "xcodebuild-ios-parallel-test-failure", withExtension: "log", subdirectory: "Fixtures"))
        let parsed = BuildLogParser.parse(try String(contentsOf: url, encoding: .utf8))
        #expect(parsed.outcome == .failed)
        #expect(!parsed.isUnexplainedFailure)
        // The two failing arguments of discountNeverNegative print lines that differ only in their
        // duration and don't name the argument, so they merge into one failure.
        #expect(parsed.testFailures.map(\.testName) == [
            "CartXCTests.testDiscountTenPercent()", "discountNeverNegative(pence:)", "discountRoundsDown()"
        ])
        #expect(parsed.testFailures.allSatisfy { $0.file == nil && $0.message.contains("no assertion message") })
    }

    /// The prefix's own closing quote must not start the "' failed on '" match (that gave a
    /// reversed range and trapped).
    @Test func parallelCloneLineWithEmptyNameDoesNotTrap() {
        #expect(BuildLogParser.parallelCloneFailure(in: "Test case ' failed on 'X'") == nil)
        let parsed = BuildLogParser.parse("Test case ' failed on 'X'\n")
        #expect(parsed.testFailures.isEmpty)
    }

    @Test func parallelClonePassIsNotAFailure() {
        #expect(BuildLogParser.parallelCloneFailure(in: "Test case 'a()' passed on 'Clone 1 of X - xctest (1)' (0.001 seconds)") == nil)
    }

    @Test func warningThatMentionsErrorStaysAWarning() {
        let parsed = BuildLogParser.parse("/src/A.swift:3:10: warning: TODO: error: offline handling\n** BUILD SUCCEEDED **")
        #expect(parsed.outcome == .succeeded)
        #expect(parsed.warningCount == 1)
        #expect(parsed.errors.isEmpty)
    }

    @Test func xcTestFailureThatMentionsFatalErrorKeepsItsLocation() {
        let line = "/src/Tests/CartTests.swift:9: error: -[CartTests.CartTests testTotal] : XCTAssertEqual failed: (\"x: Fatal error: y\") is not equal to (\"z\")"
        #expect(BuildLogParser.parse(line).testFailures == [
            TestFailure(
                testName: "CartTests.testTotal", file: "/src/Tests/CartTests.swift", line: 9,
                message: "XCTAssertEqual failed: (\"x: Fatal error: y\") is not equal to (\"z\")"
            )
        ])
    }

    @Test func bareErrorLine() {
        let parsed = BuildLogParser.parse("error: no such module 'Payments'")
        #expect(parsed.errors == [Diagnostic(severity: .error, file: nil, line: nil, column: nil, message: "no such module 'Payments'")])
        #expect(parsed.outcome == .failed)
    }

    @Test func warningsAreCountedUniquely() {
        let log = """
        /src/A.swift:1:5: warning: variable 'x' was never used
        /src/A.swift:1:5: warning: variable 'x' was never used
        /src/B.swift:2:1: warning: 'foo()' is deprecated
        ** BUILD SUCCEEDED **
        """
        let parsed = BuildLogParser.parse(log)
        #expect(parsed.warningCount == 2)
        #expect(parsed.outcome == .succeeded)
    }

    @Test func parameterizedIssueWithAnAtInTheArgument() {
        let line = "✘ Test greet(name:) recorded an issue with 1 argument name → \"meet at noon\" at GreetTests.swift:8:5: Expectation failed: ok"
        #expect(BuildLogParser.swiftTestingIssue(in: line) == TestFailure(
            testName: "greet(name:) with 1 argument name → \"meet at noon\"",
            file: "GreetTests.swift", line: 8, message: "Expectation failed: ok"
        ))
    }

    @Test func locationParsing() throws {
        let full = try #require(BuildLogParser.parseLocation("/a/b.swift:12:5"))
        #expect(full.file == "/a/b.swift")
        #expect(full.line == 12)
        #expect(full.column == 5)
        let lineOnly = try #require(BuildLogParser.parseLocation("/a/b.swift:12"))
        #expect(lineOnly.line == 12)
        #expect(lineOnly.column == nil)
        #expect(BuildLogParser.parseLocation("clang") == nil)
        #expect(BuildLogParser.parseLocation(":12:5") == nil)
    }
}

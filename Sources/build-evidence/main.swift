import Foundation
import BuildEvidence

// A thin wrapper: read a log, print the packet, exit with 0 (succeeded), 1 (failed),
// 2 (unknown) or 64 (bad arguments or unreadable log).
func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n" + CommandOptions.usage + "\n").utf8))
    exit(64)
}

let options: CommandOptions
do {
    options = try CommandOptions.parse(Array(CommandLine.arguments.dropFirst()))
} catch {
    fail("build-evidence: \(error)")
}

let data: Data
if options.logPath == "-" {
    data = FileHandle.standardInput.readDataToEndOfFile()
} else {
    guard let contents = FileManager.default.contents(atPath: options.logPath) else {
        fail("build-evidence: cannot read \(options.logPath)")
    }
    data = contents
}

let budget: EvidenceBudget
do {
    budget = try EvidenceBudget(maxBytes: options.budgetBytes)
} catch {
    fail("build-evidence: budget must be at least \(EvidenceBudget.minimumBytes) bytes (\(error))")
}

// Invalid UTF-8 bytes are replaced rather than dropping the whole log.
let text = String(decoding: data, as: UTF8.self)
let packet = EvidencePacker(budget: budget, sourceRoot: options.sourceRoot)
    .pack(BuildLogParser.parse(text), fullLogPath: options.logPath == "-" ? nil : options.logPath)
print(packet.rendered)
exit(CommandOptions.exitCode(for: packet.outcome))

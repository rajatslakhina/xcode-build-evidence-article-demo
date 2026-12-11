# BuildEvidence

**What a coding agent should read after an iOS build, instead of the raw log.**

A small Swift library that turns `xcodebuild`, `swift build` and `swift test` output into a short, typed *evidence packet* with a hard byte ceiling. It counts exactly how many errors and test failures it left out and carries the path to the full log. It reports `unknown` when the log doesn’t show the run finishing (except for the gaps listed under [What does it not guarantee?](#questions-you-might-have)), and when a run fails without an error line it recognises, it says so and keeps the lines around the failure.

This is the runnable demo for the article *“Stop Feeding Your Coding Agent Raw xcodebuild Logs. Give It a 1 KB Contract.”*
Article: [Stop Feeding Your Coding Agent Raw xcodebuild Logs. Give It a 1 KB Contract.](https://medium.com/@er.rajatlakhina/stop-feeding-your-coding-agent-raw-xcodebuild-logs-give-it-a-1-kb-contract-1853fa7b3c3d) on Medium.

<p align="center">
  <img src="Demo/Screenshots/compile-errors-1kb.png" width="260" alt="The demo app on an iPhone 17 Pro Simulator: a 138,659-byte failed xcodebuild log packed into a 461-byte packet listing three compile errors with file, line and column.">
  <img src="Demo/Screenshots/linker-error.png" width="260" alt="The demo app showing a failed link at a 1,024-byte limit: the 313-byte packet names the undefined symbol _be_missing_checkout_symbol above the generic clang linker error.">
  <img src="Demo/Screenshots/script-failure.png" width="260" alt="The demo app showing a run-script failure: the packet says no error line was recognised and keeps the script's output and the failed commands.">
</p>

## What it does

Add the package (the library has no dependencies):

```swift
.package(url: "https://github.com/rajatslakhina/xcode-build-evidence-article-demo", from: "1.0.0")
// target dependency: .product(name: "BuildEvidence", package: "xcode-build-evidence-article-demo")
```

```swift
import BuildEvidence

let log = try String(contentsOfFile: "build.log", encoding: .utf8)
let packet = EvidencePacker(
    budget: try EvidenceBudget(maxBytes: 1_024),
    sourceRoot: "/Users/me/MyApp"
).pack(BuildLogParser.parse(log), fullLogPath: "build.log")

print(packet.rendered)
```

For the bundled compile-error log (a fresh, failed `xcodebuild` of this repo’s demo app with three errors injected), the agent reads this 461-byte packet, as the demo app renders it, instead of 138,659 bytes:

```text
outcome: failed
errors 3 · test failures 0 · warnings 0 (counted, not listed)
raw log 138659 B · packet limit 1024 B
full log: build/logs/xcodebuild-compile-error.log
E Demo/EvidenceDemoView.swift:160:31 cannot convert value of type 'Int' to specified type 'String'
E Demo/EvidenceDemoView.swift:161:49 value of type 'CartLine' has no member 'quantty'
E Demo/EvidenceDemoView.swift:165:20 cannot convert value of type 'Double' to expected argument type 'Int'
```

The demo shows the path the wrapper would write. In this repo the log itself is `Sources/BuildEvidenceSamples/Samples/xcodebuild-compile-error.log`, and the broken code isn’t in the repo: [`scripts/capture-samples.sh`](scripts/capture-samples.sh) appends it to a scratch copy of the demo (see [Reproduce the logs](#reproduce-the-logs)).

The contract the code enforces, each with a test:

| Rule | Where | Test |
| --- | --- | --- |
| The packet is never larger than its budget (minimum 256 bytes), for every sample at every budget from 256 to 4,096. Nothing truncates it afterwards. | `EvidencePacker.pack` | `neverExceedsBudgetAndCountsAddUp` |
| Shown + omitted always equals the total, and a closing line says what was left out | `EvidencePacker.pack` | `tightBudgetSaysExactlyWhatItDropped` |
| The full log’s path is written whole or not at all | `EvidencePacker.pack` | `fullLogPathIsWholeOrMissingNeverCut` |
| A run the log doesn’t show finishing is `unknown`: `Build complete!` followed by an unfinished test run, or `xcodebuild build test` with `** BUILD SUCCEEDED **` but no `** TEST SUCCEEDED **` (judged from xcodebuild’s invocation header), is not a success. In an `xcodebuild` log only xcodebuild’s own `** … SUCCEEDED **` markers count. | `BuildLogParser.OutcomeTracker` | `buildSucceededThenTestsThatNeverFinishedIsUnknown`, `xcodebuildBuildAndTestKilledBeforeTestsIsUnknown`, `buildCompleteFromAScriptPhaseIsNotXcodebuildSuccess`, `realBuildTestLogCutAfterTheBuildIsUnknown`, `cuttingALogShortNeverReportsSuccess` |
| A failure with no recognised error line is flagged, with the lines before `Command … failed with a nonzero exit code` and the commands xcodebuild lists as failed | `ParsedLog.isUnexplainedFailure` | `scriptFailureIsUnexplainedButKeepsTheScriptOutput` |
| The undefined symbol is kept on a link failure, not just “linker command failed” | `BuildLogParser.undefinedSymbol` | `linkerErrorKeepsTheSymbolName` |
| Errors repeated per architecture, and the caret lines under them, are counted once | `BuildLogParser.parse` | `compileErrorsAreFoundOnceEach` |

How big should the budget be? At 256 bytes the bundled logs give the outcome, the counts and a short log path, but no errors. 1,024 bytes held every failure in the bundled logs and both test fixtures.

## Try it on your own logs

The package includes a small macOS command-line tool (a CLI, not an app):

```bash
xcodebuild -scheme MyApp -destination 'generic/platform=iOS Simulator' build > build.log 2>&1
swift run -q --package-path /path/to/this/repo build-evidence build.log --budget 1024 --root "$PWD"
echo $?   # 0 succeeded · 1 failed · 2 unknown · 64 bad arguments or unreadable log
```

`-` reads from standard input. Pass `-q` so SwiftPM’s build progress stays out of the output, and `--root` so paths under your project are shown relative to it.

### Wire it into an agent

[`scripts/agent-build.sh`](scripts/agent-build.sh) runs an `xcodebuild` build, test, archive or analyze command from your project folder, keeps the full log in `build/logs/`, prints only the packet and exits with the packet’s outcome (0, 1 or 2), or 64 if `EVIDENCE_REPO` is unset or isn’t a clone of this repo, the tool can’t be built, `EVIDENCE_BUDGET` isn’t a whole number of at least 256, or you pass `-quiet`. If the tool itself fails (any other status, a crash for example), the script prints that and the log path and exits 2 rather than passing the status on. `EVIDENCE_BUDGET` sets the packet limit (default 1024). When xcodebuild’s exit status and the packet disagree, the script prints a warning line above the packet: a non-zero xcodebuild status always overrides a `succeeded` packet (exit 1), and a zero status with a `failed` packet (a test that passed on retry, or a tool printing `error:`) exits 2, `unknown`. Other actions (`-list`, `-showBuildSettings`) print no success marker and read as `unknown`. Logs are named with the time and the process id, so parallel agents in one folder don’t share a file. Add `build/` to your `.gitignore`. It builds the tool in release mode on every call; when nothing changed that is a quick no-op, and after a `git pull` it picks up the new rules. The tool’s own build output goes to `.build/agent-build-tool.log` in your clone; if that build fails, its last 20 lines go to stderr.

```bash
export EVIDENCE_REPO=~/src/xcode-build-evidence-article-demo
cd ~/src/MyApp
"$EVIDENCE_REPO/scripts/agent-build.sh" -scheme MyApp -destination 'generic/platform=iOS Simulator' build
```

Point your agent’s build command at the script instead of `xcodebuild`. Run it from the agent’s shell or build command; don’t register it directly as a Claude Code hook, because hooks give exit code 2 their own meaning (block) and show the model stderr, not stdout. If you call it from a hook, map the exit status yourself. Tell it to treat exit code 2 (`unknown`) like a failure: rerun, or read the full log, and never report that the build passed.

### On CI

Keep a copy of the raw log before any formatter, and run the packer on that copy; xcbeautify or xcpretty output has no invocation header and different line formats. fastlane already keeps it: `scan` and `gym` store the raw `xcodebuild` log in their `buildlog_path` (by default under `~/Library/Logs/scan` and `~/Library/Logs/gym`), so run the CLI on that file. A GitHub Actions sketch (I haven’t run this exact workflow on a hosted runner; the CLI steps are the ones this repo’s own CI runs):

```yaml
- uses: actions/checkout@v4
  with:
    repository: rajatslakhina/xcode-build-evidence-article-demo
    ref: v1.0.0        # pin a tag or commit: this step builds and runs code from another repository
    path: evidence
- name: Build and test
  run: |
    set -o pipefail
    xcodebuild -scheme MyApp -destination 'platform=iOS Simulator,name=iPhone 17' build test 2>&1 | tee build.log | xcbeautify
- name: Evidence packet
  if: always()
  run: |
    swift run -q --package-path evidence build-evidence build.log --root "$GITHUB_WORKSPACE" > packet.txt || true
    # Indent every line, so the summary shows the packet as plain text, not Markdown,
    # whatever a test name or message contains.
    { echo; sed 's/^/    /' packet.txt; echo; } >> "$GITHUB_STEP_SUMMARY"
```

Hand `packet.txt` (or the job summary) to the agent that fixes the pull request, and keep `build.log` as an artifact for when it needs more.

## Run the demo app

1. `git clone` this repo.
2. Open `Demo.xcodeproj`.
3. Pick any iPhone Simulator and press Run. No other setup: the app uses the library through a local package reference.

The app lets you pick one of six real logs and drag the packet limit from 256 to 4,096 bytes.

## The bundled logs

All six were captured on 11 December 2026 with Xcode 27.2 (27B52) and Swift 6.4.2, from fresh DerivedData, and live in the separate `BuildEvidenceSamples` target so apps that use the library don’t ship them. The four demo-app logs were captured before the logs moved out of the library into that target, so they show the library compiling `Samples.swift` and copying a resource bundle. Their DerivedData folder was rewritten to `/src/DerivedData` when they were sanitised, so `--root /src` shortens those paths. With Xcode’s default DerivedData they stay absolute (and include your user name), and packets get larger. Before bundling, machine paths were replaced with `/src`, the Mac’s device id was replaced with zeros, a per-user cache folder under `/var/folders` and a scratch path were replaced with same-length placeholders, the time-zone offset in one result-bundle name was set to `+0000`, and the 565 `export` lines xcodebuild prints for a run-script phase (they include the user name and home folder) were replaced by one comment line.

| Sample | Raw size | Packet at 1 KB (CLI, run from the repo root with `--root /src`) |
| --- | --- | --- |
| `xcodebuild-compile-error.log` (demo app, 3 injected type errors) | 138,659 B | 487 B |
| `xcodebuild-linker-error.log` (demo app, missing symbol) | 138,739 B | 339 B |
| `xcodebuild-script-failure.log` (demo app, a run-script phase that exits 1) | 84,112 B | 695 B |
| `xcodebuild-test-failure.log` (small package: 1 XCTest and 3 Swift Testing failures, 2 of them from a parameterized test) | 62,224 B | 739 B |
| `swift-test-failure.log` (same package, `swift test`) | 3,460 B | 733 B |
| `xcodebuild-success.log` (demo app, clean build) | 149,313 B | 192 B |

### Reproduce the logs

[`scripts/capture-samples.sh`](scripts/capture-samples.sh) re-creates the six bundled logs and the `xcodebuild build test` fixture in a temporary folder: it appends three type errors to a scratch copy of `Demo/EvidenceDemoView.swift` (they land on lines 160, 161 and 165), adds a call to a missing `@_silgen_name` function to another copy, adds a “Generate Strings” run-script phase that prints a made-up error and exits 1 to a third, builds a clean fourth, and runs a small `Cart` package’s tests with `swift test`, `xcodebuild test` and `xcodebuild build test`. It then sanitises the logs as described above. The second test fixture, a parallel run on an iOS Simulator, was captured by hand from the same `Cart` package with `xcodebuild test -scheme Cart-Package -destination 'id=<an iPhone 17 Pro simulator>' -parallel-testing-enabled YES` and sanitised the same way. You get the same failures and the same error lines in the packet, but not byte-identical logs: timestamps, process ids, the Xcode version and the repo’s own layout all change the size. Run on 11 December 2026 after the samples moved to their own target, it produced a 187,303-byte compile log, against 138,659 bytes for the bundled one.

Packet sizes depend on the length of the log path you pass, which is why the app shows slightly different numbers (461 B for the compile log, 313 B for the linker log). The `swift test` row is the honest one: that output is already small, so the packet saves little. Raw `xcodebuild` is where the bytes go. Incremental rebuilds are smaller than a fresh one: the same compile failure rebuilt in place produced logs of 20,763 to 37,724 bytes across three runs.

## Questions you might have

**Why not just use Xcode’s MCP `BuildProject`?** Do, on your own Mac. [Antoine van der Lee measured](https://www.avanderlee.com/ai-development/xcode-mcp-vs-xcodebuild/) under 2 KB from the MCP after a failed build of his RocketSim workspace, and 0.8 to 1.6 MB from a raw `xcodebuild` log. But he keeps CI on `xcodebuild`, and so would I, and CI logs are what an agent reads when it fixes a red pull request. The rules in the table above are worth checking against whatever produces your agent’s evidence, MCP included.

**Why not `xcodebuild -quiet`?** Try it first. On the bundled linker failure, `-quiet` cut the log to 1,291 bytes and kept the `Undefined symbols` lines. It has no byte ceiling (a build with hundreds of errors, or long generic type errors, is unbounded), no count of what was left out, and no `unknown` outcome. Don’t feed a `-quiet` log to the packer: a successful `-quiet` build printed no success line at all (262 bytes: a single Xcode log line about the Simulator destination), so the packer reads it as `unknown`.

**Why not `tail`?** The last 50 lines of the bundled compile log are copy steps, module pruning, `** BUILD FAILED **` and xcodebuild’s list of failed commands. None of the three errors is in them (they sit around line 905 to 974 of 1,047).

**What about signing errors?** xcodebuild prints them as `error:` lines (`…Demo.xcodeproj: error: Signing for "Demo" requires a development team…`, `error: No profiles for '…' were found…`), and the parser keeps them as errors with their message; a test covers those shapes. None of the bundled logs is a real signing failure.

**Why not xcbeautify or xcpretty?** They format `xcodebuild` output for people to read. I haven’t tested what they keep in the linker and run-script cases, or how large their output gets; check them against the table above.

**Why parse text instead of `xcresulttool`?** The text log is what every CI job already has, and it covers `swift build` and `swift test` too. An `.xcresult` bundle needs `-resultBundlePath` on every `xcodebuild` call and doesn’t exist for SwiftPM runs. I haven’t checked whether the result bundle keeps the undefined linker symbol.

**Did the agent actually do better with the packet?** I didn’t measure that. What I measured is bytes. As a rough rule of thumb (about 4 bytes per token for English-like text), the 461-byte packet is on the order of a hundred tokens and the 138,659-byte log tens of thousands.

**Why not xcsift?** [xcsift](https://github.com/ldomaradzki/xcsift) already turns `xcodebuild` output into a compact summary, and Antoine measured it at 1.2 to 2.4 KB. If you use it, keep it. I haven’t tested how xcsift or the MCP handle the linker and run-script cases above; they’re the first two I’d check in any tool. This repo is a reference for the contract, not a replacement for a maintained parser.

**Does cutting the log hide what the agent needs?** It can, which is why the packet says exactly how many errors and test failures it left out and where the full log is. Any listed line longer than 240 bytes (the default `maxLineBytes`) is cut with “…”.

**Why are warnings counted but not listed?** In a failed build they are noise next to the errors, and in a migration there can be hundreds. If warnings are the task (a Swift 6 strict-concurrency migration, say), build with `SWIFT_TREAT_WARNINGS_AS_ERRORS=YES` (or `-Xswiftc -warnings-as-errors` for SwiftPM) so they become errors and are listed under the same budget, or have the agent read the full log.

**Why plain text and not JSON?** The packet is what the agent reads, and short text lines cost fewer bytes than the same data in JSON. The types (`ParsedLog`, `EvidencePacket`, `Diagnostic`, `TestFailure`) are `Codable` if your tooling wants JSON, and `ParsedLog` has a public initialiser, so you can pack evidence from another source (an `.xcresult` export, a CI API) with the same budget rules.

**What does it cost?** A parser to maintain. Output formats change. In these Xcode 27.2 logs, the Swift compiler prints a caret line under each error that repeats `error:` and the message, and a generic-Simulator build compiles every file for two architectures, so each error’s text appears four times. The tests run against eight captured logs (six bundled, two test fixtures). When you move to a new Xcode, re-capture seven of them with `scripts/capture-samples.sh` and the parallel Simulator fixture by hand (command in [Reproduce the logs](#reproduce-the-logs)).

**What does it not guarantee?**
- All eight captured logs come from this repo’s two-file demo app and a small `Cart` package (the largest is 149,313 B). It hasn’t been run on a large multi-target workspace log (Antoine’s were 0.8 to 1.6 MB), where many errors, interleaved target output and dependency warnings are more likely; 1 KB holding every failure is a property of these logs, not a promise.
- `note:` lines are neither kept nor counted. When the fix is in an error’s notes (a Swift 6 concurrency error’s “consider making … conform to `Sendable`”, a fix-it), the agent has to read the full log.
- It reads only the line formats listed in `BuildLogParser`. An unrecognised failure is flagged as unexplained, not hidden, but it is not explained either.
- It does not read `.xcresult` bundles. Use `xcresulttool` when you need attachments or coverage.
- Swift Testing prints only the file name for an issue, not its path (`CartSwiftTests.swift:4:35`), under both `xcodebuild` and `swift test`. The packet keeps the file and line.
- It does not decide which error is the root cause. It keeps log order.
- A `swift test` log cut off right after `Build complete!`, before the first test line, looks like a finished `swift build` and reads as `succeeded`. So does one cut between XCTest’s summary and Swift Testing’s `Test run started.`. With `swift test --parallel`, passing tests print only `[n/m] Testing …` progress lines; a run that stopped before `[m/m]` reads as `unknown`, but one cut after the last progress line and before Swift Testing starts reads as `succeeded`.
- In an `xcodebuild` log, an invocation that runs tests but doesn’t contain the word `test` as an action (a scheme that tests on `build`, for example) is judged on its build marker alone.
- A log without xcodebuild’s `Command line invocation:` header (piped through a formatter, or cut by `tail`) is judged by its markers alone. In a real `xcodebuild build test` log, 308 lines follow `** BUILD SUCCEEDED **` (test-bundle build steps, then the test host launching) and none of them says a test run has started (xcodebuild prints its own `Testing started` only after the verdict), so a headerless log cut in that gap reads as `succeeded`; a test pinned to that captured log documents it. Once XCTest’s `Test Suite 'All tests' started` or Swift Testing’s `Test run started.` has appeared, an unfinished run reads as `unknown`.
- With `-retry-tests-on-failure`, a test that fails and then passes on retry is still listed, and the log reads as `failed` though xcodebuild prints `** TEST SUCCEEDED **` and exits 0. I checked this with a deliberately flaky XCTest under Xcode 27.2. The wrapper reports that case as `unknown` (exit 2) with a warning; the CLI alone reports `failed`.
- With parallel testing (for example app tests on Simulator clones), xcodebuild prints one `Test case '…' failed on 'Clone 1 of …'` line per failing test, or per failing argument of a parameterized test, and no assertion message. The packet lists the failing tests by name only. Those lines don’t name the argument, so a parameterized test whose arguments failed is listed once, and the count can be lower than the number of failing cases. Checked with a parallel run on an iPhone 17 Pro / iOS 27.2 Simulator (kept as a test fixture). The assertion text is in the result bundle.
- A Swift runtime trap (`File.swift:12: Fatal error: Index out of range`) is kept as an error, but the stack around it is not.
- `--root` strips only paths under your project. DerivedData and toolchain paths, which can include your user name, pass through.
- It is not a security filter. Build and test output can contain text other people control (a test name, a dependency’s warning), and the packet passes messages through. That text can also flip the outcome: a dependency that logs a line like `MyLogger: error: retrying` makes a passing run read as `failed`. It can fake a success too: xcodebuild’s `** … **` verdicts are only accepted as whole lines, but a test that prints a whole line reading `** TEST SUCCEEDED **` (or a Swift Testing–style “Test run with … passed after” line) and then hangs reads as `succeeded`. Check xcodebuild’s exit status as well; the wrapper does.

## Layout

```text
Sources/BuildEvidence/        library: parser, budget, packer (no resources, no dependencies)
Sources/BuildEvidenceSamples/ the six captured logs, used by the demo app and the tests
Sources/build-evidence/       command-line tool
Tests/BuildEvidenceTests/     Swift Testing suites, most against the real logs; Fixtures/ holds two more
                              real captures (xcodebuild build test; a parallel iOS Simulator run) used only by the tests
scripts/agent-build.sh        wrapper that prints the packet for an xcodebuild build, test, archive or analyze
scripts/capture-samples.sh    re-creates the captured logs from deliberately broken copies
Demo/                         SwiftUI demo app and screenshots
Demo.xcodeproj                app project, local package reference to this repo
```

## Verification status

- `swift build -Xswiftc -warnings-as-errors` from a clean `.build`: passes (Swift 6.4.2, macOS).
- `swift test`: 68 tests in 8 suites pass.
- Demo app built with `xcodebuild` and run on an iPhone 17 Pro Simulator (iOS 27.2); the screenshots in `Demo/Screenshots/` are from that run (a 4×4-pixel capture artefact in each top-left corner was painted white).
- `scripts/agent-build.sh` run against the demo app: exit 0 on a clean build, exit 1 with the three errors on the broken one, exit 64 with `EVIDENCE_REPO` unset or pointing nowhere.
- CI on GitHub’s `xcode-27` runner image (package build and tests, CLI exit codes, demo-app build; the log prints the Xcode version): passing on Xcode 27.1 (27A9275), 68 tests in 8 suites, [run 48810864340](https://github.com/rajatslakhina/xcode-build-evidence-article-demo/actions/runs/48810864340).

## Sources

- Antoine van der Lee, [“Xcode MCP vs xcodebuild: build and test speed compared”](https://www.avanderlee.com/ai-development/xcode-mcp-vs-xcodebuild/), SwiftLee, 23 November 2026.
- Thariq Shihipar, [“The new rules of context engineering for Claude 5 generation models”](https://claude.com/blog/the-new-rules-of-context-engineering-for-claude-5-generation-models), Anthropic, 24 July 2026.

MIT licensed.

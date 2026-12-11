import SwiftUI
import BuildEvidence
import BuildEvidenceSamples

@main
struct DemoApp: App {
    var body: some Scene {
        WindowGroup {
            EvidenceDemoView(initial: LaunchOptions.current)
        }
    }
}

/// Lets the screenshot script pick a screen: `-sample xcodebuild-compile-error -budget 1024`.
struct LaunchOptions {
    var sample: SampleLog = .compileError
    var budget: Int = 1_024

    static var current: LaunchOptions {
        var options = LaunchOptions()
        let defaults = UserDefaults.standard
        if let raw = defaults.string(forKey: "sample"), let sample = SampleLog(rawValue: raw) {
            options.sample = sample
        }
        let budget = defaults.integer(forKey: "budget")
        if budget >= EvidenceBudget.minimumBytes { options.budget = budget }
        return options
    }
}

import SwiftUI
import BuildEvidence
import BuildEvidenceSamples

struct EvidenceDemoView: View {
    @State private var sample: SampleLog
    @State private var parsed: Result<ParsedLog, DemoError>
    @State private var budgetBytes: Double

    init(initial: LaunchOptions) {
        _sample = State(initialValue: initial.sample)
        _parsed = State(initialValue: Self.parse(initial.sample))
        _budgetBytes = State(initialValue: Double(min(max(initial.budget, EvidenceBudget.minimumBytes), 4_096)))
    }

    /// Parsing a 140 KB log is the slow part, so it runs once per sample, not on every slider tick.
    private static func parse(_ sample: SampleLog) -> Result<ParsedLog, DemoError> {
        guard let text = sample.load() else { return .failure(.missingSample(sample.rawValue)) }
        return .success(BuildLogParser.parse(text))
    }

    private var result: Result<EvidencePacket, DemoError> {
        parsed.flatMap { log in
            do {
                let budget = try EvidenceBudget(maxBytes: Int(budgetBytes))
                let packer = EvidencePacker(budget: budget, sourceRoot: "/src")
                return .success(packer.pack(log, fullLogPath: "/src/build/logs/\(sample.rawValue).log"))
            } catch {
                return .failure(.budget("\(error)"))
            }
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Picker("Log", selection: $sample) {
                        ForEach(SampleLog.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("samplePicker")
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Packet limit: \(Int(budgetBytes)) bytes")
                            .font(.subheadline.weight(.semibold))
                        Slider(value: $budgetBytes, in: Double(EvidenceBudget.minimumBytes)...4_096, step: 128)
                            .accessibilityLabel("Packet limit in bytes")
                    }

                    switch result {
                    case .success(let packet):
                        PacketSummary(packet: packet)
                        PacketText(text: packet.rendered)
                    case .failure(let error):
                        Text(error.description).foregroundStyle(.red)
                    }
                }
                .padding()
            }
            .navigationTitle("Build evidence")
            .onChange(of: sample) { _, newSample in
                parsed = Self.parse(newSample)
            }
        }
    }
}

enum DemoError: Error, CustomStringConvertible {
    case missingSample(String)
    case budget(String)

    var description: String {
        switch self {
        case .missingSample(let name): "Sample \(name).log is missing from the bundle."
        case .budget(let reason): "Budget rejected: \(reason)"
        }
    }
}

private struct PacketSummary: View {
    let packet: EvidencePacket

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(packet.outcome.rawValue.uppercased())
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(badgeColor.opacity(0.18), in: Capsule())
                    .foregroundStyle(badgeColor)
                if packet.isUnexplainedFailure {
                    Text("no error line recognised")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            HStack(alignment: .firstTextBaseline) {
                Metric(title: "Raw log", value: "\(Self.bytes(packet.rawLogBytes)) B")
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                Metric(title: "Packet", value: "\(Self.bytes(packet.renderedBytes)) B")
            }
            Text("Errors \(packet.shownErrors) of \(packet.totalErrors) shown · test failures \(packet.shownTestFailures) of \(packet.totalTestFailures) · \(packet.warningCount) warnings counted")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }

    /// Fixed grouping so the numbers read the same as the packet text on every device locale.
    static func bytes(_ value: Int) -> String {
        value.formatted(.number.locale(Locale(identifier: "en_US")))
    }

    private var badgeColor: Color {
        switch packet.outcome {
        case .succeeded: .green
        case .failed: .red
        case .unknown: .orange
        }
    }
}

private struct Metric: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.monospacedDigit().weight(.semibold))
        }
    }
}

private struct PacketText: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("What the agent reads")
                .font(.subheadline.weight(.semibold))
            Text(text)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
        }
    }
}

/// How much of an agent's context one build result may use.
public struct EvidenceBudget: Equatable, Sendable {
    /// Smallest budget accepted. The header (outcome, counts, sizes) always fits in it.
    public static let minimumBytes = 256
    /// Bounds for the length of one rendered line.
    public static let lineBytesRange = 40...1_000

    public enum Problem: Error, Equatable {
        case belowMinimum(Int)
        case lineLimitOutOfRange(Int)
    }

    /// Hard ceiling on the rendered packet, in UTF-8 bytes.
    public let maxBytes: Int
    /// Ceiling on any single diagnostic line, so one huge type error cannot eat the budget.
    public let maxLineBytes: Int

    public init(maxBytes: Int, maxLineBytes: Int = 240) throws(Problem) {
        guard maxBytes >= Self.minimumBytes else { throw .belowMinimum(maxBytes) }
        guard Self.lineBytesRange.contains(maxLineBytes) else { throw .lineLimitOutOfRange(maxLineBytes) }
        self.maxBytes = maxBytes
        self.maxLineBytes = maxLineBytes
    }
}

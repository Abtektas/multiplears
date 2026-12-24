/// Decides what to do when the "Multiplears" output is chosen or left in the system sound list.
///
/// macOS also changes the output by itself when headphones leave or return. Those changes must
/// not end sharing, because other apps would then play on the speakers.
public struct SelectionFollower {
    public enum Action: Equatable {
        case none, start, stop
        /// Make "Multiplears" the system output again.
        case reselect
    }

    /// How long after a headphone change a switch of the output still counts as automatic.
    private let settleTime: Double
    private var sinceChange = Double.infinity
    private var present: Set<String> = []

    public init(settleTime: Double = 4) { self.settleTime = settleTime }

    public mutating func update(selected: Bool, sharing: Bool, wanted: Set<String>, present now: Set<String>,
                                elapsed: Double) -> Action {
        sinceChange += elapsed
        if now != present {
            present = now
            sinceChange = 0
        }
        if selected { return sharing || now.isDisjoint(with: wanted) ? .none : .start }
        guard sharing else { return .none }
        // With every headphone gone, wait and keep other apps muted.
        if now.isDisjoint(with: wanted) { return .none }
        return sinceChange < settleTime ? .reselect : .stop
    }
}

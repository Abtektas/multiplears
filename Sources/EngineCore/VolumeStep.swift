/// One press of a volume key, applied to several headphones at once.
public enum VolumeStep {
    static let size = 1.0 / 16
    /// Inaudible, but above zero, so the balance survives turning the volume all the way down.
    static let lowest = 0.0001

    /// Moves the loudest one by a step and scales the others with it, so their balance stays.
    public static func apply(up: Bool, to gains: [String: Double]) -> [String: Double] {
        guard let loudest = gains.values.max() else { return gains }
        // At zero there is no balance left to keep.
        guard loudest > 0 else { return up ? gains.mapValues { _ in size } : gains }
        let target = min(1, max(lowest, loudest + (up ? size : -size)))
        return gains.mapValues { $0 * target / loudest }
    }
}

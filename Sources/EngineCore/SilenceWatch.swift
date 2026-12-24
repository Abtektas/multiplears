/// Decides when to rebuild a tap that may be stuck returning zeros.
///
/// Stuck and truly silent look the same from the samples, so the wait doubles after every
/// rebuild that brings no sound back. Real sound resets it.
public struct SilenceWatch {
    private let firstWait: Double
    private let longestWait: Double
    private var wait: Double
    private var silentFor = 0.0

    public init(firstWait: Double = 10, longestWait: Double = 300) {
        self.firstWait = firstWait
        self.longestWait = longestWait
        wait = firstWait
    }

    /// `otherAppsPlaying` is whether another process has an active output stream.
    public mutating func shouldRebuild(silent: Bool, otherAppsPlaying: Bool, elapsed: Double) -> Bool {
        guard silent else {
            silentFor = 0
            wait = firstWait
            return false
        }
        guard otherAppsPlaying else {
            silentFor = 0
            return false
        }
        silentFor += elapsed
        guard silentFor >= wait else { return false }
        silentFor = 0
        wait = min(longestWait, wait * 2)
        return true
    }
}

/// Single-producer, single-consumer ring of interleaved stereo frames.
/// The capture thread writes and one output thread reads. Neither side allocates or locks.
public final class StereoRing {
    public let capacity: Int
    public let overflows = AtomicCounter()
    /// Largest block written so far, in frames. The reader needs it to size its buffer.
    let largestWrite = AtomicCounter()

    private let mask: Int
    private let storage: UnsafeMutablePointer<Float>
    private let written = AtomicCounter()
    private let consumed = AtomicCounter()

    /// Rounds the capacity up to a power of two.
    public init(minimumFrames: Int) {
        var size = 1024
        while size < minimumFrames { size *= 2 }
        capacity = size
        mask = size - 1
        storage = .allocate(capacity: size * 2)
        storage.initialize(repeating: 0, count: size * 2)
    }

    deinit { storage.deallocate() }

    public var available: Int { Int(written.value - consumed.value) }

    /// Producer side. Drops the whole block when it does not fit, for example while the output is stopped.
    public func write(left: UnsafePointer<Float>, right: UnsafePointer<Float>, stride: Int, frames: Int) {
        if UInt64(frames) > largestWrite.value { largestWrite.value = UInt64(frames) }
        let position = written.value
        guard Int(position - consumed.value) + frames <= capacity else {
            overflows.add(1)
            return
        }
        for i in 0..<frames {
            let slot = (Int(position) + i) & mask
            storage[slot * 2] = left[i * stride]
            storage[slot * 2 + 1] = right[i * stride]
        }
        written.value = position + UInt64(frames)
    }

    /// Consumer side. `offset` counts from the oldest unread frame and must be below `available`.
    @inline(__always)
    func sample(_ offset: Int, _ channel: Int, base: Int) -> Float {
        storage[((base + offset) & mask) * 2 + channel]
    }

    var readBase: Int { Int(consumed.value) }

    /// Drops everything unread. Only call it while no output thread reads the ring.
    public func discardUnread() {
        consumed.value = written.value
        overflows.value = 0
    }

    func consume(_ frames: Int) { consumed.add(UInt64(frames)) }
}

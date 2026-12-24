import CAtomics

/// Counter that audio threads update without locks.
public final class AtomicCounter {
    private let cell = mp_cell_create(0)
    public init() {}
    deinit { mp_cell_destroy(cell) }

    public var value: UInt64 {
        get { mp_cell_load(cell) }
        set { mp_cell_store(cell, newValue) }
    }

    public func add(_ amount: UInt64) { mp_cell_add(cell, amount) }
}

/// Double that the control thread writes and an audio thread reads, or the reverse.
public final class AtomicDouble {
    private let cell: OpaquePointer
    public init(_ value: Double) { cell = mp_cell_create(value.bitPattern) }
    deinit { mp_cell_destroy(cell) }

    public var value: Double {
        get { Double(bitPattern: mp_cell_load(cell)) }
        set { mp_cell_store(cell, newValue.bitPattern) }
    }
}

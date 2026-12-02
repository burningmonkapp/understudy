import Foundation

/// Shared between every offload window in the app: limits how many files are written to the same
/// physical volume at once, so two windows feeding one spinning drive take turns file by file
/// instead of thrashing the heads. Default one writer per volume; raise it for fast SSD RAIDs.
public final class DiskLanes: @unchecked Sendable {
    public static let shared = DiskLanes()

    private let lock = NSCondition()
    private var busy = [UInt64: Int]()
    public var perVolume = 1

    /// Acquires a lane on every device in `devices` (all or nothing, so two jobs can't deadlock).
    public func acquire(_ devices: Set<UInt64>, cancelled: () -> Bool = { false }) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        while devices.contains(where: { (busy[$0] ?? 0) >= perVolume }) {
            if cancelled() { return false }
            _ = lock.wait(until: Date().addingTimeInterval(0.25))
        }
        for d in devices { busy[d, default: 0] += 1 }
        return true
    }

    public func release(_ devices: Set<UInt64>) {
        lock.lock()
        for d in devices { busy[d, default: 1] -= 1 }
        lock.broadcast()
        lock.unlock()
    }
}

/// Thread-safe cancel flag.
public final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    public init() {}
    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return value }
    public func cancel() { lock.lock(); value = true; lock.unlock() }
}

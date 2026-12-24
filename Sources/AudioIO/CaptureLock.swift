import Darwin
import Foundation

/// Two copies would capture and mute each other, so only one process may capture system audio.
/// The lock lasts until this object goes away or the process ends.
public final class CaptureLock {
    private let file: Int32

    public init() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("multiplears.lock").path
        file = open(path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw AudioError("Cannot open the lock file: \(String(cString: strerror(errno)))") }
        guard flock(file, LOCK_EX | LOCK_NB) == 0 else {
            close(file)
            throw AudioError("Multiplears is already running")
        }
    }

    deinit { close(file) }
}

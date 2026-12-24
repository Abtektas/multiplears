import CoreAudio
import Foundation

public struct AudioError: Error, CustomStringConvertible {
    public let description: String
    init(_ action: String, _ status: OSStatus? = nil) {
        guard let status else { description = action; return }
        let bytes = withUnsafeBytes(of: UInt32(bitPattern: status).bigEndian) { Array($0) }
        let printable = bytes.allSatisfy { (32..<127).contains($0) }
        let code = printable ? "'\(String(decoding: bytes, as: UTF8.self))'" : "\(status)"
        description = "\(action) failed: \(code)"
    }
}

func check(_ status: OSStatus, _ action: String) throws {
    if status != noErr { throw AudioError(action, status) }
}

/// Typed access to Core Audio object properties.
extension AudioObjectID {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    func read<T>(_ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                 initial: T) throws -> T {
        var address = Self.address(selector, scope)
        var size = UInt32(MemoryLayout<T>.size)
        var value = initial
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(self, &address, 0, nil, &size, $0)
        }
        try check(status, "Reading property of audio object \(self)")
        return value
    }

    func readString(_ selector: AudioObjectPropertySelector) throws -> String {
        var address = Self.address(selector)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var value: Unmanaged<CFString>?
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(self, &address, 0, nil, &size, $0)
        }
        try check(status, "Reading text property of audio object \(self)")
        guard let value else { throw AudioError("Audio object \(self) returned no text") }
        return value.takeRetainedValue() as String
    }

    func readIDs(_ selector: AudioObjectPropertySelector,
                 scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) throws -> [AudioObjectID] {
        var address = Self.address(selector, scope)
        var size: UInt32 = 0
        try check(AudioObjectGetPropertyDataSize(self, &address, 0, nil, &size), "Reading list size")
        guard size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        try check(AudioObjectGetPropertyData(self, &address, 0, nil, &size, &ids), "Reading list")
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    /// Removes an aggregate device that this project created. After a restart of the audio server
    /// the same number can belong to another program's device, so the UID has to match.
    func destroyOwnAggregate() {
        guard (try? readString(kAudioDevicePropertyDeviceUID))?.hasPrefix("multiplears.") == true else { return }
        AudioHardwareDestroyAggregateDevice(self)
    }

    /// Format of the device's first stream in the given direction.
    func streamFormat(_ scope: AudioObjectPropertyScope) throws -> AudioStreamBasicDescription {
        try read(kAudioDevicePropertyStreamFormat, scope: scope, initial: AudioStreamBasicDescription())
    }
}

extension AudioStreamBasicDescription {
    var isFloat32: Bool {
        mFormatID == kAudioFormatLinearPCM && mFormatFlags & kAudioFormatFlagIsFloat != 0 && mBitsPerChannel == 32
    }
}

/// The buffers of an AudioBufferList. `UnsafeMutableAudioBufferListPointer` offers the same, but
/// its runtime metadata and dispatch calls do not belong on a real-time thread.
struct AudioBuffers {
    let count: Int
    private let first: UnsafeMutablePointer<AudioBuffer>

    init(_ list: UnsafeMutablePointer<AudioBufferList>) {
        count = Int(list.pointee.mNumberBuffers)
        // The C struct ends with its first buffer, and the others follow it in memory.
        let offset = MemoryLayout<AudioBufferList>.size - MemoryLayout<AudioBuffer>.size
        first = (UnsafeMutableRawPointer(list) + offset).assumingMemoryBound(to: AudioBuffer.self)
    }

    subscript(index: Int) -> AudioBuffer { first[index] }
}

func clear(_ list: AudioBuffers) {
    for i in 0..<list.count { if let data = list[i].mData { memset(data, 0, Int(list[i].mDataByteSize)) } }
}

/// First two channels of a buffer list, whether interleaved or not. Mono repeats its channel.
struct StereoView {
    let left: UnsafeMutablePointer<Float>
    let right: UnsafeMutablePointer<Float>
    let stride: Int
    let frames: Int

    init?(_ list: AudioBuffers) {
        guard list.count > 0 else { return nil }
        let first = list[0]
        guard let data = first.mData, first.mNumberChannels > 0 else { return nil }
        let channels = Int(first.mNumberChannels)
        left = data.assumingMemoryBound(to: Float.self)
        stride = channels
        var frames = Int(first.mDataByteSize) / (MemoryLayout<Float>.size * channels)
        if channels > 1 {
            right = left + 1
        } else if list.count > 1, list[1].mNumberChannels == 1, let second = list[1].mData {
            right = second.assumingMemoryBound(to: Float.self)
            frames = min(frames, Int(list[1].mDataByteSize) / MemoryLayout<Float>.size)
        } else {
            right = left
        }
        self.frames = frames
    }
}

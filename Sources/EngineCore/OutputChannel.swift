/// Four neighbouring source samples of one channel, after the optional low-pass filter.
private struct History {
    private var a: Float = 0, b: Float = 0, c: Float = 0, d: Float = 0
    private var filter: LowPass?

    init(filter: LowPass?) { self.filter = filter }

    @inline(__always)
    mutating func push(_ sample: Float) {
        // Other apps can play NaN or infinity, and the tap passes them on.
        let sample = sample.isFinite ? sample : 0
        a = b
        b = c
        c = d
        d = filter?.process(sample) ?? sample
    }

    /// Cubic Hermite interpolation between the second and third sample.
    @inline(__always)
    func value(at t: Float) -> Float {
        let c1 = 0.5 * (c - a)
        let c2 = a - 2.5 * b + 2 * c - 0.5 * d
        let c3 = 0.5 * (d - a) + 1.5 * (b - c)
        return ((c3 * t + c2) * t + c1) * t + b
    }
}

/// Turns the captured stream into the stream of one output device.
///
/// The two devices run on different clocks, so the number of buffered frames slowly drifts.
/// A PI controller watches that number and changes the resampling ratio by at most
/// `maxCorrection` to hold it at the target. The target is the base buffer plus the user's
/// delay, so delay needs no second buffer.
public final class OutputChannel {
    public static let maxDelaySeconds = 1.0
    static let maxCorrection = 0.002
    /// Extra buffered time that is dropped at once instead of being drained by the controller.
    static let maxExcessSeconds = 0.04

    public let ring: StereoRing
    public let sourceRate: Double
    public let outputRate: Double
    public let underruns = AtomicCounter()

    private let baseBuffer: Double
    private let gainSetting: AtomicDouble
    private let delaySetting: AtomicDouble
    private let correctionReport = AtomicDouble(0)
    private let fillReport = AtomicDouble(0)

    // Only the output thread touches these.
    private var playing = false
    private let filter: LowPass?
    private var left: History
    private var right: History
    private var fraction = 0.0
    private var smoothedFill = 0.0
    private var integral = 0.0
    private var activeTarget = -1.0
    private var largestRender = 0
    private var gain: Float = 0

    /// A ring large enough for the buffer and the longest delay.
    public static func makeRing(sourceRate: Double, bufferSeconds: Double) -> StereoRing {
        StereoRing(minimumFrames: Int((bufferSeconds + maxDelaySeconds + 1) * sourceRate))
    }

    /// The ring may outlive the channel, so that a device can leave and return while capture goes on.
    public init(ring: StereoRing, sourceRate: Double, outputRate: Double, bufferSeconds: Double, gain: Double, delaySeconds: Double) {
        self.ring = ring
        self.sourceRate = sourceRate
        self.outputRate = outputRate
        baseBuffer = bufferSeconds
        // Only a much slower output needs the filter, such as a headset with its microphone on.
        // From 48 to 44.1 kHz, only sound above 20 kHz can fold back.
        filter = outputRate < sourceRate * 0.9 ? LowPass(cutoff: outputRate * 0.4, sampleRate: sourceRate) : nil
        left = History(filter: filter)
        right = History(filter: filter)
        gainSetting = AtomicDouble(OutputChannel.clampGain(gain))
        delaySetting = AtomicDouble(OutputChannel.clampDelay(delaySeconds))
    }

    public var gainValue: Double {
        get { gainSetting.value }
        set { gainSetting.value = OutputChannel.clampGain(newValue) }
    }

    public var delaySeconds: Double {
        get { delaySetting.value }
        set { delaySetting.value = OutputChannel.clampDelay(newValue) }
    }

    /// Current speed correction in parts per million.
    public var correctionPPM: Double { correctionReport.value * 1_000_000 }

    /// Smoothed buffered time in seconds, delay included.
    public var bufferedSeconds: Double { fillReport.value }

    /// Output thread only. Fills `frames` stereo frames. Equal `left` and `right` mean a mono output.
    public func render(left leftOut: UnsafeMutablePointer<Float>, right rightOut: UnsafeMutablePointer<Float>, stride: Int, frames: Int) {
        // The buffer must cover one block of each side, however small the requested value is.
        largestRender = max(largestRender, frames)
        let largestWrite = Double(ring.largestWrite.value)
        let minimum = Double(largestRender) * sourceRate / outputRate + largestWrite + 64
        let target = max(baseBuffer * sourceRate, minimum) + delaySetting.value * sourceRate
        if target != activeTarget {
            activeTarget = target
            playing = false
        }

        let available = ring.available
        if Double(available) > target + OutputChannel.maxExcessSeconds * sourceRate + largestWrite {
            playing = false
        }
        if !playing {
            guard Double(available) >= target else {
                silence(leftOut, rightOut, stride, frames)
                return
            }
            ring.consume(available - Int(target))
            left = History(filter: filter)
            right = History(filter: filter)
            fraction = 0
            smoothedFill = target
            gain = 0
            playing = true
        }

        let fill = Double(ring.available) - fraction
        let elapsed = Double(frames) / outputRate
        smoothedFill += (fill - smoothedFill) * min(1, elapsed)
        let step = sourceRate / outputRate * (1 + correction(elapsed: elapsed, target: target))

        let needed = Int(fraction + step * Double(frames)) + 1
        guard ring.available >= needed else {
            underruns.add(1)
            playing = false
            silence(leftOut, rightOut, stride, frames)
            return
        }

        let base = ring.readBase
        let targetGain = Float(gainSetting.value)
        let gainStep = Float(min(1, 1 / (0.01 * outputRate)))
        let mono = leftOut == rightOut
        // Local copies keep the loop free of repeated access checks on the class.
        var l = left, r = right, position = fraction, level = gain, used = 0
        for i in 0..<frames {
            let t = Float(position)
            level += (targetGain - level) * gainStep
            let leftValue = l.value(at: t) * level
            let rightValue = r.value(at: t) * level
            leftOut[i * stride] = mono ? (leftValue + rightValue) / 2 : leftValue
            if !mono { rightOut[i * stride] = rightValue }
            position += step
            while position >= 1 {
                l.push(ring.sample(used, 0, base: base))
                r.push(ring.sample(used, 1, base: base))
                used += 1
                position -= 1
            }
        }
        ring.consume(used)
        left = l
        right = r
        gain = level
        fraction = position
        fillReport.value = smoothedFill / sourceRate
    }

    /// PI control with a time constant near 20 seconds, slow enough that the pitch change is inaudible.
    private func correction(elapsed: Double, target: Double) -> Double {
        let proportional = 0.05, integralGain = 0.0006
        let limit = OutputChannel.maxCorrection
        let error = (smoothedFill - target) / sourceRate
        integral = min(limit, max(-limit, integral + integralGain * error * elapsed))
        let value = min(limit, max(-limit, proportional * error + integral))
        correctionReport.value = value
        return value
    }

    private func silence(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, _ stride: Int, _ frames: Int) {
        for i in 0..<frames {
            left[i * stride] = 0
            right[i * stride] = 0
        }
    }

    // NaN would reach the speakers as noise or crash an integer conversion, so it counts as zero.
    private static func clampGain(_ value: Double) -> Double { value.isNaN ? 0 : min(1, max(0, value)) }
    private static func clampDelay(_ value: Double) -> Double { value.isNaN ? 0 : min(maxDelaySeconds, max(0, value)) }
}

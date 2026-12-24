import Foundation

/// Eighth-order Butterworth low-pass filter for one channel, built from four biquads.
/// It removes frequencies that an output with a lower sample rate would fold back as noise.
struct LowPass {
    private struct Biquad {
        let b0, b1, b2, a1, a2: Double
        var z1 = 0.0, z2 = 0.0

        init(cutoff: Double, sampleRate: Double, q: Double) {
            let w = 2 * Double.pi * cutoff / sampleRate
            let alpha = sin(w) / (2 * q), a0 = 1 + alpha
            b1 = (1 - cos(w)) / a0
            b0 = b1 / 2
            b2 = b1 / 2
            a1 = -2 * cos(w) / a0
            a2 = (1 - alpha) / a0
        }

        @inline(__always)
        mutating func process(_ x: Double) -> Double {
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            return y
        }
    }

    private var first: Biquad
    private var second: Biquad
    private var third: Biquad
    private var fourth: Biquad

    init(cutoff: Double, sampleRate: Double) {
        first = Biquad(cutoff: cutoff, sampleRate: sampleRate, q: 0.509796)
        second = Biquad(cutoff: cutoff, sampleRate: sampleRate, q: 0.601345)
        third = Biquad(cutoff: cutoff, sampleRate: sampleRate, q: 0.899976)
        fourth = Biquad(cutoff: cutoff, sampleRate: sampleRate, q: 2.562915)
    }

    @inline(__always)
    mutating func process(_ x: Float) -> Float {
        Float(fourth.process(third.process(second.process(first.process(Double(x))))))
    }
}

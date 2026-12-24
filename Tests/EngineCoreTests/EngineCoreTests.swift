import XCTest
@testable import EngineCore

final class EngineCoreTests: XCTestCase {
    /// Runs a producer and a consumer whose clocks differ by `ppm`, and returns the left output.
    private func simulate(_ channel: OutputChannel, seconds: Double, ppm: Double = 0, frequency: Double = 440,
                          producerBlock: Int = 512, consumerBlock: Int = 480,
                          producing: (Double) -> Bool = { _ in true }) -> [Float] {
        let trueSourceRate = channel.sourceRate * (1 + ppm / 1_000_000)
        var input = [Float](repeating: 0, count: producerBlock * 2)
        var output = [Float](repeating: 0, count: consumerBlock * 2)
        var result: [Float] = []
        var produced = 0, rendered = 0
        while Double(rendered) / channel.outputRate < seconds {
            let now = Double(rendered) / channel.outputRate
            while Double(produced + producerBlock) / trueSourceRate <= now {
                if producing(now) {
                    for i in 0..<producerBlock {
                        let value = Float(0.5 * sin(2 * .pi * frequency * Double(produced + i) / channel.sourceRate))
                        input[i * 2] = value
                        input[i * 2 + 1] = -value
                    }
                    input.withUnsafeBufferPointer {
                        channel.ring.write(left: $0.baseAddress!, right: $0.baseAddress! + 1, stride: 2, frames: producerBlock)
                    }
                }
                produced += producerBlock
            }
            output.withUnsafeMutableBufferPointer {
                channel.render(left: $0.baseAddress!, right: $0.baseAddress! + 1, stride: 2, frames: consumerBlock)
            }
            for i in 0..<consumerBlock { result.append(output[i * 2]) }
            rendered += consumerBlock
        }
        return result
    }

    private func channel(output: Double = 48_000, delay: Double = 0, gain: Double = 1) -> OutputChannel {
        OutputChannel(ring: OutputChannel.makeRing(sourceRate: 48_000, bufferSeconds: 0.06), sourceRate: 48_000,
                      outputRate: output, bufferSeconds: 0.06, gain: gain, delaySeconds: delay)
    }

    private func firstSound(_ samples: [Float]) -> Int { samples.firstIndex { abs($0) > 0.001 } ?? -1 }

    func testRingKeepsOrderAcrossWrapAndDropsWhatDoesNotFit() {
        let ring = StereoRing(minimumFrames: 1024)
        var next: Float = 0, expected: Float = 0
        for _ in 0..<10 {
            let block = (0..<700).map { _ -> Float in next += 1; return next }
            ring.write(left: block, right: block, stride: 1, frames: 700)
            for i in 0..<700 {
                expected += 1
                XCTAssertEqual(ring.sample(i, 0, base: ring.readBase), expected)
            }
            ring.consume(700)
        }
        let block = [Float](repeating: 1, count: 1000)
        ring.write(left: block, right: block, stride: 1, frames: 1000)
        ring.write(left: block, right: block, stride: 1, frames: 1000)
        XCTAssertEqual(ring.available, 1000)
        XCTAssertEqual(ring.overflows.value, 1)
    }

    func testHoldsBufferWhenClocksDrift() {
        for ppm in [-300.0, 300.0] {
            let channel = channel()
            _ = simulate(channel, seconds: 240, ppm: ppm)
            XCTAssertEqual(channel.underruns.value, 0, "\(ppm) ppm")
            XCTAssertEqual(channel.ring.overflows.value, 0, "\(ppm) ppm")
            XCTAssertEqual(channel.bufferedSeconds, 0.06, accuracy: 0.003, "\(ppm) ppm")
            XCTAssertEqual(channel.correctionPPM, ppm, accuracy: 60, "\(ppm) ppm")
        }
    }

    func testKeepsPitchWhenOutputRateDiffers() {
        let samples = simulate(channel(output: 44_100), seconds: 4)
        let steady = Array(samples[44_100..<(44_100 * 3)])
        let crossings = zip(steady, steady.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count
        XCTAssertEqual(Double(crossings) / 2, 440, accuracy: 1)
        XCTAssertEqual(steady.max() ?? 0, 0.5, accuracy: 0.01)
    }

    func testSlowOutputDoesNotFoldHighTones() {
        // 15 kHz cannot exist at 16 or 24 kHz, so it must vanish and not return as a lower tone.
        for rate in [16_000.0, 24_000.0] {
            let high = simulate(channel(output: rate), seconds: 2, frequency: 15_000)
            XCTAssertLessThan(high.suffix(Int(rate)).max() ?? 1, 0.02, "\(rate) Hz")
            let speech = simulate(channel(output: rate), seconds: 2, frequency: 1_000)
            XCTAssertEqual(speech.suffix(Int(rate)).max() ?? 0, 0.5, accuracy: 0.02, "\(rate) Hz")
        }
    }

    func testDelayMovesSoundLater() {
        let plain = firstSound(simulate(channel(), seconds: 1))
        let delayed = firstSound(simulate(channel(delay: 0.2), seconds: 1))
        XCTAssertEqual(Double(delayed - plain) / 48_000, 0.2, accuracy: 0.015)
    }

    func testDelayChangeWhilePlaying() {
        let channel = channel()
        _ = simulate(channel, seconds: 2)
        channel.delaySeconds = 0.3
        _ = simulate(channel, seconds: 5)
        XCTAssertEqual(channel.bufferedSeconds, 0.36, accuracy: 0.01)
        XCTAssertEqual(channel.underruns.value, 0)
    }

    func testGainScalesOutput() {
        let samples = simulate(channel(gain: 0.25), seconds: 1)
        XCTAssertEqual(samples.suffix(24_000).max() ?? 0, 0.125, accuracy: 0.003)
    }

    func testTinyBufferStillPlays() {
        let channel = OutputChannel(ring: OutputChannel.makeRing(sourceRate: 48_000, bufferSeconds: 0.001),
                                    sourceRate: 48_000, outputRate: 48_000, bufferSeconds: 0.001, gain: 1, delaySeconds: 0)
        let samples = simulate(channel, seconds: 10, ppm: 200)
        XCTAssertEqual(channel.underruns.value, 0)
        XCTAssertEqual(samples.suffix(24_000).max() ?? 0, 0.5, accuracy: 0.01)
    }

    func testMonoOutputMixesBothSides() {
        let channel = channel()
        let left = [Float](repeating: 0.8, count: 480), right = [Float](repeating: 0.2, count: 480)
        var output = [Float](repeating: 0, count: 480)
        for _ in 0..<60 {
            channel.ring.write(left: left, right: right, stride: 1, frames: 480)
            output.withUnsafeMutableBufferPointer {
                channel.render(left: $0.baseAddress!, right: $0.baseAddress!, stride: 1, frames: 480)
            }
        }
        XCTAssertEqual(output.last ?? 0, 0.5, accuracy: 0.01)
    }

    func testDropsBacklogAfterOutputStall() {
        let channel = channel()
        _ = simulate(channel, seconds: 2)
        let block = [Float](repeating: 0.1, count: 512)
        for _ in 0..<40 { channel.ring.write(left: block, right: block, stride: 1, frames: 512) }
        _ = simulate(channel, seconds: 1)
        XCTAssertLessThan(Double(channel.ring.available) / 48_000, 0.08)
        XCTAssertEqual(channel.underruns.value, 0)
    }

    func testReturningDeviceSkipsWhatItMissed() {
        let ring = OutputChannel.makeRing(sourceRate: 48_000, bufferSeconds: 0.06)
        let missed = [Float](repeating: 0.9, count: 512)
        for _ in 0..<400 { ring.write(left: missed, right: missed, stride: 1, frames: 512) }
        XCTAssertGreaterThan(ring.overflows.value, 0)
        ring.discardUnread()
        let channel = OutputChannel(ring: ring, sourceRate: 48_000, outputRate: 48_000, bufferSeconds: 0.06, gain: 1, delaySeconds: 0)
        let samples = simulate(channel, seconds: 1)
        XCTAssertLessThan(samples.map(abs).max() ?? 1, 0.51)
        XCTAssertEqual(ring.overflows.value, 0)
    }

    func testRejectsUnusableSettings() {
        let channel = channel()
        channel.gainValue = .nan
        channel.delaySeconds = .nan
        XCTAssertEqual(channel.gainValue, 0)
        XCTAssertEqual(channel.delaySeconds, 0)
        channel.gainValue = 5
        channel.delaySeconds = .infinity
        XCTAssertEqual(channel.gainValue, 1)
        XCTAssertEqual(channel.delaySeconds, OutputChannel.maxDelaySeconds)
    }

    func testRecoversAfterCaptureGap() {
        let channel = channel()
        let samples = simulate(channel, seconds: 4, producing: { $0 < 1 || $0 > 2 })
        XCTAssertEqual(channel.underruns.value, 1)
        XCTAssertEqual(samples[(48_000 + 24_000)..<(48_000 * 2)].map(abs).max(), 0)
        XCTAssertEqual(samples.suffix(24_000).max() ?? 0, 0.5, accuracy: 0.01)
    }

    func testInvalidSamplesDoNotSpoilWhatFollows() {
        // 16 kHz turns on the filter, which would keep an invalid sample forever.
        let channel = channel(output: 16_000)
        _ = simulate(channel, seconds: 0.5)
        var block = [Float](repeating: 0, count: 512)
        block[100] = .nan
        block[200] = .infinity
        channel.ring.write(left: block, right: block, stride: 1, frames: 512)
        let sound = simulate(channel, seconds: 0.5)
        XCTAssertTrue(sound.allSatisfy(\.isFinite))
        XCTAssertGreaterThan(sound.suffix(1600).max() ?? 0, 0.4)
    }

    func testVolumeStepKeepsBalance() {
        let up = VolumeStep.apply(up: true, to: ["a": 0.5, "b": 0.25])
        XCTAssertEqual(up["a"]!, 0.5625, accuracy: 1e-9)
        XCTAssertEqual(up["b"]!, 0.28125, accuracy: 1e-9)
        XCTAssertEqual(VolumeStep.apply(up: true, to: ["a": 1, "b": 0.5]), ["a": 1, "b": 0.5])
        let bottom = VolumeStep.apply(up: false, to: VolumeStep.apply(up: false, to: ["a": 0.03, "b": 0.015]))
        XCTAssertLessThanOrEqual(bottom["a"]!, 0.0001)
        let back = VolumeStep.apply(up: true, to: bottom)
        XCTAssertEqual(back["a"]! / back["b"]!, 2, accuracy: 1e-9)
        XCTAssertEqual(VolumeStep.apply(up: true, to: ["a": 0, "b": 0]), ["a": 0.0625, "b": 0.0625])
        XCTAssertEqual(VolumeStep.apply(up: false, to: [:]), [:])
    }

    func testSelectionFollowerTellsUserChoiceFromHeadphoneChange() {
        let pair: Set = ["a", "b"], all: Set = ["a", "b", "speaker"]
        var follower = SelectionFollower(settleTime: 4)
        func step(_ selected: Bool, _ sharing: Bool, _ present: Set<String>, _ elapsed: Double = 1) -> SelectionFollower.Action {
            follower.update(selected: selected, sharing: sharing, wanted: pair, present: present, elapsed: elapsed)
        }
        XCTAssertEqual(step(false, false, all), .none)
        XCTAssertEqual(step(true, false, all), .start)
        XCTAssertEqual(step(true, true, all, 10), .none)
        // One pair leaves and macOS switches to the speakers.
        XCTAssertEqual(step(false, true, ["b", "speaker"]), .reselect)
        // Both are gone: wait, muted.
        XCTAssertEqual(step(false, true, ["speaker"], 60), .none)
        // They return and macOS picks one of them.
        XCTAssertEqual(step(false, true, all), .reselect)
        XCTAssertEqual(step(true, true, all, 10), .none)
        // The user picks another output, with both pairs or with one.
        XCTAssertEqual(step(false, true, all), .stop)
        XCTAssertEqual(step(true, true, ["a", "speaker"]), .none)
        XCTAssertEqual(step(false, true, ["a", "speaker"], 10), .stop)
    }

    func testSilenceWatchBacksOffAndResets() {
        var watch = SilenceWatch(firstWait: 10, longestWait: 40)
        func rebuildTimes(_ seconds: Int) -> [Int] {
            (1...seconds).filter { _ in watch.shouldRebuild(silent: true, otherAppsPlaying: true, elapsed: 1) }
        }
        XCTAssertEqual(rebuildTimes(110), [10, 30, 70, 110])
        XCTAssertFalse(watch.shouldRebuild(silent: false, otherAppsPlaying: true, elapsed: 1))
        XCTAssertEqual(rebuildTimes(10), [10])
        XCTAssertFalse((0..<100).contains { _ in
            watch.shouldRebuild(silent: true, otherAppsPlaying: false, elapsed: 1)
        })
    }
}

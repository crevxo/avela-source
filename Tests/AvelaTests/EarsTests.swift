import AVFoundation
import XCTest

@testable import Avela

final class EarsTests: XCTestCase {
    func testLevel() {
        XCTAssertEqual(Hearing.level(-120), 0)
        XCTAssertEqual(Hearing.level(-50), 0)
        XCTAssertEqual(Hearing.level(-32.5), 0.5, accuracy: 0.001)
        XCTAssertEqual(Hearing.level(-15), 1)
        XCTAssertEqual(Hearing.level(0), 1)
        XCTAssertEqual(Hearing.level(-.infinity), 0)
        XCTAssertEqual(Hearing.level(.nan), 0)
    }

    func testDecibels() {
        let half = [Float](repeating: 0.5, count: 480), silent = [Float](repeating: 0, count: 480)
        half.withUnsafeBufferPointer { XCTAssertEqual(Hearing.decibels($0), -6.02, accuracy: 0.01) }
        silent.withUnsafeBufferPointer { XCTAssertEqual(Hearing.decibels($0), -120, accuracy: 0.01) }
        [Float]().withUnsafeBufferPointer { XCTAssertEqual(Hearing.decibels($0), -120) }
    }

    func testPause() {
        for text in ["Open Safari", "Make it red.", "What is this?", "scroll down"] {
            XCTAssertEqual(Hearing.pause(after: text), 0.7, text)
        }
        for text in ["Open Safari and", "Send it to", "Close the", "Click um", "Open Notes, ", "Move this…", "and.", ""] {
            XCTAssertEqual(Hearing.pause(after: text), 1.2, text)
        }
    }

    func testEnd() {
        XCTAssertFalse(Hearing.ended("Open Safari", quiet: 0.6, still: 0.6))
        XCTAssertTrue(Hearing.ended("Open Safari", quiet: 0.7, still: 0.4))
        // The last words may still be on their way.
        XCTAssertFalse(Hearing.ended("Open Safari", quiet: 0.8, still: 0.1))
        XCTAssertFalse(Hearing.ended("Open Safari and", quiet: 1.0, still: 1.0))
        XCTAssertTrue(Hearing.ended("Open Safari and", quiet: 1.2, still: 1.2))
        // Music keeps playing, but nobody speaks any more.
        XCTAssertFalse(Hearing.ended("Open Safari", quiet: 0, still: 1.5))
        XCTAssertTrue(Hearing.ended("Open Safari", quiet: 0, still: 1.7))
        XCTAssertFalse(Hearing.ended("", quiet: 9, still: 9))
        XCTAssertFalse(Hearing.ended("um", quiet: 9, still: 9))
    }

    func testClean() {
        XCTAssertNil(Hearing.clean(""))
        XCTAssertNil(Hearing.clean(" . … "))
        XCTAssertNil(Hearing.clean("Um, uh."))
        XCTAssertEqual(Hearing.clean("  Um,  open\nSafari "), "Um, open Safari")
        XCTAssertEqual(Hearing.clean("No"), "No")
    }

    func testRoom() {
        var room = Room()
        for _ in 0..<30 { XCTAssertFalse(room.isVoice(-62, seconds: 0.033)) }
        XCTAssertTrue(room.isVoice(-30, seconds: 0.033))
        // Five seconds of speech with short gaps stay speech.
        for step in 0..<150 where step % 10 != 0 { XCTAssertTrue(room.isVoice(-30, seconds: 0.033)) }
        // A steady fan becomes the floor after a while.
        var fan = Room()
        for _ in 0..<600 { _ = fan.isVoice(-45, seconds: 0.033) }
        XCTAssertFalse(fan.isVoice(-45, seconds: 0.033))
    }

    func testTranscript() {
        var words = Transcript()
        words.add("Open", from: 0, to: 0.5, final: false)
        words.add("Open Safari", from: 0, to: 1, final: false)
        XCTAssertEqual(words.text, "Open Safari")
        words.add("Open Safari", from: 0, to: 1, final: true)
        words.add(" and go", from: 1, to: 2, final: false)
        XCTAssertEqual(words.text, "Open Safari and go")
        words.cut(at: 2.5)
        XCTAssertEqual(words.text, "")
        // The end of the last phrase comes late and must not start the next one.
        words.add("and go", from: 1, to: 2.5, final: true)
        XCTAssertEqual(words.text, "")
        words.add("Make it red", from: 2.6, to: 3.4, final: false)
        XCTAssertEqual(words.text, "Make it red")
    }

    func testResampling() throws {
        let to = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true))
        var resampler = Resampler(format: to)
        for (rate, channels) in [(48000.0, 1), (44100.0, 2)] {
            let from = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: AVAudioChannelCount(channels)))
            var frames = 0, peak = 0
            for piece in 0..<50 {
                let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: from, frameCapacity: 1024))
                buffer.frameLength = 1024
                for frame in 0..<1024 {
                    buffer.floatChannelData![0][frame] = Float(0.5 * sin(Double(piece * 1024 + frame) * 2 * .pi * 440 / rate))
                    if channels == 2 { buffer.floatChannelData![1][frame] = 0 }
                }
                let sound = try XCTUnwrap(resampler.convert(buffer))
                frames += Int(sound.frameLength)
                for frame in 0..<Int(sound.frameLength) { peak = max(peak, Int(sound.int16ChannelData![0][frame])) }
            }
            XCTAssertEqual(Double(frames), 51200 * 16000 / rate, accuracy: 100)
            XCTAssertEqual(Double(peak), 16384, accuracy: 500)
        }
    }
}

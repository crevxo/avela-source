import Testing

@testable import Avela

struct ListeningTests {
    @Test func playback() {
        var mode = Cleaning()
        #expect(!mode.clean)
        #expect(mode.playback(true, at: 1) == .sound)
        #expect(mode.clean)
        #expect(mode.playback(false, at: 2) == nil)
        #expect(mode.sample(at: 5, floor: -60, voice: false, phrase: false) == nil)
        #expect(mode.sample(at: 11, floor: -60, voice: false, phrase: false) == .quiet)
        #expect(!mode.clean)
        #expect(mode.playback(true, at: 12) == .sound)
        #expect(mode.playback(false, at: 13) == nil)
        #expect(mode.sample(at: 22, floor: -60, voice: true, phrase: false) == nil)
        #expect(mode.sample(at: 23, floor: -60, voice: false, phrase: true) == nil)
        #expect(mode.sample(at: 24, floor: -60, voice: false, phrase: false) == .quiet)
    }

    @Test func noiseBetweenWords() {
        var mode = Cleaning()
        #expect(mode.sample(at: 0, floor: -45, voice: false, phrase: false) == nil)
        #expect(mode.sample(at: 3, floor: -45, voice: true, phrase: true) == nil)
        #expect(mode.sample(at: 4, floor: -45, voice: false, phrase: false) == nil)
        #expect(mode.sample(at: 6, floor: -45, voice: false, phrase: false) == nil)
        #expect(mode.sample(at: 7, floor: -45, voice: false, phrase: false) == .noise(-45))
    }

    @Test func persistentNoise() {
        var mode = Cleaning()
        #expect(mode.sample(at: 0, floor: -42, voice: false, phrase: false) == nil)
        #expect(mode.sample(at: 3, floor: -42, voice: false, phrase: false) == .noise(-42))
        var now = 3.0
        for wait in [60.0, 120, 240, 480, 600, 600] {
            now += wait
            #expect(mode.sample(at: now - 1, floor: -75, voice: false, phrase: false) == nil)
            #expect(mode.sample(at: now, floor: -75, voice: false, phrase: false) == .quiet)
            #expect(mode.sample(at: now + 0.1, floor: -42, voice: false, phrase: false) == nil)
            #expect(mode.sample(at: now + 4, floor: -42, voice: false, phrase: false) == nil)
            now += 5
            #expect(mode.sample(at: now, floor: -42, voice: false, phrase: false) == .noise(-42))
        }
    }

    @Test func failedStart() {
        var mode = Cleaning()
        #expect(mode.playback(true, at: 0) == .sound)
        mode.fallback(at: 1)
        #expect(mode.playback(true, at: 2) == nil)
        #expect(!mode.clean)
        #expect(mode.playback(false, at: 3) == nil)
        #expect(mode.playback(true, at: 4) == .sound)
        #expect(mode.playback(false, at: 5) == nil)
        #expect(mode.sample(at: 13, floor: -60, voice: false, phrase: false) == .quiet)
    }

    @Test func frameRate() {
        var frames = FrameRate()
        func rate(_ time: Double, _ full: Int = 60, listening: Bool = true, level: Float = 0, settled: Bool = true) -> Int {
            frames.frames(at: time, rate: full, listening: listening, level: level, settled: settled)
        }
        #expect(rate(0) == 60)
        #expect(rate(0.9) == 60)
        #expect(rate(1) == 30)
        #expect(rate(1.1, level: 0.1) == 60)
        #expect(rate(2) == 60)
        #expect(rate(3) == 30)
        #expect(rate(4, settled: false) == 60)
        #expect(rate(5) == 60)
        #expect(rate(6, listening: false) == 60)
        #expect(rate(7) == 60)
        #expect(rate(8, 120) == 120)
    }
}

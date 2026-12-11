import Testing
@testable import RingStatus

@Suite struct StillnessTests {
    @Test(arguments: [
        ("2222222222", 50),
        ("2222224", 0),
        ("22223322", 10),
        ("22220222", 15),
        ("1111", 20),
        ("333222222222322222232221", 105),
    ])
    func minutesSinceLastBreak(classes: String, minutes: Int) {
        #expect(Nudge.stillBlocks(in: classes) * 5 == minutes)
    }
}

@Suite struct BreatheTests {
    let now: Double = 100_000

    @Test func oneStressBlockInAnHourIsNoise() {
        let samples = [[now - 3600, 15 * 60.0]]
        #expect(StressHistory.nudge(highSeconds: 30 * 60, samples: samples, now: now) == nil)
    }

    @Test func twoStressBlocksInAnHourNudge() {
        let samples = [[now - 3600, 15 * 60.0]]
        #expect(StressHistory.nudge(highSeconds: 45 * 60, samples: samples, now: now) == .breathe(minutes: 30))
    }

    @Test func comparesWithTheOldestSampleFromTheLastHour() {
        let samples = [[now - 7200, 0.0], [now - 3000, 30 * 60.0], [now - 600, 30 * 60.0]]
        #expect(StressHistory.nudge(highSeconds: 45 * 60, samples: samples, now: now) == nil)
    }

    @Test func stressFromBeforeAGapIsNotThisHours() {
        let samples = [[now - 3 * 3600 + 60, 0.0]]
        #expect(StressHistory.nudge(highSeconds: 60 * 60, samples: samples, now: now) == nil)
    }

    @Test func noHistoryNoNudge() {
        #expect(StressHistory.nudge(highSeconds: 90 * 60, samples: [], now: now) == nil)
    }
}

@Suite struct FormatTests {
    @Test func duration() {
        #expect(Format.duration(minutes: 45) == "45 min")
        #expect(Format.duration(minutes: 462) == "7h 42m")
    }

    @Test func countdown() {
        #expect(Format.countdown(65) == "1:05")
        #expect(Format.countdown(27.2) == "0:28")
    }
}

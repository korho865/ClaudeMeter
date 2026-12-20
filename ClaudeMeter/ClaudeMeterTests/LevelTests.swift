import Testing
@testable import ClaudeMeter

struct LevelTests {
    @Test(arguments: [
        (59.0, Level.green),    // yellowAt - 1
        (59.9, Level.green),
        (60.0, Level.yellow),   // yellowAt
        (84.0, Level.yellow),   // redAt - 1
        (85.0, Level.red),      // redAt
        (100.0, Level.red),
        (0.0, Level.green),
        (-10.0, Level.green),   // below 0 clamps to 0
        (250.0, Level.red),     // above 100 clamps to 100
    ])
    func levelForPercent(_ percent: Double, _ expected: Level) {
        #expect(Level(percent: percent, yellowAt: 60, redAt: 85) == expected)
    }

    @Test func customThresholds() {
        #expect(Level(percent: 49, yellowAt: 50, redAt: 70) == .green)
        #expect(Level(percent: 50, yellowAt: 50, redAt: 70) == .yellow)
        #expect(Level(percent: 70, yellowAt: 50, redAt: 70) == .red)
    }
}

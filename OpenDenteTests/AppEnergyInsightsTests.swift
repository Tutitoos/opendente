import Foundation
import Testing

@testable import OpenDente

@Suite("Battery-saving insights")
struct AppEnergyInsightsTests {
    private let base = Date(timeIntervalSince1970: 1_799_971_200 + 3_600)

    private func minute(
        _ offset: Int, system: Double = 10, apps: [(String, Double)] = [("Xcode", 5)],
        onBattery: Bool? = true
    ) -> AppEnergyMinute {
        AppEnergyMinute(
            timestamp: base.addingTimeInterval(Double(offset) * 60),
            apps: apps.map { .init(name: $0.0, watts: $0.1) }, systemWatts: system,
            appsWatts: apps.map(\.1).reduce(0, +), onBattery: onBattery)
    }

    private func run(_ count: Int, system: Double = 10, apps: [(String, Double)] = [("Xcode", 5)])
        -> [AppEnergyMinute]
    {
        (0..<count).map { minute($0, system: system, apps: apps) }
    }

    @Test func projectsBatteryLifeAndWhatAnAppCosts() {
        let result = AppEnergyInsights.analyze(run(40), capacityWh: 60, lowPowerModeEnabled: false)
        #expect(result.hasEnoughData)
        #expect(result.hoursOnFullBattery == 6)
        // 60 Wh at 10 W lasts 6 h; without Xcode's 5 W it would last 12 h.
        #expect(result.savings == [.init(app: "Xcode", averageWatts: 5, extraHours: 6)])
        #expect(result.tips == [.dominantApp(name: "Xcode", share: 1), .lowPowerMode])
    }

    @Test func tooLittleTimeOnBatteryGivesNoAdvice() {
        let result = AppEnergyInsights.analyze(run(10), capacityWh: 60, lowPowerModeEnabled: false)
        #expect(!result.hasEnoughData)
        #expect(result.batteryMinutes == 10)
        #expect(result.savings.isEmpty && result.tips.isEmpty)
    }

    @Test func pluggedInAndUnknownMinutesAreIgnored() {
        let plugged = (0..<40).map { minute($0, onBattery: false) }
        let unknown = (40..<80).map { minute($0, onBattery: nil) }
        let onBattery = (80..<85).map { minute($0) }
        let result = AppEnergyInsights.analyze(
            plugged + unknown + onBattery, capacityWh: 60, lowPowerModeEnabled: false)
        #expect(result.batteryMinutes == 5)
    }

    @Test func displayDominatedUsageSuggestsBrightnessAndLowPowerModeIsSkippedWhenOn() {
        let result = AppEnergyInsights.analyze(
            run(40, system: 20, apps: [("Mail", 0.4), ("Notes", 0.3)]), capacityWh: nil,
            lowPowerModeEnabled: true)
        #expect(result.hoursOnFullBattery == nil)
        #expect(result.savings.isEmpty)
        // 19.3 of 20 W is not an app, and the apps total is too small for a "dominant app" tip.
        #expect(result.tips == [.dimDisplay])
    }

    @Test func monitorAlertsOnceAfterFiveSustainedMinutesThenWaitsForTheCooldown() {
        var monitor = HeavyAppMonitor()
        var alerts: [[HeavyAppMonitor.Alert]] = []
        for index in 0..<8 {
            alerts.append(monitor.observe(minute(index, apps: [("rustc", 30)]), thresholdWatts: 15))
        }
        #expect(alerts.map(\.count) == [0, 0, 0, 0, 1, 0, 0, 0])
        #expect(alerts[4].first == .init(name: "rustc", watts: 30, minutes: 5))
    }

    @Test func monitorStreaksBreakWhenQuietPluggedInOrAfterASleepGap() {
        var monitor = HeavyAppMonitor()
        func heavy(_ offset: Int, onBattery: Bool? = true) -> [HeavyAppMonitor.Alert] {
            monitor.observe(
                minute(offset, apps: [("rustc", 30)], onBattery: onBattery), thresholdWatts: 15)
        }
        func quiet(_ range: Range<Int>) -> Bool { range.allSatisfy { heavy($0).isEmpty } }
        for index in 0..<4 { _ = heavy(index) }
        _ = monitor.observe(minute(4, apps: [("rustc", 1)]), thresholdWatts: 15)  // drops below the threshold
        #expect(quiet(5..<9))
        _ = heavy(9, onBattery: false)  // plugged in
        #expect(quiet(10..<14))
        #expect(quiet(30..<34))  // slept for 16 minutes in between
        #expect(heavy(34).count == 1)
    }

    @Test func accumulatorMarksAMinuteOnBatteryOnlyWhenMostOfItWas() {
        var accumulator = AppEnergyMinuteAccumulator()
        _ = accumulator.add(
            joules: [:], interval: 5, at: base.addingTimeInterval(5), onBattery: true)
        _ = accumulator.add(
            joules: [:], interval: 10, at: base.addingTimeInterval(15), onBattery: false)
        #expect(accumulator.flush()?.onBattery == false)
        _ = accumulator.add(
            joules: [:], interval: 10, at: base.addingTimeInterval(75), onBattery: true)
        #expect(accumulator.flush()?.onBattery == true)
        _ = accumulator.add(joules: [:], interval: 10, at: base.addingTimeInterval(135))
        #expect(accumulator.flush()?.onBattery == nil)
    }
}

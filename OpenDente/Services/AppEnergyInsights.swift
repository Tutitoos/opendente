import Foundation

/// Battery-saving findings from the recorded minutes spent unplugged. Plugged-in minutes never
/// drain the battery, so they are ignored.
struct AppEnergyInsights: Equatable, Sendable {
    struct Saving: Identifiable, Equatable, Sendable {
        let app: String
        let averageWatts: Double
        /// Extra battery life on a full charge if this app had used nothing.
        let extraHours: Double
        var id: String { app }
    }

    enum Tip: Equatable, Sendable {
        case dimDisplay
        case dominantApp(name: String, share: Double)
        case lowPowerMode
    }

    static let minimumMinutes = 30
    static let restShareForDisplayTip = 0.7
    static let appShareForDominantTip = 0.4
    static let minimumAppsWattsForDominantTip = 1.0
    static let minimumWattsForLowPowerTip = 10.0
    static let minimumSavingWatts = 0.5
    static let minimumSavingHours = 0.1

    var batteryMinutes = 0
    var averageWatts = 0.0
    /// Hours a full battery lasts at `averageWatts`; nil when the capacity is unknown.
    var hoursOnFullBattery: Double?
    var savings: [Saving] = []
    var tips: [Tip] = []
    var hasEnoughData: Bool { batteryMinutes >= Self.minimumMinutes }

    static func analyze(
        _ minutes: [AppEnergyMinute], capacityWh: Double?, lowPowerModeEnabled: Bool
    )
        -> AppEnergyInsights
    {
        let unplugged = minutes.filter {
            $0.onBattery == true && ($0.systemWatts ?? 0) > 0 && $0.appsWatts != nil
        }
        guard !unplugged.isEmpty else { return AppEnergyInsights() }
        let count = Double(unplugged.count)
        let average = unplugged.compactMap(\.systemWatts).reduce(0, +) / count
        let appsAverage = unplugged.compactMap(\.appsWatts).reduce(0, +) / count
        let restAverage = unplugged.compactMap(\.restWatts).reduce(0, +) / count
        var result = AppEnergyInsights(
            batteryMinutes: unplugged.count, averageWatts: average,
            hoursOnFullBattery: capacityWh.flatMap { $0 > 0 ? $0 / average : nil })
        guard result.hasEnoughData else { return result }

        // Apps missing from a minute's top five count as 0 W, so the average is per minute on battery.
        var perApp: [String: Double] = [:]
        for minute in unplugged {
            for app in minute.apps { perApp[app.name, default: 0] += app.watts }
        }
        let ranked = perApp.map { (name: $0.key, watts: $0.value / count) }
            .sorted { $0.watts != $1.watts ? $0.watts > $1.watts : $0.name < $1.name }

        if let capacityWh, capacityWh > 0 {
            result.savings = ranked.prefix(3).compactMap { app in
                guard app.watts >= minimumSavingWatts, average > app.watts else { return nil }
                let extra = capacityWh / (average - app.watts) - capacityWh / average
                return extra >= minimumSavingHours
                    ? Saving(app: app.name, averageWatts: app.watts, extraHours: extra) : nil
            }
        }
        if restAverage / average >= restShareForDisplayTip { result.tips.append(.dimDisplay) }
        if let top = ranked.first, appsAverage >= minimumAppsWattsForDominantTip,
            top.watts / appsAverage >= appShareForDominantTip
        {
            result.tips.append(.dominantApp(name: top.name, share: top.watts / appsAverage))
        }
        if !lowPowerModeEnabled, average >= minimumWattsForLowPowerTip {
            result.tips.append(.lowPowerMode)
        }
        return result
    }
}

/// Spots an app that keeps drawing a lot of power while unplugged, once per app per cooldown.
struct HeavyAppMonitor {
    struct Alert: Equatable {
        let name: String
        let watts: Double
        let minutes: Int
    }

    private var streaks: [String: Int] = [:]
    private var lastAlert: [String: Date] = [:]
    private var lastMinute: Date?

    /// Feed minutes in order. A plugged-in minute or a gap longer than two minutes (sleep) ends every streak.
    mutating func observe(
        _ minute: AppEnergyMinute, thresholdWatts: Double, sustainedMinutes: Int = 5,
        cooldown: TimeInterval = 1800
    ) -> [Alert] {
        defer { lastMinute = minute.timestamp }
        if minute.onBattery != true
            || lastMinute.map({ minute.timestamp.timeIntervalSince($0) > 120 }) == true
        {
            streaks = [:]
            if minute.onBattery != true { return [] }
        }
        let heavy = minute.apps.filter { $0.watts >= thresholdWatts }
        streaks = streaks.filter { name, _ in heavy.contains { $0.name == name } }
        var alerts: [Alert] = []
        for app in heavy {
            let streak = streaks[app.name, default: 0] + 1
            streaks[app.name] = streak
            let quiet =
                lastAlert[app.name].map { minute.timestamp.timeIntervalSince($0) >= cooldown }
                ?? true
            if streak >= sustainedMinutes, quiet {
                lastAlert[app.name] = minute.timestamp
                alerts.append(Alert(name: app.name, watts: app.watts, minutes: streak))
            }
        }
        return alerts
    }
}

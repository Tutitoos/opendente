import Charts
import SwiftUI

private enum AppEnergyRange: Int, CaseIterable, Identifiable {
    case day = 1
    case week = 7
    case month = 30
    var id: Int { rawValue }
    @MainActor var title: String {
        switch self {
        case .day: L10n.tr("24 hours")
        case .week: L10n.tr("7 days")
        case .month: L10n.tr("30 days")
        }
    }
}

/// Which apps drew the most power, minute by minute. Pick a moment on the chart to see who was responsible.
struct AppEnergyTab: View {
    @ObservedObject private var language = LanguageManager.shared
    @ObservedObject private var recorder = LocalActivityRecorder.shared
    @State private var range = AppEnergyRange.day
    @State private var summary = AppEnergySummary()
    @State private var insights = AppEnergyInsights()
    @State private var selection: Date?
    @State private var loading = false
    @State private var error: String?
    @State private var damaged = 0
    @State private var refresh: UInt = 0
    @State private var lastReload: Date?
    @State private var lastRange: AppEnergyRange?

    private struct Request: Equatable {
        let range: AppEnergyRange
        let revision: UInt64
        let refresh: UInt
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Picker(L10n.tr("Range"), selection: $range) {
                    ForEach(AppEnergyRange.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented)

                savingsCard

                if summary.points.isEmpty {
                    Text(
                        L10n.tr(
                            loading
                                ? "Measuring…"
                                : summary.recordedMinutes > 0
                                    ? "No app used more than 0.1 W in this range."
                                    : "No app power has been recorded in this range yet.")
                    )
                    .foregroundStyle(.secondary)
                } else {
                    GroupBox { chart.padding(8) }
                    moment
                    totals
                }
                if loading { ProgressView().controlSize(.small) }
                if damaged > 0 {
                    Label(
                        L10n.format(
                            damaged == 1
                                ? "%d damaged record was skipped. Valid records remain available."
                                : "%d damaged records were skipped. Valid records remain available.",
                            damaged),
                        systemImage: "exclamationmark.triangle"
                    ).font(.caption).foregroundStyle(.orange)
                }
                if let error {
                    Text(L10n.tr(error)).font(.caption).foregroundStyle(.red).textSelection(
                        .enabled)
                }
                Text(
                    L10n.tr(
                        "Average power of the five apps using the most each minute, stored only on this Mac. Time asleep is not recorded."
                    )
                )
                .font(.caption).foregroundStyle(.secondary)
                Button(L10n.tr("Refresh")) { refresh &+= 1 }.font(.caption)
            }.padding(20)
        }
        .task(id: Request(range: range, revision: recorder.appEnergyRevision, refresh: refresh)) {
            // Re-reading a long range on every minute is wasteful; a range change or Refresh reloads at once.
            guard
                HistoryRefreshPolicy.shouldReload(
                    rangeDays: range.rawValue, selectionChanged: range != lastRange,
                    lastReload: lastReload, now: Date())
            else { return }
            await reload()
        }
        .onChange(of: range) { _, _ in selection = nil }
    }

    private var chart: some View {
        Chart {
            ForEach(summary.stacked()) { point in
                AreaMark(
                    x: .value(L10n.tr("Time"), point.start),
                    y: .value(L10n.tr("Power"), point.watts)
                )
                .interpolationMethod(.stepEnd)
                .foregroundStyle(by: .value(L10n.tr("App"), label(point.app)))
            }
            if let selection {
                RuleMark(x: .value(L10n.tr("Time"), selection)).foregroundStyle(.secondary)
            }
        }
        .chartForegroundStyleScale(domain: summary.series.map(label), range: seriesColors)
        .chartYAxisLabel(L10n.tr("Watts"))
        .chartXSelection(value: $selection)
        .frame(height: 260)
    }

    @ViewBuilder private var moment: some View {
        if let selection {
            let apps = summary.apps(at: selection)
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.date(selection, includeTime: true)).font(.callout.weight(.semibold))
                if apps.isEmpty {
                    Text(L10n.tr("No app power was recorded at this time.")).font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(apps) { row in
                    HStack {
                        Text(label(row.app)).foregroundStyle(.secondary)
                        Spacer()
                        Text(L10n.format("%.1f W", row.watts)).monospacedDigit()
                    }.font(.callout)
                }
            }
        } else {
            Text(L10n.tr("Hover the chart to see which apps were using power at that moment."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var totals: some View {
        GroupBox(L10n.tr("Energy by App")) {
            VStack(spacing: 6) {
                ForEach(summary.totals.prefix(10)) { total in
                    HStack {
                        Text(label(total.app)).foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        Text(L10n.format("%.2f Wh", total.wattHours)).monospacedDigit()
                    }.font(.callout)
                }
            }.padding(4)
        }
    }

    private var savingsCard: some View {
        GroupBox(L10n.tr("Battery Savings")) {
            VStack(alignment: .leading, spacing: 6) {
                if !insights.hasEnoughData {
                    Text(
                        L10n.format(
                            "Not enough time on battery yet: %d of %d minutes.",
                            insights.batteryMinutes, AppEnergyInsights.minimumMinutes)
                    )
                    .foregroundStyle(.secondary)
                } else {
                    if let hours = insights.hoursOnFullBattery {
                        Text(
                            L10n.format(
                                "On battery, a full charge lasts about %@ at %.1f W on average.",
                                duration(hours), insights.averageWatts))
                    }
                    ForEach(insights.savings) { saving in
                        Text(
                            L10n.format(
                                "Without %@: about %@ more per charge.", saving.app,
                                duration(saving.extraHours)))
                    }
                    ForEach(Array(insights.tips.enumerated()), id: \.offset) { _, tip in
                        Label(tipText(tip), systemImage: "lightbulb").foregroundStyle(.secondary)
                    }
                }
            }
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
    }

    private func tipText(_ tip: AppEnergyInsights.Tip) -> String {
        switch tip {
        case .dimDisplay:
            L10n.tr(
                "Most of the power goes to the display and hardware, not apps. Lowering brightness saves the most."
            )
        case .dominantApp(let name, let share):
            L10n.format(
                "%@ accounts for %d%% of app power on battery.", name, Int((share * 100).rounded()))
        case .lowPowerMode:
            L10n.tr("Turn on Low Power Mode in System Settings > Battery to cut consumption.")
        }
    }

    private func duration(_ hours: Double) -> String {
        Duration.seconds(Int((hours * 3600).rounded()))
            .formatted(
                .units(allowed: [.hours, .minutes], width: .abbreviated, maximumUnitCount: 2)
                    .locale(L10n.locale))
    }

    private func label(_ app: String) -> String {
        app == AppEnergySummary.otherApps || app == AppEnergySummary.restOfMac ? L10n.tr(app) : app
    }

    /// The Mac's remaining draw is usually several times any single app, so it stays a neutral backdrop.
    private var seriesColors: [Color] {
        let palette: [Color] = [.blue, .green, .orange, .purple, .pink, .teal, .yellow]
        var next = 0
        return summary.series.map { app in
            if app == AppEnergySummary.restOfMac { return Color.gray.opacity(0.45) }
            defer { next += 1 }
            return palette[next % palette.count]
        }
    }

    private func reload() async {
        let selectedRange = range
        loading = true
        defer { loading = false }
        let until = Date()
        let since = until.addingTimeInterval(-Double(selectedRange.rawValue) * 86_400)
        do {
            let result = try await recorder.store.appEnergy(since: since, until: until)
            try Task.checkCancellation()
            summary = await Task.detached {
                AppEnergyHistory.summarize(result.minutes, since: since, until: until)
            }.value
            let battery = BatteryService.shared.batteryState
            insights = AppEnergyInsights.analyze(
                result.minutes, capacityWh: battery.fullChargeWattHours,
                lowPowerModeEnabled: battery.isLowPowerModeEnabled)
            damaged = result.damagedRecords
            error = nil
            lastRange = selectedRange
            lastReload = until
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }
}

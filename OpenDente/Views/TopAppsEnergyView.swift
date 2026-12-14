import SwiftUI

/// Live list of the apps drawing the most power. Samples only while on screen (`.task` is cancelled on disappear).
struct TopAppsEnergyView: View {
    @StateObject private var sampler = AppEnergySampler()

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text(L10n.tr("Top Apps by Power"))
                    .font(.system(size: 11, weight: .semibold))
                Spacer()
            }
            if sampler.top.isEmpty {
                Text(
                    L10n.tr(
                        sampler.isMeasuring ? "Measuring…" : "No app is drawing noticeable power")
                )
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ForEach(sampler.top) { usage in
                    HStack {
                        Text(usage.name)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        Text(L10n.format("%.1f W", usage.watts))
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                    }
                }
            }
        }
        .task { await sampler.run() }
    }
}

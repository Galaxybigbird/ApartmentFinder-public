import SwiftUI
import ApartmentCore

struct RouteStopSummaryView: View {
    @ObservedObject var store: AppStore
    let onImportUpdatedManifest: () -> Void
    @Environment(\.dismiss) private var dismiss

    private func formatCount(_ stops: Int, packages: Int) -> String {
        let stopText = stops == 1 ? "1 stop" : "\(stops) stops"
        guard packages != stops else { return stopText }
        let pkgText = packages == 1 ? "1 pkg" : "\(packages) pkgs"
        return "\(stopText) (\(pkgText))"
    }

    private func color(for kind: ManifestEventKind) -> Color {
        switch kind {
        case .delivered: return .green
        case .loaded: return .teal
        case .exception: return .orange
        case .other: return .blue
        case .notLoaded: return .secondary
        }
    }

    var body: some View {
        let activeStops = store.personal.stops
        let liveSummary = ManifestEventSummary.summarize(activeStops)
        let report = store.personal.activeManifest?.importReport
        let apartmentStops = store.apartmentPlan.groups.flatMap(\.stops)
        let apartmentUniqueTotal = ManifestEventSummary.uniqueStopCount(in: apartmentStops)
        let apartmentUniqueDone = ManifestEventSummary.uniqueStopCount(in: apartmentStops.filter(\.completed))
        let otherStops = store.apartmentPlan.unmatched + store.apartmentPlan.excluded
        let otherUniqueTotal = ManifestEventSummary.uniqueStopCount(in: otherStops)

        let totalFileStops = report?.totalManifestStops ?? liveSummary.totalUniqueStops
        let totalFilePackages = report?.totalManifestPackages ?? liveSummary.totalPackages
        let importedStops = report?.importedStops ?? liveSummary.totalUniqueStops
        let importedPackages = report?.importedPackages ?? liveSummary.totalPackages
        let excludedStops = report?.excludedStops ?? 0
        let excludedPackages = report?.excludedPackages ?? 0
        let manifestDeliveredStops = report?.deliveredStops ?? liveSummary.deliveredUniqueStops
        let manifestDeliveredPackages = report?.deliveredPackages ?? liveSummary.deliveredPackages

        NavigationStack {
            List {
                if manifestDeliveredStops > 0 {
                    Section {
                        HStack(spacing: 12) {
                            Image(systemName: "checkmark.seal.fill")
                                .font(.title2)
                                .foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(manifestDeliveredStops) delivered \(manifestDeliveredStops == 1 ? "stop" : "stops")")
                                    .font(.title3.bold())
                                    .foregroundStyle(.green)
                                    .monospacedDigit()
                                    .accessibilityIdentifier("routeSummary.deliveredCount")
                                Text(manifestDeliveredPackages != manifestDeliveredStops
                                     ? "\(manifestDeliveredPackages) delivered packages in manifest Last Event"
                                     : "Counted from manifest Last Event status")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    } header: {
                        Text("Delivered count")
                    }
                }

                Section("Route stop totals") {
                    summaryRow("Active route stops", value: formatCount(importedStops, packages: importedPackages), tint: .teal)
                    if excludedStops > 0 || excludedPackages > 0 {
                        summaryRow("Excluded (not loaded / filtered)", value: formatCount(excludedStops, packages: excludedPackages), tint: .orange)
                    }
                    summaryRow("Total in manifest file", value: formatCount(totalFileStops, packages: totalFilePackages), tint: .primary)
                    summaryRow("Apartment stops", value: "\(apartmentUniqueDone) of \(apartmentUniqueTotal) done", tint: .secondary)
                    if otherUniqueTotal > 0 {
                        summaryRow("Other / house stops", value: formatCount(otherUniqueTotal, packages: otherStops.count), tint: .secondary)
                    }
                }

                if let report, report.hasEventData, !report.statuses.isEmpty {
                    Section {
                        ForEach(report.statuses) { entry in
                            HStack(spacing: 10) {
                                Circle()
                                    .fill(color(for: entry.kind))
                                    .frame(width: 9, height: 9)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.label)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(entry.included ? Color.primary : Color.secondary)
                                    Text(entry.included ? "Included in route" : "Excluded")
                                        .font(.caption2)
                                        .foregroundStyle(entry.included ? Color.teal : Color.secondary)
                                }
                                Spacer()
                                Text(formatCount(entry.uniqueStopCount, packages: entry.packageCount))
                                    .font(.subheadline.weight(.semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(entry.included ? Color.primary : Color.secondary)
                            }
                        }
                    } header: {
                        Text("Manifest Last Event breakdown")
                    } footer: {
                        Text("Duplicate stop numbers are grouped so multi-package stops count as 1 stop.")
                    }
                } else if liveSummary.hasEventData {
                    Section("Manifest Last Event breakdown") {
                        ForEach(liveSummary.groups) { group in
                            HStack(spacing: 10) {
                                Circle()
                                    .fill(color(for: group.kind))
                                    .frame(width: 9, height: 9)
                                Text(group.label).font(.subheadline.weight(.medium))
                                Spacer()
                                Text(formatCount(group.uniqueStopCount, packages: group.packageCount))
                                    .font(.subheadline.weight(.semibold))
                                    .monospacedDigit()
                            }
                        }
                    }
                }

                Section {
                    Button {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            onImportUpdatedManifest()
                        }
                    } label: {
                        Label("Import Updated / End-of-Day Manifest", systemImage: "arrow.down.doc")
                    }
                    .accessibilityIdentifier("routeSummary.importUpdated")
                } footer: {
                    Text("Export your manifest again after finishing your shift and import it here to count every stop marked Delivered.")
                }
            }
            .navigationTitle("Route Stop Count")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func summaryRow(_ title: String, value: String, tint: Color) -> some View {
        HStack {
            Text(title).font(.subheadline)
            Spacer()
            Text(value)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(tint)
        }
    }
}

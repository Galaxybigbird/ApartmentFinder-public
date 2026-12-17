import SwiftUI
import ApartmentCore

/// Reusable review card for a non-apartment address with 2+ packages.
/// Displays every piece of extracted manifest data (recipient names, barcodes, Seq No, event times,
/// raw address, notes, and background GPS verification) with instant 1-tap paid/multi-paid/unpaid actions.
struct MultiPackageReviewCard: View {
    let item: MultiPackageReviewItem
    let ratePerStop: Double
    let onResolve: (MultiPackageResolution, Int) -> Void

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.timeStyle = .short
        f.dateStyle = .none
        return f
    }()

    private var resolutionColor: Color {
        switch item.resolution {
        case .pendingReview: return .orange
        case .singlePaidStop: return .teal
        case .multiPaidStops: return .green
        case .unpaid: return .red
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header: address, stop numbers, resolution badge
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.address)
                        .font(.headline)
                        .foregroundStyle(.primary)
                    HStack(spacing: 6) {
                        Text(item.stopLabels.count == 1 ? "Stop \(item.stopLabels[0])" : "Stops \(item.stopLabels.joined(separator: ", "))")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.teal)
                        Text("· \(item.packageCount) packages")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if item.gpsVerified {
                            Label(gpsBadgeText, systemImage: "location.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.green)
                        }
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(item.resolution == .multiPaidStops ? "\(item.paidStopCount) paid stops" : item.resolution.label)
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(resolutionColor.opacity(0.18), in: Capsule())
                        .foregroundStyle(resolutionColor)
                    if ratePerStop > 0 {
                        Text(String(format: "$%.2f", Double(item.paidStopCount) * ratePerStop))
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(item.paidStopCount > 0 ? Color.green : Color.secondary)
                    }
                }
            }

            // Auto-detection / dwell evidence banner (1-photo vs. multi-photo signals)
            if let reason = item.detectionReason, !reason.isEmpty, item.detectionMethod != .driverConfirmed {
                let style = detectionStyle(for: item.detectionMethod)
                HStack(spacing: 6) {
                    Image(systemName: style.icon)
                        .foregroundStyle(style.color)
                    Text(reason)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(style.color)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(style.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }

            // Recipient name intelligence banner
            if item.hasDistinctRecipientNames {
                HStack(spacing: 6) {
                    Image(systemName: "person.2.fill")
                        .foregroundStyle(.green)
                    Text("\(item.distinctRecipientNames.count) recipient names: \(item.distinctRecipientNames.joined(separator: " · "))")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.green)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            } else if item.hasAnyRecipientName {
                HStack(spacing: 6) {
                    Image(systemName: "person.fill")
                        .foregroundStyle(.teal)
                    Text("Recipient: \(item.distinctRecipientNames.joined(separator: ", "))")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.teal)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.teal.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            } else if item.detectionReason == nil {
                Text("No recipient name in CSV — 1 photo = 1 Paid, separate photos = Multi-Paid.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            // Per-package details extracted from manifest
            VStack(spacing: 6) {
                ForEach(Array(item.packages.enumerated()), id: \.element.id) { idx, pkg in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("Pkg \(idx + 1)")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.18), in: Capsule())
                            Text("Seq \(pkg.stopLabel)")
                                .font(.caption2.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            if let name = pkg.recipientName, !name.isEmpty {
                                Text(name)
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.mint)
                            }
                            Spacer()
                            if let event = pkg.lastEvent, !event.isEmpty {
                                Text(event)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(eventColor(event))
                            }
                        }

                        HStack(spacing: 10) {
                            if let barcode = pkg.barcode, !barcode.isEmpty {
                                Label(barcode, systemImage: "barcode")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            if let time = pkg.lastEventTime, !time.isEmpty {
                                Text(time)
                                    .font(.caption2)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if let raw = pkg.rawAddress, !raw.isEmpty,
                           raw.lowercased() != item.address.lowercased() {
                            Text(raw)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        if let notes = pkg.notes, !notes.isEmpty {
                            Text("Note: \(notes)")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                }
            }

            // 1-tap Paid / Multi-Paid / Unpaid decision bar
            HStack(spacing: 8) {
                decisionButton(
                    title: "1 Paid (1 Pic)",
                    active: item.resolution == .singlePaidStop,
                    tint: .teal
                ) {
                    onResolve(.singlePaidStop, 1)
                }

                let multiCount = max(2, item.paidStopCount)
                decisionButton(
                    title: item.resolution == .multiPaidStops ? "\(multiCount) Paid" : "\(min(item.packageCount, max(2, item.distinctRecipientNames.count))) Paid (Multi)",
                    active: item.resolution == .multiPaidStops,
                    tint: .green
                ) {
                    let target = item.resolution == .multiPaidStops
                        ? multiCount
                        : min(item.packageCount, max(2, item.distinctRecipientNames.count))
                    onResolve(.multiPaidStops, target)
                }

                if item.resolution == .multiPaidStops && item.packageCount > 2 {
                    HStack(spacing: 4) {
                        Button {
                            onResolve(.multiPaidStops, max(2, item.paidStopCount - 1))
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .foregroundStyle(item.paidStopCount > 2 ? Color.green : Color.secondary.opacity(0.35))
                        }
                        .buttonStyle(.plain)
                        .disabled(item.paidStopCount <= 2)

                        Button {
                            onResolve(.multiPaidStops, min(item.packageCount, item.paidStopCount + 1))
                        } label: {
                            Image(systemName: "plus.circle.fill")
                                .foregroundStyle(item.paidStopCount < item.packageCount ? Color.green : Color.secondary.opacity(0.35))
                        }
                        .buttonStyle(.plain)
                        .disabled(item.paidStopCount >= item.packageCount)
                    }
                    .font(.title3)
                }

                decisionButton(
                    title: "Unpaid",
                    active: item.resolution == .unpaid,
                    tint: .red
                ) {
                    onResolve(.unpaid, 0)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func detectionStyle(for method: MultiPackageDetectionMethod?) -> (icon: String, color: Color) {
        switch method {
        case .deliveryTimestampGap: return ("camera.on.rectangle.fill", .green)
        case .singleBatchDelivery: return ("photo.fill", .teal)
        case .distinctStopNumbers: return ("list.number", .green)
        case .distinctRecipientNames: return ("person.2.fill", .green)
        case .separateGPSVisits: return ("location.fill.viewfinder", .green)
        case .longDwellHint: return ("clock.badge.questionmark", .orange)
        case .driverConfirmed: return ("checkmark.seal.fill", .teal)
        case .none: return ("sparkles", .orange)
        }
    }

    private var gpsBadgeText: String {
        var parts: [String] = []
        if let at = item.gpsVerifiedAt { parts.append(Self.timeFormatter.string(from: at)) }
        if let d = item.gpsDistanceM { parts.append("\(Int(d.rounded()))m") }
        if let dwell = item.gpsDwellSeconds, dwell >= 4 { parts.append("\(Int(dwell.rounded()))s") }
        if let visits = item.gpsVisitCount, visits >= 2 { parts.append("\(visits) visits") }
        return parts.isEmpty ? "GPS" : parts.joined(separator: " · ")
    }

    private func eventColor(_ raw: String) -> Color {
        switch ManifestEventKind.classify(raw) {
        case .delivered: return .green
        case .loaded: return .teal
        case .exception: return .orange
        case .other: return .blue
        case .notLoaded: return .secondary
        }
    }

    private func decisionButton(title: String, active: Bool, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.bold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(active ? tint : tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 9))
                .foregroundStyle(active ? Color.black : tint)
        }
        .buttonStyle(.plain)
    }
}

/// Full filterable drill-down of Paid vs. Unverified vs. Unpaid vs. Multi-Package stops on the active shift.
struct ShiftStopsBreakdownSheet: View {
    @ObservedObject var store: AppStore
    @ObservedObject var shiftTracker: ShiftTrackingCoordinator
    @Environment(\.dismiss) private var dismiss

    private enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case paid = "Paid"
        case unverified = "Unvisited"
        case unpaid = "Unpaid"
        case multiPkg = "Multi-Pkg"
        var id: String { rawValue }
    }

    @State private var filter: Filter = .all
    @State private var searchText = ""

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.timeStyle = .short
        f.dateStyle = .none
        return f
    }()

    var body: some View {
        let session = store.personal.activeShiftSession
        let rate = store.personal.paySettings.ratePerStop

        NavigationStack {
            List {
                if let session {
                    let stats = session.accounting
                    Section {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(stats.verifiedPaidStops) verified paid stops")
                                        .font(.title3.bold())
                                        .foregroundStyle(.green)
                                        .monospacedDigit()
                                    Text(String(format: "$%.2f earned · %d GPS · %d manual/manifest", Double(stats.verifiedPaidStops) * rate, stats.gpsVerifiedStops, stats.manualOrManifestVerifiedStops))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            HStack(spacing: 8) {
                                miniStat("Unvisited", "\(stats.unverifiedStops)", .orange)
                                miniStat("Unpaid", "\(stats.unpaidStops)", .red)
                                miniStat("1-Paid Multi", "\(stats.singlePaidFromMultiPackages)", .teal)
                                miniStat("Multi-Paid", "+\(stats.extraPaidStopsFromMultiPackages)", .green)
                            }
                            HStack {
                                Text("Mapped for GPS: \(stats.mappedStops) / \(stats.totalStops) stops")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                if stats.mappedStops < stats.totalStops && !shiftTracker.isGeocoding {
                                    Button("Map remaining") { shiftTracker.mapRemainingStopsNow() }
                                        .font(.caption2.weight(.semibold))
                                } else if shiftTracker.isGeocoding {
                                    Text("Mapping \(shiftTracker.geocodeCompleted)/\(shiftTracker.geocodeTotal)…")
                                        .font(.caption2)
                                        .foregroundStyle(.teal)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    } header: {
                        Text("Paid vs. unpaid summary")
                    }

                    Section {
                        Picker("Filter", selection: $filter) {
                            ForEach(Filter.allCases) { f in
                                Text(f.rawValue).tag(f)
                            }
                        }
                        .pickerStyle(.segmented)
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                        .listRowBackground(Color.clear)
                    }

                    if filter == .multiPkg {
                        if session.nonApartmentMultiPackageReviews.isEmpty {
                            Section {
                                Text("No non-apartment multi-package addresses in this manifest.")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Section("Non-apartment multi-package addresses") {
                                ForEach(filteredReviews(session.nonApartmentMultiPackageReviews)) { item in
                                    MultiPackageReviewCard(item: item, ratePerStop: rate) { resolution, count in
                                        shiftTracker.resolveMultiPackageReview(id: item.id, resolution: resolution, paidStopCount: count)
                                    }
                                }
                            }
                        }
                    } else {
                        let visibleStops = filteredStops(session.stops)
                        Section("\(visibleStops.count) stops") {
                            ForEach(visibleStops) { stop in
                                stopRow(stop)
                            }
                        }
                    }
                } else {
                    ContentUnavailableView(
                        "No active shift manifest",
                        systemImage: "location.slash",
                        description: Text("Import a manifest on the Apartments tab to map stops and track GPS-verified deliveries.")
                    )
                }
            }
            .searchable(text: $searchText, prompt: "Search address, stop #, recipient, barcode")
            .navigationTitle("Shift Stops")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func filteredReviews(_ items: [MultiPackageReviewItem]) -> [MultiPackageReviewItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return items }
        return items.filter { item in
            item.address.lowercased().contains(q) ||
            item.stopLabels.contains { $0.lowercased().contains(q) } ||
            item.packages.contains { pkg in
                (pkg.recipientName?.lowercased().contains(q) ?? false) ||
                (pkg.barcode?.lowercased().contains(q) ?? false)
            }
        }
    }

    private func filteredStops(_ stops: [TrackedShiftStop]) -> [TrackedShiftStop] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return stops.filter { stop in
            let matchesFilter: Bool
            switch filter {
            case .all: matchesFilter = true
            case .paid: matchesFilter = stop.isPaid
            case .unverified: matchesFilter = stop.verification == .unverified
            case .unpaid: matchesFilter = stop.verification == .unpaidExcluded
            case .multiPkg: matchesFilter = stop.packageCount >= 2
            }
            guard matchesFilter else { return false }
            guard !q.isEmpty else { return true }
            return stop.address.lowercased().contains(q) ||
                stop.stopLabel.lowercased().contains(q) ||
                stop.unit.lowercased().contains(q) ||
                stop.packages.contains { pkg in
                    (pkg.recipientName?.lowercased().contains(q) ?? false) ||
                    (pkg.barcode?.lowercased().contains(q) ?? false)
                }
        }
    }

    private func miniStat(_ title: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.caption.weight(.bold)).monospacedDigit().foregroundStyle(color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    private func stopRow(_ stop: TrackedShiftStop) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: stop.isApartment ? "building.2.fill" : "house.fill")
                    .font(.caption)
                    .foregroundStyle(stop.isApartment ? Color.teal : Color.secondary)
                    .padding(.top, 3)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Stop \(stop.stopLabel) · \(stop.address)" + (stop.unit.isEmpty ? "" : " #\(stop.unit)"))
                        .font(.subheadline.weight(.semibold))
                    HStack(spacing: 6) {
                        Text(verificationSummary(stop))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(verificationColor(stop.verification))
                        if stop.packageCount > 1 {
                            Text("· \(stop.packageCount) pkgs")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        if stop.coordinate == nil {
                            Text("· No pin yet")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                    }
                    let names = MultiPackageReviewItem.uniqueRecipientNames(in: stop.packages)
                    if !names.isEmpty {
                        Text(names.joined(separator: " · "))
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.mint)
                    }
                }
                Spacer()
                Menu {
                    Button("Mark Paid (1 stop)", systemImage: "checkmark.circle.fill") {
                        shiftTracker.setStopStatus(stopID: stop.id, verification: .manualDelivered, paidStopCount: 1)
                    }
                    if stop.packageCount >= 2 {
                        Button("Mark Multi-Paid (\(stop.packageCount) stops)", systemImage: "person.2.fill") {
                            shiftTracker.setStopStatus(stopID: stop.id, verification: .manualDelivered, paidStopCount: stop.packageCount)
                        }
                    }
                    Button("Mark Unpaid (0 stops)", systemImage: "xmark.circle") {
                        shiftTracker.setStopStatus(stopID: stop.id, verification: .unpaidExcluded, paidStopCount: 0)
                    }
                    Button("Reset to Unvisited", systemImage: "arrow.uturn.backward") {
                        shiftTracker.setStopStatus(stopID: stop.id, verification: .unverified, paidStopCount: 1)
                    }
                } label: {
                    Text(stop.isPaid ? "\(stop.paidStopCount) paid" : (stop.verification == .unpaidExcluded ? "Unpaid" : "Pending"))
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(verificationColor(stop.verification).opacity(0.16), in: Capsule())
                        .foregroundStyle(verificationColor(stop.verification))
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func verificationSummary(_ stop: TrackedShiftStop) -> String {
        switch stop.verification {
        case .gpsVerified:
            var parts = ["GPS verified"]
            if let at = stop.verifiedAt { parts.append(Self.timeFormatter.string(from: at)) }
            if let d = stop.closestDistanceM { parts.append("\(Int(d.rounded()))m") }
            return parts.joined(separator: " · ")
        case .manifestDelivered:
            return "Manifest delivered"
        case .manualDelivered:
            return "Marked delivered"
        case .unpaidExcluded:
            return "Unpaid / excluded"
        case .unverified:
            return "Not visited yet"
        }
    }

    private func verificationColor(_ status: StopVerificationSource) -> Color {
        switch status {
        case .gpsVerified: return .green
        case .manifestDelivered, .manualDelivered: return .teal
        case .unverified: return .orange
        case .unpaidExcluded: return .red
        }
    }
}

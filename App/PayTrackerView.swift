import SwiftUI
import UniformTypeIdentifiers
import CoreLocation
import UIKit
import ApartmentCore

private struct PayManifestDayDraft: Identifiable {
    let id = UUID()
    var record: DeliveryDayRecord
    var selected: Bool
}

@MainActor
struct PayTrackerView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var imports: ManifestImportCoordinator
    @ObservedObject var shiftTracker: ShiftTrackingCoordinator
    let location: LocationService

    @State private var period: DeliveryPayPeriod = .thisWeek
    @State private var importingFile = false
    @State private var loadingFile = false
    @State private var importPreview: PayManifestImportBatch?
    @State private var importError: String?
    @State private var showingSettings = false
    @State private var showingManualAdd = false
    @State private var showingShiftBreakdown = false
    @State private var editingRecord: DeliveryDayRecord?

    private struct PayManifestImportBatch: Identifiable {
        let id = UUID()
        let filename: String
        var drafts: [PayManifestDayDraft]
    }

    private var settings: DeliveryPaySettings { store.personal.paySettings }

    private static let dayTitleFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE, MMM d"
        return f
    }()

    private static let weekRangeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMM d"
        return f
    }()

    private func money(_ amount: Double) -> String {
        String(format: "$%.2f", max(0, amount))
    }

    private func weekStartName(_ weekday: Int) -> String {
        let names = Calendar.current.weekdaySymbols
        let idx = max(0, min(names.count - 1, weekday - 1))
        return names[idx]
    }

    private var unloggedActiveRouteRecord: DeliveryDayRecord? {
        guard !store.personal.stops.isEmpty,
              !store.isShowingSampleRoute,
              let manifest = store.personal.activeManifest else { return nil }
        let record = DeliveryPayLog.makeRecord(
            fromStops: store.personal.stops,
            manifestName: manifest.name,
            importReport: manifest.importReport,
            apartmentPlan: store.apartmentPlan
        )
        guard record.effectiveDeliveredStops > 0 else { return nil }
        if store.personal.deliveryLog.contains(where: { $0.dayKey == record.dayKey }) {
            return nil
        }
        return record
    }

    @ViewBuilder
    private func liveShiftSection(_ session: ShiftTrackingSession) -> some View {
        let stats = session.accounting
        let rate = settings.ratePerStop
        let allDone = stats.totalStops > 0 && stats.unverifiedStops == 0
        Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: allDone ? "checkmark.seal.fill" : (shiftTracker.isTracking ? "location.fill.viewfinder" : "location.viewfinder"))
                        .font(.title2)
                        .foregroundStyle(allDone ? Color.green : (shiftTracker.isTracking ? Color.green : Color.secondary))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(allDone
                             ? "All Shift Stops Verified"
                             : (shiftTracker.isTracking ? "Auto Tracking Active" : "Auto Tracking Paused"))
                            .font(.headline)
                            .foregroundStyle(allDone || shiftTracker.isTracking ? Color.green : Color.primary)
                        Text(allDone
                             ? "Background GPS auto-stopped to save battery"
                             : (shiftTracker.isTracking
                                ? "Lightweight background GPS & mapping running automatically"
                                : "Resume to map & verify stops automatically in the background"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !allDone {
                        Button {
                            shiftTracker.setTracking(!shiftTracker.isTracking)
                        } label: {
                            Text(shiftTracker.isTracking ? "Pause" : "Resume")
                                .font(.caption.weight(.bold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(shiftTracker.isTracking ? Color.secondary.opacity(0.18) : Color.green, in: Capsule())
                                .foregroundStyle(shiftTracker.isTracking ? Color.primary : Color.black)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("payTracker.shiftGpsToggle")
                    }
                }

                if shiftTracker.isTracking && location.authorizationStatus == .authorizedWhenInUse {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill").foregroundStyle(.orange)
                        Text("Tip: Set Location to \"Always\" in iPhone Settings for silent, full-shift background tracking.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                        .font(.caption2.weight(.semibold))
                    }
                    .padding(8)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                } else if location.authorizationStatus == .denied || location.authorizationStatus == .restricted {
                    Text("Location permission is off. Enable it in iPhone Settings to auto-verify stops.")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }

                HStack(spacing: 8) {
                    shiftMetricPill(title: "Verified Paid", value: "\(stats.verifiedPaidStops)", subtitle: money(Double(stats.verifiedPaidStops) * rate), tint: .green)
                    shiftMetricPill(title: "Unvisited", value: "\(stats.unverifiedStops)", subtitle: "pending", tint: .orange)
                    shiftMetricPill(title: "Unpaid", value: "\(stats.unpaidStops)", subtitle: "excluded", tint: .red)
                }

                HStack(spacing: 8) {
                    Text("GPS: \(stats.gpsVerifiedStops) · Mapped: \(stats.mappedStops)/\(stats.totalStops)")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Spacer()
                    if shiftTracker.isGeocoding {
                        HStack(spacing: 4) {
                            ProgressView().controlSize(.mini)
                            Text("\(shiftTracker.geocodeCompleted)/\(shiftTracker.geocodeTotal)")
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundStyle(.teal)
                        }
                    } else if stats.mappedStops < stats.totalStops {
                        Button("Map remaining") {
                            shiftTracker.mapRemainingStopsNow()
                        }
                        .font(.caption2.weight(.semibold))
                    }
                    Button {
                        shiftTracker.setMultiPackageAlertsEnabled(!shiftTracker.multiPackageAlertsEnabled)
                    } label: {
                        Label(
                            shiftTracker.multiPackageAlertsEnabled ? "Alerts On" : "Alerts Off",
                            systemImage: shiftTracker.multiPackageAlertsEnabled ? "bell.badge.fill" : "bell.slash"
                        )
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background((shiftTracker.multiPackageAlertsEnabled ? Color.teal : Color.secondary).opacity(0.16), in: Capsule())
                        .foregroundStyle(shiftTracker.multiPackageAlertsEnabled ? Color.teal : Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("payTracker.multiPkgAlerts")
                }

                if let last = shiftTracker.lastVerifiedSummary {
                    Label(last, systemImage: "checkmark.circle.fill")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.green)
                }

                HStack(spacing: 10) {
                    Button {
                        showingShiftBreakdown = true
                    } label: {
                        Label("All Stops (Paid vs. Unpaid)", systemImage: "checklist")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(Color.teal.opacity(0.16), in: RoundedRectangle(cornerRadius: 10))
                            .foregroundStyle(.teal)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("payTracker.shiftBreakdown")

                    if stats.verifiedPaidStops > 0 {
                        let usingGPSCount = store.personal.deliveryLog.first(where: { $0.dayKey == session.dayKey })?.countSource == .gpsVerified
                        Button {
                            shiftTracker.saveSessionToPayLog()
                        } label: {
                            Label(
                                usingGPSCount ? "GPS Synced" : "Use GPS (\(stats.verifiedPaidStops))",
                                systemImage: usingGPSCount ? "checkmark.circle.fill" : "arrow.triangle.2.circlepath"
                            )
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(Color.green.opacity(0.16), in: RoundedRectangle(cornerRadius: 10))
                                .foregroundStyle(.green)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("payTracker.syncShiftLog")
                    }
                }
            }
            .padding(.vertical, 4)
        } header: {
            HStack {
                Text("Live shift verification")
                Spacer()
                Text(session.dayKey)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func multiPackageReviewSection(_ session: ShiftTrackingSession) -> some View {
        let items = session.nonApartmentMultiPackageReviews
        if !items.isEmpty {
            let pending = items.filter { $0.resolution == .pendingReview }
            let reviewed = items.filter { $0.resolution != .pendingReview }
            let singleCount = reviewed.filter { $0.resolution == .singlePaidStop }.count
            let multiCount = reviewed.filter { $0.resolution == .multiPaidStops }.count
            let extraStops = reviewed.filter { $0.resolution == .multiPaidStops }.reduce(0) { $0 + $1.extraPaidStops }

            Section {
                if !pending.isEmpty {
                    ForEach(pending) { item in
                        MultiPackageReviewCard(item: item, ratePerStop: settings.ratePerStop) { resolution, count in
                            shiftTracker.resolveMultiPackageReview(id: item.id, resolution: resolution, paidStopCount: count)
                        }
                    }
                } else {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                        Text("All \(items.count) multi-package houses reviewed (\(singleCount) single-paid · \(multiCount) multi-paid, +\(extraStops) stops).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if !reviewed.isEmpty {
                    DisclosureGroup("Auto-detected & reviewed houses (\(reviewed.count) · \(singleCount) single · \(multiCount) multi-paid)") {
                        ForEach(reviewed) { item in
                            MultiPackageReviewCard(item: item, ratePerStop: settings.ratePerStop) { resolution, count in
                                shiftTracker.resolveMultiPackageReview(id: item.id, resolution: resolution, paidStopCount: count)
                            }
                        }
                    }
                    .font(.subheadline.weight(.medium))
                }
            } header: {
                HStack {
                    Text("Non-Apartment Multi-Package Review")
                    Spacer()
                    if !pending.isEmpty {
                        Text("\(pending.count) to review")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.orange)
                    }
                }
            } footer: {
                Text("Auto-detects 1-photo vs. multi-photo stops from delivery timestamps, stop #s, recipient names, and separate GPS visits — plus sends a 1-tap banner right after delivering ambiguous multi-package houses.")
            }
        }
    }

    private func shiftMetricPill(title: String, value: String, subtitle: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.headline.weight(.bold)).monospacedDigit().foregroundStyle(tint)
            Text(subtitle).font(.caption2).monospacedDigit().foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }

    var body: some View {
        let summary = DeliveryPayLog.summarize(
            records: store.personal.deliveryLog,
            period: period,
            settings: settings
        )
        let weekBars = DeliveryPayLog.weekBars(
            records: store.personal.deliveryLog,
            period: period,
            settings: settings
        )
        let weekGroups = DeliveryPayLog.groupedByWeek(
            records: summary.records,
            settings: settings
        )

        NavigationStack {
            List {
                Section {
                    Picker("Period", selection: $period) {
                        ForEach(DeliveryPayPeriod.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier("payTracker.period")
                }

                Section {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(money(summary.totalEarnings))
                                    .font(.system(size: 36, weight: .bold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(summary.totalEarnings > 0 ? Color.green : Color.primary)
                                    .accessibilityIdentifier("payTracker.totalEarnings")
                                Text("\(summary.deliveredStops) \(summary.deliveredStops == 1 ? "stop" : "stops") delivered" + (summary.deliveredPackages != summary.deliveredStops && summary.deliveredPackages > 0 ? " · \(summary.deliveredPackages) pkgs" : ""))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .accessibilityIdentifier("payTracker.totalStops")
                            }
                            Spacer()
                            Button {
                                showingSettings = true
                            } label: {
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text(String(format: "$%.2f / stop", settings.ratePerStop))
                                        .font(.caption.weight(.semibold))
                                        .monospacedDigit()
                                        .foregroundStyle(.teal)
                                    Text("\(weekStartName(settings.weekStartWeekday).prefix(3)) week")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.teal.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("payTracker.rateChip")
                        }

                        if summary.dayCount > 0 {
                            HStack(spacing: 12) {
                                statPill(title: "Days", value: "\(summary.dayCount)")
                                statPill(title: "Avg / day", value: String(format: "%.0f stops", summary.averageStopsPerDay))
                                statPill(title: "Avg pay", value: money(summary.averageEarningsPerDay))
                            }
                        }

                        if !weekBars.isEmpty {
                            weekChart(bars: weekBars)
                        }
                    }
                    .padding(.vertical, 6)
                }

                if let activeSession = store.personal.activeShiftSession {
                    liveShiftSection(activeSession)
                    multiPackageReviewSection(activeSession)
                }

                Section {
                    if let activeCandidate = unloggedActiveRouteRecord {
                        let dateText = DeliveryPayLog.date(fromDayKey: activeCandidate.dayKey).map { Self.dayTitleFormatter.string(from: $0) } ?? activeCandidate.dayKey
                        Button {
                            if store.logDeliveryDays([activeCandidate], preserveManualFields: true) {
                                editingRecord = store.personal.deliveryLog.first { $0.dayKey == activeCandidate.dayKey }
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "clock.arrow.circlepath")
                                    .foregroundStyle(.green)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Log Active Route · \(dateText)")
                                        .font(.headline)
                                        .foregroundStyle(.green)
                                    Text("\(activeCandidate.deliveredStops) stops (\(money(activeCandidate.earnings(defaultRate: settings.ratePerStop)))) · Forgot last night? Tap to log & adjust.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 2)
                        }
                        .accessibilityIdentifier("payTracker.logActiveRoute")
                    }

                    Button {
                        importingFile = true
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "square.and.arrow.down.fill")
                                .foregroundStyle(.teal)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Import Manifest (End-of-Day or Yesterday)")
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                Text("Counts Delivered or Loaded stops from CSV/ZIP & calculates pay")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if loadingFile { ProgressView() }
                        }
                        .padding(.vertical, 2)
                    }
                    .disabled(loadingFile)
                    .accessibilityIdentifier("payTracker.import")

                    if imports.pendingCount > 0 {
                        Button("Review shared manifest") {
                            imports.refresh(store: store, includeDeferred: true)
                        }
                        .accessibilityIdentifier("payTracker.pendingShared")
                    }
                }

                if weekGroups.isEmpty {
                    Section {
                        ContentUnavailableView(
                            period == .allTime ? "No delivered days logged yet" : "No days logged for \(period.title)",
                            systemImage: "dollarsign.circle",
                            description: Text("Imported manifests automatically appear here. You can also import an end-of-day or previous day's manifest above.")
                        )
                    }
                } else {
                    ForEach(weekGroups) { group in
                        Section {
                            ForEach(group.records) { record in
                                Button {
                                    editingRecord = record
                                } label: {
                                    dayRow(record)
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("payTracker.day.\(record.dayKey)")
                            }
                            .onDelete { offsets in
                                for idx in offsets {
                                    _ = store.deleteDeliveryDay(dayKey: group.records[idx].dayKey)
                                }
                            }
                        } header: {
                            HStack {
                                Text("\(Self.weekRangeFormatter.string(from: group.weekStartDate)) – \(Self.weekRangeFormatter.string(from: group.weekEndDate))")
                                Spacer()
                                Text("\(group.deliveredStops) stops · \(money(group.totalEarnings))")
                                    .monospacedDigit()
                                    .foregroundStyle(.green)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Stops & Pay")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Pay Rate", systemImage: "slider.horizontal.3") {
                        showingSettings = true
                    }
                    .accessibilityIdentifier("payTracker.settings")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Add Day", systemImage: "plus") {
                        showingManualAdd = true
                    }
                    .accessibilityIdentifier("payTracker.addManual")
                }
            }
            .fileImporter(isPresented: $importingFile, allowedContentTypes: [.zip, .commaSeparatedText, .plainText]) { result in
                handleFileSelection(result)
            }
            .sheet(isPresented: $showingSettings) {
                PaySettingsSheet(settings: settings) { updated in
                    _ = store.updatePaySettings(updated)
                }
            }
            .sheet(isPresented: $showingShiftBreakdown) {
                ShiftStopsBreakdownSheet(store: store, shiftTracker: shiftTracker)
            }
            .sheet(isPresented: $showingManualAdd) {
                ManualDeliveryDaySheet(defaultRate: settings.ratePerStop) { record in
                    _ = store.saveDeliveryDay(record)
                }
            }
            .sheet(item: $editingRecord) { record in
                DeliveryDayDetailSheet(
                    record: record,
                    defaultRate: settings.ratePerStop,
                    onSave: { updated, oldKey in
                        _ = store.saveDeliveryDay(updated, replacingDayKey: oldKey)
                    },
                    onDelete: { key in
                        _ = store.deleteDeliveryDay(dayKey: key)
                    }
                )
            }
            .sheet(item: $importPreview) { batch in
                PayManifestImportSheet(
                    filename: batch.filename,
                    drafts: batch.drafts,
                    defaultRate: settings.ratePerStop,
                    onSave: { chosen in
                        _ = store.logDeliveryDays(chosen, preserveManualFields: true)
                        importPreview = nil
                    },
                    onCancel: { importPreview = nil }
                )
            }
            .alert("Could not read manifest", isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
                Button("OK") { importError = nil }
            } message: { Text(importError ?? "") }
        }
    }

    private func statPill(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.caption.weight(.semibold)).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }

    private func weekChart(bars: [DeliveryWeekDayBar]) -> some View {
        let maxStops = max(1, bars.map(\.stops).max() ?? 1)
        return HStack(alignment: .bottom, spacing: 8) {
            ForEach(bars) { bar in
                let fraction = CGFloat(bar.stops) / CGFloat(maxStops)
                VStack(spacing: 4) {
                    Text(bar.stops > 0 ? "\(bar.stops)" : "")
                        .font(.system(size: 10, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(bar.isToday ? Color.green : Color.secondary)
                        .frame(height: 14)
                    RoundedRectangle(cornerRadius: 5)
                        .fill(bar.stops > 0 ? (bar.isToday ? Color.green : Color.teal) : Color.secondary.opacity(0.18))
                        .frame(height: max(6, fraction * 68))
                    Text(bar.weekdayShort)
                        .font(.caption2.weight(bar.isToday ? .bold : .regular))
                        .foregroundStyle(bar.isToday ? Color.green : Color.secondary)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.top, 4)
    }

    private func dayRow(_ record: DeliveryDayRecord) -> some View {
        let displayDate = DeliveryPayLog.date(fromDayKey: record.dayKey).map { Self.dayTitleFormatter.string(from: $0) } ?? record.dayKey
        let earned = record.earnings(defaultRate: settings.ratePerStop)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(displayDate)
                        .font(.headline)
                        .foregroundStyle(.primary)
                    if record.manualStopOverride != nil {
                        Text("Adjusted")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.18), in: Capsule())
                            .foregroundStyle(.orange)
                    } else if record.extraRecipientStops > 0 {
                        Text("+\(record.extraRecipientStops) multi-rec")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.teal.opacity(0.18), in: Capsule())
                            .foregroundStyle(.teal)
                    }
                    if record.countSource == .gpsVerified {
                        Text("GPS")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.green.opacity(0.18), in: Capsule())
                            .foregroundStyle(.green)
                    } else if record.countSource == .loaded {
                        Text("Loaded")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.blue.opacity(0.16), in: Capsule())
                            .foregroundStyle(.blue)
                    }
                    if record.pendingMultiPackageReviewCount > 0 {
                        Text("\(record.pendingMultiPackageReviewCount) to review")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.18), in: Capsule())
                            .foregroundStyle(.orange)
                    }
                }
                HStack(spacing: 6) {
                    Text(record.manifestName)
                        .lineLimit(1)
                    if record.notLoadedStops > 0 {
                        Text("· \(record.notLoadedStops) unloaded")
                    }
                    if record.exceptionStops > 0 {
                        Text("· \(record.exceptionStops) exc")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if !record.notes.isEmpty {
                    Text(record.notes)
                        .font(.caption2)
                        .foregroundStyle(.teal)
                        .lineLimit(1)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(money(earned))
                    .font(.headline.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(.green)
                Text("\(record.effectiveDeliveredStops) \(record.effectiveDeliveredStops == 1 ? "stop" : "stops")")
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    private func handleFileSelection(_ result: Result<URL, Error>) {
        guard !loadingFile else { return }
        let url: URL
        do { url = try result.get() }
        catch {
            if (error as? CocoaError)?.code == .userCancelled { return }
            importError = error.localizedDescription
            return
        }
        loadingFile = true
        let knownAddresses = store.knownApartmentAddresses
        Task {
            defer { loadingFile = false }
            do {
                let data = try SharedManifestContainer.data(url)
                let filename = url.lastPathComponent
                let documents = try await Task.detached(priority: .userInitiated) {
                    try ManifestReader.read(data, filename: filename, knownAddresses: knownAddresses)
                }.value
                let valid = documents.filter { $0.result.canImport }
                guard !valid.isEmpty else {
                    let msg = documents.first?.result.errors.first ?? "This file contains no valid stops."
                    throw CoreError(msg)
                }
                let directory = store.directoryIndex
                let rules = store.personal.apartmentRules
                let drafts = valid.map { doc -> PayManifestDayDraft in
                    let plan = ApartmentRoutePlan.make(stops: doc.result.stops, directory: directory, rules: rules)
                    let record = DeliveryPayLog.makeRecord(from: doc, apartmentPlan: plan)
                    return PayManifestDayDraft(record: record, selected: record.deliveredStops > 0)
                }
                // If none had a Delivered Last Event, pre-select the first file so the user can inspect its statuses.
                var normalized = drafts
                if !normalized.contains(where: \.selected), !normalized.isEmpty {
                    normalized[0].selected = true
                }
                importPreview = PayManifestImportBatch(filename: filename, drafts: normalized)
            } catch {
                importError = error.localizedDescription
            }
        }
    }
}

private struct PaySettingsSheet: View {
    @State private var rateText: String
    @State private var weekStartWeekday: Int
    let onSave: (DeliveryPaySettings) -> Void
    @Environment(\.dismiss) private var dismiss

    init(settings: DeliveryPaySettings, onSave: @escaping (DeliveryPaySettings) -> Void) {
        _rateText = State(initialValue: String(format: "%.2f", settings.ratePerStop))
        _weekStartWeekday = State(initialValue: settings.weekStartWeekday)
        self.onSave = onSave
    }

    private var parsedRate: Double? {
        let cleaned = rateText.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "$", with: "")
        guard let value = Double(cleaned), value.isFinite, value >= 0 else { return nil }
        return value
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Text("$")
                            .font(.title3.bold())
                            .foregroundStyle(.green)
                        TextField("1.50", text: $rateText)
                            .keyboardType(.decimalPad)
                            .font(.title3.bold())
                            .monospacedDigit()
                            .accessibilityIdentifier("paySettings.rateField")
                        Text("per delivered stop")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 8) {
                        ForEach([1.25, 1.50, 1.75, 2.00, 2.50], id: \.self) { preset in
                            Button(String(format: "$%.2f", preset)) {
                                rateText = String(format: "%.2f", preset)
                            }
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(parsedRate == preset ? Color.teal : Color.secondary.opacity(0.16), in: Capsule())
                            .foregroundStyle(parsedRate == preset ? Color.black : Color.primary)
                            .buttonStyle(.plain)
                        }
                    }
                } header: {
                    Text("Pay rate")
                } footer: {
                    Text("Multiplies each day's delivered stop count to calculate daily, weekly, and monthly earnings.")
                }

                Section {
                    Picker("Pay week starts on", selection: $weekStartWeekday) {
                        ForEach(1...7, id: \.self) { day in
                            Text(Calendar.current.weekdaySymbols[day - 1]).tag(day)
                        }
                    }
                } header: {
                    Text("Pay week")
                } footer: {
                    Text("Choose the first day of your pay week (for example, Sunday for Sun–Sat or Monday for Mon–Sun).")
                }
            }
            .navigationTitle("Pay Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let rate = parsedRate {
                            onSave(DeliveryPaySettings(ratePerStop: rate, weekStartWeekday: weekStartWeekday))
                            dismiss()
                        }
                    }
                    .disabled(parsedRate == nil)
                    .accessibilityIdentifier("paySettings.save")
                }
            }
        }
    }
}

private struct ManualDeliveryDaySheet: View {
    let defaultRate: Double
    let onSave: (DeliveryDayRecord) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var date = Date()
    @State private var stopsText = ""
    @State private var notes = ""

    private var parsedStops: Int? {
        guard let value = Int(stopsText.trimmingCharacters(in: .whitespacesAndNewlines)), value >= 0 else { return nil }
        return value
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Delivery day") {
                    DatePicker("Date", selection: $date, displayedComponents: .date)
                    HStack {
                        Text("Delivered stops")
                        Spacer()
                        TextField("0", text: $stopsText)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .frame(width: 90)
                            .accessibilityIdentifier("manualDay.stops")
                    }
                    if let stops = parsedStops {
                        HStack {
                            Text("Estimated pay")
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(String(format: "$%.2f", Double(stops) * defaultRate))
                                .font(.headline)
                                .monospacedDigit()
                                .foregroundStyle(.green)
                        }
                    }
                }
                Section("Notes (optional)") {
                    TextField("e.g. Heavy apartments, split route", text: $notes)
                }
            }
            .navigationTitle("Log Day Manually")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let stops = parsedStops else { return }
                        let record = DeliveryDayRecord(
                            dayKey: DeliveryPayLog.dayKey(for: date),
                            manifestName: "Manual entry",
                            updatedAt: Date(),
                            deliveredStops: stops,
                            deliveredPackages: stops,
                            notes: notes.trimmingCharacters(in: .whitespacesAndNewlines),
                            countSource: .manual
                        )
                        onSave(record)
                        dismiss()
                    }
                    .disabled(parsedStops == nil)
                    .accessibilityIdentifier("manualDay.save")
                }
            }
        }
    }
}

private struct DeliveryDayDetailSheet: View {
    let originalDayKey: String
    let defaultRate: Double
    let onSave: (DeliveryDayRecord, String) -> Void
    let onDelete: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var record: DeliveryDayRecord
    @State private var selectedDate: Date
    @State private var overrideStopsText: String
    @State private var overrideRateText: String
    @State private var confirmingDelete = false

    init(record: DeliveryDayRecord, defaultRate: Double, onSave: @escaping (DeliveryDayRecord, String) -> Void, onDelete: @escaping (String) -> Void) {
        self.originalDayKey = record.dayKey
        self.defaultRate = defaultRate
        self.onSave = onSave
        self.onDelete = onDelete
        _record = State(initialValue: record)
        _selectedDate = State(initialValue: DeliveryPayLog.date(fromDayKey: record.dayKey) ?? Date())
        _overrideStopsText = State(initialValue: record.manualStopOverride.map(String.init) ?? "")
        _overrideRateText = State(initialValue: record.ratePerStopOverride.map { String(format: "%.2f", $0) } ?? "")
    }

    private var previewRecord: DeliveryDayRecord {
        var copy = record
        copy.dayKey = DeliveryPayLog.dayKey(for: selectedDate)
        copy.updatedAt = Date()
        let cleanedStops = overrideStopsText.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.manualStopOverride = cleanedStops.isEmpty ? nil : Int(cleanedStops).map { max(0, $0) }
        let cleanedRate = overrideRateText.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "$", with: "")
        copy.ratePerStopOverride = cleanedRate.isEmpty ? nil : Double(cleanedRate).flatMap { ($0.isFinite && $0 >= 0) ? $0 : nil }
        copy.notes = copy.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        return copy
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
        let current = previewRecord
        let earned = current.earnings(defaultRate: defaultRate)
        NavigationStack {
            Form {
                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(String(format: "$%.2f", earned))
                                .font(.title.bold())
                                .monospacedDigit()
                                .foregroundStyle(.green)
                            Text("\(current.effectiveDeliveredStops) paid \(current.effectiveDeliveredStops == 1 ? "stop" : "stops") · \(String(format: "$%.2f/stop", current.effectiveRate(defaultRate: defaultRate)))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 2)
                    DatePicker("Delivery date", selection: $selectedDate, displayedComponents: .date)
                    HStack {
                        Text("Source file").foregroundStyle(.secondary)
                        Spacer()
                        Text(record.manifestName).lineLimit(1).font(.caption)
                    }
                    if record.totalManifestStops > 0 {
                        HStack {
                            Text("Total in manifest").foregroundStyle(.secondary)
                            Spacer()
                            Text("\(record.totalManifestStops) stops (\(record.totalManifestPackages) pkgs)")
                                .font(.caption.weight(.semibold))
                                .monospacedDigit()
                        }
                    }
                }

                if !record.statuses.isEmpty {
                    Section {
                        ForEach(record.statuses) { entry in
                            Button {
                                var keys = Set(record.statuses.filter(\.included).map(\.key))
                                if keys.contains(entry.key) { keys.remove(entry.key) }
                                else { keys.insert(entry.key) }
                                record.applyStatusInclusion(keys)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: entry.included ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(entry.included ? Color.green : Color.secondary)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.label)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(entry.included ? Color.primary : Color.secondary)
                                        Text(entry.kind.title)
                                            .font(.caption2)
                                            .foregroundStyle(color(for: entry.kind))
                                    }
                                    Spacer()
                                    Text("\(entry.uniqueStopCount) stops" + (entry.packageCount != entry.uniqueStopCount ? " (\(entry.packageCount) pkgs)" : ""))
                                        .font(.caption.weight(.semibold))
                                        .monospacedDigit()
                                        .foregroundStyle(entry.included ? Color.primary : Color.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    } header: {
                        Text("Manifest Last Event statuses")
                    } footer: {
                        Text("Tap any status to include or exclude it from this day's paid stop count.")
                    }
                }

                if let reviews = record.multiPackageReviews, !reviews.isEmpty {
                    Section {
                        ForEach(reviews) { item in
                            MultiPackageReviewCard(item: item, ratePerStop: current.effectiveRate(defaultRate: defaultRate)) { resolution, count in
                                record.resolveMultiPackageReview(id: item.id, resolution: resolution, paidStopCount: count)
                            }
                        }
                    } header: {
                        HStack {
                            Text("Non-apartment multi-package review (\(reviews.count))")
                            Spacer()
                            if record.pendingMultiPackageReviewCount > 0 {
                                Text("\(record.pendingMultiPackageReviewCount) pending")
                                    .foregroundStyle(.orange)
                            }
                        }
                    } footer: {
                        Text("Review non-apartment multi-package houses with all extracted CSV data (recipient names, barcodes, timestamps). Decisions update this day's paid stop count immediately.")
                    }
                } else if let multiStops = record.multiPackageStops, !multiStops.isEmpty {
                    Section {
                        ForEach(multiStops.indices, id: \.self) { idx in
                            let item = multiStops[idx]
                            let totalCounted = 1 + item.extraRecipients
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Stop \(item.stopLabel) · \(item.address)" + (item.unit.isEmpty ? "" : " #\(item.unit)"))
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(2)
                                    Text("\(item.packageCount) packages at same address" + (item.extraRecipients > 0 ? " · +\(item.extraRecipients) extra recipient" : ""))
                                        .font(.caption2)
                                        .foregroundStyle(item.extraRecipients > 0 ? Color.teal : Color.secondary)
                                }
                                Spacer()
                                HStack(spacing: 6) {
                                    Button {
                                        if var list = record.multiPackageStops, list[idx].extraRecipients > 0 {
                                            list[idx].extraRecipients -= 1
                                            record.multiPackageStops = list
                                        }
                                    } label: {
                                        Image(systemName: "minus.circle.fill")
                                            .font(.title3)
                                            .foregroundStyle(item.extraRecipients > 0 ? Color.secondary : Color.secondary.opacity(0.3))
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(item.extraRecipients == 0)

                                    Text("\(totalCounted)")
                                        .font(.subheadline.weight(.bold))
                                        .monospacedDigit()
                                        .frame(minWidth: 20)
                                        .foregroundStyle(item.extraRecipients > 0 ? Color.green : Color.primary)

                                    Button {
                                        if var list = record.multiPackageStops, list[idx].extraRecipients < list[idx].maxExtraRecipients {
                                            list[idx].extraRecipients += 1
                                            record.multiPackageStops = list
                                        }
                                    } label: {
                                        Image(systemName: "plus.circle.fill")
                                            .font(.title3)
                                            .foregroundStyle(item.extraRecipients < item.maxExtraRecipients ? Color.teal : Color.secondary.opacity(0.3))
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(item.extraRecipients >= item.maxExtraRecipients)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    } header: {
                        HStack {
                            Text("Multi-package addresses (\(multiStops.count))")
                            Spacer()
                            if record.extraRecipientStops > 0 {
                                Text("+\(record.extraRecipientStops) stops")
                                    .foregroundStyle(.teal)
                            }
                        }
                    } footer: {
                        Text("CSV exports do not include recipient names. Tap + on any same-address stop where packages had different contact names so it counts as 2+ stops.")
                    }
                }

                Section {
                    HStack {
                        Text("Manual stop override")
                        Spacer()
                        TextField("\(record.deliveredStops)", text: $overrideStopsText)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .frame(width: 90)
                    }
                    HStack {
                        Text("Custom rate ($/stop)")
                        Spacer()
                        TextField(String(format: "%.2f", defaultRate), text: $overrideRateText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .frame(width: 90)
                    }
                    TextField("Notes (optional)", text: $record.notes)
                } header: {
                    Text("Adjustments")
                } footer: {
                    Text("Leave blank to use the manifest's counted stops and your default pay rate.")
                }

                Section {
                    Button("Delete Day Record", role: .destructive) {
                        confirmingDelete = true
                    }
                }
            }
            .navigationTitle("Day Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(previewRecord, originalDayKey)
                        dismiss()
                    }
                    .accessibilityIdentifier("dayDetail.save")
                }
            }
            .confirmationDialog("Delete this day from Stops & Pay?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    onDelete(originalDayKey)
                    dismiss()
                }
            }
        }
    }
}

private struct PayManifestImportSheet: View {
    let filename: String
    let defaultRate: Double
    let onSave: ([DeliveryDayRecord]) -> Void
    let onCancel: () -> Void

    @State private var items: [(id: UUID, record: DeliveryDayRecord, date: Date, selected: Bool)]

    init(
        filename: String,
        drafts: [PayManifestDayDraft],
        defaultRate: Double,
        onSave: @escaping ([DeliveryDayRecord]) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.filename = filename
        self.defaultRate = defaultRate
        self.onSave = onSave
        self.onCancel = onCancel
        _items = State(initialValue: drafts.map { draft in
            (
                id: draft.id,
                record: draft.record,
                date: DeliveryPayLog.date(fromDayKey: draft.record.dayKey) ?? Date(),
                selected: draft.selected
            )
        })
    }

    var body: some View {
        let chosen = items.filter(\.selected)
        let totalStops = chosen.reduce(0) { $0 + $1.record.effectiveDeliveredStops }
        let totalPay = Double(totalStops) * defaultRate

        NavigationStack {
            List {
                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(String(format: "$%.2f", totalPay))
                                .font(.title2.bold())
                                .monospacedDigit()
                                .foregroundStyle(.green)
                            Text("\(totalStops) delivered \(totalStops == 1 ? "stop" : "stops") across \(chosen.count) \(chosen.count == 1 ? "day" : "days")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    Text(filename)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    ForEach(items.indices, id: \.self) { idx in
                        let item = items[idx]
                        VStack(alignment: .leading, spacing: 8) {
                            Button {
                                items[idx].selected.toggle()
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: item.selected ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(item.selected ? Color.green : Color.secondary)
                                        .font(.title3)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.record.manifestName)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text("\(item.record.effectiveDeliveredStops) \(item.record.countSource == .loaded ? "loaded" : "delivered") · \(item.record.totalManifestStops) total" + (item.record.notLoadedStops > 0 ? " · \(item.record.notLoadedStops) unloaded" : ""))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        if let multi = item.record.multiPackageStops, !multi.isEmpty {
                                            Text("\(multi.count) multi-package \(multi.count == 1 ? "address" : "addresses") · tap day after saving to add +1 for 2-recipient stops")
                                                .font(.caption2)
                                                .foregroundStyle(.teal)
                                        }
                                    }
                                    Spacer()
                                    Text(String(format: "$%.2f", item.record.earnings(defaultRate: defaultRate)))
                                        .font(.subheadline.weight(.bold))
                                        .monospacedDigit()
                                        .foregroundStyle(item.selected ? Color.green : Color.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if item.selected {
                                DatePicker(
                                    "Log under date",
                                    selection: Binding(
                                        get: { items[idx].date },
                                        set: { newDate in
                                            items[idx].date = newDate
                                            items[idx].record.dayKey = DeliveryPayLog.dayKey(for: newDate)
                                        }
                                    ),
                                    displayedComponents: .date
                                )
                                .font(.caption)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    Text(items.count > 1 ? "Days in export" : "Manifest summary")
                } footer: {
                    Text("Re-importing the same date updates that day's stop count without double-counting.")
                }
            }
            .navigationTitle("Log Delivered Stops")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let records = items.filter(\.selected).map { item -> DeliveryDayRecord in
                            var updated = item.record
                            updated.dayKey = DeliveryPayLog.dayKey(for: item.date)
                            updated.updatedAt = Date()
                            return updated
                        }
                        onSave(records)
                    }
                    .disabled(chosen.isEmpty)
                    .accessibilityIdentifier("payImport.save")
                }
            }
        }
    }
}

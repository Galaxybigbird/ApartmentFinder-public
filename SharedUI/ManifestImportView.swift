import SwiftUI
import ApartmentCore

struct ManifestImportView: View {
    let documents: [ManifestDocument]
    let sharing: Bool
    var communities: [Community] = []
    var directoryIndex: ApartmentRoutePlan.DirectoryIndex? = nil
    var rules: [ApartmentAddressRule] = []
    var payRatePerStop: Double? = nil
    var logToPayTracker: (([ManifestDocument]) throws -> Void)? = nil
    let save: (ManifestImportSubmission) throws -> Void
    let cancel: () -> Void
    var discard: (() -> Void)? = nil
    @State private var confirmingDiscard = false
    @State private var selectedID: String?
    @State private var selectedEventKeys: Set<String>?
    @State private var markDeliveredCompleted = true
    @State private var error: String?
    @State private var saved = false
    @State private var saving = false

    private var selection: ManifestDocument? { documents.first { $0.id == selectedID } }

    private func resetFilters(for document: ManifestDocument?) {
        guard let document else {
            selectedEventKeys = nil
            markDeliveredCompleted = true
            return
        }
        let summary = ManifestEventSummary.summarize(document.result.stops)
        selectedEventKeys = summary.defaultSelectedKeys
        markDeliveredCompleted = summary.hasDeliveredStops
    }

    private func stopCountText(_ stops: Int, packages: Int) -> String {
        let stopLabel = stops == 1 ? "1 stop" : "\(stops) stops"
        guard packages != stops else { return stopLabel }
        let pkgLabel = packages == 1 ? "1 package" : "\(packages) packages"
        return "\(stopLabel) · \(pkgLabel)"
    }

    private func icon(for kind: ManifestEventKind) -> (name: String, color: Color) {
        switch kind {
        case .delivered: return ("checkmark.circle.fill", .green)
        case .loaded: return ("shippingbox.fill", .teal)
        case .exception: return ("exclamationmark.triangle.fill", .orange)
        case .other: return ("tag.fill", .blue)
        case .notLoaded: return ("tray", .secondary)
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if saved {
                    ContentUnavailableView("Saved to ApartmentFinder", systemImage: "checkmark.circle",
                        description: Text("Open ApartmentFinder to see your apartment mini-routes."))
                        .accessibilityIdentifier("manifest.saved")
                } else {
                    List {
                        if documents.count > 1 {
                            Section("Choose an exported day") {
                                Text("Select the day you want to deliver. Only that manifest will be loaded.").font(.subheadline)
                                ForEach(documents) { document in
                                    let daySummary = ManifestEventSummary.summarize(document.result.stops)
                                    Button {
                                        selectedID = document.id
                                        resetFilters(for: document)
                                    } label: {
                                        HStack {
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(document.name).font(.subheadline)
                                                Text(daySubtitle(document: document, summary: daySummary)).font(.caption).foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                            if selectedID == document.id { Image(systemName: "checkmark.circle.fill") }
                                        }
                                    }.accessibilityIdentifier("manifest.file.\(document.name)")
                                }
                            }
                        }
                        if let selection {
                            let summary = ManifestEventSummary.summarize(selection.result.stops)
                            let allKeys = Set(summary.groups.map(\.key))
                            let activeKeys = sharing ? allKeys : (selectedEventKeys ?? summary.defaultSelectedKeys)
                            let filtered = selection.filtered(by: activeKeys)
                            let activeStops = filtered.document.result.stops
                            let report = filtered.report

                            Section {
                                Text(selection.name).font(.subheadline)
                                Text(sharing ? "Save this day, then open ApartmentFinder to filter statuses and start your mini-routes." :
                                        "This clears the previous manifest and its delivery progress. Your saved door pins stay.")
                                if summary.hasDeliveredStops {
                                    HStack(spacing: 10) {
                                        Image(systemName: "checkmark.seal.fill")
                                            .font(.title3)
                                            .foregroundStyle(.green)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("\(summary.deliveredUniqueStops) delivered \(summary.deliveredUniqueStops == 1 ? "stop" : "stops")")
                                                .font(.headline)
                                                .foregroundStyle(.green)
                                                .accessibilityIdentifier("manifest.delivered-count")
                                            if let rate = payRatePerStop, rate > 0 {
                                                let pay = Double(summary.deliveredUniqueStops) * rate
                                                Text(String(format: "$%.2f at $%.2f/stop", pay, rate) + (summary.deliveredPackages != summary.deliveredUniqueStops ? " · \(summary.deliveredPackages) pkgs" : ""))
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            } else if summary.deliveredPackages != summary.deliveredUniqueStops {
                                                Text("\(summary.deliveredPackages) delivered packages in manifest")
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                    }
                                    .padding(.vertical, 2)
                                }
                                if !sharing {
                                    let plan = directoryIndex.map {
                                        ApartmentRoutePlan.make(stops: activeStops, directory: $0, rules: rules)
                                    } ?? ApartmentRoutePlan.make(stops: activeStops, communities: communities, rules: rules)
                                    Text("\(plan.groups.count) apartment communities · \(plan.groups.reduce(0) { $0 + $1.stops.count }) apartment stops").font(.headline)
                                    Text("\(plan.unmatched.count) other stops to review").font(.caption).foregroundStyle(.secondary)
                                    if report.excludedStops > 0 || report.excludedPackages > 0 {
                                        Text("\(stopCountText(report.importedStops, packages: report.importedPackages)) selected · \(stopCountText(report.excludedStops, packages: report.excludedPackages)) excluded")
                                            .font(.caption)
                                            .foregroundStyle(.teal)
                                            .accessibilityIdentifier("manifest.filter-summary")
                                    } else if report.totalManifestPackages != report.totalManifestStops {
                                        Text(stopCountText(report.totalManifestStops, packages: report.totalManifestPackages))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .accessibilityIdentifier("manifest.stop-summary")
                                    }
                                    if let first = plan.groups.first {
                                        Text("First apartment: Stop \(first.firstSequenceLabel) · \(first.name)")
                                            .accessibilityIdentifier("manifest.first-apartment")
                                    }
                                } else {
                                    Text(stopCountText(summary.totalUniqueStops, packages: summary.totalPackages))
                                        .font(.headline)
                                }
                                ForEach(selection.result.warnings, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                            }

                            if summary.hasEventData {
                                Section {
                                    if !sharing && summary.hasMultipleStatuses {
                                        ScrollView(.horizontal, showsIndicators: false) {
                                            HStack(spacing: 8) {
                                                if summary.hasLoadedStops {
                                                    let loadedKeys = Set(summary.groups.filter { $0.kind == .loaded }.map(\.key))
                                                    presetChip("On van (\(summary.loadedUniqueStops))", active: activeKeys == loadedKeys) {
                                                        selectedEventKeys = loadedKeys
                                                    }
                                                }
                                                if summary.hasDeliveredStops {
                                                    let deliveredKeys = Set(summary.groups.filter { $0.kind == .delivered }.map(\.key))
                                                    presetChip("Delivered (\(summary.deliveredUniqueStops))", active: activeKeys == deliveredKeys) {
                                                        selectedEventKeys = deliveredKeys
                                                    }
                                                }
                                                if summary.hasNotLoadedStops {
                                                    let activeOnly = Set(summary.groups.filter { $0.kind != .notLoaded }.map(\.key))
                                                    if !activeOnly.isEmpty && activeOnly != allKeys {
                                                        presetChip("Exclude unloaded", active: activeKeys == activeOnly) {
                                                            selectedEventKeys = activeOnly
                                                        }
                                                    }
                                                }
                                                presetChip("All (\(summary.totalUniqueStops))", active: activeKeys == allKeys) {
                                                    selectedEventKeys = allKeys
                                                }
                                            }
                                            .padding(.vertical, 2)
                                        }
                                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                                    }

                                    ForEach(summary.groups) { group in
                                        let isIncluded = activeKeys.contains(group.key)
                                        let style = icon(for: group.kind)
                                        if sharing {
                                            eventRowContent(group: group, style: style, isIncluded: nil)
                                        } else {
                                            Button {
                                                var updated = activeKeys
                                                if updated.contains(group.key) { updated.remove(group.key) }
                                                else { updated.insert(group.key) }
                                                selectedEventKeys = updated
                                            } label: {
                                                eventRowContent(group: group, style: style, isIncluded: isIncluded)
                                            }
                                            .buttonStyle(.plain)
                                            .accessibilityIdentifier("manifest.event.\(group.key.isEmpty ? "blank" : group.key)")
                                        }
                                    }

                                    if !sharing && activeStops.contains(where: { ManifestEventKind.classify($0.lastEvent) == .delivered }) {
                                        Toggle("Mark \"Delivered\" stops as complete", isOn: $markDeliveredCompleted)
                                            .font(.subheadline)
                                            .accessibilityIdentifier("manifest.mark-delivered-complete")
                                    }
                                } header: {
                                    Text(sharing ? "Manifest status breakdown" : "Filter by Last Event status")
                                } footer: {
                                    Text(sharing
                                         ? "Counts group duplicate stop numbers so multi-package stops count once."
                                         : "Uncheck statuses that were not loaded onto your van. Multi-package stops with the same stop number count as 1 stop.")
                                }
                            }

                            if selection.result.stops.isEmpty && selection.result.errors.isEmpty {
                                Text("This exported day contains no stops. Choose another route file.").accessibilityIdentifier("manifest.empty")
                            } else if !sharing && activeStops.isEmpty && selection.result.errors.isEmpty {
                                Text("Select at least one status above to import stops.").foregroundStyle(.orange)
                            }
                            ForEach(selection.result.errors, id: \.self) { Text($0).foregroundStyle(.orange) }
                            Section {
                                if !sharing, let logToPayTracker, summary.hasDeliveredStops {
                                    Button {
                                        saving = true
                                        do {
                                            try logToPayTracker([selection])
                                        } catch { self.error = error.localizedDescription }
                                        saving = false
                                    } label: {
                                        Label("Log \(summary.deliveredUniqueStops) Delivered Stops to Pay Tracker", systemImage: "dollarsign.circle.fill")
                                            .foregroundStyle(.green)
                                    }
                                    .disabled(saving)
                                    .accessibilityIdentifier("manifest.log-pay")

                                    let deliveredDocs = documents.filter {
                                        $0.result.canImport && ManifestEventSummary.summarize($0.result.stops).hasDeliveredStops
                                    }
                                    if deliveredDocs.count > 1 {
                                        Button {
                                            saving = true
                                            do {
                                                try logToPayTracker(deliveredDocs)
                                            } catch { self.error = error.localizedDescription }
                                            saving = false
                                        } label: {
                                            Label("Log All \(deliveredDocs.count) Delivered Days to Pay Tracker", systemImage: "calendar.badge.plus")
                                                .foregroundStyle(.teal)
                                        }
                                        .disabled(saving)
                                        .accessibilityIdentifier("manifest.log-pay-all")
                                    }
                                }
                                Button(sharing ? "Save to ApartmentFinder" : "Import & Find Apartments") {
                                    saving = true
                                    do {
                                        let submission: ManifestImportSubmission
                                        if sharing {
                                            let full = selection.filtered(by: allKeys)
                                            submission = ManifestImportSubmission(document: selection, report: full.report, markDeliveredCompleted: false)
                                        } else {
                                            let payRecord = summary.hasDeliveredStops ? DeliveryPayLog.makeRecord(from: selection) : nil
                                            submission = ManifestImportSubmission(
                                                document: filtered.document,
                                                report: report,
                                                markDeliveredCompleted: markDeliveredCompleted && summary.hasDeliveredStops,
                                                payRecord: payRecord
                                            )
                                        }
                                        try save(submission)
                                        if sharing { saved = true }
                                    } catch { self.error = error.localizedDescription }
                                    saving = false
                                }
                                .disabled(!(sharing ? selection.result.canImport : filtered.document.result.canImport) || saving)
                                .accessibilityIdentifier("manifest.import")
                            }
                            if discard != nil {
                                Button("Discard shared manifest", role: .destructive) { confirmingDiscard = true }
                            }
                            DisclosureGroup("All \(activeStops.count) selected manifest stops") {
                                ForEach(activeStops.sorted { $0.sequence < $1.sequence }) { stop in
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("\(stop.sequenceLabel). \(stop.address)")
                                        if !stop.unit.isEmpty { Text("Unit \(stop.unit)").font(.subheadline) }
                                        if let event = stop.lastEvent, !event.isEmpty {
                                            Text(event).font(.caption).foregroundStyle(icon(for: ManifestEventKind.classify(event)).color)
                                        }
                                        if !stop.notes.isEmpty { Text(stop.notes).font(.caption) }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(saved ? "Ready" : "Preview manifest")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(saved ? "Done" : "Cancel", action: cancel) } }
            .confirmationDialog("Discard this shared manifest?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
                Button("Discard", role: .destructive) { discard?() }
            } message: { Text("Your active stops, pins and paths stay intact.") }
            .onAppear {
                if selectedID == nil && documents.count == 1 {
                    selectedID = documents.first?.id
                    resetFilters(for: documents.first)
                }
            }
            .alert("Could not import", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK") { error = nil }
            } message: { Text(error ?? "") }
        }
    }

    private func daySubtitle(document: ManifestDocument, summary: ManifestEventSummary) -> String {
        var parts = [stopCountText(summary.totalUniqueStops, packages: summary.totalPackages)]
        if summary.hasDeliveredStops {
            parts.append("\(summary.deliveredUniqueStops) delivered")
        }
        if !document.result.errors.isEmpty {
            parts.append("needs attention")
        }
        return parts.joined(separator: " · ")
    }

    private func presetChip(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(active ? Color.teal : Color.secondary.opacity(0.16), in: Capsule())
            .foregroundStyle(active ? Color.black : Color.primary)
            .buttonStyle(.plain)
    }

    private func eventRowContent(group: ManifestEventGroup, style: (name: String, color: Color), isIncluded: Bool?) -> some View {
        HStack(spacing: 12) {
            if let isIncluded {
                Image(systemName: isIncluded ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isIncluded ? Color.teal : Color.secondary)
                    .font(.title3)
            } else {
                Image(systemName: style.name)
                    .foregroundStyle(style.color)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(group.label)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(isIncluded == false ? Color.secondary : Color.primary)
                if group.label.lowercased() != group.kind.title.lowercased() {
                    Text(group.kind.title)
                        .font(.caption2)
                        .foregroundStyle(style.color)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(group.uniqueStopCount) \(group.uniqueStopCount == 1 ? "stop" : "stops")")
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(isIncluded == false ? Color.secondary : Color.primary)
                if group.packageCount != group.uniqueStopCount {
                    Text("\(group.packageCount) pkgs")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        }
        .contentShape(Rectangle())
    }
}

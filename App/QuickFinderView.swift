import SwiftUI
import ApartmentCore

/// Keep the map out of the typing path. The only input to a lookup is a
/// snapshot of the query and catalog revisions, never the GPS or map camera.
struct QuickFinderView: View {
    @ObservedObject var store: AppStore
    let location: LocationService
    let navigation: LocalNavigation
    @Binding var offline: Bool
    @Binding var recentPins: [Place]
    @Environment(\.dismiss) private var dismiss
    private enum Field { case propertyName, unit }
    @FocusState private var focus: Field?
    @State private var address = ""
    @State private var unit = ""
    @State private var selectedID: String?
    @State private var personalRevision: UInt64 = 0
    @State private var result: Result?
    @State private var pendingSubmit: Request?
    @State private var browsing = false
    @State private var showingTools = false
    @State private var showingUpdates = false
    @State private var preview: [Place] = []
    @State private var showingPreview = false
    @State private var addingUnit = false
    @State private var didFocus = false

    private struct Request: Equatable, Sendable {
        let address: String
        let unit: String
        let selectedID: String?
        let pack: UInt64
        let catalog: UInt64
        let personal: UInt64
    }
    private struct Result {
        let request: Request
        let query: QuickFinder
        let units: QuickFinder.Units
    }
    private var request: Request {
        Request(address: address, unit: unit, selectedID: selectedID,
                pack: store.packRevision, catalog: store.publicCatalogDataRevision, personal: personalRevision)
    }
    private var current: Result? { result?.request == request ? result : nil }
    private var selected: Community? { store.community(id: selectedID) }
    private var idle: Bool { selectedID == nil && address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // UIKit can keep the underlying text fields in the accessibility
                // tree while the cover is on screen. Keep the query in state
                // and present only one set of editable fields at a time.
                if showingTools {
                    Color(.systemGroupedBackground)
                } else {
                    searchFields.padding(.horizontal, 16).padding(.vertical, 10)
                    List {
                        if idle {
                            shortcuts
                        } else if let current {
                            matches(current)
                        } else {
                            ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
                        }
                    }
                    .listStyle(.insetGrouped)
                    .contentMargins(.top, 0, for: .scrollContent)
                    .scrollDismissesKeyboard(.interactively)
                    .accessibilityIdentifier("finder.results")
                }
            }
            .background(Color(.systemGroupedBackground))
            .accessibilityHidden(showingTools || showingUpdates || browsing || showingPreview)
            .navigationTitle(addingUnit ? "Add a unit" : "Find a unit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .navigationDestination(isPresented: $showingPreview) {
                if let only = preview.first, preview.count == 1, only.unit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    addressPreview(only)
                } else if !preview.isEmpty {
                    QuickFinderMapView(store: store, location: location, navigation: navigation, offline: $offline,
                                       places: $preview, addUnit: addUnit, remember: remember, done: { dismiss() })
                }
            }
            .sheet(isPresented: $browsing) {
                CommunityPicker(store: store) { community in
                    choose(community, property: "", proposedUnit: unit)
                }
            }
            .sheet(isPresented: $showingUpdates) { PublicCatalogUpdatesView(store: store) }
            .fullScreenCover(isPresented: $showingTools) {
                FinderView(store: store, location: location, navigation: navigation, offline: $offline,
                           initialCommunity: selected ?? singleProperty,
                           initialUnit: current?.query.unit ?? unit)
            }
            .onAppear {
                if !didFocus {
                    didFocus = true
                    focus = .propertyName
                } else if addingUnit { focus = .unit }
            }
            .task(id: request) { [request] in await search(request) }
            .onChange(of: request) { _, new in if pendingSubmit != new { pendingSubmit = nil } }
            .onChange(of: store.personal.places) { _, _ in
                personalRevision &+= 1
                refreshPreview()
            }
            .onChange(of: store.packRevision) { _, _ in refreshPreview() }
            .onChange(of: store.publicCatalogDataRevision) { _, _ in refreshPreview() }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            if addingUnit {
                Button("Cancel") { addingUnit = false; focus = nil; showingPreview = true }
                    .accessibilityIdentifier("finder.cancelAdd")
            } else {
                Button("Done") { dismiss() }.accessibilityIdentifier("finder.close")
            }
        }
        if !addingUnit {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Browse apartments", systemImage: "building.2") { focus = nil; browsing = true }
                    Button("Map tools", systemImage: "map") { focus = nil; showingTools = true }
                        .accessibilityIdentifier("finder.tools")
                    Button("Pin data", systemImage: "arrow.triangle.2.circlepath") { focus = nil; showingUpdates = true }
                } label: {
                    Label("More options", systemImage: "ellipsis.circle")
                }
                .accessibilityIdentifier("finder.more")
            }
        }
    }

    private var searchFields: some View {
        VStack(spacing: 1) {
            if let selected {
                HStack(spacing: 12) {
                    Image(systemName: "building.2.fill").foregroundStyle(.teal).frame(width: 22)
                    propertyLabel(selected, query: current?.query)
                    Spacer(minLength: 0)
                    if !addingUnit {
                        Button("Change") { changeProperty() }
                            .font(.subheadline.weight(.medium)).frame(minHeight: 44)
                            .accessibilityIdentifier("finder.change")
                    }
                }.padding(.vertical, 7)
            } else {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).frame(width: 22)
                    TextField("Apartment name or address", text: $address)
                        .accessibilityIdentifier("finder.quick.address")
                        .autocorrectionDisabled().textInputAutocapitalization(.words)
                        .focused($focus, equals: .propertyName)
                        .submitLabel(.search).onSubmit(submit)
                        .frame(minHeight: 48)
                    if !address.isEmpty {
                        clearButton("Clear apartment", id: "finder.clearAddress") {
                            address = ""; focus = .propertyName
                        }
                    }
                }
            }
            Divider()
            HStack(spacing: 10) {
                Image(systemName: "number").foregroundStyle(.secondary).frame(width: 22)
                TextField("Unit", text: $unit)
                    .accessibilityIdentifier("finder.quick.unit")
                    .keyboardType(.numbersAndPunctuation).autocorrectionDisabled()
                    .textInputAutocapitalization(.characters)
                    .focused($focus, equals: .unit)
                    .submitLabel(.search).onSubmit(submit)
                    .frame(minHeight: 48)
                if !unit.isEmpty {
                    clearButton("Clear unit", id: "finder.clearUnit") { unit = ""; focus = .unit }
                }
                Button(action: submit) {
                    Image(systemName: "arrow.right").font(.headline.bold())
                        .foregroundStyle(.white).frame(width: 48, height: 38)
                        .background(Color(red: 0.0, green: 0.43, blue: 0.42), in: Capsule())
                        .frame(minHeight: 46).contentShape(Rectangle())
                }
                .accessibilityLabel("Find unit").accessibilityIdentifier("finder.quick.search")
            }
        }
        .padding(.leading, 15).padding(.trailing, 8).padding(.vertical, 3)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    private func clearButton(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(title).accessibilityIdentifier(id)
    }

    private func propertyLabel(_ community: Community, query: QuickFinder?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(community.name).font(.headline).foregroundStyle(.primary)
            Text([query?.displayAddress(for: community) ?? community.address, community.zip].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.subheadline).foregroundStyle(.secondary)
        }.fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var shortcuts: some View {
        let typed = LocalSearch.normalized(unit)
        let choices = QuickFinder.routeChoices(in: store.apartmentPlan.groups, unit: unit)
        if typed.isEmpty && !recentPins.isEmpty {
            Section {
                ForEach(recentPins) { pin in
                    Button { open(pin) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Unit \(pin.unit) · \(store.community(id: pin.communityID)?.name ?? pin.address)")
                                    .font(.subheadline.weight(.semibold)).lineLimit(2)
                                Text(pin.address).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("finder.recent.\(pin.id)")
                }
            } header: {
                HStack {
                    Text("Recent")
                    Spacer()
                    Button("Clear") { recentPins.removeAll() }
                        .accessibilityLabel("Clear recent searches")
                        .accessibilityIdentifier("finder.clearHistory")
                        .frame(minHeight: 44)
                }
            }
        }
        if !choices.isEmpty {
            Section("On your route") {
                ForEach(choices) { choice in
                    NavigationLink {
                        ApartmentMiniRouteView(store: store, location: location, groupID: choice.groupID,
                                               startActive: true, initialStopID: choice.stopID)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                                .foregroundStyle(.teal)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(choice.name).font(.headline)
                                Text(choice.address).font(.subheadline).foregroundStyle(.secondary)
                                if !choice.detail.isEmpty {
                                    Text(choice.detail).font(.caption.weight(.medium)).monospacedDigit()
                                }
                            }
                        }.padding(.vertical, 3)
                    }
                    .accessibilityIdentifier("finder.route.\(choice.id)")
                }
            }
        }
        Section {
            Button {
                focus = nil
                browsing = true
            } label: {
                Label("Browse apartments", systemImage: "building.2")
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }.accessibilityIdentifier("finder.browse")
        } footer: {
            if choices.isEmpty && (recentPins.isEmpty || !typed.isEmpty) {
                Text(typed.isEmpty ? "Try “Tuscano 2066” or paste a full address." : "Enter an apartment name or street above.")
                    .font(.subheadline)
            }
        }
    }

    @ViewBuilder private func noResult(_ title: String, _ hint: String) -> some View {
        if store.catalogIndexingPending || store.catalogRefreshPending {
            HStack(spacing: 12) {
                ProgressView()
                Text("Loading more pins…").font(.subheadline)
            }
            .frame(minHeight: 48)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("finder.loading")
        } else {
            message(title, hint)
        }
    }

    @ViewBuilder private func matches(_ result: Result) -> some View {
        let query = result.query
        let rows = result.units.rows
        if query.conflict {
            message("Two different units", "Clear one unit number to continue.")
        } else if query.communities.isEmpty {
            noResult("No apartment found", "Try a shorter name or a street number.")
        } else {
            if !rows.isEmpty {
                if !result.units.exact.isEmpty {
                    Section {
                        unitButtons(result.units.exact, result: result)
                    } header: {
                        if result.units.exact.count > 1 { Text("Choose a location") }
                    }
                }
                if !result.units.labelSuggestions.isEmpty {
                    Section("Check the unit label") {
                        unitButtons(result.units.labelSuggestions, result: result)
                    }
                }
                if !result.units.prefixes.isEmpty {
                    Section {
                        unitButtons(result.units.prefixes, result: result)
                    } header: {
                        if !query.unit.isEmpty { Text("Units starting with \(query.unit)") }
                    }
                }
            } else if !addingUnit && !result.units.addressPins.isEmpty {
                addressRows(result)
            } else if !query.loadIDs.isEmpty {
                if query.unit.isEmpty {
                    noResult("No units mapped", "Use Map tools to add a pin.")
                } else {
                    noResult("Unit \(query.unit) not found", "Check the unit or try another apartment.")
                }
            }
            if selectedID == nil && ((rows.isEmpty && result.units.addressPins.isEmpty) || query.communities.count > 1) {
                Section {
                    ForEach(query.communities) { community in
                        Button {
                            guard result.request == request else { return }
                            choose(community, property: query.property, proposedUnit: query.unit)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "building.2").foregroundStyle(.teal)
                                propertyLabel(community, query: query)
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                            }.padding(.vertical, 5).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityIdentifier("finder.site.\(community.id)")
                    }
                } header: {
                    if !query.unit.isEmpty && query.loadIDs.isEmpty { Text("Choose an apartment") }
                }
            }
        }
    }

    private func addressRows(_ result: Result) -> some View {
        Section {
            ForEach(result.units.addressPins) { place in
                Button {
                    guard request == result.request, !addingUnit else { return }
                    // An address can be inspected, never added to a route,
                    // saved as a recent unit or linked to a manifest stop.
                    pendingSubmit = nil
                    focus = nil
                    preview = [place]
                    showingPreview = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "mappin.circle").font(.title2).foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(place.address).font(.headline)
                            Text("Show address pin").font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                    }.padding(.vertical, 4).frame(minHeight: 48).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("finder.addressPin.\(place.id)")
            }
        } header: {
            Text(result.query.unit.isEmpty ? "Address pins only" : "Unit \(result.query.unit) isn’t mapped")
        }
    }

    private func addressPreview(_ place: Place) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            FinderPinMap(places: [place], selected: place, location: location, select: { _ in })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("finder.address.map")
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Text(place.address).font(.headline)
                if let site = store.community(id: place.communityID) {
                    Text(site.name).font(.subheadline)
                }
                Label("Address only · Check the entrance", systemImage: "mappin.and.ellipse")
                    .font(.caption.weight(.semibold))
                if !place.notes.isEmpty {
                    Text(place.notes).font(.footnote).foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            }.padding()
        }
        .navigationTitle("Address pin")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }.accessibilityIdentifier("finder.address.done")
            }
        }
    }

    private func unitButtons(_ places: [Place], result: Result) -> some View {
        ForEach(places) { place in
            Button {
                guard result.request == request else { return }
                open(place)
            } label: {
                unitRow(place, showProperty: selectedID == nil, peers: places)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("finder.quick.result.\(place.id)")
        }
    }

    private func unitRow(_ place: Place, showProperty: Bool, peers: [Place]) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "mappin.circle.fill").font(.title2)
                .foregroundStyle(place.isCheckedFinderDoor ? Color.teal : Color.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text(place.finderUnitTitle).font(.headline).monospacedDigit()
                if showProperty, let site = store.community(id: place.communityID) {
                    Text(site.name).font(.subheadline)
                }
                if showProperty || place.address != selected.map({ current?.query.displayAddress(for: $0) ?? $0.address }) {
                    Text(place.address).font(.subheadline).foregroundStyle(.secondary)
                }
                if place.identityUncertain == true {
                    let caption = place.finderAlternate(in: peers).map { place.finderChoiceCaption(comparedWith: $0) }
                    Text(caption ?? place.finderEvidenceTitle)
                        .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
        }.padding(.vertical, 4).frame(minHeight: 48).contentShape(Rectangle())
    }

    private func message(_ title: String, _ hint: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            Text(hint).font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(.vertical, 5).accessibilityIdentifier("finder.message")
    }

    private var singleProperty: Community? {
        guard let sites = current?.query.communities, sites.count == 1 else { return nil }
        return sites.first
    }

    @MainActor private func search(_ input: Request) async {
        guard !idle else { result = nil; pendingSubmit = nil; return }
        let index = store.finderIndex
        // Yield once so a burst of changes, including a paste or Clear, can cancel stale work.
        await Task.yield()
        guard !Task.isCancelled, input == request else { return }
        let query = await Task.detached(priority: .userInitiated) {
            QuickFinder(address: input.address, unit: input.unit, selectedID: input.selectedID, index: index)
        }.value
        guard !Task.isCancelled, input == request else { return }
        let places = query.loadIDs.flatMap { store.places(in: $0) }
        let units = await Task.detached(priority: .userInitiated) { query.units(in: places) }.value
        guard !Task.isCancelled, input == request else { return }
        let updated = Result(request: input, query: query, units: units)
        result = updated
        if pendingSubmit == input { submit() }
    }

    private func submit() {
        guard !idle else { focus = .propertyName; return }
        guard let current else { pendingSubmit = request; return }
        pendingSubmit = nil
        if let place = current.units.direct {
            open(place)
        } else if !current.query.conflict, current.query.unit.isEmpty, let site = singleProperty {
            choose(site, property: current.query.property, proposedUnit: "")
        } else {
            // Keep every candidate visible when multiple locations share a number.
            focus = nil
        }
    }

    private func choose(_ site: Community, property: String, proposedUnit: String) {
        pendingSubmit = nil
        address = property
        selectedID = site.id
        unit = proposedUnit
        if proposedUnit.isEmpty {
            focus = .unit
        } else {
            // They already supplied the unit and explicitly chose the site.
            // Apply the same exact-match safety rules as the Search key.
            focus = nil
            pendingSubmit = request
        }
    }

    private func changeProperty() {
        selectedID = nil
        pendingSubmit = nil
        address = ""
        focus = .propertyName
    }

    private func remember(_ place: Place) {
        let alternateID = place.finderAlternate(in: store.places(in: place.communityID))?.id
        recentPins = [place] + Array(recentPins.filter { $0.id != place.id && $0.id != alternateID }.prefix(2))
    }

    private func open(_ place: Place) {
        pendingSubmit = nil
        focus = nil
        remember(place)
        if addingUnit && preview.first?.communityID == place.communityID {
            if let alternate = place.finderAlternate(in: store.places(in: place.communityID)),
               let slot = preview.firstIndex(where: { $0.id == alternate.id }) {
                preview[slot] = place
            } else if !preview.contains(where: { $0.id == place.id }) {
                preview.append(place)
            }
        } else {
            preview = [place]
        }
        addingUnit = false
        showingPreview = true
    }

    private func addUnit() {
        guard let place = preview.first else { return }
        selectedID = place.communityID
        address = ""; unit = ""
        addingUnit = true
        showingPreview = false
    }

    private func refreshPreview() {
        pendingSubmit = nil
        if selectedID != nil && selected == nil { changeProperty() }
        guard !preview.isEmpty else { return }
        let fresh = preview.compactMap { store.place(id: $0.id) }
        // An ID may have been removed, moved or reassigned by a new pack.
        guard fresh == preview else {
            showingPreview = false
            addingUnit = false
            preview = []
            return
        }
    }
}

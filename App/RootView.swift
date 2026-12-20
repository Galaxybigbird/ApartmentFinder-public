import SwiftUI
import MapKit
import UniformTypeIdentifiers
import ApartmentCore

@MainActor
struct RootView: View {
    @ObservedObject var store: AppStore
    let location: LocationService
    @StateObject private var imports = ManifestImportCoordinator()
    @StateObject private var finderNavigation = LocalNavigation()
    @StateObject private var shiftTracker = ShiftTrackingCoordinator()
    @AppStorage("offlineMap") private var offline = true
    @State private var selectedTab = RootTab.apartments
    @State private var importingPack = false
    @State private var showingFinder = false
    // Session-only history. Never write unit lookups to disk or the public catalog.
    @State private var recentFinderPins: [Place] = []
    @Environment(\.scenePhase) private var scenePhase
    private enum RootTab: Hashable { case apartments, tracker }
    var body: some View {
        // Allocate banner space outside navigation bars, keeping their controls reachable.
        VStack(spacing: 0) {
            if store.catalogIndexingPending {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Preparing offline pin index…").font(.subheadline)
                }.padding(10).frame(maxWidth: .infinity).background(.regularMaterial)
            } else if store.requiresPrivatePack {
                VStack(spacing: 6) {
                    Text("Private map data is not installed.").font(.subheadline)
                    Button("Import private map pack", systemImage: "folder") { importingPack = true }
                        .disabled(store.privatePackImportPending || location.recordingNeedsFinish)
                    if location.recordingNeedsFinish { Text("Save the recorded path section before importing a map pack.").font(.caption) }
                    if store.privatePackImportPending { ProgressView("Importing map pack…") }
                }.padding().frame(maxWidth: .infinity).background(.regularMaterial)
                #if DEBUG
                .modifier(SyntheticBannerHitTestProbe())
                #endif
            }
            // Stable slots retain both navigation stacks and maps when the banner disappears.
            TabView(selection: $selectedTab) {
                ApartmentRoutesView(store: store, imports: imports, location: location, onOpenFinder: { showingFinder = true })
                    .tabItem { Label("Apartments", systemImage: "building.2") }
                    .tag(RootTab.apartments)
                PayTrackerView(store: store, imports: imports, shiftTracker: shiftTracker, location: location)
                    .tabItem { Label("Stops & Pay", systemImage: "dollarsign.circle.fill") }
                    .tag(RootTab.tracker)
            }
            .disabled(store.privatePackImportPending)
        }
        .fileImporter(isPresented: $importingPack, allowedContentTypes: [.folder]) { result in
            importSelectedPrivatePack(result, into: store, location: location)
        }
        .onOpenURL { url in imports.open(url, addresses: store.knownApartmentAddresses) }
        .task {
            shiftTracker.bind(store: store, location: location)
            imports.refresh(store: store)
        }
        .task(id: scenePhase) { await checkPublicCatalogWhileActive() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                imports.refresh(store: store)
                shiftTracker.refreshAutoTrackingState()
            }
        }
        .onChange(of: store.personal.activeManifest?.id) { _, _ in
            shiftTracker.syncWithActiveManifest(autoGeocode: true)
        }
        .onChange(of: store.publicCatalogDataRevision) { _, _ in
            recentFinderPins.removeAll()
            shiftTracker.syncWithActiveManifest(autoGeocode: false)
        }
        .onChange(of: store.packRevision) { _, _ in
            recentFinderPins.removeAll()
            finderNavigation.clearPreview()
            location.endNavigation()
        }
        .onChange(of: store.personal.places) { _, _ in recentFinderPins.removeAll() }
        .onChange(of: imports.error) { _, message in if let message { store.errorMessage = message; imports.error = nil } }
        #if DEBUG
        .onAppear { SyntheticUIDiagnostics.rootAppeared(store: store, imports: imports, phase: scenePhase) }
        .onChange(of: scenePhase) { _, phase in SyntheticUIDiagnostics.sceneChanged(phase, store: store, imports: imports) }
        .onChange(of: importingPack) { _, requested in SyntheticUIDiagnostics.packPickerChanged(requested) }
        #endif
        .sheet(isPresented: $showingFinder) {
            QuickFinderView(store: store, location: location, navigation: finderNavigation,
                            offline: $offline, recentPins: $recentFinderPins)
        }
        .sheet(item: $imports.request) { request in
            ManifestImportView(
                documents: request.documents,
                sharing: false,
                communities: store.communities,
                directoryIndex: store.directoryIndex,
                rules: PersonalCommunityDirectory.preservingRules(
                    places: store.personal.places,
                    rules: store.personal.apartmentRules,
                    communities: store.communities
                ),
                payRatePerStop: store.personal.paySettings.ratePerStop,
                logToPayTracker: { docs in
                    try imports.logToPayTracker(docs, store: store)
                    selectedTab = .tracker
                },
                save: { submission in
                    try imports.commit(
                        submission.document,
                        store: store,
                        preserveDeliveredCompletion: submission.markDeliveredCompleted,
                        report: submission.report,
                        payRecord: submission.payRecord
                    )
                },
                cancel: { imports.cancel() },
                discard: request.shared == nil ? nil : { imports.discardPending() }
            )
            #if DEBUG
            .onAppear { SyntheticUIDiagnostics.manifestSheetAppeared() }
            #endif
        }
        .alert("ApartmentFinder",isPresented: Binding(get: { store.errorMessage != nil },set: { if !$0 { store.errorMessage = nil } })) {
            Button("OK") { store.errorMessage = nil }
        } message: { Text(store.errorMessage ?? "") }
    }
    private func checkPublicCatalogWhileActive() async {
        // Acceptance fixtures use controlled manual refreshes and never contact the live feed.
        guard scenePhase == .active, !ProcessInfo.processInfo.arguments.contains("--uitesting") else { return }
        while !Task.isCancelled {
            await store.refreshPublicCatalogIfDue()
            do { try await Task.sleep(for: .seconds(300)) }
            catch { return }
        }
    }
}

struct FinderView: View {
    @ObservedObject var store: AppStore
    let location: LocationService
    @ObservedObject var navigation: LocalNavigation
    @Binding var offline: Bool
    var initialPlace: Place? = nil
    var initialCommunity: Community? = nil
    var initialUnit = ""
    @Environment(\.dismiss) private var dismiss
    @State private var initialized = false
    @State private var appliedPackRevision: UInt64 = 0
    @State private var appliedPublicDataRevision: UInt64 = 0
    @State private var appliedPublicPaths: [PathSegment] = []
    @State private var selectedApproach: Place?
    @State private var communityID: String?
    @State private var address = ""
    @State private var unit = ""
    @State private var building = ""
    @State private var matches: [Place] = []
    @State private var searched = false
    @State private var selected: Place?
    @State private var communityPicker = false
    #if DEBUG && targetEnvironment(simulator)
    @State private var pickerTraceStages: [SyntheticCommunityPickerStage] = []
    @State private var pickerTraceOwnsPresentation = false
    #endif
    @State private var pinEditor: Place?
    @State private var pathEditor: PathSegment?
    @State private var routeDestination: Place?
    @State private var publicDestination: Place?
    @State private var onlineLookup = false
    @State private var publicCatalogUpdates = false
    private enum RevealTarget: Hashable { case search, results, selectedLocation }
    private struct RevealRequest: Equatable {
        let id = UUID()
        let target: RevealTarget
    }
    @State private var revealRequest: RevealRequest?
    private enum SearchField: String, Hashable { case address, unit, building }
    @FocusState private var focusedField: SearchField?
    private var community: Community? {
        store.finderCommunity(for: selected, communityID: communityID)
    }
    private var communityPlaces: [Place] {
        store.finderPlaces(for: community, communityID: communityID)
    }
    private var communityPaths: [PathSegment] {
        if let community, let owner = store.community(id: communityID) {
            let targetKey = LocalSearch.addressKey(community.address)
            if !owner.matchingAddresses.contains(where: { LocalSearch.addressKey($0) == targetKey }) { return [] }
        }
        return store.paths(in: communityID)
    }
    var body: some View {
        NavigationStack {
            ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Find the right entrance").font(.title2.bold())
                            Text("Your saved apartment maps").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "location.fill").font(.title2).foregroundStyle(.mint)
                    }
                    searchCard.id(RevealTarget.search)
                    Button { communityPicker = true } label: {
                        HStack {
                            Image(systemName: "building.2")
                            Text(community?.name ?? "Choose a community").fontWeight(.semibold)
                            Spacer(); Image(systemName: "chevron.down").font(.caption)
                        }.padding(12).background(.teal.opacity(0.15),in: RoundedRectangle(cornerRadius: 14))
                    }
                    .accessibilityIdentifier("finder.community")
                    #if DEBUG && targetEnvironment(simulator)
                    .modifier(SyntheticCommunityPickerTraceValue(value: pickerTraceValue))
                    #endif
                    if let community {
                        DigitalLockerStatusView(evidence: community.digitalLocker, sources: store.pack?.catalog.sources ?? [])
                        CommunityMap(places: communityPlaces,paths: communityPaths,route: navigation.route?.coordinates ?? [],
                                     focus: selected?.coordinate ?? community.coordinate,selectedID: selected?.id,offline: offline,digitalLocker: community.digitalLocker,
                                     onSelect: { id in
                                         if let place = communityPlaces.first(where: { $0.id == id }) { select(place) }
                                     }, liveLocation: location)
                            .frame(height: 320).clipShape(RoundedRectangle(cornerRadius: 20))
                            .automaticMapLocation(location)
                            .accessibilityIdentifier("finder.map")
                        HStack {
                            FinderLocationStatus(location: location)
                            Spacer()
                            Button { location.start() } label: { Image(systemName: "location.circle").font(.title2) }.accessibilityLabel("Start GPS")
                            Toggle("Local map",isOn: $offline).font(.caption).fixedSize()
                        }
                        if navigation.route != nil {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(navigation.instruction).font(.headline)
                                HStack {
                                    Text("\(Int(navigation.remaining)) m remaining").monospacedDigit()
                                    Spacer()
                                    Button("Stop") { navigation.clearPreview(); location.stop() }
                                }
                            }.padding().background(.teal.opacity(0.2),in: RoundedRectangle(cornerRadius: 16))
                        }
                        if let selected { detail(selected).id(RevealTarget.selectedLocation) }
                        HStack {
                            Button("Add a pin",systemImage: "mappin.and.ellipse") {
                                guard let coordinate = location.fix.flatMap({ $0.usable(at: .now) ? $0.coordinate : nil }) ?? selected?.coordinate ?? communityPlaces.first?.coordinate ?? community.coordinate else {
                                    store.errorMessage = "Start GPS at this community to place the first pin."; return
                                }
                                pinEditor = Place(communityID: community.id,address: community.address,unit: unit,kind: .unitPosition,verification: .sourceMapped,coordinate: coordinate)
                            }
                            .accessibilityIdentifier("finder.addPin")
                            Spacer()
                            Button(location.recordingNeedsFinish ? "Finish / save section" : "Record path",systemImage: location.recordingNeedsFinish ? "stop.circle.fill" : "record.circle") {
                                if location.recordingNeedsFinish {
                                    location.finishRecording()
                                    guard location.recorded.count >= 2 else { store.errorMessage = "The path needs at least two reliable GPS positions."; return }
                                    pathEditor = PathSegment(communityID: community.id,fromNode: UUID().uuidString,toNode: UUID().uuidString,coordinates: location.recorded)
                                } else { navigation.clearPreview(); location.startRecording() }
                            }
                        }.font(.subheadline)
                        if location.recording {
                            Text("Recording \(location.recorded.count) GPS points. Review the path and its gates before confirming it.").font(.caption).foregroundStyle(.orange)
                        }
                        if location.recordingNeedsFinish, let interruption = location.recordingInterruption {
                            Text(interruption).font(.caption).foregroundStyle(.orange)
                        }
                    }
                    if searched {
                        Text(matches.isEmpty ? "No saved match" : "\(matches.count) saved match\(matches.count == 1 ? "" : "es")").font(.headline).accessibilityIdentifier("finder.matchCount")
                            .id(RevealTarget.results)
                        if matches.isEmpty {
                            Text("Check the street address and unit. This community may still need mapping; add a pin after visiting.").foregroundStyle(.secondary)
                            #if DEBUG
                            Button("Optional online street-address lookup") { onlineLookup = true }.font(.subheadline)
                                .accessibilityIdentifier("finder.onlineLookup")
                            #else
                            if ServiceConfiguration.ready && !ServiceConfiguration.value("GeocodingProxyURL").isEmpty {
                                Button("Optional online street-address lookup") { onlineLookup = true }.font(.subheadline)
                                    .accessibilityIdentifier("finder.onlineLookup")
                            }
                            #endif
                        }
                        if matches.count > 1 { Text("Choose the matching building and floor. Repeated unit numbers remain separate.").font(.caption).foregroundStyle(.secondary) }
                        ForEach(matches.prefix(100)) { place in
                            Button { select(place) } label: { PlaceRow(place: place) }.buttonStyle(.plain)
                                .accessibilityIdentifier("finder.result.\(place.id)")
                        }
                        if matches.count > 100 { Text("Add a unit or building to narrow these results.").font(.caption) }
                    }
                }.padding()
            }.background(Color(.systemGroupedBackground))
                .accessibilityIdentifier("finder.page")
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: revealRequest) { _, request in
                    guard let request else { return }
                    withAnimation { scroll.scrollTo(request.target, anchor: .top) }
                }
            }
            .navigationTitle("Map tools").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") { dismiss() }.accessibilityIdentifier("finder.tools.close")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Pin data", systemImage: "arrow.triangle.2.circlepath") { publicCatalogUpdates = true }
                        .labelStyle(.iconOnly)
                        .accessibilityIdentifier("finder.tools.pinData")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Edit search", systemImage: "magnifyingglass") {
                        focusedField = nil
                        revealRequest = RevealRequest(target: .search)
                    }
                    .labelStyle(.iconOnly)
                    .accessibilityIdentifier("finder.editSearch")
                }
            }
            .sheet(isPresented: $communityPicker) {
                CommunityPicker(store: store) { community in
                    communityID = community.id; address = community.address; selected = nil; searched = false
                    #if DEBUG && targetEnvironment(simulator)
                    if community.id == "tuscano" {
                        recordPickerStage(communityID == "tuscano" && address == "7255 W Sunset Rd"
                                          ? .finderTargetAssigned : .finderAssignmentMismatch)
                        recordPickerStage(.clearPreviewEntered)
                    }
                    #endif
                    navigation.clearPreview()
                    #if DEBUG && targetEnvironment(simulator)
                    if community.id == "tuscano" { recordPickerStage(.clearPreviewReturned) }
                    #endif
                }
                #if DEBUG && targetEnvironment(simulator)
                .observingSelection { stage, community in
                    guard community.id == "tuscano" else { return }
                    recordPickerStage(stage)
                }
                .onAppear { beginPickerObservation() }
                .onDisappear { endPickerObservation() }
                #endif
            }
            .sheet(item: $pinEditor) { PinEditor(store: store,location: location,place: $0,offline: offline) }
            .sheet(item: $pathEditor) { PathEditor(store: store,location: location,path: $0,offline: offline) }
            .sheet(item: $routeDestination) { LocalRoutePlanner(store: store,location: location,navigation: navigation,destination: $0) }
            .fullScreenCover(item: $publicDestination) { PublicRoadView(destination: $0,store: store) }
            .sheet(isPresented: $onlineLookup) { OnlineLookup(store: store,address: address) }
            .sheet(isPresented: $publicCatalogUpdates) { PublicCatalogUpdatesView(store: store) }
            .onAppear {
                if !initialized {
                    initialized = true
                    appliedPackRevision = store.packRevision
                    appliedPublicDataRevision = store.publicCatalogDataRevision
                    communityID = initialPlace?.communityID ?? initialCommunity?.id
                    address = initialPlace?.address ?? initialCommunity?.address ?? ""
                    unit = initialPlace?.unit ?? initialUnit
                    building = initialPlace?.building ?? ""
                    selected = initialPlace
                }
                if appliedPackRevision != store.packRevision { refreshAfterPackReplacement() }
                if appliedPublicDataRevision != store.publicCatalogDataRevision { refreshAfterPublicCatalogUpdate() }
                else { rememberPublicNavigationInputs() }
            }
            .onChange(of: store.packRevision) { _, _ in refreshAfterPackReplacement() }
            .onChange(of: store.publicCatalogDataRevision) { _, _ in refreshAfterPublicCatalogUpdate() }
            .onChange(of: selected?.id) { _,_ in navigation.clearPreview(); rememberPublicNavigationInputs() }
            .onChange(of: store.personal.places) { _,_ in
                let selectedID = selected?.id
                if searched { refreshMatches() }
                if let selectedID {
                    selected = store.place(id: selectedID)
                    if let selected { communityID = selected.communityID }
                }
                // Moving a pin can invalidate its graph connection; an old route must not stay active.
                navigation.clearPreview()
                rememberPublicNavigationInputs()
            }
            .onChange(of: store.personal.paths) { _,_ in navigation.clearPreview(); rememberPublicNavigationInputs() }
        }
    }
    #if DEBUG && targetEnvironment(simulator)
    private var pickerTraceValue: String {
        "PickerTraceV1:" + pickerTraceStages.map(\.rawValue).joined(separator: ",")
    }
    private func beginPickerObservation() {
        guard SyntheticCommunityPickerObservation.enabled, !pickerTraceOwnsPresentation else { return }
        pickerTraceOwnsPresentation = true
        pickerTraceStages = pickerTraceStages.isEmpty ? [.armed] : [.mirrorUnavailable]
    }
    private func recordPickerStage(_ stage: SyntheticCommunityPickerStage) {
        guard SyntheticCommunityPickerObservation.enabled else { return }
        guard pickerTraceOwnsPresentation, pickerTraceStages.first == .armed,
              !pickerTraceStages.contains(stage), pickerTraceStages.count < 8 else {
            pickerTraceStages = [.mirrorUnavailable]
            return
        }
        pickerTraceStages.append(stage)
    }
    private func endPickerObservation() {
        guard SyntheticCommunityPickerObservation.enabled, pickerTraceOwnsPresentation else { return }
        recordPickerStage(.sheetDisappeared)
        pickerTraceOwnsPresentation = false
    }
    #endif
    private func refreshAfterPublicCatalogUpdate() {
        let previousSelection = selected
        let currentSelection = previousSelection.flatMap { previous in store.place(id: previous.id) }
        let currentApproach = currentSelection?.approachID.flatMap { id in store.place(id: id) }
        let targetChanged = !sameNavigationTarget(previousSelection, currentSelection) ||
            !sameNavigationTarget(selectedApproach, currentApproach)
        let usedPathChanged = navigation.route?.edgeIDs.contains { id in
            !sameNavigationPath(appliedPublicPaths.first { $0.id == id }, store.paths.first { $0.id == id })
        } ?? false

        // Rebuild results without rerunning selection or replacing the owner's query.
        if searched { matches = store.search(address: address, unit: unit, building: building) }
        selected = currentSelection
        if let selected { communityID = selected.communityID }
        else if store.community(id: communityID) == nil { communityID = nil }

        if targetChanged || usedPathChanged {
            let wasNavigating = navigation.active
            navigation.clearPreview()
            if wasNavigating { location.endNavigation() }
            routeDestination = nil
            if targetChanged { publicDestination = nil }
        }
        appliedPublicDataRevision = store.publicCatalogDataRevision
        rememberPublicNavigationInputs()
    }
    private func rememberPublicNavigationInputs() {
        appliedPublicPaths = store.paths
        selectedApproach = selected?.approachID.flatMap { id in store.place(id: id) }
    }
    private func sameNavigationTarget(_ previous: Place?, _ current: Place?) -> Bool {
        guard let previous, let current else { return previous == nil && current == nil }
        return previous.id == current.id && previous.communityID == current.communityID &&
            LocalSearch.addressKey(previous.address) == LocalSearch.addressKey(current.address) &&
            previous.unit == current.unit && previous.building == current.building && previous.floor == current.floor &&
            previous.coordinate == current.coordinate && previous.kind == current.kind &&
            previous.verification == current.verification && previous.identityUncertain == current.identityUncertain &&
            previous.graphNodeID == current.graphNodeID && previous.approachID == current.approachID
    }
    private func sameNavigationPath(_ previous: PathSegment?, _ current: PathSegment?) -> Bool {
        guard let previous, let current else { return false }
        return previous.id == current.id && previous.communityID == current.communityID &&
            previous.fromNode == current.fromNode && previous.toNode == current.toNode &&
            previous.coordinates == current.coordinates && previous.mode == current.mode &&
            previous.oneWay == current.oneWay && previous.blocked == current.blocked &&
            previous.stairs == current.stairs && previous.confirmed == current.confirmed
    }
    private func refreshAfterPackReplacement() {
        let selectedID = selected?.id, previousCommunity = communityID
        if searched { refreshMatches() }
        let selectedCandidate = selectedID.flatMap { store.place(id: $0) }.map { [$0] } ?? []
        let current = FinderPackRefresh.make(selectedID: selectedID, communityID: previousCommunity,
            places: selectedCandidate, communities: store.communities,
            matches: searched ? matches : nil, searchCommunityID: searched ? communityID : nil)
        selected = current.selected; communityID = current.communityID
        if address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            address = store.community(id: communityID)?.address ?? ""
        }
        navigation.clearPreview()
        routeDestination = nil; publicDestination = nil; onlineLookup = false
        if let pinEditor, !store.personal.places.contains(where: { $0.id == pinEditor.id }) { self.pinEditor = nil }
        if let pathEditor, !store.personal.paths.contains(where: { $0.id == pathEditor.id }) { self.pathEditor = nil }
        revealRequest = nil
        appliedPackRevision = store.packRevision
        rememberPublicNavigationInputs()
    }
    @ViewBuilder private func clearButton(_ text: Binding<String>, _ field: SearchField, label: String) -> some View {
        if !text.wrappedValue.isEmpty {
            Button {
                text.wrappedValue = ""
                selected = nil
                matches = []
                searched = false
                navigation.clearPreview()
                focusedField = field
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
            .accessibilityIdentifier("finder.tools.clear.\(field.rawValue)")
        }
    }
    private var searchCard: some View {
        VStack(spacing: 10) {
            HStack(spacing: 0) {
                TextField("Street address",text: $address).textContentType(.fullStreetAddress).autocorrectionDisabled()
                    .frame(minHeight: 44)
                    .focused($focusedField, equals: .address).submitLabel(.search).onSubmit(search)
                    .accessibilityIdentifier("finder.address")
                clearButton($address, .address, label: "Clear address")
            }
            HStack {
                HStack(spacing: 0) {
                    TextField("Apartment / unit",text: $unit).autocorrectionDisabled()
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .focused($focusedField, equals: .unit).submitLabel(.search).onSubmit(search)
                        .accessibilityIdentifier("finder.unit")
                    clearButton($unit, .unit, label: "Clear unit")
                }.frame(maxWidth: .infinity)
                Divider().frame(height: 24)
                HStack(spacing: 0) {
                    TextField("Building (optional)",text: $building).autocorrectionDisabled()
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .focused($focusedField, equals: .building).submitLabel(.search).onSubmit(search)
                        .accessibilityIdentifier("finder.building")
                    clearButton($building, .building, label: "Clear building")
                }.frame(maxWidth: .infinity)
            }
            Button(action: search) { Label("Search saved maps",systemImage: "magnifyingglass").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .accessibilityIdentifier("finder.search")
        }.padding().background(Color(.secondarySystemGroupedBackground),in: RoundedRectangle(cornerRadius: 18))
    }
    private func search() {
        focusedField = nil
        navigation.clearPreview()
        refreshMatches()
        // A new request also reveals identical searches with the same selected ID or match count.
        revealRequest = RevealRequest(target: selected == nil ? .results : .selectedLocation)
    }
    private func refreshMatches() {
        matches = store.search(address: address, unit: unit, building: building)
        communityID = store.selectedCommunityID
        searched = true
        if matches.count == 1 { selected = matches[0]; communityID = matches[0].communityID }
        else { selected = nil }
    }
    private func select(_ place: Place) {
        focusedField = nil
        selected = place
        communityID = place.communityID
        revealRequest = RevealRequest(target: .selectedLocation)
    }
    private func detail(_ place: Place) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            PlaceRow(place: place)
            DisclosureGroup("Evidence details") {
                if let estimate = place.entranceSideEstimate {
                    EntranceSideEstimateNotice(estimate: estimate).accessibilityIdentifier("finder.entranceSideEstimate.\(place.id)")
                    Text(estimate.evidenceNotes).font(.caption).foregroundStyle(.secondary)
                }
                if !place.notes.isEmpty { Text(place.notes).font(.caption).foregroundStyle(.secondary) }
                if place.identityUncertain == true { Text("Unit or building identity needs checking").font(.caption) }
            }.font(.caption).accessibilityIdentifier("finder.evidenceDetails")

            HStack {
                Button("Local route",systemImage: "point.topleft.down.to.point.bottomright.curvepath") { navigation.clearPreview(); routeDestination = place }
                    .accessibilityIdentifier("finder.localRoute.\(place.id)")
                Spacer()
                Button("Correct pin",systemImage: "pencil") { pinEditor = place }
                    .accessibilityIdentifier("finder.correct.\(place.id)")
            }
            Button("Navigate public roads to approach",systemImage: "car.fill") {
                guard let id = place.approachID, let approach = store.place(id: id), approach.communityID == place.communityID,
                      approach.kind == .entrance, approach.verification == .fieldVerified else {
                    store.errorMessage = "Add a field-verified vehicle entrance and link it as this pin's vehicle approach first."; return
                }
                if ServiceConfiguration.ready {
                    publicDestination = approach
                } else {
                    let item = MKMapItem(placemark: MKPlacemark(coordinate: approach.coordinate.cl))
                    item.name = approach.notes.isEmpty ? "Verified vehicle entrance" : approach.notes
                    if !item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDriving]) {
                        store.errorMessage = "Apple Maps could not open this driving destination."
                    }
                }
            }.font(.subheadline)
            DisclosureGroup("Location sources") {
                ForEach(store.sources(for: place)) { source in
                    if let url = URL(string: source.url) { Link("\(source.title) · \(source.retrievedAt.prefix(10))",destination: url).font(.caption) }
                }
                if place.sourceIDs.isEmpty { Text("Personal pin stored only on this phone.").font(.caption) }
            }.font(.caption)
        }.padding().background(Color(.secondarySystemGroupedBackground),in: RoundedRectangle(cornerRadius: 16))
    }
}

private struct FinderLocationStatus: View {
    let location: LocationService

    var body: some View {
        Label(location.status, systemImage: "location")
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("finder.locationStatus")
    }
}

struct PlaceRow: View {
    var place: Place
    private var title: String {
        return place.unit.isEmpty ? place.kind.label : "Unit \(place.unit)"
    }
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: place.kind == .door ? "door.left.hand.closed" : "mappin.circle.fill")
                .font(.title2).foregroundStyle(place.verification == .fieldVerified ? .mint : .orange)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text([place.building.isEmpty ? nil : "Building \(place.building)", place.floor.isEmpty ? nil : "Floor \(place.floor)"].compactMap { $0 }.joined(separator: " · ")).font(.subheadline)
                Text(place.pinEvidenceLabel).font(.caption).foregroundStyle(.secondary)

            }
            Spacer()
        }.padding(.vertical,4)
    }
}

struct EntranceSideEstimateNotice: View {
    let estimate: EntranceSideEstimate
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(estimate.compactNotice).font(.caption).fixedSize(horizontal: false, vertical: true)
        }.foregroundStyle(.orange)
            .accessibilityElement(children: .combine)
    }
}

#if DEBUG && targetEnvironment(simulator)
// Fixed diagnostic tokens only. No chosen names, addresses or IDs are stored.
fileprivate enum SyntheticCommunityPickerStage: String {
    case armed
    case chooseEntered
    case finderTargetAssigned
    case finderAssignmentMismatch
    case clearPreviewEntered
    case clearPreviewReturned
    case chooseReturned
    case dismissRequested
    case sheetDisappeared
    case mirrorUnavailable
}
private enum SyntheticCommunityPickerObservation {
    static var enabled: Bool {
        UITestSupport.enabled && UITestSupport.storeURL() != nil &&
            ProcessInfo.processInfo.arguments.contains("--synthetic-community-picker-trace")
    }
}
private struct SyntheticCommunityPickerTraceValue: ViewModifier {
    let value: String
    @ViewBuilder func body(content: Content) -> some View {
        if SyntheticCommunityPickerObservation.enabled {
            content.accessibilityValue(Text(verbatim: value))
        } else { content }
    }
}
#endif
struct CommunityPicker: View {
    @ObservedObject var store: AppStore
    var choose: (Community) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @FocusState private var searchFocused: Bool
    #if DEBUG && targetEnvironment(simulator)
    fileprivate func observingSelection(_ observe: @escaping (SyntheticCommunityPickerStage, Community) -> Void) -> Self {
        guard SyntheticCommunityPickerObservation.enabled else { return self }
        var copy = self
        let originalChoose = choose
        copy.choose = { community in
            observe(.chooseEntered, community)
            originalChoose(community)
            observe(.chooseReturned, community)
            observe(.dismissRequested, community)
        }
        return copy
    }
    #endif
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        TextField("Name, address or ZIP", text: $search)
                            .textFieldStyle(.plain)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.search)
                            .focused($searchFocused)
                            .onSubmit { searchFocused = false }
                            .accessibilityIdentifier("communityPicker.search")
                    }
                    .padding(.leading, 12)
                    .padding(.trailing, search.isEmpty ? 12 : 8)
                    .contentShape(Rectangle())
                    .simultaneousGesture(TapGesture().onEnded { searchFocused = true })
                    if !search.isEmpty {
                        Button { search = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 44, minHeight: 44)
                                .padding(.trailing, 12)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                        .accessibilityIdentifier("communityPicker.clearSearch")
                    }
                }
                .frame(minHeight: 44)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                .padding(.horizontal)
                .padding(.vertical, 8)
                List(store.matchingCommunities(for: search)) { community in
                    Button { choose(community); dismiss() } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(community.name).font(.headline)
                            Text("\(community.address) · \(community.zip)").font(.caption).foregroundStyle(.secondary)
                            if let countyZIPs = community.countyZIPs, !countyZIPs.contains(community.zip) {
                                Text("County ZIP: \(countyZIPs.joined(separator: ", ")) · directory postal ZIP unconfirmed")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }.buttonStyle(.plain)
                        .accessibilityIdentifier("finder.community.\(community.id)")
                }
            }
            .navigationTitle("Communities")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
    }
}

struct LocalRoutePlanner: View {
    @ObservedObject var store: AppStore
    let location: LocationService
    @ObservedObject var navigation: LocalNavigation
    var destination: Place
    @Environment(\.dismiss) private var dismiss
    @State private var mode = TravelMode.walk
    @State private var start = ""
    @State private var error = ""
    private var paths: [PathSegment] { store.paths(in: destination.communityID) }
    private var nodes: [GraphNode] { graphNodes(paths: paths,mode: mode) }
    private var target: Place? {
        if mode == .walk { return destination }
        guard let approachID = destination.approachID, let approach = store.place(id: approachID),
              approach.communityID == destination.communityID, approach.kind == .entrance else { return nil }
        return approach
    }
    private var identity: RoutePreviewIdentity {
        RoutePreviewIdentity(destinationID: destination.id, communityID: destination.communityID,
                             mode: mode, startNode: start, targetNode: target?.graphNodeID)
    }
    var body: some View {
        NavigationStack {
            Form {
                Section { PlaceRow(place: destination) }
                Section("Travel") {
                    Picker("Mode",selection: $mode) { Text("Walk").tag(TravelMode.walk); Text("Drive to approach").tag(TravelMode.drive) }
                    Picker("Start junction",selection: $start) {
                        Text("Choose your actual junction").tag("")
                        ForEach(nodes) { node in
                            Text(node.label + (location.fix.map { " · \(Int(Geometry.distance($0.coordinate,node.coordinate))) m" } ?? "")).tag(node.id)
                        }
                    }
                    Text("Choose the junction you are standing on. Nearby paths may be separated by walls or gates.").font(.caption)
                    Toggle("Voice guidance",isOn: $navigation.voice)
                    Button("Acquire GPS") { location.start() }
                }
                if target?.graphNodeID == nil {
                    Section { Text("The destination has no confirmed graph connection. Record its approach and attach the endpoint in Correct pin. A unit position alone cannot supply a route.").foregroundStyle(.orange) }
                }
                Section {
                    Button("Preview confirmed route") { preview() }.disabled(start.isEmpty || target?.graphNodeID == nil)
                    if navigation.canStart(identity) {
                        Text(navigation.instruction)
                        Button("Start guidance") {
                            do { try navigation.start(location: location, identity: identity); dismiss() } catch { self.error = error.localizedDescription }
                        }.disabled(!error.isEmpty)
                    }
                    if !error.isEmpty { Text(error).foregroundStyle(.orange) }
                }
            }.navigationTitle("Inside the community").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
                .onAppear { navigation.clearPreview() }
                .onChange(of: store.packRevision) { _, _ in navigation.clearPreview(); dismiss() }
                .onChange(of: destination.id) { _,_ in navigation.clearPreview(); start = ""; error = "" }
                .onChange(of: mode) { _,_ in navigation.clearPreview(); start = ""; error = "" }
                .onChange(of: start) { _,_ in navigation.clearPreview(); error = "" }
        }
    }
    private func preview() {
        do {
            guard let target, let goal = target.graphNodeID else { throw CoreError("No connected endpoint.") }
            guard let node = nodes.first(where: { $0.id == goal }), Geometry.distance(node.coordinate,target.coordinate) <= 3 else {
                throw CoreError("The pin must be at its connected endpoint. Adjust the pin or path first.")
            }
            try navigation.preview(paths: paths,identity: identity)
            error = ""
        } catch { navigation.clearPreview(); self.error = error.localizedDescription }
    }
}

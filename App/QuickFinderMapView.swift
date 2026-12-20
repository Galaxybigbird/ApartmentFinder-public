import SwiftUI
import ApartmentCore

struct QuickFinderMapView: View {
    @ObservedObject var store: AppStore
    let location: LocationService
    let navigation: LocalNavigation
    @Binding var offline: Bool
    @Binding var places: [Place]
    let addUnit: () -> Void
    let remember: (Place) -> Void
    let done: () -> Void
    @State private var selectedID: String?
    @State private var pinCaption: (id: String, text: String, alternate: Place?)?
    @State private var showingTools = false
    @State private var editing: Place?
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var route: StopLink?

    private struct StopLink: Identifiable, Hashable {
        let group: String
        let stop: DeliveryStop
        var id: String { stop.id }
    }

    /// Use the real delivery match, including personal overrides and ambiguous
    /// streets. A shared unit string alone is never sufficient to open a stop.
    private func routeLinks(for place: Place) -> [StopLink] {
        var links: [StopLink] = []
        for group in store.apartmentPlan.groups {
            guard [group.id, group.directoryCommunityID, group.legacyCommunityID].contains(place.communityID) else { continue }
            for stop in group.stops where LocalSearch.normalized(stop.unit) == LocalSearch.normalized(place.unit) {
                let match = store.doorMatch(stop, groupID: group.id)
                let resolved = match.readyDoor ?? (match.candidates.count == 1 ? match.candidates.first : nil)
                if resolved?.id == place.id {
                    links.append(StopLink(group: group.id, stop: stop))
                }
            }
        }
        return links
    }

    var body: some View {
        Group {
            if let place = places.first(where: { $0.id == selectedID }) ?? places.last {
                content(place)
            } else {
                ContentUnavailableView("Pin changed", systemImage: "mappin.slash")
            }
        }
        .navigationTitle(places.count > 1 ? "Mini Route" : "Unit pin")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done", action: done).accessibilityIdentifier("finder.pin.done")
            }
        }
    }

    private func content(_ place: Place) -> some View {
        VStack(spacing: 0) {
            FinderPinMap(places: places, selected: place, location: location, select: { selectedID = $0 })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("finder.pin.map")
            Divider()
            if places.count > 1 {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(places.enumerated()), id: \.element.id) { index, pin in
                                Button {
                                    selectedID = pin.id
                                } label: {
                                    Text("\(index + 1) · #\(pin.unit)").font(.subheadline.bold()).monospacedDigit()
                                        .padding(.horizontal, 14).frame(minHeight: 40)
                                        .background(place.id == pin.id ? Color.teal.opacity(0.22) : Color.secondary.opacity(0.1),
                                                    in: Capsule())
                                        .frame(minHeight: 44)
                                }
                                .id(pin.id)
                                .buttonStyle(.plain)
                                .accessibilityLabel(pin.finderUnitTitle)
                                .accessibilityAddTraits(place.id == pin.id ? .isSelected : [])
                                .accessibilityIdentifier("finder.pin.unit.\(pin.id)")
                            }
                        }.padding(.horizontal, 16)
                    }.padding(.top, 6)
                    .onAppear { proxy.scrollTo(place.id, anchor: .center) }
                    .onChange(of: place.id) { _, id in proxy.scrollTo(id, anchor: .center) }
                }
            }
            ViewThatFits(in: .vertical) {
                summary(place).fixedSize(horizontal: false, vertical: true)
                ScrollView { summary(place) }.frame(maxHeight: 220)
            }
            .layoutPriority(1)
        }
        .background(Color(.systemBackground))
        .task(id: place) {
            // Use the selected community once when opening or changing a pin.
            // Panning the map never needs to reload the location index.
            let peers = store.places(in: place.communityID)
            pinCaption = (place.id, place.finderPinCaption(in: peers), place.finderAlternate(in: peers))
        }
        .navigationDestination(item: $route) { link in
            ApartmentMiniRouteView(store: store, location: location, groupID: link.group,
                                   startActive: true, initialStopID: link.stop.id)
        }
        .sheet(item: $editing) { PinEditor(store: store, location: location, place: $0, offline: offline) }
        .fullScreenCover(isPresented: $showingTools) {
            FinderView(store: store, location: location, navigation: navigation, offline: $offline,
                       initialPlace: place)
        }
    }

    private func summary(_ place: Place) -> some View {
        let links = routeLinks(for: place)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(place.finderUnitTitle).font(.headline)
                        .accessibilityIdentifier("finder.pin.title")
                    if let site = store.community(id: place.communityID) {
                        Text(site.name).font(.subheadline.weight(.medium))
                    }
                    Text(place.address).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Menu {
                    if places.count > 1 {
                        Button("Remove from preview", systemImage: "minus.circle") {
                            guard places.count > 1 else { return }
                            places.removeAll { $0.id == place.id }
                            selectedID = places.last?.id
                        }
                        .accessibilityIdentifier("finder.pin.remove")
                    }
                    Button("Correct pin", systemImage: "pencil") { editing = place }
                        .accessibilityIdentifier("finder.correct.\(place.id)")
                    Button("Map tools and sources", systemImage: "map") { showingTools = true }
                        .accessibilityIdentifier("finder.pin.tools")
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Pin options").accessibilityIdentifier("finder.pin.options")
            }
            let caption = pinCaption.flatMap { $0.id == place.id ? $0.text : nil }
            Label(caption ?? place.finderEvidenceTitle,
                  systemImage: place.isCheckedFinderDoor ? "checkmark.seal.fill" : "mappin.and.ellipse")
                .font(.caption.weight(.semibold))
                .foregroundStyle(place.isCheckedFinderDoor ? Color.teal : Color.primary)
                .accessibilityIdentifier("finder.pin.evidence")
            if let info = pinCaption, info.id == place.id, let alternate = info.alternate {
                Button {
                    guard let slot = places.firstIndex(where: { $0.id == place.id }),
                          store.place(id: alternate.id) == alternate,
                          !places.contains(where: { $0.id == alternate.id }) else { return }
                    // Compare the other estimate in the same slot. This is
                    // still one delivery and must never create a second stop.
                    places[slot] = alternate
                    selectedID = alternate.id
                    remember(alternate)
                } label: {
                    Label("Show other pin", systemImage: "arrow.left.arrow.right")
                        .frame(minHeight: 44)
                }
                .accessibilityIdentifier("finder.pin.other")
            }
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout(spacing: 10))
            layout {
                if let link = links.first, links.count == 1 {
                    linkButton(link)
                        .buttonStyle(.borderedProminent)
                } else if links.count > 1 {
                    Menu("Choose stop") {
                        ForEach(links) { link in linkButton(link) }
                    }
                    .buttonStyle(.borderedProminent)
                }
                Button(action: addUnit) {
                    Label("Add unit", systemImage: "plus")
                        .frame(maxWidth: .infinity, minHeight: 30)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("finder.pin.addUnit")
            }.padding(.top, 3)
        }.padding(.horizontal, 16).padding(.vertical, 12)
    }

    private func linkButton(_ link: StopLink) -> some View {
        Button { route = link } label: {
            Label("Mini Route · \(link.stop.sequenceLabel)", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                .frame(maxWidth: .infinity, minHeight: 30)
        }
        .accessibilityIdentifier("finder.pin.route.\(link.stop.id)")
    }
}

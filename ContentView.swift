import SwiftUI
import MapKit
import CoreLocation
import Combine
import UIKit

// MARK: - GPS Location Manager

final class LocationManager: NSObject,
                             ObservableObject,
                             CLLocationManagerDelegate {

    private let manager = CLLocationManager()

    @Published var location: CLLocation?
    @Published private(set) var heading: CLLocationDirection?
    @Published var status = "Waiting for GPS..."

    override init() {
        super.init()

        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 5
        manager.activityType = .fitness
    }

    func start() {
        manager.requestWhenInUseAuthorization()

        if manager.authorizationStatus == .authorizedWhenInUse ||
            manager.authorizationStatus == .authorizedAlways {
            manager.startUpdatingLocation()
        }
    }

    func locationManagerDidChangeAuthorization(
        _ manager: CLLocationManager
    ) {
        switch manager.authorizationStatus {

        case .authorizedAlways, .authorizedWhenInUse:
            manager.startUpdatingLocation()

        case .denied, .restricted:
            status = "Location permission unavailable"

        default:
            break
        }
    }

    func locationManager(
        _ manager: CLLocationManager,
        didUpdateLocations locations: [CLLocation]
    ) {
        guard let latest = locations.last,
              latest.horizontalAccuracy >= 0 else {
            return
        }

        location = latest
        status = "GPS connected"
    }

    func locationManager(
        _ manager: CLLocationManager,
        didFailWithError error: Error
    ) {
        status = error.localizedDescription
    }

    func setRideTracking(_ enabled: Bool) {
        manager.allowsBackgroundLocationUpdates = enabled
        manager.showsBackgroundLocationIndicator = enabled
        if enabled {
            manager.pausesLocationUpdatesAutomatically = false
            manager.startUpdatingLocation()
        } else {
            manager.pausesLocationUpdatesAutomatically = true
        }
    }

    func setHeadingUpdates(_ enabled: Bool) {
        if enabled && CLLocationManager.headingAvailable() {
            manager.headingFilter = 1
            updateHeadingOrientation()
            manager.startUpdatingHeading()
        } else {
            manager.stopUpdatingHeading()
            heading = nil
        }
    }

    func updateHeadingOrientation() {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        switch scene?.interfaceOrientation {
        case .landscapeLeft: manager.headingOrientation = .landscapeRight
        case .landscapeRight: manager.headingOrientation = .landscapeLeft
        case .portraitUpsideDown: manager.headingOrientation = .portraitUpsideDown
        default: manager.headingOrientation = .portrait
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        guard newHeading.headingAccuracy >= 0 else { return }
        heading = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
    }

    var speed: Double {
        max(0, location?.speed ?? 0) * 3.6
    }
}


// MARK: - Address Autocomplete

final class AddressAutocomplete: NSObject, ObservableObject,
                                     MKLocalSearchCompleterDelegate {
    @Published private(set) var results: [MKLocalSearchCompletion] = []

    private let completer = MKLocalSearchCompleter()
    private var fragment = ""

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
    }

    func update(_ text: String, near coordinate: CLLocationCoordinate2D) {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 2 else {
            clear()
            return
        }

        guard query != fragment else { return }
        results = []
        fragment = query
        completer.region = MKCoordinateRegion(
            center: coordinate,
            latitudinalMeters: 30000,
            longitudinalMeters: 30000
        )
        completer.queryFragment = query
    }

    func clear() {
        fragment = ""
        completer.cancel()
        completer.queryFragment = ""
        results = []
    }

    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        guard !fragment.isEmpty else { return }
        results = Array(completer.results.prefix(5))
    }

    func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        results = []
    }
}


private struct FavouriteDestination: Codable, Identifiable {
    let id: UUID
    let name: String
    let address: String
    let latitude: Double
    let longitude: Double

    var mapItem: MKMapItem {
        let coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        let item = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
        item.name = name
        return item
    }

    func matches(_ item: MKMapItem) -> Bool {
        let coordinate = item.location.coordinate
        let savedLocation = CLLocation(latitude: latitude, longitude: longitude)
        let itemLocation = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        return savedLocation.distance(from: itemLocation) < 8 && (item.name == nil || name == item.name)
    }
}


// MARK: - Main Application View

struct ContentView: View {

    @StateObject private var gps = LocationManager()
    @StateObject private var autocomplete = AddressAutocomplete()
    private enum AddressField: Hashable {
        case start, destination

        var prompt: String {
            switch self {
            case .start: "Current location"
            case .destination: "Enter destination"
            }
        }

        var label: String {
            switch self {
            case .start: "Starting point"
            case .destination: "Destination"
            }
        }

        var icon: String {
            switch self {
            case .start: "location.circle"
            case .destination: "mappin.circle"
            }
        }
    }

    @FocusState private var focusedAddress: AddressField?
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startText = ""
    @State private var customStart: MKMapItem?
    @State private var showingFavourites = false
    @State private var showingRoutingLogs = false
    @AppStorage("favouriteDestinations") private var favouritesData = Data()

    private var favourites: [FavouriteDestination] {
        (try? JSONDecoder().decode([FavouriteDestination].self, from: favouritesData)) ?? []
    }

    private var hasCustomStart: Bool {
        !startText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var searchCentre: CLLocationCoordinate2D {
        customStart?.location.coordinate ?? gps.location?.coordinate ?? demoStart
    }

    private var canStartRide: Bool {
        guard let location = gps.location, !demoRoute else { return false }
        guard let customStart else { return true }
        return location.distance(from: customStart.location) <= 100
    }

    // Default location for testing without GPS
    private let demoStart = CLLocationCoordinate2D(
        latitude: -34.9285,
        longitude: 138.6007
    )

    @State private var camera: MapCameraPosition = .automatic

    @State private var destinationText = ""
    @State private var destination: MKMapItem?

    @State private var route: BikeRoute?
    @State private var previewStartCoordinate: CLLocationCoordinate2D?
    @State private var previewFitRequest = 0
    @State private var routeOptions: [BikeRoute] = []
    @State private var selectedRouteIndex = 0
    @State private var showingRouteDetails = false
    @State private var routeAscents: [UUID: Int] = [:]
    @State private var routeThumbnailMap: (routeID: UUID, snapshot: MKMapSnapshotter.Snapshot)?
    @AppStorage("avoidHighways") private var avoidHighways = false
    @State private var steps: [BikeRoute.Step] = []
    @State private var osmRouter = GeofabrikRouter()
    @ObservedObject private var osmPreparation = OSMPreparation.shared
    @State private var offeredOSMLocation = false
    @AppStorage("useOSMRouting") private var prefersOSMRouting = false
    private var useOSMRouting: Bool { prefersOSMRouting && osmPreparation.isReady }
    @State private var currentStep = 0

    @State private var navigating = false
    @StateObject private var guidance = RideGuidance()
    @State private var turnCue = TurnCueProgress()
    @AppStorage("muteRideDirections") private var muteRideDirections = false
    @AppStorage("rotateNavigationMap") private var rotateNavigationMap = true
    @State private var rideProgress: RideProgress?
    @State private var offRoute = OffRouteDetector()
    @State private var rerouteTask: Task<Void, Never>?
    @State private var rerouteMessage: String?
    @State private var calculating = false
    @State private var routeProgress = "Calculating..."
    @State private var arrived = false
    @State private var demoRoute = false
    @State private var didCenter = false

    @State private var errorMessage = ""
    @State private var distanceToStep: Double = 0


    // MARK: - Main Interface

    var body: some View {

        VStack(spacing: 0) {

            // Top panel

            if navigating {
                navigationHeader
            } else {
                searchPanel
            }

            if let focusedAddress, !navigating {
                addressSuggestions(for: focusedAddress)
            } else {
                mapPanel
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()

                if !navigating, let route {
                    RouteElevationView(polyline: route.polyline)
                        .id(route.id)
                }

                // Bottom panel

                if navigating {
                    navigationFooter

                } else if let route = route {
                    routePreview(route)

                } else {

                    Text(gps.status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(12)
                }

                if !errorMessage.isEmpty {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding()
                }
            }
        }
        .onAppear {

            gps.start()

            camera = .region(
                MKCoordinateRegion(
                    center: demoStart,
                    latitudinalMeters: 12000,
                    longitudinalMeters: 12000
                )
            )
        }
        .onReceive(
            gps.$location.compactMap { $0 }
        ) { location in

            if !offeredOSMLocation, !osmPreparation.isReady {
                offeredOSMLocation = true
                Task { await osmPreparation.offer(location.coordinate) }
            }

            if navigating {
                updateNavigation(location)

            } else if !didCenter && route == nil {
                didCenter = true

                camera = .region(
                    MKCoordinateRegion(
                        center: location.coordinate,
                        latitudinalMeters: 1500,
                        longitudinalMeters: 1500
                    )
                )
            }
        }
        .task { await osmPreparation.restore() }
        .onChange(of: customStart.map { [$0.location.coordinate.latitude, $0.location.coordinate.longitude] }) {
            if gps.location == nil, let customStart {
                Task { await osmPreparation.offer(customStart.location.coordinate) }
            }
        }
        .sheet(isPresented: $showingRouteDetails) {
            routeDetails
        }
        .onChange(of: avoidHighways) {
            refreshPreview()
        }
        .onChange(of: useOSMRouting) {
            refreshPreview()
        }
        .sheet(isPresented: $showingFavourites) {
            favouritesSheet
        }
        .onChange(of: focusedAddress) { _, field in
            autocomplete.clear()
            guard let field else { return }
            updateSuggestions(for: field)
        }
        .sheet(isPresented: $showingRoutingLogs) {
            RoutingDiagnosticsView()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            if navigating { gps.updateHeadingOrientation() }
        }
        .onChange(of: navigating) { _, active in
            gps.setHeadingUpdates(active)
            gps.setRideTracking(active)
            UIApplication.shared.isIdleTimerDisabled = active
        }
        .onDisappear {
            cancelReroute()
            gps.setHeadingUpdates(false)
            gps.setRideTracking(false)
            if navigating { guidance.finish() }
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }


    @ViewBuilder
    private var mapPanel: some View {
        if navigating {
            NavigationMap(route: route?.polyline, destination: destination?.location.coordinate,
                          location: gps.location, compass: gps.heading,
                          followsHeading: rotateNavigationMap, reduceMotion: reduceMotion)
                .overlay(alignment: .bottomTrailing) {
                    Button {
                        rotateNavigationMap.toggle()
                    } label: {
                        Image(systemName: rotateNavigationMap ? NavigationMap.arrow : "location.north")
                            .font(.title2)
                            .padding(14)
                            .background(.regularMaterial, in: Circle())
                            .shadow(radius: 3)
                    }
                    .accessibilityLabel(rotateNavigationMap ? "Switch to north up" : "Follow phone heading")
                    .padding()
                }
        } else if let route, let start = previewStartCoordinate, let destination {
            RouteOverviewMap(polyline: route.polyline, start: start,
                             destination: destination.location.coordinate,
                             destinationName: destination.name ?? "Destination",
                             fitRequest: previewFitRequest)
                .overlay(alignment: .topTrailing) {
                    Button {
                        previewFitRequest += 1
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.body.weight(.semibold))
                            .frame(width: 44, height: 44)
                            .background(.regularMaterial, in: Circle())
                    }
                    .accessibilityLabel("Fit full route")
                    .padding(8)
                }
        } else {
            Map(position: $camera) {
                UserAnnotation()

                if let destination {
                    Marker(item: destination).tint(.red)
                }

                if let route {
                    MapPolyline(route.polyline)
                        .stroke(.blue, lineWidth: 6)
                }
            }
            .mapStyle(.standard(elevation: .flat))
            .mapControls {
                MapCompass()
                MapScaleView()
            }
            .overlay(alignment: .bottomTrailing) {
                Button {
                    centerOnUser()
                } label: {
                    Image(systemName: NavigationMap.arrow)
                        .font(.title2)
                        .padding(14)
                        .background(.regularMaterial, in: Circle())
                        .shadow(radius: 3)
                }
                .accessibilityLabel("Centre on my location")
                .padding()
            }
        }
    }


    // MARK: - Route Planning

    private var searchPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("BikeNav", systemImage: "bicycle")
                    .font(.title3.bold())

                Spacer()

                Button {
                    focusedAddress = nil
                    showingFavourites = true
                } label: {
                    Label("Favourites", systemImage: "star")
                        .font(.subheadline.weight(.semibold))
                }
                .disabled(calculating)

                Button {
                    focusedAddress = nil
                    showingRoutingLogs = true
                } label: {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.subheadline.weight(.semibold))
                }
                .accessibilityLabel("OSM diagnostics")
            }

            addressInput(.start, text: $startText)
            addressInput(.destination, text: $destinationText)

            if focusedAddress == nil {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) {
                        routingPreferences
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        routingPreferences
                    }
                }
                .disabled(calculating)
                osmDownloadStatus
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    routePlanningActions
                }
                VStack(alignment: .leading, spacing: 6) {
                    routePlanningActions
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if gps.location == nil && !hasCustomStart && focusedAddress == nil {
                Label("No GPS yet. Preview uses central Adelaide.", systemImage: "location.slash")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(.regularMaterial)
    }

    @ViewBuilder
    private var routePlanningActions: some View {
        previewRouteButton
        if focusedAddress == nil && !routeOptions.isEmpty {
            routeDetailsButton
        }
    }

    private var previewRouteButton: some View {
        Button {
            Task { await calculateRoute() }
        } label: {
            HStack(spacing: 6) {
                if calculating {
                    ProgressView().tint(.white)
                } else {
                    Image(systemName: "bicycle")
                }
                Text(calculating ? routeProgress : "Preview route")
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 8)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .disabled(calculating || destinationText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    @ViewBuilder
    private var routingPreferences: some View {
        compactToggle("OSM routing", isOn: Binding(get: { useOSMRouting }, set: { prefersOSMRouting = $0 }))
            .disabled(!osmPreparation.isReady)
            .accessibilityHint(osmPreparation.isReady ? "Uses downloaded Geofabrik data" : "Available after the regional download")
        compactToggle(useOSMRouting ? "Prefer quieter roads" : "Avoid highways", isOn: $avoidHighways)
    }

    @ViewBuilder
    private var osmDownloadStatus: some View {
        switch osmPreparation.status {
        case .waiting:
            Text("OSM download starts once your location is available or you choose a starting point.")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .finding:
            ProgressView("Finding OSM data for this area…")
                .font(.caption)
        case .downloading(let received, let expected):
            if expected > 0 {
                ProgressView(value: min(1, Double(received) / Double(expected))) {
                    Text("Downloading OSM data")
                } currentValueLabel: {
                    Text("\(Int(min(100, Double(received) * 100 / Double(expected))))%")
                        .monospacedDigit()
                }
                .font(.caption)
            } else {
                ProgressView(received > 0
                             ? "Downloading OSM data (\(ByteCountFormatter.string(fromByteCount: received, countStyle: .file)))"
                             : "Starting OSM download…")
                    .font(.caption)
            }
        case .failed:
            HStack {
                Text("OSM download failed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Retry") { Task { await osmPreparation.retry() } }
                    .font(.caption.weight(.semibold))
            }
        case .ready:
            EmptyView()
        }
    }

    private func compactToggle(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 10) {
            Button {
                isOn.wrappedValue.toggle()
            } label: {
                Text(title)
                    .font(.subheadline)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(.plain)
            .accessibilityHidden(true)
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .scaleEffect(0.76, anchor: .trailing)
                .frame(width: 52, height: 33, alignment: .trailing)
        }
    }

    private func addressInput(_ field: AddressField, text: Binding<String>) -> some View {
        HStack(spacing: 10) {
            Image(systemName: field.icon)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(field.label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField(field.prompt, text: text, prompt: Text(field.prompt).foregroundStyle(.secondary))
                    .accessibilityLabel(field.label)
                    .focused($focusedAddress, equals: field)
                    .autocorrectionDisabled()
                    .submitLabel(field == .start ? .next : .search)
                    .onChange(of: text.wrappedValue) { _, _ in
                        if focusedAddress == field {
                            if field == .start { customStart = nil }
                            clearRoute()
                            updateSuggestions(for: field)
                        }
                    }
                    .onSubmit {
                        if field == .start {
                            focusedAddress = .destination
                        } else {
                            Task { await calculateRoute() }
                        }
                    }
            }

            if !text.wrappedValue.isEmpty {
                Button {
                    text.wrappedValue = ""
                    if field == .start { customStart = nil }
                    clearRoute()
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .accessibilityLabel(field == .start ? "Use current location" : "Clear destination")
            }

            if focusedAddress == field {
                Button("Done") { focusedAddress = nil }
                    .font(.subheadline)
            }
        }
        .disabled(calculating)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.gray.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }

    private func updateSuggestions(for field: AddressField) {
        let coordinate = field == .start ? gps.location?.coordinate ?? demoStart : searchCentre
        autocomplete.update(field == .start ? startText : destinationText, near: coordinate)
    }

    private func addressSuggestions(for field: AddressField) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if field == .start {
                    Button {
                        focusedAddress = nil
                        if hasCustomStart {
                            startText = ""
                            customStart = nil
                            clearRoute()
                        }
                    } label: {
                        Label("Use current location", systemImage: "location.fill")
                            .padding(.vertical, 12)
                    }
                    Divider()
                }

                if autocomplete.results.isEmpty {
                    Text("Enter a street address, suburb or town.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 12)
                }

                ForEach(autocomplete.results, id: \.self) { suggestion in
                    Button {
                        if field == .start {
                            Task { await selectStart(suggestion) }
                        } else {
                            Task { await calculateRoute(completion: suggestion) }
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(suggestion.title)
                                .foregroundStyle(.primary)
                            if !suggestion.subtitle.isEmpty {
                                Text(suggestion.subtitle)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 11)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(calculating)
                    Divider()
                }
            }
            .padding(.horizontal)
        }
        .scrollDismissesKeyboard(.never)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func selectStart(_ completion: MKLocalSearchCompletion) async {
        guard !calculating else { return }
        calculating = true
        clearRoute()
        focusedAddress = nil
        customStart = nil
        startText = addressText(for: completion)
        defer { calculating = false }

        do {
            customStart = try await searchAddress(
                startText, completion: completion, near: gps.location?.coordinate ?? demoStart
            )
        } catch {
            errorMessage = "Starting point search failed: \(error.localizedDescription)"
        }
    }

    private func addressText(for completion: MKLocalSearchCompletion) -> String {
        [completion.title, completion.subtitle].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private func searchAddress(
        _ query: String, completion: MKLocalSearchCompletion? = nil, near coordinate: CLLocationCoordinate2D
    ) async throws -> MKMapItem {
        let request: MKLocalSearch.Request
        if let completion {
            request = MKLocalSearch.Request(completion: completion)
        } else {
            request = MKLocalSearch.Request()
            request.naturalLanguageQuery = query
        }
        request.region = MKCoordinateRegion(center: coordinate, latitudinalMeters: 30000, longitudinalMeters: 30000)
        let response = try await MKLocalSearch(request: request).start()
        guard let item = response.mapItems.first else { throw MKError(.placemarkNotFound) }
        return item
    }

    // MARK: - Favourites

    private var favouritesSheet: some View {
        NavigationStack {
            List {
                if favourites.isEmpty {
                    ContentUnavailableView("No favourites", systemImage: "star",
                                           description: Text("Tap the star in a route preview to save its destination."))
                }
                ForEach(favourites) { favourite in
                    Button {
                        showingFavourites = false
                        destinationText = favourite.address
                        Task { await calculateRoute(resolvedDestination: favourite.mapItem) }
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(favourite.name).foregroundStyle(.primary)
                            if favourite.address != favourite.name {
                                Text(favourite.address)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .onDelete { offsets in
                    var remaining = favourites
                    remaining.remove(atOffsets: offsets)
                    saveFavourites(remaining)
                }
            }
            .navigationTitle("Favourites")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showingFavourites = false }
                }
            }
        }
    }

    private func toggleFavourite(_ item: MKMapItem) {
        var updated = favourites
        if let index = updated.firstIndex(where: { $0.matches(item) }) {
            updated.remove(at: index)
        } else {
            let coordinate = item.location.coordinate
            let address = item.address?.fullAddress ?? destinationText
            updated.append(FavouriteDestination(id: UUID(), name: item.name ?? address, address: address,
                                                latitude: coordinate.latitude, longitude: coordinate.longitude))
        }
        saveFavourites(updated)
    }

    private func saveFavourites(_ updated: [FavouriteDestination]) {
        if let data = try? JSONEncoder().encode(updated) {
            favouritesData = data
        }
    }


    // MARK: - Route Preview

    private func routePreview(_ route: BikeRoute) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(destination?.name ?? "Destination")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                Spacer()
                if let destination {
                    let saved = favourites.contains { $0.matches(destination) }
                    Button {
                        toggleFavourite(destination)
                    } label: {
                        Image(systemName: saved ? "star.fill" : "star")
                            .font(.title3)
                            .foregroundStyle(saved ? Color.orange : Color.accentColor)
                            .frame(width: 44, height: 38)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(saved ? "Remove from favourites" : "Save destination to favourites")
                }
            }

            if arrived {
                Label("Destination reached", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.caption)
            }

            if demoRoute {
                Text("Demo route — GPS required to navigate")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if customStart != nil && !canStartRide && !arrived {
                Text(gps.location == nil
                     ? "GPS is required to start navigation."
                     : "Go to the selected starting point to begin navigation.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            routeEstimate(route)

            if route.hasHighways == true {
                Label("Includes highways", systemImage: "exclamationmark.triangle")
                    .font(.caption)
            }

            if route.usesOpenStreetMap {
                Link("Routing data © OpenStreetMap contributors",
                     destination: URL(string: "https://www.openstreetmap.org/copyright")!)
                    .font(.caption)
            }

            Button {
                startNavigation()
            } label: {
                Label("Start navigation", systemImage: "location.fill")
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)
            .disabled(!canStartRide || calculating || arrived)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 3)
        .background(.regularMaterial)
    }

    private func routeEstimate(_ route: BikeRoute) -> some View {
        Text("\(formatDistance(route.distance)) · \(max(1, Int(route.expectedTravelTime / 60))) min")
            .font(.headline.monospacedDigit())
            .fixedSize(horizontal: true, vertical: false)
    }

    private var routeDetailsButton: some View {
        Button(routeOptions.count > 1 ? "Alternative routes" : "Route details") {
            showingRouteDetails = true
        }
        .font(.subheadline.weight(.semibold))
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
    }


    private var routeDetails: some View {
        let options = routeOptions
        let primary = options.first
        let shortest = options.map { Int(($0.distance / 100).rounded()) }
        let quickest = options.map { routeMinutes($0) }
        let ascentValues = options.compactMap { routeAscents[$0.id] }
        let lowestAscent = ascentValues.count == options.count ? distinctMinimum(ascentValues) : nil
        let shortestDistance = distinctMinimum(shortest)
        let quickestTime = distinctMinimum(quickest)
        let thumbnailBounds = routeOptions.reduce(MKMapRect.null) {
            $0.union($1.polyline.boundingMapRect)
        }
        let thumbnailRouteID = routeOptions.first?.id
        let snapshot = routeThumbnailMap.flatMap { $0.routeID == thumbnailRouteID ? $0.snapshot : nil }

        return NavigationStack {
            List {
                Section {
                    ForEach(options.indices, id: \.self) { index in
                        let option = options[index]
                        let isSelected = index == selectedRouteIndex
                        Button {
                            selectedRouteIndex = index
                            selectRoute(option)
                            showingRouteDetails = false
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(index == 0 ? "Primary route" : "Alternative \(index)")
                                        .font(.headline)

                                    if !option.name.isEmpty {
                                        Text(option.usesOpenStreetMap ? "Via \(option.name)" : option.name)
                                            .lineLimit(2)
                                    }

                                    let ascent = routeAscents[option.id]
                                    Text(routeMetrics(option, ascent: ascent))
                                        .monospacedDigit()

                                    let strengths = [
                                        quickest[index] == quickestTime ? "Fastest estimate" : nil,
                                        shortest[index] == shortestDistance ? "Shortest" : nil,
                                        ascent != nil && ascent == lowestAscent ? "Least climbing" : nil
                                    ].compactMap { $0 }
                                    if !strengths.isEmpty {
                                        Text(strengths.joined(separator: " · "))
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.blue)
                                    }

                                    if index > 0, let primary,
                                       let difference = routeDifference(option, relativeTo: primary) {
                                        Text(difference)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }

                                    if let hasHighways = option.hasHighways {
                                        Text(hasHighways ? "Includes highways" : "No highways reported")
                                    }

                                    ForEach(Array(option.advisoryNotices.enumerated()), id: \.offset) { _, notice in
                                        Label(notice, systemImage: "exclamationmark.triangle")
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)

                                RouteThumbnail(polyline: option.polyline, bounds: thumbnailBounds, snapshot: snapshot)
                            }
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(isSelected ? Color(red: 0.51, green: 0.80, blue: 1).opacity(0.35) : nil)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                } footer: {
                    if options.count > 1 {
                        Text(primary?.usesOpenStreetMap == true
                             ? "Valhalla finds each option using the same cycling preferences. Climb figures are terrain estimates."
                             : "Apple Maps provides these route options. Climb figures are terrain estimates.")
                    }
                }
            }
            .task(id: options.map(\.id)) {
                let current = Set(options.map(\.id))
                routeAscents = routeAscents.filter { current.contains($0.key) }
                for option in options where routeAscents[option.id] == nil {
                    guard !Task.isCancelled else { return }
                    if let metres = try? await RouteElevationView.estimatedAscent(for: option.polyline),
                       !Task.isCancelled {
                        routeAscents[option.id] = Int((Double(metres) / 10).rounded()) * 10
                    }
                }
            }
            .task(id: thumbnailRouteID) {
                guard let thumbnailRouteID, routeThumbnailMap?.routeID != thumbnailRouteID else { return }
                if let snapshot = try? await RouteThumbnail.makeSnapshot(bounds: thumbnailBounds),
                   !Task.isCancelled {
                    routeThumbnailMap = (thumbnailRouteID, snapshot)
                }
            }
            .navigationTitle(routeOptions.count > 1 ? "Alternative routes" : "Route details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        showingRouteDetails = false
                    }
                }
            }
        }
    }


    private func routeMinutes(_ route: BikeRoute) -> Int {
        max(1, Int((route.expectedTravelTime / 60).rounded()))
    }

    private func distinctMinimum(_ values: [Int]) -> Int? {
        guard let minimum = values.min(), values.contains(where: { $0 > minimum }) else { return nil }
        return minimum
    }

    private func routeMetrics(_ route: BikeRoute, ascent: Int?) -> String {
        let base = "\(formatDistance(route.distance)) · \(routeMinutes(route)) min"
        if let ascent {
            return base + " · ↑\(ascent) m"
        }
        return base
    }

    private func routeDifference(_ route: BikeRoute, relativeTo primary: BikeRoute) -> String? {
        let minutes = routeMinutes(route) - routeMinutes(primary)
        let metres = ((route.distance - primary.distance) / 100).rounded() * 100
        var parts: [String] = []
        if minutes != 0 {
            parts.append("\(minutes > 0 ? "+" : "−")\(abs(minutes)) min")
        }
        if metres != 0 {
            parts.append("\(metres > 0 ? "+" : "−")\(formatDistance(abs(metres)))")
        }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " · ") + " vs primary"
    }


    // MARK: - Navigation Header

    private var navigationHeader: some View {

        VStack(alignment: .leading, spacing: 8) {

            HStack(alignment: .top, spacing: 10) {
                Button {
                    muteRideDirections.toggle()
                    guidance.setMuted(muteRideDirections)
                } label: {
                    Image(systemName: muteRideDirections ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.title3.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .background(.black.opacity(0.24), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(muteRideDirections ? "Unmute directions" : "Mute directions")

                VStack(alignment: .leading, spacing: 5) {
                    Text(currentInstruction)
                        .font(.title2.bold())
                    if !steps.isEmpty {
                        Text("\(formatDistance(distanceToStep)) to step end")
                            .font(.headline)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)

                Button(role: .destructive) {
                    stopNavigation()
                } label: {
                    Label("End ride", systemImage: "stop.fill")
                        .font(.subheadline.weight(.semibold))
                        .fixedSize()
                        .padding(.horizontal, 10)
                        .frame(minHeight: 44)
                        .foregroundStyle(.white)
                        .background(.black.opacity(0.24), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            if currentStep + 1 < steps.count {

                Divider()
                    .overlay(.white.opacity(0.4))

                Text(
                    "Then: \(steps[currentStep + 1].instructions)"
                )
                .font(.subheadline)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .foregroundStyle(.white)
        .background(Color.green.opacity(0.9))
    }


    // MARK: - Navigation Footer

    private var navigationFooter: some View {
        let fraction = 1 - (rideProgress?.fractionComplete ?? 0)
        let distance = (route?.distance ?? 0) * fraction
        let seconds = (route?.expectedTravelTime ?? 0) * fraction

        return VStack(alignment: .leading, spacing: 8) {
            if rerouteTask != nil {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Recalculating route…")
                }
                .font(.subheadline)
                .accessibilityElement(children: .combine)
            } else if let rerouteMessage {
                Text(rerouteMessage)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            TimelineView(.periodic(from: .now, by: 30)) { context in
                let arrival = context.date.addingTimeInterval(seconds).formatted(date: .omitted, time: .shortened)
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 7) {
                    if verticalSizeClass == .compact {
                        GridRow {
                            rideMetric(String(format: "%.1f", gps.speed), label: "Speed · km/h")
                            rideMetric(formatDistance(distance), label: "Distance left")
                            rideMetric(formatRideTime(seconds), label: "Time left")
                            rideMetric(arrival, label: "Arrival")
                        }
                    } else {
                        GridRow {
                            rideMetric(String(format: "%.1f", gps.speed), label: "Speed · km/h")
                            rideMetric(formatDistance(distance), label: "Distance left")
                        }
                        GridRow {
                            rideMetric(formatRideTime(seconds), label: "Time left")
                            rideMetric(arrival, label: "Arrival")
                        }
                    }
                }
            }
        }
        .padding()
        .background(.regularMaterial)
    }

    private func rideMetric(_ value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value)
                .font(.title.bold())
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(label)
                .font(.subheadline)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func formatRideTime(_ seconds: TimeInterval) -> String {
        let minutes = max(0, Int(ceil(seconds / 60)))
        if minutes >= 60 {
            return "\(minutes / 60) h \(minutes % 60) m"
        }
        return "\(minutes) min"
    }


    // MARK: - Calculate Bicycle Route

    private func refreshPreview() {
        guard !navigating, !calculating, route != nil, let destination else { return }
        Task {
            await calculateRoute(resolvedDestination: destination)
        }
    }

    private func calculateRoute(
        completion: MKLocalSearchCompletion? = nil,
        resolvedDestination: MKMapItem? = nil
    ) async {

        let query = destinationText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !calculating, resolvedDestination != nil || completion != nil || !query.isEmpty else { return }

        calculating = true
        routeProgress = "Calculating..."
        focusedAddress = nil
        autocomplete.clear()
        if let completion { destinationText = addressText(for: completion) }
        clearRoute()
        defer { calculating = false }

        var startCoordinate = gps.location?.coordinate ?? demoStart
        demoRoute = !hasCustomStart && gps.location == nil
        if hasCustomStart {
            do {
                if customStart == nil {
                    customStart = try await searchAddress(startText, near: startCoordinate)
                }
                if let customStart { startCoordinate = customStart.location.coordinate }
            } catch {
                errorMessage = "Starting point search failed: \(error.localizedDescription)"
                return
            }
        }

        let target: MKMapItem
        do {
            if let resolvedDestination {
                target = resolvedDestination
            } else {
                target = try await searchAddress(query, completion: completion, near: startCoordinate)
            }
        } catch {
            errorMessage = "Destination search failed: \(error.localizedDescription)"
            return
        }

        do {
            destination = target

            routeOptions = try await cyclingRoutes(
                from: startCoordinate, to: target, usingOSM: useOSMRouting, showingProgress: true
            )
            guard !routeOptions.isEmpty else {
                errorMessage = "No cycling route available."
                return
            }
            previewStartCoordinate = startCoordinate
            selectedRouteIndex = preferredRouteIndex(in: routeOptions)
            selectRoute(routeOptions[selectedRouteIndex])

        } catch {

            errorMessage =
                "Routing failed: \(error.localizedDescription)"
        }
    }


    private func cyclingRoutes(
        from coordinate: CLLocationCoordinate2D, to target: MKMapItem,
        usingOSM: Bool, showingProgress: Bool = false
    ) async throws -> [BikeRoute] {
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
        request.destination = target
        request.transportType = .cycling
        request.requestsAlternateRoutes = !usingOSM
        if avoidHighways && !usingOSM {
            request.highwayPreference = .avoid
        }

        if usingOSM {
            let trace = RoutingTrace(preview: showingProgress)
            do {
                if showingProgress { routeProgress = "Finding the download area..." }
                trace.mark("apple.corridor.start")
                let preview = try? await MKDirections(request: request).calculate()
                trace.mark(preview == nil ? "apple.corridor.unavailable" : "apple.corridor.end")
                try Task.checkCancellation()
                let targetCoordinate = target.location.coordinate
                let start = MKMapPoint(coordinate)
                let end = MKMapPoint(targetCoordinate)
                let endpoints = MKMapRect(x: min(start.x, end.x), y: min(start.y, end.y),
                                          width: abs(start.x - end.x), height: abs(start.y - end.y))
                let rectangle = preview?.routes.first?.polyline.boundingMapRect.union(endpoints) ?? endpoints
                let routes = try await osmRouter.routes(
                    from: RoutePoint(lat: coordinate.latitude, lon: coordinate.longitude),
                    to: RoutePoint(lat: targetCoordinate.latitude, lon: targetCoordinate.longitude),
                    around: rectangle,
                    preferQuieterRoads: avoidHighways, trace: trace
                ) { message in
                    if showingProgress {
                        await MainActor.run { routeProgress = message }
                    }
                }
                trace.mark("finished routes=\(routes.count)")
                return routes
            } catch {
                trace.finish(error)
                throw error
            }
        }

        let response = try await MKDirections(request: request).calculate()
        return response.routes.map(BikeRoute.init(apple:))
    }

    private func preferredRouteIndex(in options: [BikeRoute]) -> Int {
        avoidHighways ? options.firstIndex { $0.hasHighways == false } ?? 0 : 0
    }

    private func selectRoute(_ selected: BikeRoute) {
        route = selected
        steps = selected.steps
        currentStep = 0
        distanceToStep = 0
        arrived = false
        previewFitRequest += 1
    }


    // MARK: - Start Navigation

    private func startNavigation() {

        guard let route,
              let location = gps.location,
              canStartRide else {
            return
        }

        currentStep = 0
        arrived = false
        rideProgress = RideProgress(polyline: route.polyline)
        offRoute = OffRouteDetector()
        rerouteMessage = nil
        turnCue = TurnCueProgress()
        navigating = true
        guidance.start(muted: muteRideDirections, instruction: currentInstruction)

        updateNavigation(location)
    }


    // MARK: - Update Live Navigation

    private func updateNavigation(
        _ location: CLLocation
    ) {

        guard navigating else { return }

        let distanceFromRoute = rideProgress?.update(with: MKMapPoint(location.coordinate))

        // Advance through the route instructions
        // when approaching the end of each step

        if !steps.isEmpty {

            while currentStep < steps.count - 1 {

                let distance = distanceToEnd(
                    of: steps[currentStep],
                    from: location
                )

                if distance > 30 {
                    break
                }

                currentStep += 1
            }

            distanceToStep = distanceToEnd(
                of: steps[currentStep],
                from: location
            )
        }

        // Detect arrival at the end of the route

        if let route = route,
           route.polyline.pointCount > 0 {

            let lastPoint = route.polyline.points()[
                route.polyline.pointCount - 1
            ].coordinate

            let endLocation = CLLocation(
                latitude: lastPoint.latitude,
                longitude: lastPoint.longitude
            )

            let distance = location.distance(from: endLocation)

            if distance < 30 &&
                (steps.isEmpty ||
                 currentStep == steps.count - 1) {

                arrived = true
                stopNavigation()
                return
            }
        }

        if let distanceFromRoute {
            checkForReroute(from: location, distance: distanceFromRoute)
        }
        guard rerouteTask == nil,
              abs(Date().timeIntervalSince(location.timestamp)) <= 15,
              (0...35).contains(location.horizontalAccuracy) else { return }
        if let distanceFromRoute, distanceFromRoute > 45 {
            guidance.publish(instruction: rerouteMessage ?? "Return to the route",
                             distance: nil, symbol: "exclamationmark.triangle")
        } else {
            updateGuidance()
        }
    }

    private func updateGuidance() {
        let upcoming = currentStep + 1
        if steps.indices.contains(upcoming) {
            let distance = max(25, Int((distanceToStep / 25).rounded()) * 25)
            guidance.publish(instruction: steps[upcoming].instructions,
                             distance: "In \(formatDistance(Double(distance)))")
        } else {
            guidance.publish(instruction: currentInstruction, distance: nil)
        }
        switch turnCue.next(current: currentStep, count: steps.count, distance: distanceToStep) {
        case let .approaching(step, metres):
            guidance.speak("In \(metres) metres, \(steps[step].instructions)")
        case let .turn(step):
            guidance.speak(steps[step].instructions)
        case nil:
            break
        }
    }

    private func checkForReroute(from location: CLLocation, distance: Double) {
        guard rerouteTask == nil, let destination, let route else { return }
        let now = Date()
        guard abs(now.timeIntervalSince(location.timestamp)) <= 15 else { return }
        let needsReroute = offRoute.observe(distance: distance, accuracy: location.horizontalAccuracy, at: location.timestamp)
        if (0...35).contains(location.horizontalAccuracy), distance <= 50 {
            rerouteMessage = nil
        }
        guard needsReroute else { return }

        rerouteMessage = nil
        guidance.publish(instruction: "Recalculating route…", distance: nil, symbol: "arrow.clockwise")
        rerouteTask = Task {
            defer {
                if !Task.isCancelled { rerouteTask = nil }
            }
            do {
                let options = try await cyclingRoutes(from: location.coordinate, to: destination,
                                                      usingOSM: route.usesOpenStreetMap)
                guard !Task.isCancelled, navigating else { return }
                let index = preferredRouteIndex(in: options)
                guard options.indices.contains(index) else {
                    rerouteMessage = "Couldn’t find a new route. Retrying if you remain off route."
                    guidance.publish(instruction: "Couldn’t find a new route", distance: nil,
                                     symbol: "exclamationmark.triangle")
                    return
                }

                let replacement = options[index]
                self.route = replacement
                previewStartCoordinate = location.coordinate
                routeOptions = options
                selectedRouteIndex = index
                steps = replacement.steps
                currentStep = 0
                distanceToStep = 0
                rideProgress = RideProgress(polyline: replacement.polyline)
                turnCue = TurnCueProgress()
                guidance.speak("New route. \(currentInstruction)")
                guidance.publish(instruction: currentInstruction, distance: nil)
                if let latest = gps.location {
                    updateNavigation(latest)
                }
            } catch {
                guard !Task.isCancelled, navigating else { return }
                rerouteMessage = "Couldn’t update the route. Retrying if you remain off route."
                guidance.publish(instruction: "Couldn’t update the route", distance: nil,
                                 symbol: "exclamationmark.triangle")
            }
        }
    }

    private func cancelReroute() {
        rerouteTask?.cancel()
        rerouteTask = nil
        rerouteMessage = nil
        offRoute = OffRouteDetector()
    }


    // MARK: - Distance to Navigation Step

    private func distanceToEnd(
        of step: BikeRoute.Step,
        from location: CLLocation
    ) -> Double {
        let endpoint = CLLocation(latitude: step.end.latitude, longitude: step.end.longitude)
        return location.distance(from: endpoint)
    }


    // MARK: - Navigation Instructions

    private var currentInstruction: String {

        guard currentStep < steps.count else {
            return "Follow the blue route"
        }

        return steps[currentStep].instructions
    }


    // MARK: - Stop Navigation

    private func stopNavigation() {

        cancelReroute()
        guidance.finish(arrived: arrived)
        navigating = false
        previewFitRequest += 1
    }


    // MARK: - Map Camera Controls

    private func centerOnUser() {

        guard let location = gps.location else {
            errorMessage = "GPS position unavailable."
            return
        }

        camera = .region(
            MKCoordinateRegion(
                center: location.coordinate,
                latitudinalMeters: 1000,
                longitudinalMeters: 1000
            )
        )
    }

    // MARK: - Clear Route

    private func clearRoute() {

        navigating = false
        arrived = false
        route = nil
        previewStartCoordinate = nil
        routeOptions = []
        selectedRouteIndex = 0
        destination = nil
        steps = []
        currentStep = 0
        errorMessage = ""
        demoRoute = false
    }


    // MARK: - Formatting

    private func formatDistance(
        _ distance: Double
    ) -> String {

        if distance >= 1000 {

            return String(
                format: "%.1f km",
                distance / 1000
            )
        }

        return "\(Int(distance)) m"
    }
}


private struct RouteOverviewMap: UIViewRepresentable {
    let polyline: MKPolyline
    let start: CLLocationCoordinate2D
    let destination: CLLocationCoordinate2D
    let destinationName: String
    let fitRequest: Int

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> OverviewMapView {
        let overview = OverviewMapView(frame: .zero)
        overview.map.delegate = context.coordinator
        return overview
    }

    func updateUIView(_ map: OverviewMapView, context: Context) {
        map.show(polyline, from: start, to: destination,
                 destinationName: destinationName, fitRequest: fitRequest)
    }

    final class OverviewMapView: UIView {
        let map = MKMapView(frame: .zero)
        private var route: MKPolyline?
        private var endpoints: [Endpoint] = []
        private var routeBounds: MKMapRect = .null
        private var fittedSize: CGSize = .zero
        private var fitRequest: Int?

        override init(frame: CGRect) {
            super.init(frame: frame)
            map.showsUserLocation = true
            map.showsCompass = false
            map.isRotateEnabled = false
            map.isPitchEnabled = false
            addSubview(map)
        }

        required init?(coder: NSCoder) {
            return nil
        }

        func show(_ polyline: MKPolyline, from start: CLLocationCoordinate2D,
                  to destination: CLLocationCoordinate2D, destinationName: String, fitRequest: Int) {
            if route !== polyline {
                if let route { map.removeOverlay(route) }
                map.removeAnnotations(endpoints)

                route = polyline
                endpoints = [
                    Endpoint(start, title: "Start", isStart: true),
                    Endpoint(destination, title: destinationName, isStart: false)
                ]
                map.addOverlay(polyline, level: .aboveRoads)
                map.addAnnotations(endpoints)

                let startPoint = MKMapPoint(start)
                let endPoint = MKMapPoint(destination)
                let endpointBounds = MKMapRect(x: min(startPoint.x, endPoint.x), y: min(startPoint.y, endPoint.y),
                                              width: max(1, abs(startPoint.x - endPoint.x)),
                                              height: max(1, abs(startPoint.y - endPoint.y)))
                let combined = polyline.boundingMapRect.union(endpointBounds)
                let minimumSpan = 140 * MKMapPointsPerMeterAtLatitude(start.latitude)
                routeBounds = combined.insetBy(dx: -max(0, minimumSpan - combined.width) / 2,
                                               dy: -max(0, minimumSpan - combined.height) / 2)
                fittedSize = .zero
            }

            if self.fitRequest != fitRequest {
                self.fitRequest = fitRequest
                fittedSize = .zero
            }
            if fittedSize != bounds.size { setNeedsLayout() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            map.frame = bounds
            let size = bounds.size
            guard size.width > 0, size.height > 0, size != fittedSize, !routeBounds.isNull else { return }

            // The map may gain or lose height when the summary, keyboard or safe area changes.
            // Fit after layout, leaving enough screen space for the endpoint pins.
            fittedSize = size
            let horizontal = min(30, size.width * 0.12)
            let padding = UIEdgeInsets(top: min(52, size.height * 0.25), left: horizontal,
                                      bottom: min(26, size.height * 0.15), right: horizontal)
            map.setVisibleMapRect(routeBounds, edgePadding: padding, animated: false)
        }
    }

    private final class Endpoint: NSObject, MKAnnotation {
        let coordinate: CLLocationCoordinate2D
        let title: String?
        let isStart: Bool

        init(_ coordinate: CLLocationCoordinate2D, title: String, isStart: Bool) {
            self.coordinate = coordinate
            self.title = title
            self.isStart = isStart
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let line = overlay as? MKPolyline else { return MKOverlayRenderer(overlay: overlay) }
            let renderer = MKPolylineRenderer(polyline: line)
            renderer.strokeColor = .systemBlue
            renderer.lineWidth = 6
            renderer.lineJoin = .round
            renderer.lineCap = .round
            return renderer
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard let endpoint = annotation as? Endpoint else { return nil }
            let identifier = "RouteEndpoint"
            let marker = (mapView.dequeueReusableAnnotationView(withIdentifier: identifier) as? MKMarkerAnnotationView)
                ?? MKMarkerAnnotationView(annotation: endpoint, reuseIdentifier: identifier)
            marker.annotation = endpoint
            marker.markerTintColor = endpoint.isStart ? .systemGreen : .systemRed
            marker.glyphImage = UIImage(systemName: endpoint.isStart ? "bicycle" : "flag.fill")
            marker.titleVisibility = .hidden
            marker.displayPriority = .required
            marker.collisionMode = .none
            marker.canShowCallout = true
            return marker
        }
    }
}


private struct RouteThumbnail: View {
    static let size = CGSize(width: 104, height: 72)
    let polyline: MKPolyline
    let bounds: MKMapRect
    let snapshot: MKMapSnapshotter.Snapshot?

    static func makeSnapshot(bounds: MKMapRect) async throws -> MKMapSnapshotter.Snapshot {
        let options = MKMapSnapshotter.Options()
        options.size = size
        options.preferredConfiguration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)

        // Use one map and scale for all alternatives, with extra room for the endpoints.
        let minimumSpan = 160 * MKMapPointsPerMeterAtLatitude(MKMapPoint(x: bounds.midX, y: bounds.midY).coordinate.latitude)
        let scale = max(max(bounds.width, minimumSpan) / (size.width - 24),
                        max(bounds.height, minimumSpan) / (size.height - 24))
        let width = size.width * scale
        let height = size.height * scale
        options.mapRect = MKMapRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2,
                                    width: width, height: height)
        let renderer = MKMapSnapshotter(options: options)
        return try await withTaskCancellationHandler {
            try await renderer.start()
        } onCancel: {
            renderer.cancel()
        }
    }

    var body: some View {
        Canvas { context, size in
            let points = UnsafeBufferPointer(start: polyline.points(), count: polyline.pointCount)
            guard let first = points.first, let last = points.last, !bounds.isNull else { return }

            let inset: CGFloat = 8
            let scale = min((size.width - 2 * inset) / max(1, bounds.width),
                            (size.height - 2 * inset) / max(1, bounds.height))
            func project(_ point: MKMapPoint) -> CGPoint {
                if let snapshot { return snapshot.point(for: point.coordinate) }
                return CGPoint(x: size.width / 2 + (point.x - bounds.midX) * scale,
                        y: size.height / 2 + (point.y - bounds.midY) * scale)
            }

            var path = Path()
            path.move(to: project(first))
            for point in points.dropFirst() {
                path.addLine(to: project(point))
            }
            context.stroke(path, with: .color(.white.opacity(0.9)),
                           style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            context.stroke(path, with: .color(.blue), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))

            let start = project(first)
            let end = project(last)
            context.fill(Path(ellipseIn: CGRect(x: start.x - 2.5, y: start.y - 2.5, width: 5, height: 5)),
                         with: .color(.green))
            context.fill(Path(ellipseIn: CGRect(x: end.x - 2.5, y: end.y - 2.5, width: 5, height: 5)),
                         with: .color(.red))
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background {
            if let snapshot {
                Image(uiImage: snapshot.image).resizable()
            } else {
                Color.blue.opacity(0.09)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityHidden(true)
    }
}

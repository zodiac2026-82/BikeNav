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

    func setHeadingUpdates(_ enabled: Bool) {
        if enabled && CLLocationManager.headingAvailable() {
            manager.headingFilter = 3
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
    @State private var navigationHeading: CLLocationDirection?
    @State private var presentedHeading: CLLocationDirection?
    @State private var cameraLocation: CLLocation?

    @State private var destinationText = ""
    @State private var destination: MKMapItem?

    @State private var route: BikeRoute?
    @State private var routeOptions: [BikeRoute] = []
    @State private var selectedRouteIndex = 0
    @State private var showingRouteDetails = false
    @AppStorage("avoidHighways") private var avoidHighways = false
    @State private var steps: [BikeRoute.Step] = []
    @State private var adelaideRouter = AdelaideRouter()
    @AppStorage("useAdelaidePilot") private var useOSMRouting = false
    @State private var currentStep = 0

    @State private var navigating = false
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
                // Interactive map

                Map(position: $camera) {

                    UserAnnotation()

                    if demoRoute {
                        Marker(
                            "Demo start",
                            coordinate: demoStart
                        )
                        .tint(.green)
                    }

                    if let customStart, route != nil, !navigating {
                        Marker(customStart.name ?? "Starting point", coordinate: customStart.location.coordinate)
                            .tint(.green)
                    }

                    if let destination = destination {
                        Marker(item: destination)
                            .tint(.red)
                    }

                    if let route = route {
                        MapPolyline(route.polyline)
                            .stroke(.blue, lineWidth: 6)
                    }
                }
                .mapStyle(.standard(elevation: navigating ? .realistic : .flat))
                .mapControls {
                    MapCompass()
                    MapScaleView()
                }
                .overlay(alignment: .bottomTrailing) {

                    Button {
                        if navigating {
                            rotateNavigationMap.toggle()
                            gps.setHeadingUpdates(rotateNavigationMap)
                            navigationHeading = nil
                            if let location = gps.location {
                                updateNavigationCamera(location, force: true)
                            }
                        } else {
                            centerOnUser()
                        }
                    } label: {
                        Image(systemName: navigating && !rotateNavigationMap ? "location.north" : "location.fill")
                            .font(.title2)
                            .padding(14)
                            .background(.regularMaterial)
                            .clipShape(Circle())
                            .shadow(radius: 3)
                    }
                    .accessibilityLabel(navigating
                        ? (rotateNavigationMap ? "Switch to north up" : "Follow phone heading")
                        : "Centre on my location")
                    .padding()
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
        .task(id: navigating && rotateNavigationMap) {
            guard navigating, rotateNavigationMap else { return }
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .milliseconds(280))
                } catch {
                    return
                }
                if let location = gps.location {
                    updateNavigationCamera(location)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            if navigating { gps.updateHeadingOrientation() }
        }
        .onChange(of: navigating) { _, active in
            gps.setHeadingUpdates(active && rotateNavigationMap)
            UIApplication.shared.isIdleTimerDisabled = active
        }
        .onDisappear {
            cancelReroute()
            gps.setHeadingUpdates(false)
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }


    // MARK: - Route Planning

    private var searchPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("BikeNav", systemImage: "bicycle")
                    .font(.title2.bold())

                Spacer()

                Button {
                    focusedAddress = nil
                    showingFavourites = true
                } label: {
                    Label("Favourites", systemImage: "star")
                        .font(.subheadline.weight(.semibold))
                }
                .disabled(calculating)
            }

            addressInput(.start, text: $startText)
            addressInput(.destination, text: $destinationText)

            if focusedAddress == nil {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("OSM routing", isOn: $useOSMRouting)
                    Toggle(useOSMRouting ? "Prefer quieter roads" : "Avoid highways",
                           isOn: $avoidHighways)
                    if useOSMRouting {
                        Text("Uses downloaded OpenStreetMap data for cycling routes in Adelaide.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.subheadline)
                .disabled(calculating)
            }

            Button {
                Task { await calculateRoute() }
            } label: {
                HStack {
                    if calculating {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: "bicycle")
                    }
                    Text(calculating ? routeProgress : "Preview route")
                }
                .fontWeight(.semibold)
                .frame(maxWidth: .infinity)
                .padding(6)
            }
            .buttonStyle(.borderedProminent)
            .disabled(calculating || destinationText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            if gps.location == nil && !hasCustomStart && focusedAddress == nil {
                Label("No GPS yet. Preview uses central Adelaide.", systemImage: "location.slash")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding()
        .background(.regularMaterial)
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
        .padding(.vertical, 8)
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

        VStack(alignment: .leading, spacing: 12) {

            HStack {
                Text(destination?.name ?? "Destination")
                    .font(.headline)
                Spacer()
                if let destination {
                    let saved = favourites.contains { $0.matches(destination) }
                    Button {
                        toggleFavourite(destination)
                    } label: {
                        Image(systemName: saved ? "star.fill" : "star")
                            .font(.title3)
                            .foregroundStyle(saved ? Color.orange : Color.accentColor)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(saved ? "Remove from favourites" : "Save destination to favourites")
                }
            }

            if arrived {

                Label(
                    "Destination reached",
                    systemImage: "checkmark.circle.fill"
                )
                .foregroundStyle(.green)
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

            HStack {

                VStack(alignment: .leading) {

                    Text(formatDistance(route.distance))
                        .font(.title.bold())

                    Text("Distance")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                VStack(alignment: .trailing) {

                    Text(
                        "\(max(1, Int(route.expectedTravelTime / 60))) min"
                    )
                    .font(.title.bold())

                    Text("Estimated time")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if route.hasHighways == true {
                Label("Includes highways", systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
            }

            if route.usesOpenStreetMap {
                Link("Routing data © OpenStreetMap contributors",
                     destination: URL(string: "https://www.openstreetmap.org/copyright")!)
                    .font(.caption)
            }

            Button(routeOptions.count > 1 ? "Compare \(routeOptions.count) routes" : "Route details") {
                showingRouteDetails = true
            }

            Button {

                startNavigation()

            } label: {

                Label(
                    "Start navigation",
                    systemImage: "location.fill"
                )
                .fontWeight(.semibold)
                .frame(maxWidth: .infinity)
                .padding(8)
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)
            .disabled(!canStartRide || calculating || arrived)
        }
        .padding()
        .background(.regularMaterial)
    }


    private var routeDetails: some View {
        let shortest = routeOptions.map(\.distance).min()
        let quickest = routeOptions.map(\.expectedTravelTime).min()

        return NavigationStack {
            List {
                ForEach(routeOptions.indices, id: \.self) { index in
                    let option = routeOptions[index]
                    Button {
                        selectedRouteIndex = index
                        selectRoute(option)
                        showingRouteDetails = false
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Route \(index + 1)")
                                    .font(.headline)
                                Spacer()
                                if index == selectedRouteIndex {
                                    Label("Selected", systemImage: "checkmark")
                                        .font(.subheadline)
                                }
                            }

                            if !option.name.isEmpty {
                                Text(option.name)
                            }

                            Text("\(formatDistance(option.distance)) · \(max(1, Int(option.expectedTravelTime / 60))) min")
                                .monospacedDigit()

                            if routeOptions.count > 1 {
                                if option.distance == shortest {
                                    Label("Shortest distance", systemImage: "ruler")
                                }
                                if option.expectedTravelTime == quickest {
                                    Label("Quickest estimate", systemImage: "clock")
                                }
                            }

                            if let hasHighways = option.hasHighways {
                                Text(hasHighways ? "Includes highways" : "No highways reported")
                            }

                            ForEach(Array(option.advisoryNotices.enumerated()), id: \.offset) { _, notice in
                                Label(notice, systemImage: "exclamationmark.triangle")
                            }
                        }
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .navigationTitle(routeOptions.count > 1 ? "Compare routes" : "Route details")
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


    // MARK: - Navigation Header

    private var navigationHeader: some View {

        VStack(alignment: .leading, spacing: 8) {

            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "location.north.line")
                    .font(.system(size: 32))
                    .accessibilityHidden(true)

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
        guard !calculating, route != nil, let destination else { return }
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
            if showingProgress { routeProgress = "Finding the download area..." }
            let preview = try? await MKDirections(request: request).calculate()
            try Task.checkCancellation()
            let targetCoordinate = target.location.coordinate
            let start = MKMapPoint(coordinate)
            let end = MKMapPoint(targetCoordinate)
            let endpoints = MKMapRect(x: min(start.x, end.x), y: min(start.y, end.y),
                                      width: abs(start.x - end.x), height: abs(start.y - end.y))
            let rectangle = preview?.routes.first?.polyline.boundingMapRect.union(endpoints) ?? endpoints
            if showingProgress { routeProgress = "Preparing OSM route..." }
            return try await adelaideRouter.routes(
                from: RoutePoint(lat: coordinate.latitude, lon: coordinate.longitude),
                to: RoutePoint(lat: targetCoordinate.latitude, lon: targetCoordinate.longitude),
                window: AdelaideRouter.Window(rectangle),
                preferQuieterRoads: avoidHighways
            )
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
        showRouteOverview()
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
        navigationHeading = nil
        presentedHeading = nil
        cameraLocation = nil
        navigating = true

        updateNavigation(location)
    }


    // MARK: - Update Live Navigation

    private func updateNavigation(
        _ location: CLLocation
    ) {

        guard navigating else { return }

        updateNavigationCamera(location)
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
                    return
                }

                let replacement = options[index]
                self.route = replacement
                routeOptions = options
                selectedRouteIndex = index
                steps = replacement.steps
                currentStep = 0
                distanceToStep = 0
                rideProgress = RideProgress(polyline: replacement.polyline)
                if let latest = gps.location {
                    updateNavigation(latest)
                }
            } catch {
                guard !Task.isCancelled, navigating else { return }
                rerouteMessage = "Couldn’t update the route. Retrying if you remain off route."
            }
        }
    }

    private func cancelReroute() {
        rerouteTask?.cancel()
        rerouteTask = nil
        rerouteMessage = nil
        offRoute = OffRouteDetector()
    }


    private func updateNavigationCamera(_ location: CLLocation, force: Bool = false) {
        let course = location.course >= 0 && location.speed > 1 ? location.course : nil
        let target = gps.heading ?? course ?? navigationHeading ?? 0
        let heading: CLLocationDirection
        if !rotateNavigationMap {
            heading = 0
        } else if let previous = navigationHeading, !force {
            // Use the shortest turn across north and damp small compass swings.
            let delta = headingDelta(from: previous, to: target)
            let next = abs(delta) < 1 ? target : previous + delta * (abs(delta) >= 35 ? 0.45 : 0.25)
            heading = (next + 360).truncatingRemainder(dividingBy: 360)
        } else {
            heading = target
        }
        if navigationHeading != heading { navigationHeading = heading }

        let turned = presentedHeading.map { abs(headingDelta(from: $0, to: heading)) >= 3 } ?? true
        let moved = cameraLocation.map { location.distance(from: $0) >= 5 } ?? true
        guard force || turned || moved else { return }

        let shouldAnimate = cameraLocation != nil && !reduceMotion
        presentedHeading = heading
        cameraLocation = location
        withAnimation(shouldAnimate ? .easeOut(duration: 0.28) : nil) {
            camera = .camera(MapCamera(centerCoordinate: location.coordinate,
                                       distance: 650, heading: heading, pitch: 50))
        }
    }

    private func headingDelta(from previous: CLLocationDirection, to target: CLLocationDirection) -> Double {
        (target - previous + 540).truncatingRemainder(dividingBy: 360) - 180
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
        navigating = false
        showRouteOverview()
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

    private func showRouteOverview() {

        guard let route = route else { return }

        let rect = route.polyline.boundingMapRect

        let paddingX = max(rect.size.width * 0.20, 500)
        let paddingY = max(rect.size.height * 0.20, 500)

        camera = .rect(
            rect.insetBy(
                dx: -paddingX,
                dy: -paddingY
            )
        )
    }


    // MARK: - Clear Route

    private func clearRoute() {

        navigating = false
        arrived = false
        route = nil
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

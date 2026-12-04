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


// MARK: - Destination Autocomplete

final class DestinationAutocomplete: NSObject, ObservableObject,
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


// MARK: - Main Application View

struct ContentView: View {

    @StateObject private var gps = LocationManager()
    @StateObject private var autocomplete = DestinationAutocomplete()
    @FocusState private var destinationFocused: Bool

    // Default location for testing without GPS
    private let demoStart = CLLocationCoordinate2D(
        latitude: -34.9285,
        longitude: 138.6007
    )

    @State private var camera: MapCameraPosition = .automatic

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

            if destinationFocused && !navigating {
                destinationSuggestions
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

                    if let destination = destination {
                        Marker(item: destination)
                            .tint(.red)
                    }

                    if let route = route {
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
                        if navigating, let location = gps.location {
                            rotateNavigationMap.toggle()
                            updateNavigationCamera(location)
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
        .onReceive(gps.$heading.compactMap { $0 }) { heading in
            if navigating, rotateNavigationMap, let location = gps.location {
                updateNavigationCamera(location, deviceHeading: heading)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            if navigating { gps.updateHeadingOrientation() }
        }
        .onChange(of: navigating) { _, active in
            gps.setHeadingUpdates(active)
            UIApplication.shared.isIdleTimerDisabled = active
        }
        .onDisappear {
            cancelReroute()
            gps.setHeadingUpdates(false)
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }


    // MARK: - Destination Search

    private var searchPanel: some View {

        VStack(alignment: .leading, spacing: 12) {

            HStack {

                Image(systemName: "bicycle")
                    .font(.title)

                Text("BikeNav")
                    .font(.title2.bold())

                Spacer()

                Text("v0.1")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack {

                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)

                TextField(
                    "Enter destination",
                    text: $destinationText
                )
                .focused($destinationFocused)
                .disabled(calculating)
                .onChange(of: destinationText) { _, text in
                    guard destinationFocused, !calculating else { return }
                    autocomplete.update(text, near: gps.location?.coordinate ?? demoStart)
                }
                .onChange(of: destinationFocused) { _, focused in
                    if focused && !calculating {
                        autocomplete.update(destinationText, near: gps.location?.coordinate ?? demoStart)
                    } else {
                        autocomplete.clear()
                    }
                }
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit {
                    if !calculating &&
                        !destinationText.isEmpty {
                        Task {
                            await calculateRoute()
                        }
                    }
                }

                if !destinationText.isEmpty {

                    Button {
                        clearRoute()
                        destinationText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .disabled(calculating)
                }

                if destinationFocused {
                    Button("Done") {
                        destinationFocused = false
                    }
                    .font(.subheadline)
                }
            }
            .padding(12)
            .background(Color.gray.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 10))

            if !destinationFocused {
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

                Task {
                    await calculateRoute()
                }

            } label: {

                HStack {

                    if calculating {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Image(systemName: "bicycle")
                    }

                    Text(
                        calculating
                        ? routeProgress
                        : "Preview route"
                    )
                }
                .fontWeight(.semibold)
                .frame(maxWidth: .infinity)
                .padding(6)
            }
            .buttonStyle(.borderedProminent)
            .disabled(
                calculating ||
                destinationText.trimmingCharacters(
                    in: .whitespacesAndNewlines
                ).isEmpty
            )

            if gps.location == nil && !destinationFocused {

                Label(
                    "No GPS yet. Preview uses central Adelaide.",
                    systemImage: "location.slash"
                )
                .font(.caption)
                .foregroundStyle(.orange)
            }
        }
        .padding()
        .background(.regularMaterial)
    }


    private var destinationSuggestions: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if autocomplete.results.isEmpty {
                    Text(
                        destinationText.trimmingCharacters(in: .whitespacesAndNewlines).count < 2
                        ? "Enter a street address, suburb or town."
                        : "Keep typing for suggestions, or tap Preview route to search."
                    )
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
                }

                ForEach(autocomplete.results, id: \.self) { suggestion in
                    Button {
                        Task {
                            await calculateRoute(completion: suggestion)
                        }
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: "mappin")
                                .foregroundStyle(.secondary)

                            VStack(alignment: .leading, spacing: 4) {
                                Text(suggestion.title)
                                    .foregroundStyle(.primary)

                                if !suggestion.subtitle.isEmpty {
                                    Text(suggestion.subtitle)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .fixedSize(horizontal: false, vertical: true)

                            Spacer()
                        }
                        .padding(.vertical, 11)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Divider()
                }
            }
            .padding(.horizontal)
        }
        .scrollDismissesKeyboard(.never)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }


    // MARK: - Route Preview

    private func routePreview(_ route: BikeRoute) -> some View {

        VStack(alignment: .leading, spacing: 12) {

            Text(destination?.name ?? "Destination")
                .font(.headline)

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
            .disabled(
                demoRoute ||
                gps.location == nil ||
                calculating ||
                arrived
            )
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

            HStack {

                Image(systemName: "location.north.line")
                    .font(.system(size: 36))

                VStack(alignment: .leading, spacing: 5) {

                    Text(currentInstruction)
                        .font(.title2.bold())

                    if !steps.isEmpty {

                        Text(
                            "\(formatDistance(distanceToStep)) to step end"
                        )
                        .font(.headline)
                    }
                }

                Spacer()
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
                HStack(alignment: .top, spacing: 6) {
                    rideMetric(String(format: "%.1f", gps.speed), label: "km/h")
                    rideMetric(formatDistance(distance), label: "Distance left")
                    rideMetric(formatRideTime(seconds), label: "Time left")
                    rideMetric(context.date.addingTimeInterval(seconds).formatted(date: .omitted, time: .shortened),
                               label: "Arrival")
                }
            }

            HStack {
                if !steps.isEmpty {
                    Text("Step \(currentStep + 1) of \(steps.count)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(role: .destructive) {
                    stopNavigation()
                } label: {
                    Label("End ride", systemImage: "stop.fill")
                }
                .buttonStyle(.bordered)
            }
        }
        .padding()
        .background(.regularMaterial)
    }

    private func rideMetric(_ value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value)
                .font(.headline)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.65)
            Text(label)
                .font(.caption)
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
        destinationFocused = false
        autocomplete.clear()
        if let completion {
            destinationText = [completion.title, completion.subtitle]
                .filter { !$0.isEmpty }
                .joined(separator: ", ")
        }
        errorMessage = ""
        arrived = false
        route = nil
        routeOptions = []
        selectedRouteIndex = 0
        destination = nil
        steps = []
        currentStep = 0

        defer {
            calculating = false
        }

        // Use current GPS position, or a demo location

        let startCoordinate = gps.location?.coordinate
            ?? demoStart

        demoRoute = gps.location == nil

        do {

            let target: MKMapItem
            if let resolvedDestination {
                target = resolvedDestination
            } else {
                let searchRequest: MKLocalSearch.Request
                if let completion {
                    searchRequest = MKLocalSearch.Request(completion: completion)
                } else {
                    searchRequest = MKLocalSearch.Request()
                    searchRequest.naturalLanguageQuery = query
                }

                searchRequest.region = MKCoordinateRegion(
                    center: startCoordinate,
                    latitudinalMeters: 30000,
                    longitudinalMeters: 30000
                )

                let searchResponse = try await MKLocalSearch(request: searchRequest).start()
                guard let match = searchResponse.mapItems.first else {
                    errorMessage = "Destination not found."
                    return
                }
                target = match
            }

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
              !demoRoute else {
            return
        }

        currentStep = 0
        arrived = false
        rideProgress = RideProgress(polyline: route.polyline)
        offRoute = OffRouteDetector()
        rerouteMessage = nil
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


    private func updateNavigationCamera(_ location: CLLocation, deviceHeading: CLLocationDirection? = nil) {
        let course = location.course >= 0 && location.speed > 1 ? location.course : 0
        let heading = rotateNavigationMap ? (deviceHeading ?? gps.heading ?? course) : 0
        camera = .camera(MapCamera(centerCoordinate: location.coordinate,
                                   distance: 650, heading: heading, pitch: 0))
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

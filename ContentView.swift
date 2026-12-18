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
    var name: String
    let address: String
    let latitude: Double
    let longitude: Double
    var originalName: String?

    var mapItem: MKMapItem {
        let coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        let item = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
        item.name = name
        return item
    }

    func matches(_ item: MKMapItem, resolvedAddress: String) -> Bool {
        let coordinate = item.location.coordinate
        let savedLocation = CLLocation(latitude: latitude, longitude: longitude)
        let itemLocation = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        return savedLocation.distance(from: itemLocation) < 8 &&
            (address.localizedCaseInsensitiveCompare(resolvedAddress) == .orderedSame ||
             item.name == nil || name == item.name || originalName == item.name)
    }
}


// MARK: - Main Application View

struct ContentView: View {
    private enum PlanningMode: Hashable {
        case destination, loop
    }


    @StateObject private var gps = LocationManager()
    @StateObject private var autocomplete = AddressAutocomplete()
    private enum AddressField: Hashable, Identifiable {
        case start, destination

        var id: Self { self }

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
    @FocusState private var loopDistanceFocused: Bool
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var startText = ""
    @State private var planningMode = PlanningMode.destination
    @State private var loopDistanceText = "25"
    @State private var customStart: MKMapItem?
    @State private var favouriteField: AddressField?
    @State private var showingRideHistory = false
    @State private var completedRide: RideRecord?
    @State private var rideRecording: RideRecording?
    @State private var rideHistory: [RideRecord] = []
    @State private var rideHistoryError: String?
    private let rideHistoryStore = RideHistoryStore()
    @State private var favouriteToAdd: FavouriteDestination?
    @State private var favouriteToRename: FavouriteDestination?
    @ScaledMetric(relativeTo: .largeTitle) private var turnDistanceSize: CGFloat = 32
    @ScaledMetric(relativeTo: .title) private var compactTurnDistanceSize: CGFloat = 29
    @ScaledMetric(relativeTo: .title2) private var rideMetricSize: CGFloat = 35
    @ScaledMetric(relativeTo: .title2) private var compactRideMetricSize: CGFloat = 28

    private let plannerPadding: CGFloat = 17
    private let planningMapControlSize: CGFloat = 39
    @State private var satelliteMap = false
    @State private var showingSavedRoutes = false
    @State private var showingWaypoints = false
    @State private var namingRoute = false
    @State private var showingRideOptions = false
    @State private var routeName = ""
    @State private var savedRoutes = SavedRideRoute.load()
    @State private var offlineRideIDs = OfflineRide.downloadedIDs()
    @State private var offlineDownloads: [UUID: String] = [:]
    @State private var activeOfflineRide: UUID?
    @AppStorage("hasSeenBikeNavWelcome") private var hasSeenWelcome = false
    @State private var waypoints: [RideWaypoint] = []
    @State private var routeWaypointPlan: [RideWaypoint] = []
    @State private var waypointsBeforeEditing: [RideWaypoint] = []
    @State private var openedSavedRoute = false
    @State private var pinnedDestination: RideWaypoint?
    @State private var remainingWaypoints: [RideWaypoint] = []
    @State private var waypointLegIndex = 0
    @AppStorage("preferredOSMProfile") private var preferredOSMProfile: OSMRouteProfile = .balanced
    @AppStorage("osmBicycleType") private var osmBicycleTypeRaw = ValhallaBicycleType.hybrid.rawValue
    @AppStorage("osmRouteStyle") private var osmRouteStyleRaw = ValhallaRouteStyle.bikeFriendly.rawValue
    @AppStorage("osmAvoidBadSurfaces") private var osmAvoidBadSurfaces = false
    @AppStorage("osmUseTracks") private var osmUseTracks = false
    @AppStorage("osmUseLivingStreets") private var osmUseLivingStreets = false
    @AppStorage("osmAvoidFerries") private var osmAvoidFerries = false
    @AppStorage("osmPreferBikeInfrastructure") private var osmPreferBikeInfrastructure = false

    private var osmBicycleType: ValhallaBicycleType {
        get { ValhallaBicycleType(rawValue: osmBicycleTypeRaw) ?? .hybrid }
        set { osmBicycleTypeRaw = newValue.rawValue }
    }
    private var osmRouteStyle: ValhallaRouteStyle {
        get { ValhallaRouteStyle(rawValue: osmRouteStyleRaw) ?? .bikeFriendly }
        set { osmRouteStyleRaw = newValue.rawValue }
    }

    @AppStorage("preferGentlerClimbs") private var preferGentlerClimbs = false
    @AppStorage("learnMyRoutes") private var learnMyRoutes = false
    @AppStorage("learnedDetoursV1") private var learnedDetoursData = Data()
    @State private var routeLearning: RouteLearningRide?
    @State private var preRideLoop: (route: BikeRoute, options: [BikeRoute], start: CLLocationCoordinate2D?)?
    @AppStorage("eBikeMode") private var eBikeMode = false
    @AppStorage("eBikeCruisingSpeed") private var eBikeCruisingSpeed = 23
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
        if route?.isLoop == true, let previewStartCoordinate {
            let start = CLLocation(latitude: previewStartCoordinate.latitude, longitude: previewStartCoordinate.longitude)
            return location.distance(from: start) <= 100
        }
        guard let customStart else { return true }
        return location.distance(from: customStart.location) <= 100
    }

    // Default location for testing without GPS
    private let demoStart = CLLocationCoordinate2D(
        latitude: -34.9285,
        longitude: 138.6007
    )

    @State private var planningRegion: MKCoordinateRegion?
    @State private var centreMapRequest = 0

    @State private var destinationText = ""
    @State private var destination: MKMapItem?

    @State private var route: BikeRoute?
    @State private var previewStartCoordinate: CLLocationCoordinate2D?
    @State private var previewFitRequest = 0
    @State private var routeOptions: [BikeRoute] = []
    @State private var selectedRouteIndex = 0
    @State private var showingRouteDetails = false
    @State private var routeTerrain: [UUID: RouteTerrain] = [:]
    @State private var routeSurfaces: [UUID: RouteSurface] = [:]
    @State private var routeThumbnailMap: (routeID: UUID, snapshot: MKMapSnapshotter.Snapshot)?
    @AppStorage("avoidHighways") private var avoidHighways = false
    @State private var steps: [BikeRoute.Step] = []
    private let osmRouter = GeofabrikRouter.shared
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
    @State private var navigationZoomReset = 0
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
        mainContent
        .sheet(item: $completedRide) { ride in
            FinishedRideView(ride: ride) {
                rideHistory = try rideHistoryStore.saving(ride)
                rideHistoryError = nil
            }
        }
        .sheet(isPresented: $showingRideHistory) {
            RideHistoryView(rides: rideHistory, loadError: rideHistoryError) { id in
                rideHistory = try rideHistoryStore.deleting(id)
                rideHistoryError = nil
            }
        }
        .sheet(isPresented: $showingSavedRoutes) {
            RouteLibraryView(routes: savedRoutes, offlineIDs: offlineRideIDs, downloads: offlineDownloads,
                             open: openSavedRoute, add: addSavedRoute, remove: removeSavedRoutes,
                             download: downloadSavedRide, removeDownload: removeOfflineRide)
        }
        .sheet(isPresented: $showingWaypoints, onDismiss: {
            if waypoints != waypointsBeforeEditing { refreshAfterWaypointEdit() }
        }) {
            WaypointPlanner(centre: previewStartCoordinate ?? searchCentre, waypoints: $waypoints,
                            setDestination: planningMode == .destination ? setWaypointDestination : nil)
        }
        .sheet(isPresented: $showingRideOptions) {
            RideOptionsView(prefersOSM: $prefersOSMRouting, avoidHighways: $avoidHighways,
                            profile: $preferredOSMProfile, preferGentlerClimbs: $preferGentlerClimbs,
                            learnMyRoutes: $learnMyRoutes,
                            eBike: $eBikeMode, cruisingSpeed: $eBikeCruisingSpeed,
                            bicycleType: Binding(get: { osmBicycleType }, set: { osmBicycleTypeRaw = $0.rawValue }),
                            routeStyle: Binding(get: { osmRouteStyle }, set: { osmRouteStyleRaw = $0.rawValue }),
                            avoidBadSurfaces: $osmAvoidBadSurfaces, useTracks: $osmUseTracks,
                            useLivingStreets: $osmUseLivingStreets, avoidFerries: $osmAvoidFerries,
                            preferBikeInfrastructure: $osmPreferBikeInfrastructure,
                            osmReady: osmPreparation.isReady)
        }
        .onChange(of: showingRideOptions) { wasShowing, isShowing in
            if wasShowing && !isShowing { refreshPreview() }
        }
        .alert("Save route", isPresented: $namingRoute) {
            TextField("Route name", text: $routeName)
            Button("Save") { saveCurrentRoute() }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(item: $favouriteToAdd) { favourite in
            FavouriteNameEditor(favourite: favourite, isNew: true, onSave: saveFavourite)
        }
        .fullScreenCover(isPresented: Binding(get: { !hasSeenWelcome }, set: { if !$0 { hasSeenWelcome = true } })) {
            welcomeScreen
                .onAppear { gps.start() }
        }
        .onReceive(gps.$location.compactMap { $0 }) { location in
            if !offeredOSMLocation, !osmPreparation.isReady {
                offeredOSMLocation = true
                Task { await osmPreparation.offer(location.coordinate) }
            }
        }
        .task { await osmPreparation.restore() }
    }

    private var welcomeScreen: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Label("BikeNav", systemImage: "bicycle")
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)

                VStack(alignment: .leading, spacing: 8) {
                    Text("No-frills bike navigation")
                        .font(.title2.bold())
                    Text("Plan a ride in a few taps. Get spoken turn-by-turn directions, see your next turn on the lock screen, and save favourite places and routes.")
                }

                VStack(alignment: .leading, spacing: 8) {
                    Label("Apple Maps routing", systemImage: "map")
                        .font(.headline)
                    Text("BikeNav uses Apple Maps cycling directions by default.")
                }

                VStack(alignment: .leading, spacing: 8) {
                    Label("OpenStreetMap routing", systemImage: "arrow.triangle.branch")
                        .font(.headline)
                    Text("Once your regional data is ready, turn on OSM routing in Ride preferences to compare Direct, Balanced and Quieter routes when available.")
                    switch osmPreparation.status {
                    case .waiting:
                        Text("The regional download starts when BikeNav has your location or you set a starting point.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    case .ready:
                        Label("Regional OSM data ready", systemImage: "checkmark.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    default:
                        osmDownloadStatus
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Label("Rides without reception", systemImage: "arrow.down.circle")
                        .font(.headline)
                    Text("Download a saved ride before you leave. You can follow it offline, and OSM directions can reroute within the downloaded area.")
                }
            }
            .frame(maxWidth: 520, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) {
            Button {
                hasSeenWelcome = true
            } label: {
                Text("Get started")
                    .fontWeight(.semibold)
                    .frame(maxWidth: 520)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding()
            .frame(maxWidth: .infinity)
            .background(.regularMaterial)
        }
    }

    private var mainContent: some View {
        VStack(spacing: 0) {

            // Top panel

            if navigating {
                navigationHeader.zIndex(1)
            } else {
                searchPanel
            }

            if let focusedAddress, !navigating {
                addressSuggestions(for: focusedAddress)
            } else {
                mapPanel
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .padding(.vertical, navigating ? -22 : 0)

                if !navigating, activeOfflineRide == nil, let route {
                    RouteElevationView(polyline: route.polyline, routeDistance: route.distance)
                        .id(route.id)
                }

                // Bottom panel

                if navigating {
                    navigationFooter.zIndex(1)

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

            if hasSeenWelcome { gps.start() }

            if planningRegion == nil {
                setPlanningRegion(center: demoStart, metres: 12000)
            }
        }
        .onReceive(
            gps.$location.compactMap { $0 }
        ) { location in

            if navigating {
                updateNavigation(location)

            } else if !didCenter && route == nil {
                didCenter = true

                setPlanningRegion(center: location.coordinate, metres: 1500)
            }
        }
        .onChange(of: customStart.map { [$0.location.coordinate.latitude, $0.location.coordinate.longitude] }) {
            if gps.location == nil, let customStart {
                Task { await osmPreparation.offer(customStart.location.coordinate) }
            }
        }
        .sheet(isPresented: $showingRouteDetails) {
            routeDetails
        }
        .onChange(of: useOSMRouting) {
            if !showingRideOptions { refreshPreview() }
        }
        .sheet(item: $favouriteField) { field in
            favouritesSheet(for: field)
        }
        .onChange(of: focusedAddress) { _, field in
            autocomplete.clear()
            guard let field else { return }
            updateSuggestions(for: field)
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
                          followsHeading: rotateNavigationMap, reduceMotion: reduceMotion,
                          zoomResetRequest: navigationZoomReset, satellite: satelliteMap)
                .overlay(alignment: .bottomTrailing) {
                    VStack(spacing: 10) {
                        Button {
                            satelliteMap.toggle()
                        } label: {
                            Image(systemName: satelliteMap ? "map" : "square.3.layers.3d")
                                .foregroundStyle(.primary)
                        }
                        .accessibilityLabel(satelliteMap ? "Show street map" : "Show satellite map")
                        Button {
                            rotateNavigationMap.toggle()
                            navigationZoomReset += 1
                        } label: {
                            Image(systemName: rotateNavigationMap ? NavigationMap.arrow : "location.north")
                                .foregroundStyle(.blue)
                        }
                        .accessibilityLabel(rotateNavigationMap ? "Switch to north up" : "Follow phone heading")
                        .accessibilityHint("Resets the map zoom")
                    }
                    .buttonStyle(MapControlStyle())
                    .padding(.trailing, 12).padding(.bottom, 35)
                }
                .overlay(alignment: .bottomLeading) {
                    rideNotice
                        .padding(.leading, 10).padding(.trailing, 70).padding(.bottom, 33)
                }
        } else {
            planningMap
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .padding(.horizontal, 10)
        }
    }

    private var planningMap: some View {
        RouteOverviewMap(polyline: route?.polyline, start: previewStartCoordinate,
                         destination: route?.isLoop == true ? nil : destination?.location.coordinate,
                         destinationName: destination?.name ?? "Destination",
                         waypoints: planningMode == .loop || route == nil ? waypoints : routeWaypointPlan,
                         region: planningRegion, centreRequest: centreMapRequest,
                         fitRequest: previewFitRequest, onLongPress: handleMapLongPress)
            .overlay(alignment: .topTrailing) {
                if route != nil {
                    Button {
                        previewFitRequest += 1
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.body.weight(.semibold))
                            .frame(width: planningMapControlSize, height: planningMapControlSize)
                            .background(.regularMaterial, in: Circle())
                    }
                    .accessibilityLabel("Fit full route")
                    .padding(8)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if route != nil {
                    Button {
                        routeName = route?.isLoop == true ? "Loop ride" : (destination?.name ?? "Bike ride")
                        namingRoute = true
                    } label: {
                        Image(systemName: "bookmark")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: planningMapControlSize, height: planningMapControlSize)
                            .background(.white, in: Circle())
                            .contentShape(Circle())
                            .shadow(radius: 3)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Save route")
                    .padding(8)
                } else {
                    Button {
                        centerOnUser()
                    } label: {
                        Image(systemName: NavigationMap.arrow)
                            .font(.body.weight(.semibold))
                            .frame(width: planningMapControlSize, height: planningMapControlSize)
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
                Image(systemName: "bicycle")
                    .font(.title3.bold())
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(.blue, in: RoundedRectangle(cornerRadius: 10))
                Text("BikeNav").font(.title2.bold()).minimumScaleFactor(0.75).lineLimit(1)

                Spacer()

                plannerShortcuts

                // Keep Settings last. Add new shortcuts to plannerShortcuts.
                Button {
                    focusedAddress = nil
                    showingRideOptions = true
                } label: {
                    plannerToolbarIcon("gearshape.fill", label: "Ride preferences")
                }
                .buttonStyle(.plain)
                .disabled(calculating)
            }

            Picker("Ride type", selection: Binding(get: { planningMode }, set: selectPlanningMode)) {
                Text("To destination").tag(PlanningMode.destination)
                Text("Loop ride").tag(PlanningMode.loop)
            }
            .pickerStyle(.segmented)
            .disabled(calculating)

            HStack(spacing: 8) {
                VStack(spacing: 6) {
                    addressInput(.start, text: $startText)
                    if planningMode == .destination {
                        addressInput(.destination, text: $destinationText)
                    }
                }
                if planningMode == .destination {
                    Button(action: swapEndpoints) {
                        Image(systemName: "arrow.up.arrow.down")
                            .frame(width: 40, height: 44)
                            .background(.background, in: RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(.quaternary))
                    }
                    .buttonStyle(.plain)
                    .disabled(calculating || destinationText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              (!hasCustomStart && gps.location == nil))
                    .accessibilityLabel("Swap start and destination")
                }
            }
            if planningMode == .loop && focusedAddress == nil { loopDistanceInput }

            if focusedAddress == nil {
                activeRouteSettingsSummary
                osmDownloadStatus
            }

            routePlanningActions

            if gps.location == nil && !hasCustomStart && focusedAddress == nil {
                Label("No GPS yet. Preview uses central Adelaide.", systemImage: "location.slash")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(.horizontal, plannerPadding)
        .padding(.vertical, 6)
        .background(Color(uiColor: .systemBackground))
    }

    private func swapEndpoints() {
        focusedAddress = nil
        let previousStart = customStart ?? (hasCustomStart ? nil : gps.location.map { RoutePoint($0.coordinate).mapItem })
        let previousName = hasCustomStart ? startText : "Current location"
        customStart = pinnedDestination?.mapItem ?? destination
        startText = destinationText
        destinationText = previousName
        pinnedDestination = previousStart.map {
            RideWaypoint(name: previousName, point: RoutePoint($0.location.coordinate))
        }
        waypoints.reverse()
        clearRoute()
    }

    @ViewBuilder
    private var plannerShortcuts: some View {
        Button {
            favouriteField = focusedAddress ?? .destination
            focusedAddress = nil
            loopDistanceFocused = false
        } label: {
            plannerToolbarIcon("star.fill", label: "Favourites")
        }
        .buttonStyle(.plain)
        .disabled(calculating)

        Button {
            focusedAddress = nil
            showingSavedRoutes = true
        } label: {
            plannerToolbarIcon("bookmark", label: "Saved routes")
        }
        .buttonStyle(.plain)
        .disabled(calculating)

        Button {
            focusedAddress = nil
            loopDistanceFocused = false
            do {
                rideHistory = try rideHistoryStore.load()
                rideHistoryError = nil
            } catch {
                rideHistoryError = "BikeNav couldn’t load your ride history."
            }
            showingRideHistory = true
        } label: {
            plannerToolbarIcon("clock.arrow.circlepath", label: "Ride history")
        }
        .buttonStyle(.plain)
        .disabled(calculating)
    }

    private func selectPlanningMode(_ mode: PlanningMode) {
        guard planningMode != mode, !calculating else { return }
        focusedAddress = nil
        loopDistanceFocused = false
        planningMode = mode
        clearRoute()
    }

    private var loopDistanceKilometres: Double? {
        let input = loopDistanceText.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = Double(input.replacingOccurrences(of: ",", with: "."))
        return value.flatMap { LoopRidePlanner.distanceRange.contains($0) ? $0 : nil }
    }

    private var loopDistanceInput: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                ForEach(LoopRidePlanner.presets, id: \.self) { distance in
                    Button("\(distance) km") {
                        updateLoopDistance(String(distance))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityAddTraits(loopDistanceKilometres == Double(distance) ? .isSelected : [])
                }
                TextField("Custom km", text: Binding(get: { loopDistanceText }, set: updateLoopDistance))
                    .keyboardType(.decimalPad)
                    .textFieldStyle(.roundedBorder)
                    .focused($loopDistanceFocused)
                    .accessibilityLabel("Target distance in kilometres")
            }
            if loopDistanceKilometres == nil {
                Text("Enter a distance from 5 to 160 km.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .disabled(calculating)
    }

    private func updateLoopDistance(_ value: String) {
        guard value != loopDistanceText else { return }
        loopDistanceText = value
        if route != nil { clearRoute() }
    }

    private func plannerToolbarIcon(_ symbol: String, label: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
            if symbol == "gearshape.fill" && !dynamicTypeSize.isAccessibilitySize {
                Text("Settings").font(.caption.bold()).lineLimit(1)
            }
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.blue)
        .padding(.horizontal, 6)
        .frame(minWidth: 33, minHeight: 36)
        .background(.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 11))
        .accessibilityLabel(label)
    }

    private var routePlanningActions: some View {
        let showsRouteDetails = focusedAddress == nil && !calculating && !routeOptions.isEmpty
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 10))

        return layout {
            previewRouteButton(expands: true)
            if showsRouteDetails {
                routeDetailsButton
            } else if focusedAddress == nil && !calculating {
                waypointCountButton
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var activeRouteSettings: [String] {
        var settings: [String] = []
        if useOSMRouting {
            settings.append("OSM routing · \(preferredOSMProfile.rawValue)")
            if osmBicycleType != .hybrid { settings.append("\(osmBicycleType.rawValue) bike") }
            if osmRouteStyle != .bikeFriendly { settings.append("\(osmRouteStyle.rawValue)") }
            if osmAvoidBadSurfaces { settings.append("Avoid rough surfaces") }
            if osmPreferBikeInfrastructure { settings.append("Prefer cycleways") }
            if osmAvoidFerries { settings.append("Avoid ferries") }
        } else if avoidHighways {
            settings.append("Avoid highways")
        }
        if preferGentlerClimbs { settings.append("Prefer gentler climbs") }
        if eBikeMode { settings.append("E-bike") }
        return settings
    }

    private var activeRouteSettingsSummary: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button {
                    loopDistanceFocused = false
                    showingRideOptions = true
                } label: {
                    HStack {
                        Text("Route preferences").font(.headline).foregroundStyle(.primary)
                        Image(systemName: "chevron.right").font(.caption.bold())
                    }
                }
                .buttonStyle(.plain)
                Spacer()
                if !routeOptions.isEmpty { waypointCountButton }
            }
            if let route {
                Text("\(route.usesOpenStreetMap ? "OSM" : "Apple Maps") · \(formatDistance(route.distance)) · \(routeMinutes(route)) min")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(activeRouteSettings.isEmpty ? ["Apple Maps"] : activeRouteSettings, id: \.self) { setting in
                        Button {
                            loopDistanceFocused = false
                            showingRideOptions = true
                        } label: {
                            Label(setting, systemImage: preferenceIcon(setting))
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 9).frame(minHeight: 31)
                                .background(.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 9))
                        }
                    }
                }
            }
        }
        .disabled(calculating)
        .padding(9)
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(.quaternary))
    }

    private func preferenceIcon(_ setting: String) -> String {
        switch setting {
        case "E-bike": "bolt.fill"
        case "Prefer gentler climbs": "mountain.2"
        case "Prefer cycleways": "shield"
        case "Avoid ferries": "ferry"
        case "Fastest": "timer"
        default: "bicycle"
        }
    }

    private var waypointCountButton: some View {
        let label = waypoints.isEmpty ? "Add waypoint" :
            (waypoints.count == 1 ? "1 waypoint" : "\(waypoints.count) waypoints")
        return Button(action: editWaypoints) {
            Label(label, systemImage: "mappin")
                .font(.subheadline.weight(.semibold))
                .lineLimit(1).minimumScaleFactor(0.7)
                .frame(maxWidth: routeOptions.isEmpty ? .infinity : nil)
        }
        .buttonStyle(PlanningPillStyle(foreground: .blue, background: .blue.opacity(0.1),
                                       minimumHeight: routeOptions.isEmpty ? 38 : 28))
    }

    private var previewActionLabel: some View {
        HStack(spacing: 6) {
            Image(systemName: "play.fill")
            Text(planningMode == .loop ? "Preview loops" : "Preview route")
        }
        .font(.subheadline.weight(.semibold))
    }

    private func previewRouteButton(expands: Bool) -> some View {
        Button {
            Task {
                if planningMode == .loop {
                    await calculateLoop()
                } else {
                    await calculateRoute()
                }
            }
        } label: {
            Group {
                if calculating {
                    HStack(spacing: 6) {
                        ProgressView().tint(.white)
                        Text(routeProgress)
                    }
                    .font(.subheadline.weight(.semibold))
                } else {
                    previewActionLabel
                }
            }
            .frame(maxWidth: expands ? .infinity : nil)
        }
        .buttonStyle(PlanningPillStyle(foreground: .white, background: .accentColor))
        .disabled(calculating || (planningMode == .loop
                                  ? loopDistanceKilometres == nil
                                  : destinationText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
    }

    @ViewBuilder
    private var osmDownloadStatus: some View {
        switch osmPreparation.status {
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
        case .waiting, .ready:
            EmptyView()
        }
    }

    private func addressInput(_ field: AddressField, text: Binding<String>) -> some View {
        HStack(spacing: 10) {
            Image(systemName: field == .start ? "record.circle.fill" : "mappin.circle.fill")
                .foregroundStyle(field == .start ? Color.green : Color.red)
                .frame(width: 20)
                .accessibilityHidden(true)
            addressTextField(field, text: text)
                .font(.body)
                .frame(maxWidth: .infinity, alignment: .leading)

            if !text.wrappedValue.isEmpty {
                Button {
                    text.wrappedValue = ""
                    if field == .start { customStart = nil }
                    if field == .destination { pinnedDestination = nil }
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
        .padding(.vertical, 2)
        .frame(minHeight: 38)
        .background(Color.gray.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.quaternary).allowsHitTesting(false))
    }

    private func addressTextField(_ field: AddressField, text: Binding<String>) -> some View {
        TextField(field.prompt, text: text, prompt: Text(field.prompt).foregroundStyle(.secondary))
            .accessibilityLabel(field.label)
            .focused($focusedAddress, equals: field)
            .autocorrectionDisabled()
            .submitLabel(field == .start ? .next : .search)
            .onChange(of: text.wrappedValue) { _, _ in
                if focusedAddress == field {
                    if field == .start { customStart = nil }
                    if field == .destination { pinnedDestination = nil }
                    clearRoute()
                    updateSuggestions(for: field)
                }
            }
            .onSubmit {
                if field == .start {
                    focusedAddress = planningMode == .loop ? nil : .destination
                } else {
                    Task { await calculateRoute() }
                }
            }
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

    private func favouritesSheet(for field: AddressField) -> some View {
        NavigationStack {
            List {
                if favourites.isEmpty {
                    ContentUnavailableView("No favourites", systemImage: "star",
                                           description: Text("Tap the star in a route preview to save its destination."))
                }
                ForEach(favourites) { favourite in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(favourite.name)
                        if favourite.address != favourite.name {
                            Text(favourite.address)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .gesture(
                        LongPressGesture().exclusively(before: TapGesture())
                            .onEnded { gesture in
                                switch gesture {
                                case .first: favouriteToRename = favourite
                                case .second: openFavourite(favourite, for: field)
                                }
                            }
                    )
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { openFavourite(favourite, for: field) }
                    .accessibilityAction(named: Text("Rename favourite")) { favouriteToRename = favourite }
                }
                .onDelete { offsets in
                    var remaining = favourites
                    remaining.remove(atOffsets: offsets)
                    saveFavourites(remaining)
                }
            }
            .sheet(item: $favouriteToRename) { favourite in
                FavouriteNameEditor(favourite: favourite, isNew: false, onSave: saveFavourite)
            }
            .navigationTitle(field == .start ? "Choose starting point" : "Favourites")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { favouriteField = nil }
                }
            }
        }
    }

    private func openFavourite(_ favourite: FavouriteDestination, for field: AddressField) {
        favouriteField = nil
        let item = favourite.mapItem
        switch field {
        case .start:
            clearRoute()
            startText = favourite.address
            customStart = item
        case .destination:
            selectPlanningMode(.destination)
            pinnedDestination = RideWaypoint(id: favourite.id, name: favourite.name,
                                             point: RoutePoint(item.location.coordinate))
            destinationText = favourite.address
            Task { await calculateRoute() }
        }
    }

    private func favouriteAddress(for item: MKMapItem) -> String {
        let addresses: [String?] = [item.address?.fullAddress, destinationText, item.name]
        return addresses.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? "Dropped pin"
    }

    private func toggleFavourite(_ item: MKMapItem) {
        let address = favouriteAddress(for: item)
        var updated = favourites
        if let index = updated.firstIndex(where: { $0.matches(item, resolvedAddress: address) }) {
            updated.remove(at: index)
            saveFavourites(updated)
        } else {
            let coordinate = item.location.coordinate
            favouriteToAdd = FavouriteDestination(id: UUID(), name: address, address: address,
                                                   latitude: coordinate.latitude, longitude: coordinate.longitude,
                                                   originalName: item.name)
        }
    }

    private func saveFavourite(_ favourite: FavouriteDestination) {
        var updated = favourites
        if let index = updated.firstIndex(where: { $0.id == favourite.id }) {
            updated[index] = favourite
        } else {
            updated.append(favourite)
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
                    let address = favouriteAddress(for: destination)
                    let saved = favourites.contains { $0.matches(destination, resolvedAddress: address) }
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
            } else if (customStart != nil || route.isLoop) && !canStartRide && !arrived {
                Text(gps.location == nil
                     ? "GPS is required to start navigation."
                     : "Go to the selected starting point to begin navigation.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            routeEstimate(route)
            if route.usesLearnedDetours {
                Label("Uses learned detours", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if activeOfflineRide != nil {
                Label("Available offline", systemImage: "checkmark.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if route.fixedTrack {
                Text("GPX track · Follow the saved line")
                    .font(.caption).foregroundStyle(.secondary)
            }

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
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(PlanningPillStyle(foreground: .white, background: .green, minimumHeight: 35))
            .disabled(!canStartRide || calculating || arrived)
        }
        .padding(.horizontal, plannerPadding)
        .padding(.bottom, 3)
        .background(.regularMaterial)
    }

    private func routeEstimate(_ route: BikeRoute) -> some View {
        Text("\(formatDistance(route.distance)) · \(max(1, Int(route.expectedTravelTime / 60))) min")
            .font(.headline.monospacedDigit())
            .fixedSize(horizontal: true, vertical: false)
    }

    private var routeDetailsButton: some View {
        Button {
            showingRouteDetails = true
        } label: {
            Label(routeOptions.count > 1 ? "Alternative routes" : "Route details", systemImage: "arrow.triangle.branch")
                .lineLimit(1).minimumScaleFactor(0.7)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
        .font(.subheadline.weight(.semibold))
        .buttonStyle(PlanningPillStyle(foreground: .accentColor, background: .accentColor.opacity(0.12)))
    }


    private var routeDetails: some View {
        let options = routeOptions
        let primary = options.first
        let shortest = options.map { Int(($0.distance / 100).rounded()) }
        let quickest = options.map { routeMinutes($0) }
        let ascentValues = options.compactMap { routeTerrain[$0.id].map { roundedAscent($0.ascent) } }
        let lowestAscent = ascentValues.count == options.count ? distinctMinimum(ascentValues) : nil
        let shortestDistance = distinctMinimum(shortest)
        let quickestTime = distinctMinimum(quickest)
        let loops = primary?.isLoop == true
        let closestLoop = loopDistanceKilometres.flatMap { target in
            options.min(by: { abs($0.distance - target * 1000) < abs($1.distance - target * 1000) })?.id
        }
        let backtracking = options.compactMap { $0.loopBacktracking }.map { Int(($0 * 100).rounded()) }
        let leastBacktracking = distinctMinimum(backtracking)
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
                        let terrain = routeTerrain[option.id]
                        let ascent = terrain.map { roundedAscent($0.ascent) }
                        let repeated = option.loopBacktracking.map { Int(($0 * 100).rounded()) }
                        let strengths = [
                            quickest[index] == quickestTime ? "Fastest estimate" : nil,
                            !loops && shortest[index] == shortestDistance ? "Shortest" : nil,
                            ascent != nil && ascent == lowestAscent ? (loops ? "Gentlest" : "Least climbing") : nil,
                            loops && option.id == closestLoop && options.count > 1 ? "Closest to target" : nil,
                            repeated != nil && repeated == leastBacktracking ? "Least backtracking" : nil
                        ].compactMap { $0 }
                        Button {
                            selectedRouteIndex = index
                            selectRoute(option)
                            showingRouteDetails = false
                        } label: {
                            routeChoiceLabel(option, index: index, primary: primary, strengths: strengths,
                                             thumbnailBounds: thumbnailBounds, snapshot: snapshot)
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(index == selectedRouteIndex
                                           ? Color(red: 0.51, green: 0.80, blue: 1).opacity(0.35) : nil)
                        .accessibilityAddTraits(index == selectedRouteIndex ? .isSelected : [])
                    }
                } footer: {
                    if loops {
                        Text("All loops return to your starting point. Distances, ride times and climbing figures are estimates.")
                    } else if primary?.usesOpenStreetMap == true, options.count > 1 || (primary?.profiles.count ?? 0) > 1 {
                        Text("Direct gives roads more weight. Balanced blends road and path preferences. Quieter favours lower-stress roads and paths. Shared labels mean the profiles found the same route. Surface and climb figures are estimates.")
                    } else if options.count > 1 {
                        Text("Apple Maps provides these route options. Climb figures are terrain estimates.")
                    }
                }
            }
            .task(id: options.map(\.id)) {
                guard activeOfflineRide == nil else { return }
                await loadTerrain(for: options)
            }
            .task(id: options.map(\.id)) {
                await loadSurfaces(for: options)
            }
            .task(id: thumbnailRouteID) {
                guard activeOfflineRide == nil, let thumbnailRouteID, routeThumbnailMap?.routeID != thumbnailRouteID else { return }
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


    private func routeChoiceLabel(_ option: BikeRoute, index: Int, primary: BikeRoute?, strengths: [String],
                                  thumbnailBounds: MKMapRect, snapshot: MKMapSnapshotter.Snapshot?) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(option.isLoop ? "Loop \(index + 1)" : option.usesLearnedDetours ? "Learned route" : option.profiles.isEmpty
                     ? (index == 0 ? "Primary route" : "Alternative \(index)")
                     : option.profiles.map(\.rawValue).joined(separator: " / "))
                    .font(.headline)

                if !option.name.isEmpty {
                    Text(option.usesOpenStreetMap ? "Via \(option.name)" : option.name)
                        .lineLimit(2)
                }

                let terrain = routeTerrain[option.id]
                let ascent = terrain.map { roundedAscent($0.ascent) }
                Text(routeMetrics(option, ascent: ascent))
                    .monospacedDigit()
                if let grade = terrain?.steepest {
                    Text("Steepest climb \(grade.formatted(.number.precision(.fractionLength(1))))%")
                        .font(.caption)
                }
                if let surface = routeSurfaces[option.id] ?? option.surface {
                    Text(surfaceSummary(surface))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(routeQualitySummary(option, surface: surface))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }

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

    private func loadTerrain(for options: [BikeRoute]) async {
        let current = Set(options.map(\.id))
        routeTerrain = routeTerrain.filter { current.contains($0.key) }
        for option in options {
            guard !Task.isCancelled else { return }
            if routeTerrain[option.id] == nil,
               let terrain = try? await RouteElevationView.terrain(for: option), !Task.isCancelled {
                routeTerrain[option.id] = terrain
            }
        }
    }

    private func loadSurfaces(for options: [BikeRoute]) async {
        let current = Set(options.map(\.id))
        routeSurfaces = routeSurfaces.filter { current.contains($0.key) }
        for option in options {
            guard !Task.isCancelled else { return }
            if option.usesOpenStreetMap, routeSurfaces[option.id] == nil,
               let surface = try? await osmRouter.surface(for: option), !Task.isCancelled {
                routeSurfaces[option.id] = surface
            }
        }
    }

    private func roundedAscent(_ metres: Int) -> Int {
        Int((Double(metres) / 10).rounded()) * 10
    }

    private func surfaceSummary(_ surface: RouteSurface) -> String {
        [
            (surface.cyclePaths, "cycle paths"), (surface.roadsWithBikeLanes, "bike lanes"),
            (surface.paved, "paved"), (surface.unpaved, "unpaved"), (surface.unknown, "unknown surface")
        ].filter { $0.0 >= 1 }.map { "\(formatDistance($0.0)) \($0.1)" }.joined(separator: " · ")
    }

    private func routeQualitySummary(_ route: BikeRoute, surface: RouteSurface) -> String {
        var parts: [String] = []
        if surface.cyclePaths >= 1000 { parts.append("strong cycleway coverage") }
        else if surface.roadsWithBikeLanes >= 1000 { parts.append("bike-lane coverage") }
        if surface.unpaved >= 500 { parts.append("some unpaved sections") }
        if route.hasHighways == true { parts.append("major-road exposure") }
        else if route.hasHighways == false { parts.append("no highways reported") }
        if route.usesOpenStreetMap {
            if route.profiles.contains(.quieter) { parts.append("lower-stress profile") }
            if route.profiles.contains(.direct) { parts.append("more direct profile") }
        }
        return parts.isEmpty ? "Route quality details are limited by available map data." : parts.joined(separator: " · ")
    }

    private func saveCurrentRoute() {
        let title = routeName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let route, let destination, !title.isEmpty else { return }
        let record = SavedRideRoute(name: title, points: route.points,
                                    cues: route.steps.map { .init(instructions: $0.instructions, end: RoutePoint($0.end)) },
                                    distance: route.distance, expectedTime: route.expectedTravelTime,
                                    destination: RideWaypoint(name: destination.name ?? title,
                                                              point: RoutePoint(destination.location.coordinate)),
                                    waypoints: routeWaypointPlan, legEnds: route.legEnds,
                                    usesOpenStreetMap: route.usesOpenStreetMap, profiles: route.profiles,
                                    surface: routeSurfaces[route.id] ?? route.surface, fixedTrack: route.fixedTrack,
                                    isLoop: route.isLoop ? true : nil,
                                    loopRequiredWaypoints: route.isLoop ? waypoints : nil)
        do { try addSavedRoute(record) } catch { errorMessage = error.localizedDescription }
    }

    private func addSavedRoute(_ record: SavedRideRoute) throws {
        let updated = [record] + savedRoutes
        try SavedRideRoute.save(updated)
        savedRoutes = updated
    }

    private func removeSavedRoutes(_ offsets: IndexSet) throws {
        let removed = offsets.map { savedRoutes[$0] }
        guard removed.allSatisfy({ offlineDownloads[$0.id] == nil }) else { return }
        var updated = savedRoutes
        updated.remove(atOffsets: offsets)
        try SavedRideRoute.save(updated)
        savedRoutes = updated
        for record in removed {
            offlineRideIDs.remove(record.id)
            if activeOfflineRide == record.id { clearRoute() }
            try OfflineRide.remove(record.id)
        }
    }

    private func downloadSavedRide(_ record: SavedRideRoute) async throws {
        guard offlineDownloads[record.id] == nil else { return }
        offlineDownloads[record.id] = "Preparing offline ride…"
        defer { offlineDownloads[record.id] = nil }
        let speed = eBikeMode ? Double(eBikeCruisingSpeed) : nil
        try await osmRouter.downloadRide(record, preferredProfile: preferredOSMProfile, speed: speed) { message in
            await MainActor.run { offlineDownloads[record.id] = message }
        }
        offlineRideIDs.insert(record.id)
    }

    private func removeOfflineRide(_ record: SavedRideRoute) throws {
        try OfflineRide.remove(record.id)
        offlineRideIDs.remove(record.id)
        if activeOfflineRide == record.id { openSavedRoute(record, useOffline: false) }
    }

    private func openSavedRoute(_ original: SavedRideRoute, useOffline: Bool) {
        let record: SavedRideRoute
        do {
            if useOffline {
                record = try OfflineRide.load(original.id)
            } else {
                record = original
            }
        } catch {
            offlineRideIDs.remove(original.id)
            errorMessage = "The offline copy couldn’t be opened. Download this ride again."
            return
        }
        guard let start = record.points.first else { return }
        clearRoute()
        planningMode = record.isLoop == true ? .loop : .destination
        openedSavedRoute = true
        activeOfflineRide = useOffline ? record.id : nil
        waypoints = record.isLoop == true ? (record.loopRequiredWaypoints ?? []) : record.waypoints
        if record.isLoop == true, record.distance.isFinite {
            let range = LoopRidePlanner.distanceRange
            loopDistanceText = String(Int(min(range.upperBound, max(range.lowerBound, (record.distance / 1000).rounded()))))
        }
        routeWaypointPlan = record.waypoints
        pinnedDestination = record.destination
        destination = record.destination.mapItem
        destinationText = record.destination.name
        startText = "Saved starting point"
        customStart = start.mapItem
        previewStartCoordinate = start.coordinate
        var restored = record.bikeRoute
        if useOffline, !record.fixedTrack {
            restored.graph = OfflineRide.graph(for: record.id)
        }
        routeOptions = [restored]
        selectRoute(restored)
    }

    private func handleMapLongPress(_ press: RouteOverviewMap.WaypointPress) {
        guard !navigating else { return }
        switch press {
        case .add(let coordinate):
            guard !calculating, CLLocationCoordinate2DIsValid(coordinate) else { return }
            let names = Set(waypoints.map(\.name))
            let number = (1...(waypoints.count + 1)).first { !names.contains("Waypoint \($0)") } ?? 1
            waypoints.append(RideWaypoint(name: "Waypoint \(number)", point: RoutePoint(coordinate)))
            refreshAfterWaypointEdit()
        case .delete(let id):
            guard let index = waypoints.firstIndex(where: { $0.id == id }) else { return }
            waypoints.remove(at: index)
            refreshAfterWaypointEdit()
        }
    }

    private func refreshAfterWaypointEdit() {
        guard route != nil else { return }
        openedSavedRoute = false
        refreshPreview()
    }

    private func editWaypoints() {
        focusedAddress = nil
        loopDistanceFocused = false
        waypointsBeforeEditing = waypoints
        showingWaypoints = true
    }

    private func setWaypointDestination(_ pin: RideWaypoint) {
        clearRoute()
        pinnedDestination = pin
        destinationText = pin.name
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
        let compact = verticalSizeClass == .compact
        let upcoming = steps.indices.contains(currentStep + 1) ? currentStep + 1 : nil
        let instruction = upcoming.map { steps[$0].instructions } ?? currentInstruction
        let symbol = maneuverSymbol(instruction)
        let details = VStack(alignment: .leading, spacing: 2) {
            if upcoming != nil {
                Text(formatDistance(distanceToStep))
                    .font(.system(size: compact ? compactTurnDistanceSize : turnDistanceSize, weight: .heavy))
                    .monospacedDigit()
                    .accessibilityLabel("Next turn in \(formatDistance(distanceToStep))")
            }
            Text(instruction)
                .font(compact ? .headline : .title3.bold())
                .fixedSize(horizontal: false, vertical: true)
        }

        return VStack(alignment: .leading, spacing: compact ? 4 : 8) {
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                : AnyLayout(HStackLayout(alignment: .center, spacing: compact ? 12 : 8))
            layout {
                HStack(spacing: 8) {
                    maneuverIcon(symbol, compact: compact)
                    details
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                rideControls
                    .padding(.leading, 12)
                    .overlay(alignment: .leading) { Rectangle().fill(.white.opacity(0.35)).frame(width: 1) }
            }

            if let upcoming, steps.indices.contains(upcoming + 1), distanceToStep <= 250 {
                let current = steps[upcoming].end
                let following = steps[upcoming + 1].instructions
                let previous = steps[currentStep].end
                if MKMapPoint(previous).distance(to: MKMapPoint(current)) <= 120 {
                    Text("Then: \(following)")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.leading, compact ? 0 : 68)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, compact ? 5 : 10)
        .foregroundStyle(.white)
        .background {
            LinearGradient(colors: [Color(red: 0, green: 0.45, blue: 1), Color(red: 0, green: 0.32, blue: 0.85)],
                           startPoint: .top, endPoint: .bottom)
                .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 22, bottomTrailingRadius: 22))
                .ignoresSafeArea(edges: .top)
        }
    }

    private func maneuverIcon(_ symbol: String, compact: Bool) -> some View {
        Image(systemName: symbol)
            .font(.system(size: compact ? 29 : 45, weight: .heavy))
            .frame(width: compact ? 34 : 42)
            .accessibilityHidden(true)
    }

    private func maneuverSymbol(_ instruction: String) -> String {
        let cue = instruction.lowercased()
        if cue.contains("arrive") || cue.contains("reach waypoint") { return "flag.checkered" }
        if cue.contains("u-turn") || cue.contains("uturn") { return "arrow.uturn.left" }
        if cue.contains("roundabout") { return "arrow.clockwise" }
        if cue.contains("slight left") || cue.contains("keep left") { return "arrow.up.left" }
        if cue.contains("slight right") || cue.contains("keep right") { return "arrow.up.right" }
        if cue.contains("left") { return "arrow.turn.up.left" }
        if cue.contains("right") { return "arrow.turn.up.right" }
        if cue.hasPrefix("continue") || cue.hasPrefix("go straight") { return "arrow.up" }
        return "location.north.line"
    }

    private var rideControls: some View {
        HStack(spacing: 8) {
            Button {
                muteRideDirections.toggle()
                guidance.setMuted(muteRideDirections)
            } label: {
                Image(systemName: muteRideDirections ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .background(.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 12))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(muteRideDirections ? "Unmute directions" : "Mute directions")

            Button(role: .destructive) {
                stopNavigation()
            } label: {
                Text("End ride")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 10)
                    .frame(minHeight: 44)
                    .background(.white, in: RoundedRectangle(cornerRadius: 14))
                    .foregroundStyle(Color(red: 0.03, green: 0.29, blue: 0.76))
            }
            .buttonStyle(.plain)
        }
        .fixedSize(horizontal: true, vertical: false)
    }


    // MARK: - Navigation Footer

    @ViewBuilder
    private var rideNotice: some View {
        if rerouteTask != nil {
            ProgressView("Recalculating…").padding(10).background(.regularMaterial, in: Capsule())
        } else if let rerouteMessage {
            Text(rerouteMessage).font(.subheadline.bold()).padding(10).background(.regularMaterial, in: Capsule())
        } else if let route, let terrain = routeTerrain[route.id],
                  let climb = terrain.upcomingClimb(at: rideProgress?.fractionComplete ?? 0,
                                                    distance: route.distance) {
            Label("\(climb.grade)% climb ahead · \(formatDistance(climb.metres))", systemImage: "mountain.2.fill")
                .font(.subheadline.bold())
                .foregroundStyle(.black)
                .padding(10)
                .background(Color(red: 1, green: 0.89, blue: 0.52), in: RoundedRectangle(cornerRadius: 15))
        }
    }

    private var navigationFooter: some View {
        let fraction = 1 - (rideProgress?.fractionComplete ?? 0)
        let distance = (route?.distance ?? 0) * fraction
        let seconds = (route?.expectedTravelTime ?? 0) * fraction
        let minutes = Int(ceil(max(0, seconds) / 60))
        let compact = verticalSizeClass == .compact
        let columns = dynamicTypeSize.isAccessibilitySize ? 2 : 4
        return TimelineView(.periodic(from: .now, by: 30)) { context in
            let arrival = context.date.addingTimeInterval(seconds)
            let clock = Calendar.current.dateComponents([.hour, .minute], from: arrival)
            let metrics = [
                (String(format: "%.1f", gps.speed), "km/h"),
                (distance >= 1000 ? String(format: "%.1f", distance / 1000) : String(Int(distance)),
                 distance >= 1000 ? "km\nremaining" : "m\nremaining"),
                (minutes >= 60 ? String(format: "%d:%02d", minutes / 60, minutes % 60) : String(minutes),
                 minutes >= 60 ? "h:min\nremaining" : "min\nremaining"),
                (String(format: "%02d:%02d", clock.hour ?? 0, clock.minute ?? 0), "Arrival")
            ]
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: columns), spacing: 10) {
                ForEach(metrics.indices, id: \.self) { index in
                    VStack(spacing: 4) {
                        Text(metrics[index].0)
                            .font(.system(size: compact ? compactRideMetricSize : (index == 0 ? rideMetricSize : 26),
                                          weight: .bold))
                            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.55)
                            .frame(height: compact ? compactRideMetricSize + 4 : rideMetricSize + 4)
                        Text(metrics[index].1)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .lineLimit(2, reservesSpace: true)
                            .minimumScaleFactor(0.75)
                    }
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .leading) {
                        if index % columns != 0 { Divider() }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.top, compact ? 8 : 20)
        .padding(.bottom, compact ? 4 : 12)
        .background {
            Color(uiColor: .systemBackground)
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: 22, topTrailingRadius: 22))
                .ignoresSafeArea(edges: .bottom)
        }
        .task(id: route?.id) {
            guard let route, activeOfflineRide == nil, routeTerrain[route.id] == nil,
                  let terrain = try? await RouteElevationView.terrain(for: route), !Task.isCancelled else { return }
            routeTerrain[route.id] = terrain
        }
    }

    // MARK: - Calculate Bicycle Route

    private func refreshPreview() {
        guard !navigating, !calculating, !openedSavedRoute, route != nil, let destination else { return }
        Task {
            if planningMode == .loop {
                await calculateLoop()
            } else {
                await calculateRoute(resolvedDestination: destination)
            }
        }
    }

    private func resolveRideStart() async throws -> CLLocationCoordinate2D {
        let nearby = gps.location?.coordinate ?? demoStart
        demoRoute = !hasCustomStart && gps.location == nil
        guard hasCustomStart else { return nearby }
        if customStart == nil { customStart = try await searchAddress(startText, near: nearby) }
        return customStart?.location.coordinate ?? nearby
    }

    private func calculateLoop() async {
        guard !calculating, let kilometres = loopDistanceKilometres else { return }
        let requestedWaypoints = waypoints
        calculating = true
        routeProgress = "Planning loops…"
        focusedAddress = nil
        loopDistanceFocused = false
        autocomplete.clear()
        clearRoute()
        defer {
            calculating = false
            if requestedWaypoints != waypoints {
                Task { await calculateLoop() }
            }
        }

        let start: CLLocationCoordinate2D
        do {
            start = try await resolveRideStart()
        } catch {
            errorMessage = "Starting point search failed: \(error.localizedDescription)"
            return
        }
        let planner = LoopRidePlanner(start: start, target: kilometres * 1000, requiredWaypoints: requestedWaypoints)
        let target = RoutePoint(start).mapItem
        target.name = "Back to start"
        let speed = eBikeMode ? Double(eBikeCruisingSpeed) : nil

        do {
            let graph: URL?
            if useOSMRouting {
                graph = try await osmRouter.prepareLoopGraph(covering: planner.coverage) { message in
                    await MainActor.run { routeProgress = message }
                }
            } else {
                graph = nil
            }

            var trials: [(bearing: Double, candidate: LoopRidePlanner.Candidate)] = []
            let bearings = LoopRidePlanner.bearings
            for (index, bearing) in bearings.enumerated() {
                try Task.checkCancellation()
                routeProgress = "Checking loop \(index + 1) of \(bearings.count)…"
                let stops = planner.checkpoints(bearing: bearing)
                if let option = try? await loopCandidate(planner: planner, stops: stops,
                                                         target: target, graph: graph, speed: speed) {
                    trials.append((bearing, option))
                }
            }
            if let closest = trials.min(by: {
                abs($0.candidate.route.distance - planner.target) < abs($1.candidate.route.distance - planner.target)
            }), abs(closest.candidate.route.distance - planner.target) > planner.target * 0.1 {
                try Task.checkCancellation()
                routeProgress = "Adjusting loop distance…"
                let scale = planner.target / closest.candidate.route.distance
                let stops = planner.checkpoints(bearing: closest.bearing, scale: scale)
                if let adjusted = try? await loopCandidate(planner: planner, stops: stops,
                                                           target: target, graph: graph, speed: speed) {
                    trials.append((closest.bearing, adjusted))
                }
            }
            try Task.checkCancellation()
            var candidates = trials.map(\.candidate)
            if !requestedWaypoints.isEmpty, !candidates.contains(where: { planner.isNearTarget($0.route.distance) }) {
                routeProgress = "Connecting your waypoints…"
                if let direct = try? await loopCandidate(planner: planner, stops: requestedWaypoints,
                                                         target: target, graph: graph, speed: speed) {
                    candidates.append(direct)
                }
            }
            try Task.checkCancellation()
            guard requestedWaypoints == waypoints else { return }
            let options = planner.ranked(candidates)
            guard !options.isEmpty else {
                errorMessage = requestedWaypoints.isEmpty
                    ? "No cycling loop found near that distance. Try a different start or target distance."
                    : "No cycling loop could connect all your waypoints. Try moving a waypoint to a nearby road or path."
                return
            }
            var ranked = await preferGentlerOptions(options)
            let preferred = preferredRouteIndex(in: ranked)
            let checkpoints = ranked[preferred].loopCheckpoints
            if var learned = await learnedPreview(basedOn: ranked[preferred], from: start, to: target,
                                                   via: checkpoints, localGraph: graph),
               learned.legEnds.count == checkpoints.count + 1,
               planner.isNearTarget(learned.distance) {
                learned.isLoop = true
                learned.loopCheckpoints = snappedCheckpoints(checkpoints, on: learned)
                let candidate = LoopRidePlanner.Candidate(route: learned, start: start)
                let overlapsAlternative = ranked.enumerated().contains { index, alternative in
                    index != preferred && candidate.isSimilar(to: LoopRidePlanner.Candidate(route: alternative, start: start))
                }
                if !overlapsAlternative {
                    learned.loopBacktracking = candidate.backtracking
                    ranked[preferred] = learned
                }
            }
            try Task.checkCancellation()
            guard requestedWaypoints == waypoints else { return }
            previewStartCoordinate = start
            destination = target
            routeOptions = ranked
            selectedRouteIndex = preferred
            selectRoute(ranked[selectedRouteIndex])
        } catch is CancellationError {
            return
        } catch {
            errorMessage = "Loop routing failed: \(error.localizedDescription)"
        }
    }

    private func loopCandidate(planner: LoopRidePlanner, stops: [RideWaypoint], target: MKMapItem,
                               graph: URL?, speed: Double?) async throws -> LoopRidePlanner.Candidate? {
        var route: BikeRoute
        if let graph {
            let points = [RoutePoint(planner.start)] + stops.map(\.point) + [RoutePoint(planner.start)]
            route = try await osmRouter.offlineRoute(locations: points, waypointNames: stops.map(\.name),
                                                    graph: graph, profile: preferredOSMProfile, speed: speed)
        } else {
            guard let option = try await cyclingRoutes(from: planner.start, to: target, via: stops,
                                                       usingOSM: false).first else { return nil }
            route = option
        }
        guard route.legEnds.count == stops.count + 1, route.distance.isFinite, route.distance > 0,
              !planner.requiredWaypoints.isEmpty || (0.30...2.0).contains(route.distance / planner.target)
        else { return nil }
        route.isLoop = true
        route.loopCheckpoints = snappedCheckpoints(stops, on: route)
        var candidate = LoopRidePlanner.Candidate(route: route, start: planner.start)
        candidate.route.loopBacktracking = candidate.backtracking
        return candidate
    }

    private func snappedCheckpoints(_ checkpoints: [RideWaypoint], on route: BikeRoute) -> [RideWaypoint] {
        zip(checkpoints, route.legEnds).map { checkpoint, end in
            RideWaypoint(id: checkpoint.id, name: checkpoint.name, point: end)
        }
    }

    private func calculateRoute(
        completion: MKLocalSearchCompletion? = nil,
        resolvedDestination: MKMapItem? = nil
    ) async {

        let query = destinationText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !calculating, resolvedDestination != nil || completion != nil || !query.isEmpty else { return }

        let requestedWaypoints = waypoints
        calculating = true
        routeProgress = "Calculating..."
        focusedAddress = nil
        autocomplete.clear()
        if let completion {
            pinnedDestination = nil
            destinationText = addressText(for: completion)
        }
        clearRoute()
        defer {
            calculating = false
            if requestedWaypoints != waypoints {
                let target = destination ?? resolvedDestination
                Task { await calculateRoute(resolvedDestination: target) }
            }
        }

        let startCoordinate: CLLocationCoordinate2D
        do {
            startCoordinate = try await resolveRideStart()
        } catch {
            errorMessage = "Starting point search failed: \(error.localizedDescription)"
            return
        }

        let target: MKMapItem
        do {
            if let resolvedDestination {
                target = resolvedDestination
            } else if let pinnedDestination {
                target = pinnedDestination.mapItem
            } else {
                target = try await searchAddress(query, completion: completion, near: startCoordinate)
            }
        } catch {
            errorMessage = "Destination search failed: \(error.localizedDescription)"
            return
        }

        do {
            destination = target

            guard requestedWaypoints == waypoints else { return }
            let options = try await cyclingRoutes(
                from: startCoordinate, to: target, via: requestedWaypoints, usingOSM: useOSMRouting, showingProgress: true
            )
            guard requestedWaypoints == waypoints else { return }
            guard !options.isEmpty else {
                errorMessage = "No cycling route available."
                return
            }
            let ranked = await preferGentlerOptions(options)
            let baseline = ranked[preferredRouteIndex(in: ranked)]
            let learned = await learnedPreview(basedOn: baseline, from: startCoordinate, to: target,
                                               via: requestedWaypoints)
            guard requestedWaypoints == waypoints else { return }
            previewStartCoordinate = startCoordinate
            routeWaypointPlan = requestedWaypoints
            routeOptions = learned.map { [$0] + ranked } ?? ranked
            selectedRouteIndex = learned == nil ? preferredRouteIndex(in: ranked) : 0
            selectRoute(routeOptions[selectedRouteIndex])

        } catch {

            errorMessage =
                "Routing failed: \(error.localizedDescription)"
        }
    }

    private func learnedPreview(basedOn baseline: BikeRoute, from origin: CLLocationCoordinate2D,
                                to target: MKMapItem, via waypoints: [RideWaypoint], localGraph: URL? = nil) async -> BikeRoute? {
        guard learnMyRoutes,
              let detours = try? JSONDecoder().decode([LearnedDetour].self, from: learnedDetoursData),
              let plan = LearnedRoutePlan(learned: detours, route: baseline, waypoints: waypoints)
        else { return nil }

        routeProgress = "Applying learned detours…"
        guard let options = try? await cyclingRoutes(
            from: origin, to: target, via: plan.stops, usingOSM: baseline.usesOpenStreetMap,
            selectedProfile: baseline.profiles.first, shapingIDs: plan.shapingIDs,
            knownCoverage: baseline.polyline.boundingMapRect, localGraph: localGraph
        ), var route = options.first,
           (!avoidHighways || route.usesOpenStreetMap || route.hasHighways != true),
           plan.detours.allSatisfy({ $0.follows(route) }) else { return nil }

        route.usesLearnedDetours = true
        return route
    }

    private func cyclingRoutes(
        from coordinate: CLLocationCoordinate2D, to target: MKMapItem, via waypoints: [RideWaypoint],
        usingOSM: Bool, showingProgress: Bool = false, selectedProfile: OSMRouteProfile? = nil,
        shapingIDs: Set<UUID> = [], knownCoverage: MKMapRect? = nil, localGraph: URL? = nil
    ) async throws -> [BikeRoute] {
        let stops = waypoints.map(\.mapItem) + [target]
        let origin = RoutePoint(coordinate)
        let speed = eBikeMode ? Double(eBikeCruisingSpeed) : nil

        if usingOSM {
            let locations = [origin] + stops.map { RoutePoint($0.location.coordinate) }
            let throughStops: Set<Int> = Set(waypoints.enumerated().compactMap { index, waypoint in
                shapingIDs.contains(waypoint.id) ? index + 1 : nil
            })
            let waypointNames = waypoints.filter { !shapingIDs.contains($0.id) }.map(\.name)
            if let localGraph {
                let route = try await osmRouter.offlineRoute(locations: locations, waypointNames: waypointNames,
                                                             graph: localGraph, profile: selectedProfile ?? preferredOSMProfile,
                                                             speed: speed, throughStops: throughStops)
                return [route]
            }
            let trace = RoutingTrace(preview: showingProgress)
            do {
                if showingProgress { routeProgress = "Finding the download area…" }
                trace.mark("apple.corridor.start")
                var area = knownCoverage ?? .null
                for location in locations {
                    let point = MKMapPoint(location.coordinate)
                    area = area.union(MKMapRect(x: point.x, y: point.y, width: 1, height: 1))
                }
                // Use Apple’s path for each leg when available, with all endpoints included.
                var appleSource = origin.mapItem
                var foundAppleLeg = false
                for stop in knownCoverage == nil ? stops : [] {
                    try Task.checkCancellation()
                    if let response = try? await appleDirections(from: appleSource, to: stop, alternatives: false,
                                                                  honourHighwayPreference: false),
                       let preview = response.routes.first {
                        area = area.union(preview.polyline.boundingMapRect)
                        foundAppleLeg = true
                    }
                    appleSource = stop
                }
                trace.mark(foundAppleLeg ? "apple.corridor.end" : "apple.corridor.end endpoints")
                try Task.checkCancellation()
                let profiles = selectedProfile.map { [$0] }
                    ?? ([preferredOSMProfile] + OSMRouteProfile.allCases.filter { $0 != preferredOSMProfile })
                let options = try await osmRouter.routes(locations: locations, waypointNames: waypointNames,
                                                        around: area, profiles: profiles, speed: speed, trace: trace,
                                                        throughStops: throughStops) { message in
                    if showingProgress {
                        await MainActor.run { routeProgress = message }
                    }
                }
                trace.mark("finished routes=\(options.count)")
                return options
            } catch {
                trace.finish(error)
                throw error
            }
        }

        if waypoints.isEmpty {
            let reply = try await appleDirections(from: origin.mapItem, to: target, alternatives: showingProgress)
            return reply.routes.map { route in
                let option = BikeRoute(apple: route)
                guard let speed else { return option }
                return BikeRoute(distance: option.distance, expectedTravelTime: option.distance / (speed / 3.6),
                                 points: option.points, steps: option.steps, name: option.name,
                                 usesOpenStreetMap: false, hasHighways: option.hasHighways,
                                 advisoryNotices: option.advisoryNotices)
            }
        }

        var source = origin.mapItem
        var parts: [BikeRoute] = []
        for (index, stop) in stops.enumerated() {
            let reply = try await appleDirections(from: source, to: stop, alternatives: false)
            guard let first = reply.routes.first else { return [] }
            let waypoint = waypoints.indices.contains(index) ? waypoints[index] : nil
            let shaping = waypoint.map { shapingIDs.contains($0.id) } ?? false
            parts.append(BikeRoute(apple: first, intermediateWaypoint: shaping ? nil : waypoint?.name,
                                   endsAtShapingPoint: shaping))
            source = stop
        }
        let distance = parts.map(\.distance).reduce(0, +)
        let time = speed.map { distance / ($0 / 3.6) } ?? parts.map(\.expectedTravelTime).reduce(0, +)
        let legEnds: [RoutePoint] = parts.enumerated().compactMap { index, part in
            if waypoints.indices.contains(index), shapingIDs.contains(waypoints[index].id) { return nil }
            return part.points.last
        }
        let route = BikeRoute(distance: distance, expectedTravelTime: time,
                              points: parts.flatMap(\.points), steps: parts.flatMap(\.steps),
                              usesOpenStreetMap: false, legEnds: legEnds,
                              hasHighways: parts.contains { $0.hasHighways == true },
                              advisoryNotices: parts.flatMap(\.advisoryNotices))
        return [route]
    }

    private func appleDirections(from source: MKMapItem, to target: MKMapItem, alternatives: Bool,
                                 honourHighwayPreference: Bool = true) async throws -> MKDirections.Response {
        let request = MKDirections.Request()
        request.source = source
        request.destination = target
        request.transportType = .cycling
        request.requestsAlternateRoutes = alternatives
        if avoidHighways && honourHighwayPreference { request.highwayPreference = .avoid }
        return try await MKDirections(request: request).calculate()
    }

    private func preferGentlerOptions(_ options: [BikeRoute]) async -> [BikeRoute] {
        guard preferGentlerClimbs, options.count > 1 else { return options }
        routeProgress = "Comparing climbs…"
        for option in options {
            if let terrain = try? await RouteElevationView.terrain(for: option) {
                routeTerrain[option.id] = terrain
            }
        }
        guard options.allSatisfy({ routeTerrain[$0.id] != nil }) else { return options }
        let compareGrades = options.allSatisfy { routeTerrain[$0.id]?.steepest != nil }
        return options.sorted { first, second in
            guard let a = routeTerrain[first.id], let b = routeTerrain[second.id] else { return false }
            if compareGrades, let firstGrade = a.steepest, let secondGrade = b.steepest,
               (firstGrade * 10).rounded() != (secondGrade * 10).rounded() {
                return firstGrade < secondGrade
            }
            if a.ascent != b.ascent { return a.ascent < b.ascent }
            return first.expectedTravelTime < second.expectedTravelTime
        }
    }

    private func preferredRouteIndex(in options: [BikeRoute]) -> Int {
        if preferGentlerClimbs || options.first?.usesOpenStreetMap == true { return 0 }
        return avoidHighways ? options.firstIndex { $0.hasHighways == false } ?? 0 : 0
    }

    private func selectRoute(_ selected: BikeRoute) {
        route = selected
        if selected.isLoop { routeWaypointPlan = selected.loopCheckpoints }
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
        preRideLoop = route.isLoop ? (route, routeOptions, previewStartCoordinate) : nil
        rideRecording = RideRecording(name: route.isLoop ? "Loop ride" : (destination?.name ?? "Bike ride"))
        rideProgress = RideProgress(polyline: route.polyline)
        routeLearning = learnMyRoutes && !route.fixedTrack ? RouteLearningRide(route: route) : nil
        remainingWaypoints = routeWaypointPlan
        waypointLegIndex = 0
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

        rideRecording?.record(location)
        routeLearning?.observe(location)
        let distanceFromRoute = rideProgress?.update(with: MKMapPoint(location.coordinate))
        visitWaypointIfNeeded(from: location, distanceFromRoute: distanceFromRoute)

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

            let progress = rideProgress?.fractionComplete ?? 0
            let atFinish = route.isLoop
                ? LoopRidePlanner.canFinish(checkpointsRemaining: remainingWaypoints.count,
                                            fraction: progress, distanceToFinish: distance)
                : distance < 30 && remainingWaypoints.isEmpty &&
                    (!route.fixedTrack || progress >= 0.9) && (steps.isEmpty || currentStep == steps.count - 1)
            if atFinish {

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
            guidance.publish(instruction: route?.fixedTrack == true ? "Return to the saved track" :
                                 (rerouteMessage ?? "Return to the route"),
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

    private func visitWaypointIfNeeded(from location: CLLocation, distanceFromRoute: Double?) {
        guard let next = remainingWaypoints.first, let route,
              let distanceFromRoute, distanceFromRoute <= 45,
              (0...35).contains(location.horizontalAccuracy) else { return }
        let point = route.legEnds.indices.contains(waypointLegIndex) ? route.legEnds[waypointLegIndex] : next.point
        let waypoint = CLLocation(latitude: point.lat, longitude: point.lon)
        if location.distance(from: waypoint) <= 40 {
            remainingWaypoints.removeFirst()
            waypointLegIndex += 1
        }
    }

    private func checkForReroute(from location: CLLocation, distance: Double) {
        guard rerouteTask == nil, let destination, let route, !route.fixedTrack else { return }
        let now = Date()
        guard abs(now.timeIntervalSince(location.timestamp)) <= 15 else { return }
        let needsReroute = offRoute.observe(distance: distance, accuracy: location.horizontalAccuracy, at: location.timestamp)
        if (0...35).contains(location.horizontalAccuracy), distance <= 50 {
            rerouteMessage = nil
        }
        guard needsReroute else { return }

        rerouteMessage = nil
        guidance.publish(instruction: "Recalculating route…", distance: nil, symbol: "arrow.clockwise")
        let pendingWaypoints = remainingWaypoints
        rerouteTask = Task {
            defer {
                if !Task.isCancelled { rerouteTask = nil }
            }
            do {
                let options: [BikeRoute]
                if let activeOfflineRide {
                    let locations = [RoutePoint(location.coordinate)] + pendingWaypoints.map(\.point) +
                        [RoutePoint(destination.location.coordinate)]
                    let speed = eBikeMode ? Double(eBikeCruisingSpeed) : nil
                    let replacement = try await osmRouter.offlineRoute(
                        locations: locations, waypointNames: pendingWaypoints.map(\.name),
                        graph: OfflineRide.graph(for: activeOfflineRide),
                        profile: route.profiles.first ?? preferredOSMProfile, speed: speed
                    )
                    options = [replacement]
                } else {
                    options = try await cyclingRoutes(from: location.coordinate, to: destination, via: pendingWaypoints,
                                                      usingOSM: route.usesOpenStreetMap,
                                                      selectedProfile: route.profiles.first)
                }
                guard !Task.isCancelled, navigating, remainingWaypoints == pendingWaypoints else { return }
                let index = preferredRouteIndex(in: options)
                guard options.indices.contains(index) else {
                    rerouteMessage = "Couldn’t find a new route. Retrying if you remain off route."
                    guidance.publish(instruction: "Couldn’t find a new route", distance: nil,
                                     symbol: "exclamationmark.triangle")
                    return
                }

                var replacement = options[index]
                replacement.isLoop = route.isLoop
                if replacement.isLoop { replacement.loopCheckpoints = pendingWaypoints }
                self.route = replacement
                routeWaypointPlan = pendingWaypoints
                previewStartCoordinate = location.coordinate
                routeOptions = options
                selectedRouteIndex = index
                steps = replacement.steps
                currentStep = 0
                distanceToStep = 0
                rideProgress = RideProgress(polyline: replacement.polyline)
                waypointLegIndex = 0
                turnCue = TurnCueProgress()
                guidance.speak("New route. \(currentInstruction)")
                guidance.publish(instruction: currentInstruction, distance: nil)
                if let latest = gps.location {
                    updateNavigation(latest)
                }
            } catch {
                guard !Task.isCancelled, navigating else { return }
                if activeOfflineRide != nil {
                    rerouteMessage = "Return to the downloaded route."
                    guidance.publish(instruction: "Return to the downloaded route", distance: nil,
                                     symbol: "exclamationmark.triangle")
                } else {
                    rerouteMessage = "Couldn’t update the route. Retrying if you remain off route."
                    guidance.publish(instruction: "Couldn’t update the route", distance: nil,
                                     symbol: "exclamationmark.triangle")
                }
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
        guard navigating else { return }
        let finishedRide = rideRecording?.finish(arrived: arrived)
        rideRecording = nil
        if let observations = routeLearning?.observations, !observations.isEmpty {
            var saved = (try? JSONDecoder().decode([LearnedDetour].self, from: learnedDetoursData)) ?? []
            LearnedDetour.record(observations, in: &saved)
            if let data = try? JSONEncoder().encode(saved) { learnedDetoursData = data }
        }
        routeLearning = nil
        cancelReroute()
        guidance.finish(arrived: arrived)
        navigating = false
        if let original = preRideLoop, original.route.id != route?.id {
            let didArrive = arrived
            previewStartCoordinate = original.start
            routeOptions = original.options
            selectedRouteIndex = routeOptions.firstIndex(where: { $0.id == original.route.id }) ?? 0
            selectRoute(original.route)
            arrived = didArrive
        }
        preRideLoop = nil
        previewFitRequest += 1
        completedRide = finishedRide
    }


    // MARK: - Map Camera Controls

    private func centerOnUser() {

        guard let location = gps.location else {
            errorMessage = "GPS position unavailable."
            return
        }

        didCenter = true
        setPlanningRegion(center: location.coordinate, metres: 1000)
    }

    private func setPlanningRegion(center: CLLocationCoordinate2D, metres: Double) {
        planningRegion = MKCoordinateRegion(center: center, latitudinalMeters: metres, longitudinalMeters: metres)
        centreMapRequest += 1
    }

    // MARK: - Clear Route

    private func clearRoute() {

        navigating = false
        arrived = false
        route = nil
        rideRecording = nil
        preRideLoop = nil
        routeLearning = nil
        openedSavedRoute = false
        activeOfflineRide = nil
        routeWaypointPlan = []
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

private struct FavouriteNameEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name: String

    let favourite: FavouriteDestination
    let isNew: Bool
    let onSave: (FavouriteDestination) -> Void

    init(favourite: FavouriteDestination, isNew: Bool, onSave: @escaping (FavouriteDestination) -> Void) {
        self.favourite = favourite
        self.isNew = isNew
        self.onSave = onSave
        _name = State(initialValue: favourite.name)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Favourite name")
                        .font(.headline)
                        .accessibilityHidden(true)
                    TextField("Favourite name", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .submitLabel(.done)
                        .onSubmit(save)
                    Text(favourite.address)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding()
            }
            .navigationTitle(isNew ? "Add favourite" : "Rename favourite")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var updated = favourite
        if !isNew, updated.originalName == nil {
            updated.originalName = favourite.name
        }
        updated.name = trimmed.isEmpty ? favourite.address : trimmed
        onSave(updated)
        dismiss()
    }
}

private struct MapControlStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.title3.weight(.semibold))
            .frame(width: 46, height: 46)
            .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 14))
            .shadow(color: .black.opacity(0.18), radius: 4, y: 2)
            .opacity(configuration.isPressed ? 0.65 : 1)
    }
}

private struct PlanningPillStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    let foreground: Color
    let background: Color
    var minimumHeight: CGFloat = 38

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 12)
            .padding(.vertical, 2)
            .frame(minHeight: minimumHeight)
            .foregroundStyle(foreground)
            .background(background, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.5)
    }
}


private struct RouteOverviewMap: UIViewRepresentable {
    enum WaypointPress {
        case add(CLLocationCoordinate2D)
        case delete(UUID)
    }

    let polyline: MKPolyline?
    let start: CLLocationCoordinate2D?
    let destination: CLLocationCoordinate2D?
    let destinationName: String
    let waypoints: [RideWaypoint]
    let region: MKCoordinateRegion?
    let centreRequest: Int
    let fitRequest: Int
    let onLongPress: (WaypointPress) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> OverviewMapView {
        let overview = OverviewMapView(frame: .zero)
        overview.map.delegate = context.coordinator
        let longPress = UILongPressGestureRecognizer(target: context.coordinator,
                                                     action: #selector(Coordinator.handleLongPress(_:)))
        longPress.delegate = context.coordinator
        overview.addGestureRecognizer(longPress)
        return overview
    }

    func updateUIView(_ map: OverviewMapView, context: Context) {
        context.coordinator.onLongPress = onLongPress
        map.show(polyline, from: start, to: destination, destinationName: destinationName,
                 waypoints: waypoints, region: region, centreRequest: centreRequest, fitRequest: fitRequest)
    }

    final class OverviewMapView: UIView {
        let map = MKMapView(frame: .zero)
        private var route: MKPolyline?
        private var endpoints: [Endpoint] = []
        private var lastWaypoints: [RideWaypoint] = []
        private var destinationKey: RoutePoint?
        private var lastDestinationName: String?
        private var startKey: RoutePoint?
        private var routeBounds: MKMapRect = .null
        private var fittedSize: CGSize = .zero
        private var fitRequest: Int?
        private var centreRequest: Int?
        private var pendingRegion: MKCoordinateRegion?

        override init(frame: CGRect) {
            super.init(frame: frame)
            map.showsUserLocation = true
            map.showsCompass = true
            map.showsScale = true
            map.isPitchEnabled = false
            addSubview(map)
        }

        required init?(coder: NSCoder) {
            return nil
        }

        func show(_ polyline: MKPolyline?, from start: CLLocationCoordinate2D?,
                  to destination: CLLocationCoordinate2D?, destinationName: String,
                  waypoints: [RideWaypoint], region: MKCoordinateRegion?, centreRequest: Int, fitRequest: Int) {
            if route !== polyline {
                if let route { map.removeOverlay(route) }
                if let polyline { map.addOverlay(polyline, level: .aboveRoads) }
                route = polyline
                fittedSize = .zero
                routeBounds = .null
                map.showsCompass = polyline == nil
                map.showsScale = polyline == nil
                map.isRotateEnabled = polyline == nil
                if polyline != nil {
                    pendingRegion = nil
                    let camera = map.camera
                    if camera.heading != 0 {
                        camera.heading = 0
                        map.setCamera(camera, animated: false)
                    }
                }
            }

            let destinationKey = destination.map { RoutePoint($0) }
            let startKey = start.map { RoutePoint($0) }
            if waypoints != lastWaypoints || destinationKey != self.destinationKey ||
                startKey != self.startKey || destinationName != lastDestinationName {
                map.removeAnnotations(endpoints)
                endpoints = waypoints.enumerated().map { index, waypoint in
                    Endpoint(waypoint.point.coordinate, title: waypoint.name, isStart: false,
                             stop: index + 1, waypointID: waypoint.id)
                }
                if let start { endpoints.append(Endpoint(start, title: "Start", isStart: true)) }
                if let destination {
                    endpoints.append(Endpoint(destination, title: destinationName, isStart: false))
                }
                map.addAnnotations(endpoints)
                lastWaypoints = waypoints
                self.destinationKey = destinationKey
                self.startKey = startKey
                lastDestinationName = destinationName
                fittedSize = .zero
                routeBounds = .null
            }

            if self.centreRequest != centreRequest, let region {
                self.centreRequest = centreRequest
                if polyline == nil {
                    pendingRegion = region
                    setNeedsLayout()
                }
            }

            guard let polyline else {
                routeBounds = .null
                return
            }
            if self.fitRequest != fitRequest {
                self.fitRequest = fitRequest
                fittedSize = .zero
            }
            if fittedSize != bounds.size || routeBounds.isNull {
                let combined = endpoints.reduce(polyline.boundingMapRect) { area, endpoint in
                    let point = MKMapPoint(endpoint.coordinate)
                    return area.union(MKMapRect(x: point.x, y: point.y, width: 1, height: 1))
                }
                let minimumSpan = 140 * MKMapPointsPerMeterAtLatitude(start?.latitude ?? map.centerCoordinate.latitude)
                routeBounds = combined.insetBy(dx: -max(0, minimumSpan - combined.width) / 2,
                                               dy: -max(0, minimumSpan - combined.height) / 2)
                setNeedsLayout()
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            map.frame = bounds
            let size = bounds.size
            guard size.width > 0, size.height > 0 else { return }
            if let pendingRegion {
                self.pendingRegion = nil
                map.setRegion(pendingRegion, animated: false)
            }
            guard size != fittedSize, !routeBounds.isNull else { return }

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
        let stop: Int?
        let waypointID: UUID?

        init(_ coordinate: CLLocationCoordinate2D, title: String, isStart: Bool,
             stop: Int? = nil, waypointID: UUID? = nil) {
            self.coordinate = coordinate
            self.title = title
            self.isStart = isStart
            self.stop = stop
            self.waypointID = waypointID
        }
    }

    private final class WaypointView: MKAnnotationView {
        private let number = UILabel()

        override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
            super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
            bounds = CGRect(x: 0, y: 0, width: 32, height: 32)
            centerOffset = CGPoint(x: 0, y: -14)
            backgroundColor = .systemOrange
            layer.cornerRadius = 16
            layer.borderWidth = 2
            layer.borderColor = UIColor.white.cgColor
            number.frame = bounds
            number.textAlignment = .center
            number.font = .monospacedDigitSystemFont(ofSize: 15, weight: .bold)
            number.textColor = .black
            number.isUserInteractionEnabled = false
            addSubview(number)
            canShowCallout = false
            displayPriority = .required
            zPriority = .max
            collisionMode = .none
            isAccessibilityElement = true
        }

        required init?(coder: NSCoder) { return nil }

        func show(_ endpoint: Endpoint) {
            annotation = endpoint
            number.text = endpoint.stop.map { String($0) }
            accessibilityLabel = endpoint.title
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate {
        var onLongPress: ((WaypointPress) -> Void)?
        private weak var deleteAlert: UIAlertController?

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
            guard gesture.state == .began, let overview = gesture.view as? OverviewMapView else { return }
            let map = overview.map
            let location = gesture.location(in: map)
            let hits = map.annotations.compactMap { annotation -> (Endpoint, CGFloat)? in
                guard let endpoint = annotation as? Endpoint, let view = map.view(for: annotation),
                      !view.isHidden else { return nil }
                let rect = view.convert(view.bounds, to: map).insetBy(dx: -8, dy: -8)
                guard rect.contains(location) else { return nil }
                return (endpoint, hypot(rect.midX - location.x, rect.midY - location.y))
            }
            if let waypoint = hits.filter({ $0.0.waypointID != nil }).min(by: { $0.1 < $1.1 })?.0 {
                confirmDeletion(of: waypoint, on: map)
            } else if hits.isEmpty {
                onLongPress?(.add(map.convert(location, toCoordinateFrom: map)))
            }
        }

        private func confirmDeletion(of waypoint: Endpoint, on map: MKMapView) {
            guard deleteAlert == nil, let id = waypoint.waypointID,
                  var presenter = map.window?.rootViewController else { return }
            while let presented = presenter.presentedViewController {
                presenter = presented
            }
            guard !(presenter is UIAlertController) else { return }

            let alert = UIAlertController(title: "Delete waypoint?", message: waypoint.title, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
            alert.addAction(UIAlertAction(title: "OK", style: .destructive) { [weak self] _ in
                self?.onLongPress?(.delete(id))
            })
            deleteAlert = alert
            presenter.present(alert, animated: true)
        }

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
            if endpoint.waypointID != nil {
                let identifier = "RouteWaypoint"
                let waypoint = (mapView.dequeueReusableAnnotationView(withIdentifier: identifier) as? WaypointView)
                    ?? WaypointView(annotation: endpoint, reuseIdentifier: identifier)
                waypoint.show(endpoint)
                waypoint.accessibilityCustomActions = [
                    UIAccessibilityCustomAction(name: "Delete waypoint") { [weak self, weak mapView] _ in
                        guard let self, let mapView else { return false }
                        self.confirmDeletion(of: endpoint, on: mapView)
                        return true
                    }
                ]
                return waypoint
            }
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


struct RouteThumbnail: View {
    static let size = CGSize(width: 104, height: 72)
    let segments: [MKPolyline]
    let bounds: MKMapRect
    let snapshot: MKMapSnapshotter.Snapshot?
    let displaySize: CGSize

    init(polyline: MKPolyline, bounds: MKMapRect, snapshot: MKMapSnapshotter.Snapshot?) {
        self.init(segments: [polyline], bounds: bounds, snapshot: snapshot, displaySize: Self.size)
    }

    init(segments: [MKPolyline], bounds: MKMapRect, snapshot: MKMapSnapshotter.Snapshot?, displaySize: CGSize) {
        self.segments = segments
        self.bounds = bounds
        self.snapshot = snapshot
        self.displaySize = displaySize
    }

    static func makeSnapshot(bounds: MKMapRect, size: CGSize = RouteThumbnail.size) async throws -> MKMapSnapshotter.Snapshot {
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
            guard !bounds.isNull else { return }

            let inset: CGFloat = 8
            let scale = min((size.width - 2 * inset) / max(1, bounds.width),
                            (size.height - 2 * inset) / max(1, bounds.height))
            func project(_ point: MKMapPoint) -> CGPoint {
                if let snapshot { return snapshot.point(for: point.coordinate) }
                return CGPoint(x: size.width / 2 + (point.x - bounds.midX) * scale,
                        y: size.height / 2 + (point.y - bounds.midY) * scale)
            }

            var path = Path()
            var start: CGPoint?
            var end: CGPoint?
            for segment in segments {
                let points = UnsafeBufferPointer(start: segment.points(), count: segment.pointCount)
                guard let first = points.first, let last = points.last else { continue }
                let segmentStart = project(first)
                if start == nil { start = segmentStart }
                end = project(last)
                path.move(to: segmentStart)
                for point in points.dropFirst() {
                    path.addLine(to: project(point))
                }
            }
            guard let start, let end else { return }
            context.stroke(path, with: .color(.white.opacity(0.9)),
                           style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            context.stroke(path, with: .color(.blue), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))

            context.fill(Path(ellipseIn: CGRect(x: start.x - 2.5, y: start.y - 2.5, width: 5, height: 5)),
                         with: .color(.green))
            context.fill(Path(ellipseIn: CGRect(x: end.x - 2.5, y: end.y - 2.5, width: 5, height: 5)),
                         with: .color(.red))
        }
        .frame(width: displaySize.width, height: displaySize.height)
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

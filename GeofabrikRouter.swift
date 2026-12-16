import Foundation
import MapKit

actor GeofabrikRouter {
    typealias Window = GeofabrikExtracts.Window
    static let shared = GeofabrikRouter()

    private struct Response: Decodable {
        struct Trip: Decodable {
            struct Summary: Decodable {
                let length: Double
                let time: Double
            }
            struct Leg: Decodable {
                struct Maneuver: Decodable {
                    let instruction: String
                    let endShapeIndex: Int
                    let streetNames: [String]?
                    let length: Double?
                }
                let shape: String
                let maneuvers: [Maneuver]
            }
            let summary: Summary
            let legs: [Leg]
        }
        let trip: Trip
    }

    private enum RoutingError: LocalizedError {
        case noExtract, invalidData, outsideOfflineArea, alreadyDownloading, native(String)

        var errorDescription: String? {
            switch self {
            case .noExtract:
                return "Geofabrik has no single extract covering this route."
            case .invalidData:
                return "BikeNav couldn't read the local routing data."
            case .outsideOfflineArea:
                return "You’re outside the downloaded area."
            case .alreadyDownloading:
                return "This ride is already downloading."
            case .native(let message):
                return message
            }
        }
    }

    private struct Graph: Codable {
        let window: Window
        let builtAt: Date
    }

    private let extracts = GeofabrikExtracts()
    private let nativeQueue = DispatchQueue(label: "com.bikenav.valhalla", qos: .utility)
    private let cacheLifetime: TimeInterval = 30 * 24 * 60 * 60
    private var cleanedInterruptedBuilds = false
    private var cleanedInterruptedDownloads = false
    private var offlineDownloads: Set<UUID> = []

    private var cacheRoot: URL {
        URL.applicationSupportDirectory.appendingPathComponent("GeofabrikRouting-v1", isDirectory: true)
    }

    func routes(locations: [RoutePoint], waypointNames: [String], around rectangle: MKMapRect,
                profiles: [OSMRouteProfile], speed: Double?, trace: RoutingTrace,
                throughStops: Set<Int> = [],
                progress: (String) async -> Void) async throws -> [BikeRoute] {
        let window = Window(rectangle, buffer: 4000)
        let core = Window(rectangle, buffer: 0)
        let graph = try await graphDirectory(covering: window, core: core, trace: trace, progress: progress)
        try Task.checkCancellation()
        await progress("Finding OSM routes…")
        var routes: [BikeRoute] = []
        var shapes: [[String]: Int] = [:]
        var lastError: Error?
        for profile in profiles {
            do {
                let trip = try await calculate(locations: locations, using: graph, profile: profile,
                                               speed: speed, trace: trace, throughStops: throughStops)
                let shape = trip.legs.map(\.shape)
                if let index = shapes[shape] {
                    routes[index].profiles.append(profile)
                } else {
                    let route = try makeRoute(trip, profile: profile, graph: graph, waypointNames: waypointNames)
                    shapes[shape] = routes.count
                    routes.append(route)
                }
            } catch {
                try Task.checkCancellation()
                lastError = error
            }
        }
        if routes.isEmpty { throw lastError ?? RoutingError.invalidData }
        return routes
    }

    private func graphDirectory(covering window: Window, core: Window, trace: RoutingTrace,
                                progress: (String) async -> Void) async throws -> URL {
        trace.mark("graph.cache.check.start")
        let files = FileManager.default
        var root = cacheRoot
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        try root.setResourceValues(values)
        let graphs = root.appendingPathComponent("graphs", isDirectory: true)
        let sources = root.appendingPathComponent("extracts", isDirectory: true)
        try files.createDirectory(at: graphs, withIntermediateDirectories: true)
        try files.createDirectory(at: sources, withIntermediateDirectories: true)

        for source in try files.contentsOfDirectory(at: sources, includingPropertiesForKeys: [.contentModificationDateKey]) {
            if let date = try? source.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               Date().timeIntervalSince(date) >= cacheLifetime {
                try? files.removeItem(at: source)
            }
        }

        var cachedGraph: URL?
        for directory in try files.contentsOfDirectory(at: graphs, includingPropertiesForKeys: nil) {
            if directory.lastPathComponent.hasPrefix(".") {
                if !cleanedInterruptedBuilds { try? files.removeItem(at: directory) }
                continue
            }
            let metadata = directory.appendingPathComponent("graph.json")
            guard let data = try? Data(contentsOf: metadata),
                  let graph = try? JSONDecoder().decode(Graph.self, from: data),
                  Date().timeIntervalSince(graph.builtAt) < cacheLifetime else {
                try? files.removeItem(at: directory)
                continue
            }
            if cachedGraph == nil, graph.window.contains(window) { cachedGraph = directory }
        }
        cleanedInterruptedBuilds = true
        if let cachedGraph {
            trace.mark("graph.cache.hit")
            return cachedGraph
        }
        trace.mark("graph.cache.miss")

        await progress("Finding a Geofabrik extract…")
        let buildWindow = window.roundedOut(step: 0.05)
        let selections = try await extracts.extracts(covering: [buildWindow, window, core], indexDirectory: root, record: trace.mark)
        guard let extract = selections.compactMap({ $0 }).first else { throw RoutingError.noExtract }

        trace.mark("extract.selected region=\(extract.id)")
        await progress("Preparing \(extract.id.replacingOccurrences(of: "-", with: " ")) OSM data…")
        let source = try await extracts.download(extract, to: sources, record: trace.mark)
        try Task.checkCancellation()

        await progress("Building the local cycling graph…")
        let config = try configPath()
        // Publish completed graphs atomically. Partial builds remain invisible to routing.
        let id = UUID().uuidString
        let staging = graphs.appendingPathComponent("." + id, isDirectory: true)
        let destination = graphs.appendingPathComponent(id, isDirectory: true)
        defer { try? files.removeItem(at: staging) }
        trace.mark("native.queue.start")
        try await runNative {
            trace.mark("native.queue.ready")
            var error: UnsafeMutablePointer<CChar>?
            defer { bikenav_free_graph_string(error) }
            let success = bikenav_build_graph(config, source.path, staging.path,
                                              buildWindow.south, buildWindow.west,
                                              buildWindow.north, buildWindow.east, { stage, bytes, context in
                guard let stage, let context else { return }
                let trace = Unmanaged<RoutingTrace>.fromOpaque(context).takeUnretainedValue()
                let suffix = bytes > 0 ? " bytes=\(bytes)" : ""
                trace.mark(String(cString: stage) + suffix)
            }, Unmanaged.passUnretained(trace).toOpaque(), &error)
            guard success != 0 else { throw Self.nativeError(error) }
        }

        let metadata = try JSONEncoder().encode(Graph(window: buildWindow, builtAt: Date()))
        try metadata.write(to: staging.appendingPathComponent("graph.json"), options: .atomic)
        try files.moveItem(at: staging, to: destination)
        trace.mark("graph.save.end")
        return destination
    }

    func downloadRide(_ saved: SavedRideRoute, preferredProfile: OSMRouteProfile, speed: Double?,
                      progress: (String) async -> Void) async throws {
        guard let start = saved.points.first, saved.points.count >= 2 else { throw RoutingError.invalidData }
        if (try? OfflineRide.load(saved.id)) != nil { return }
        guard offlineDownloads.insert(saved.id).inserted else { throw RoutingError.alreadyDownloading }
        defer { offlineDownloads.remove(saved.id) }

        let files = FileManager.default
        var root = OfflineRide.root
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        var properties = URLResourceValues()
        properties.isExcludedFromBackup = true
        try root.setResourceValues(properties)
        if !cleanedInterruptedDownloads {
            let folders = try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            for folder in folders where folder.lastPathComponent.hasPrefix(".") {
                try? files.removeItem(at: folder)
            }
            cleanedInterruptedDownloads = true
        }
        let staging = root.appendingPathComponent("." + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: staging) }

        var offline = saved
        if !saved.fixedTrack {
            let locations = [start] + saved.waypoints.map(\.point) + [saved.destination.point]
            // Apple-planned rides get an independent OSM route between the saved stops.
            let coverage = (saved.usesOpenStreetMap ? saved.points + locations : locations).reduce(MKMapRect.null) { area, location in
                let point = MKMapPoint(location.coordinate)
                return area.union(MKMapRect(x: point.x, y: point.y, width: 1, height: 1))
            }
            let trace = RoutingTrace(preview: false)
            let source = try await graphDirectory(covering: Window(coverage, buffer: 4000),
                                                  core: Window(coverage, buffer: 0), trace: trace, progress: progress)
            try Task.checkCancellation()
            let graph = staging.appendingPathComponent("graph", isDirectory: true)
            try files.copyItem(at: source, to: graph)
            if !saved.usesOpenStreetMap {
                await progress("Preparing offline directions…")
                let replacement = try await offlineRoute(locations: locations, waypointNames: saved.waypoints.map(\.name),
                                                          graph: graph, profile: preferredProfile, speed: speed)
                offline = SavedRideRoute(id: saved.id, name: saved.name, points: replacement.points,
                                         cues: replacement.steps.map {
                                             .init(instructions: $0.instructions, end: RoutePoint($0.end))
                                         }, distance: replacement.distance, expectedTime: replacement.expectedTravelTime,
                                         destination: saved.destination, waypoints: saved.waypoints,
                                         legEnds: replacement.legEnds, usesOpenStreetMap: true,
                                         profiles: replacement.profiles, isLoop: saved.isLoop,
                                         loopRequiredWaypoints: saved.loopRequiredWaypoints)
            }
        }
        try Task.checkCancellation()
        try JSONEncoder().encode(offline).write(to: staging.appendingPathComponent("route.json"), options: .atomic)
        try OfflineRide.remove(saved.id)
        try files.moveItem(at: staging, to: OfflineRide.folder(for: saved.id))
    }

    func offlineRoute(locations: [RoutePoint], waypointNames: [String], graph: URL,
                      profile: OSMRouteProfile, speed: Double?, throughStops: Set<Int> = []) async throws -> BikeRoute {
        let metadata = try Data(contentsOf: graph.appendingPathComponent("graph.json"))
        let window = try JSONDecoder().decode(Graph.self, from: metadata).window
        guard locations.allSatisfy({ point in
            (window.south...window.north).contains(point.lat) && (window.west...window.east).contains(point.lon)
        }) else { throw RoutingError.outsideOfflineArea }
        let trip = try await calculate(locations: locations, using: graph, profile: profile,
                                       speed: speed, trace: RoutingTrace(preview: false), throughStops: throughStops)
        return try makeRoute(trip, profile: profile, graph: graph, waypointNames: waypointNames)
    }

    func prepareLoopGraph(covering bounds: MKMapRect, progress: (String) async -> Void) async throws -> URL {
        try await graphDirectory(covering: Window(bounds, buffer: 4000), core: Window(bounds, buffer: 0),
                                 trace: RoutingTrace(preview: false), progress: progress)
    }

    private func configPath() throws -> String {
        guard let config = Bundle.main.path(forResource: "valhalla-default", ofType: "json") else {
            throw RoutingError.invalidData
        }
        return config
    }

    private func runNative<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            nativeQueue.async {
                continuation.resume(with: Result(catching: work))
            }
        }
    }

    private static func nativeError(_ error: UnsafeMutablePointer<CChar>?) -> RoutingError {
        guard let error else { return .invalidData }
        return .native(String(cString: error))
    }

    private func calculate(locations: [RoutePoint], using graph: URL, profile: OSMRouteProfile,
                           speed: Double?, trace: RoutingTrace, throughStops: Set<Int> = []) async throws -> Response.Trip {
        let defaults = UserDefaults.standard
        let routeStyle = defaults.string(forKey: "osmRouteStyle") ?? "Bike-friendly"
        let styleRoadPreference: Double = routeStyle == "Fastest" ? 0.85 : (routeStyle == "Shortest" ? 0.35 : profile.roadPreference)
        var bicycle: [String: Any] = ["use_roads": styleRoadPreference]
        if let speed { bicycle["cycling_speed"] = speed }
        bicycle["bicycle_type"] = (defaults.string(forKey: "osmBicycleType") ?? "Hybrid").lowercased()
        bicycle["use_hills"] = defaults.bool(forKey: "preferGentlerClimbs") ? 0.1 : 0.5
        bicycle["avoid_bad_surfaces"] = defaults.bool(forKey: "osmAvoidBadSurfaces") ? 1.0 : 0.0
        bicycle["use_tracks"] = defaults.bool(forKey: "osmUseTracks") ? 1.0 : 0.0
        bicycle["use_living_streets"] = defaults.bool(forKey: "osmUseLivingStreets") ? 1.0 : 0.0
        bicycle["use_ferry"] = defaults.bool(forKey: "osmAvoidFerries") ? 0.0 : 1.0
        bicycle["use_primary"] = defaults.bool(forKey: "osmPreferBikeInfrastructure") ? 0.15 : 0.5
        bicycle["use_secondary"] = defaults.bool(forKey: "osmPreferBikeInfrastructure") ? 0.25 : 0.5
        let request: [String: Any] = [
            "locations": locations.enumerated().map { index, point in
                ["lat": point.lat, "lon": point.lon, "type": throughStops.contains(index) ? "through" : "break"] as [String: Any]
            },
            "costing": "bicycle",
            "units": "kilometers",
            "costing_options": ["bicycle": bicycle]
        ]
        trace.mark("route.start profile=\(profile.rawValue)")
        let reply = try await query(request, graph: graph, traceAttributes: false)
        trace.mark("route.native.end profile=\(profile.rawValue)")
        try Task.checkCancellation()
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Response.self, from: Data(reply.utf8)).trip
    }

    func surface(for route: BikeRoute) async throws -> RouteSurface? {
        guard let graph = route.graph else { return route.surface }
        guard !route.traceShapes.isEmpty else { return route.surface }
        struct Attributes: Decodable {
            struct Edge: Decodable {
                let length: Double?
                let use: String?
                let surface: String?
                let cycleLane: String?
            }

            let edges: [Edge]
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        var edges: [Attributes.Edge] = []
        for shape in route.traceShapes {
            try Task.checkCancellation()
            let request: [String: Any] = [
                "encoded_polyline": shape, "costing": "bicycle", "units": "kilometers",
                "shape_match": "edge_walk",
                "filters": ["action": "include", "attributes": ["edge.length", "edge.use", "edge.surface", "edge.cycle_lane"]]
            ]
            let reply = try await query(request, graph: graph, traceAttributes: true)
            edges.append(contentsOf: try decoder.decode(Attributes.self, from: Data(reply.utf8)).edges)
        }
        var breakdown = RouteSurface()
        for edge in edges {
            guard let length = edge.length, length.isFinite, length > 0 else { continue }
            let metres = length * 1000
            if edge.use == "cycleway" {
                breakdown.cyclePaths += metres
            } else if let lane = edge.cycleLane, ["dedicated", "separated"].contains(lane) {
                breakdown.roadsWithBikeLanes += metres
            }
            switch edge.surface {
            case "paved_smooth", "paved", "paved_rough":
                breakdown.paved += metres
            case "compacted", "dirt", "gravel", "path", "impassable":
                breakdown.unpaved += metres
            default:
                breakdown.unknown += metres
            }
        }
        return breakdown.hasData ? breakdown : nil
    }

    private func query(_ request: [String: Any], graph: URL, traceAttributes: Bool) async throws -> String {
        let payload = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
        let config = try configPath()
        return try await runNative {
            var error: UnsafeMutablePointer<CChar>?
            defer { bikenav_free_graph_string(error) }
            let result = traceAttributes
                ? bikenav_trace_graph(config, graph.path, payload, &error)
                : bikenav_route_graph(config, graph.path, payload, &error)
            guard let result else { throw Self.nativeError(error) }
            defer { bikenav_free_graph_string(result) }
            return String(cString: result)
        }
    }

    private func makeRoute(_ trip: Response.Trip, profile: OSMRouteProfile, graph: URL,
                           waypointNames: [String]) throws -> BikeRoute {
        var legEnds: [RoutePoint] = []
        var points: [RoutePoint] = []
        var steps: [BikeRoute.Step] = []
        var namedDistance: [String: Double] = [:]
        for (legIndex, leg) in trip.legs.enumerated() {
            let line = try Self.decodeShape(leg.shape)
            guard let last = line.last else { throw RoutingError.invalidData }
            legEnds.append(last)
            if points.last == line.first {
                points.append(contentsOf: line.dropFirst())
            } else {
                points.append(contentsOf: line)
            }
            for (index, maneuver) in leg.maneuvers.enumerated() {
                if let length = maneuver.length, length > 0,
                   let name = maneuver.streetNames?.first(where: { !$0.isEmpty }) {
                    namedDistance[name, default: 0] += length
                }
                guard !maneuver.instruction.isEmpty else { continue }
                guard line.indices.contains(maneuver.endShapeIndex) else { throw RoutingError.invalidData }
                let point = line[maneuver.endShapeIndex]
                let instruction = waypointNames.indices.contains(legIndex) && index == leg.maneuvers.count - 1
                    ? "Reach waypoint \(waypointNames[legIndex])"
                    : maneuver.instruction
                steps.append(BikeRoute.Step(
                    instructions: instruction,
                    end: CLLocationCoordinate2D(latitude: point.lat, longitude: point.lon)
                ))
            }
        }
        guard points.count >= 2 else { throw RoutingError.invalidData }
        let name = namedDistance.sorted { first, second in
            first.value == second.value ? first.key < second.key : first.value > second.value
        }.prefix(2).map(\.key).joined(separator: " / ")
        var route = BikeRoute(distance: trip.summary.length * 1000,
                              expectedTravelTime: trip.summary.time, points: points, steps: steps, name: name,
                              profiles: [profile], legEnds: legEnds, graph: graph)
        route.traceShapes = trip.legs.map(\.shape)
        return route
    }

    private static func decodeShape(_ encoded: String) throws -> [RoutePoint] {
        var iterator = encoded.utf8.makeIterator()
        var latitude = 0
        var longitude = 0
        var points: [RoutePoint] = []

        func delta(startingWith first: UInt8) throws -> Int {
            var next = first
            var value = 0
            var shift = 0
            while true {
                guard (63...126).contains(next), shift <= 30 else { throw RoutingError.invalidData }
                let chunk = Int(next) - 63
                value |= (chunk & 31) << shift
                if chunk < 32 { return value & 1 == 0 ? value >> 1 : ~(value >> 1) }
                shift += 5
                guard let following = iterator.next() else { throw RoutingError.invalidData }
                next = following
            }
        }

        while let first = iterator.next() {
            latitude += try delta(startingWith: first)
            guard let next = iterator.next() else { throw RoutingError.invalidData }
            longitude += try delta(startingWith: next)
            points.append(RoutePoint(lat: Double(latitude) / 1_000_000, lon: Double(longitude) / 1_000_000))
        }
        return points
    }
}

extension GeofabrikExtracts.Window {
    init(_ rectangle: MKMapRect, buffer: Double) {
        let topLeft = MKMapPoint(x: rectangle.minX, y: rectangle.minY).coordinate
        let bottomRight = MKMapPoint(x: rectangle.maxX, y: rectangle.maxY).coordinate
        let latitudePadding = max(1, buffer) / 111_195.0
        let longitudePadding = latitudePadding / max(0.1, cos(topLeft.latitude * .pi / 180))
        self.init(south: max(-90, bottomRight.latitude - latitudePadding),
                  west: max(-180, topLeft.longitude - longitudePadding),
                  north: min(90, topLeft.latitude + latitudePadding),
                  east: min(180, bottomRight.longitude + longitudePadding))
    }

    func contains(_ other: Self) -> Bool {
        south <= other.south && west <= other.west && north >= other.north && east >= other.east
    }

    func roundedOut(step: Double) -> Self {
        Self(south: max(-90, floor(south / step) * step), west: max(-180, floor(west / step) * step),
             north: min(90, ceil(north / step) * step), east: min(180, ceil(east / step) * step))
    }
}

import Foundation
import MapKit

struct RoutePoint {
    let lat: Double
    let lon: Double
}

actor GeofabrikRouter {
    typealias Window = GeofabrikExtracts.Window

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
        struct Alternate: Decodable {
            let trip: Trip
        }

        let trip: Trip
        let alternates: [Alternate]?
    }

    private enum RoutingError: LocalizedError {
        case noExtract, invalidData, native(String)

        var errorDescription: String? {
            switch self {
            case .noExtract:
                return "Geofabrik has no single extract covering this route."
            case .invalidData:
                return "BikeNav couldn't read the local routing data."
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

    private var cacheRoot: URL {
        URL.applicationSupportDirectory.appendingPathComponent("GeofabrikRouting-v1", isDirectory: true)
    }

    func routes(from start: RoutePoint, to end: RoutePoint, around rectangle: MKMapRect,
                preferQuieterRoads: Bool, trace: RoutingTrace, progress: (String) async -> Void) async throws -> [BikeRoute] {
        let window = Window(rectangle, buffer: 4000)
        let core = Window(rectangle, buffer: 0)
        let graph = try await graphDirectory(covering: window, core: core, trace: trace, progress: progress)
        try Task.checkCancellation()
        await progress("Finding OSM routes…")
        return try await calculate(from: start, to: end, using: graph, preferQuieterRoads: preferQuieterRoads, trace: trace)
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

    private func calculate(from start: RoutePoint, to end: RoutePoint, using graph: URL,
                           preferQuieterRoads: Bool, trace: RoutingTrace) async throws -> [BikeRoute] {
        var request: [String: Any] = [
            "locations": [["lat": start.lat, "lon": start.lon], ["lat": end.lat, "lon": end.lon]],
            "costing": "bicycle",
            "units": "kilometers",
            "alternates": 2
        ]
        if preferQuieterRoads {
            request["costing_options"] = ["bicycle": ["use_roads": 0]]
        }
        let payload = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
        let config = try configPath()
        trace.mark("route.start")
        let reply: String = try await runNative {
            var error: UnsafeMutablePointer<CChar>?
            defer { bikenav_free_graph_string(error) }
            guard let result = bikenav_route_graph(config, graph.path, payload, &error) else {
                throw Self.nativeError(error)
            }
            defer { bikenav_free_graph_string(result) }
            return String(cString: result)
        }
        trace.mark("route.native.end")
        try Task.checkCancellation()

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let response = try decoder.decode(Response.self, from: Data(reply.utf8))
        let trips = [response.trip] + (response.alternates ?? []).map(\.trip)
        var shapes = Set<[String]>()
        return try trips.filter { trip in
            shapes.insert(trip.legs.map(\.shape)).inserted
        }.prefix(3).map(makeRoute)
    }

    private func makeRoute(_ trip: Response.Trip) throws -> BikeRoute {
        var points: [RoutePoint] = []
        var steps: [BikeRoute.Step] = []
        var namedDistance: [String: Double] = [:]
        for leg in trip.legs {
            let line = try Self.decodeShape(leg.shape)
            guard !line.isEmpty else { throw RoutingError.invalidData }
            points.append(contentsOf: line)
            for maneuver in leg.maneuvers {
                if let length = maneuver.length, length > 0,
                   let name = maneuver.streetNames?.first(where: { !$0.isEmpty }) {
                    namedDistance[name, default: 0] += length
                }
                guard !maneuver.instruction.isEmpty else { continue }
                guard line.indices.contains(maneuver.endShapeIndex) else { throw RoutingError.invalidData }
                let point = line[maneuver.endShapeIndex]
                steps.append(BikeRoute.Step(
                    instructions: maneuver.instruction,
                    end: CLLocationCoordinate2D(latitude: point.lat, longitude: point.lon)
                ))
            }
        }
        guard points.count >= 2 else { throw RoutingError.invalidData }
        let name = namedDistance.sorted { first, second in
            first.value == second.value ? first.key < second.key : first.value > second.value
        }.prefix(2).map(\.key).joined(separator: " / ")
        return BikeRoute(distance: trip.summary.length * 1000,
                         expectedTravelTime: trip.summary.time, points: points, steps: steps, name: name)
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

import CryptoKit
import Foundation
import MapKit
import Valhalla
import ValhallaConfigModels

struct RoutePoint {
    let lat: Double
    let lon: Double
}

actor AdelaideRouter {
    struct Window {
        let south: Double
        let west: Double
        let north: Double
        let east: Double

        init(_ rect: MKMapRect) {
            let topLeft = MKMapPoint(x: rect.minX, y: rect.minY).coordinate
            let bottomRight = MKMapPoint(x: rect.maxX, y: rect.maxY).coordinate
            let latitudePadding = 4000 / 111_195.0
            let longitudePadding = latitudePadding / max(0.1, cos(topLeft.latitude * .pi / 180))
            south = bottomRight.latitude - latitudePadding
            west = topLeft.longitude - longitudePadding
            north = topLeft.latitude + latitudePadding
            east = bottomRight.longitude + longitudePadding
        }

        func overlaps(_ bounds: [Double]) -> Bool {
            bounds.count == 4 && south <= bounds[2] && north >= bounds[0]
                && west <= bounds[3] && east >= bounds[1]
        }
    }

    private struct Manifest: Decodable {
        struct Tile: Decodable {
            let path: String
            let asset: String
            let sha256: String
            let bounds: [Double]
        }

        let tiles: [Tile]
    }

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

    enum RoutingError: LocalizedError {
        case unavailable
        case invalidData
        case outsideArea
        case noRoute

        var errorDescription: String? {
            switch self {
            case .unavailable:
                return "The Adelaide routing download is unavailable."
            case .invalidData:
                return "BikeNav couldn't read the Adelaide routing data."
            case .outsideArea:
                return "This trip is outside the Adelaide OSM coverage. Turn off OSM routing to use Apple Maps."
            case .noRoute:
                return "No OSM cycling route was found in the downloaded area."
            }
        }
    }

    private let remote = URL(string: "https://github.com/zodiac2026-82/BikeNav/releases/download/adelaide-routing-tiles-v1/")!
    private let cacheLifetime: TimeInterval = 30 * 24 * 60 * 60
    private let fileManager = FileManager.default
    private var engine: Valhalla?

    static func mayCover(_ point: RoutePoint) -> Bool {
        // Match the published graph's source extract in scripts/build_adelaide.sh.
        (-35.01 ... -34.84).contains(point.lat) && (138.52 ... 138.70).contains(point.lon)
    }

    func routes(
        from start: RoutePoint, to end: RoutePoint, window: Window, preferQuieterRoads: Bool
    ) async throws -> [BikeRoute] {
        guard Self.mayCover(start), Self.mayCover(end) else { throw RoutingError.outsideArea }
        let manifest = try await tileManifest()
        let selected = manifest.tiles.filter { window.overlaps($0.bounds) }
        guard selected.contains(where: { $0.path.hasPrefix("2/") }) else { throw RoutingError.outsideArea }
        try await prepare(selected)
        do {
            return try calculate(from: start, to: end, preferQuieterRoads: preferQuieterRoads)
        } catch RoutingError.noRoute where selected.count < manifest.tiles.count {
            // A detour may need a neighbouring tile beyond the initial window.
            try await prepare(manifest.tiles)
            return try calculate(from: start, to: end, preferQuieterRoads: preferQuieterRoads)
        }
    }

    private func calculate(from start: RoutePoint, to end: RoutePoint, preferQuieterRoads: Bool) throws -> [BikeRoute] {
        guard let engine else { throw RoutingError.invalidData }
        try Task.checkCancellation()

        var request: [String: Any] = [
            "locations": [["lat": start.lat, "lon": start.lon], ["lat": end.lat, "lon": end.lon]],
            "costing": "bicycle",
            "units": "kilometers",
            "alternates": 2
        ]
        if preferQuieterRoads {
            request["costing_options"] = ["bicycle": ["use_roads": 0]]
        }

        let payload = try JSONSerialization.data(withJSONObject: request)
        let reply: String
        do {
            reply = try engine.route(rawRequest: String(decoding: payload, as: UTF8.self))
        } catch let error as ValhallaError {
            if case let .valhallaError(code, _) = error, [170, 171, 442].contains(code) {
                throw RoutingError.noRoute
            }
            throw error
        }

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
        for leg in trip.legs {
            let line = try Self.decodeShape(leg.shape)
            guard !line.isEmpty else { throw RoutingError.invalidData }
            points.append(contentsOf: line)
            for maneuver in leg.maneuvers where !maneuver.instruction.isEmpty {
                guard line.indices.contains(maneuver.endShapeIndex) else { throw RoutingError.invalidData }
                let point = line[maneuver.endShapeIndex]
                steps.append(BikeRoute.Step(
                    instructions: maneuver.instruction,
                    end: CLLocationCoordinate2D(latitude: point.lat, longitude: point.lon)
                ))
            }
        }
        guard points.count >= 2 else { throw RoutingError.invalidData }
        return BikeRoute(distance: trip.summary.length * 1000,
                         expectedTravelTime: trip.summary.time, points: points, steps: steps)
    }

    private var cacheRoot: URL {
        URL.applicationSupportDirectory.appendingPathComponent("AdelaideRoutingTiles-v1", isDirectory: true)
    }

    private func tileManifest() async throws -> Manifest {
        var root = cacheRoot
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)

        let cached = root.appendingPathComponent("manifest.json")
        if isFresh(cached), let data = try? Data(contentsOf: cached),
           let manifest = try? JSONDecoder().decode(Manifest.self, from: data) {
            return manifest
        }

        let (data, response) = try await URLSession.shared.data(from: remote.appendingPathComponent("manifest.json"))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw RoutingError.unavailable }
        let manifest = try JSONDecoder().decode(Manifest.self, from: data)
        try data.write(to: cached, options: .atomic)
        return manifest
    }

    private func isFresh(_ url: URL) -> Bool {
        guard let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else {
            return false
        }
        return Date().timeIntervalSince(modified) < cacheLifetime
    }

    private func prepare(_ tiles: [Manifest.Tile]) async throws {
        let directory = cacheRoot.appendingPathComponent("graph", isDirectory: true)
        let present = fileManager.enumerator(at: directory, includingPropertiesForKeys: nil)
        let expired = (present?.allObjects as? [URL] ?? []).filter {
            $0.pathExtension == "gph" && !isFresh($0)
        }
        if !expired.isEmpty {
            engine = nil
            for file in expired { try fileManager.removeItem(at: file) }
        }
        for tile in tiles {
            guard tile.path.range(of: #"^[012](?:/[0-9]{3})+\.gph$"#, options: .regularExpression) != nil,
                  tile.asset == tile.path.replacingOccurrences(of: "/", with: "-") else {
                throw RoutingError.invalidData
            }
            let destination = directory.appendingPathComponent(tile.path)
            if !isFresh(destination) {
                engine = nil
                try await download(tile, to: destination)
            }
        }
        if engine == nil {
            let config = try ValhallaConfig(tilesDir: directory)
            engine = try Valhalla(config)
        }
    }

    private func download(_ tile: Manifest.Tile, to destination: URL) async throws {
        let (temporary, response) = try await URLSession.shared.download(from: remote.appendingPathComponent(tile.asset))
        defer { try? fileManager.removeItem(at: temporary) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw RoutingError.unavailable }

        let handle = try FileHandle(forReadingFrom: temporary)
        defer { try? handle.close() }
        var hash = SHA256()
        while let bytes = try handle.read(upToCount: 1024 * 1024), !bytes.isEmpty {
            try Task.checkCancellation()
            hash.update(data: bytes)
        }
        let checksum = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard checksum == tile.sha256 else { throw RoutingError.invalidData }
        try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: temporary.path)
        try fileManager.moveItem(at: temporary, to: destination)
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

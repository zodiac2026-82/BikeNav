import CryptoKit
import Foundation
import MapKit
import Valhalla
import ValhallaConfigModels

actor AdelaideRouter {
    private struct Manifest: Decodable {
        struct Asset: Decodable { let sha256: String }

        let schema: Int
        let graph: Asset
        let crossings: Asset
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
        let trip: Trip
    }

    enum PilotError: LocalizedError {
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
                return "This trip is outside the Adelaide pilot area."
            case .noRoute:
                return "No route meeting the pilot crossing rule was found in the downloaded area."
            }
        }
    }

    private let remote = URL(string: "https://github.com/zodiac2026-82/BikeNav/releases/download/adelaide-pilot-data-v1/")!
    private let cacheLifetime: TimeInterval = 30 * 24 * 60 * 60
    private let fileManager = FileManager.default
    private var engine: Valhalla?
    private var index: AdelaideCrossings?
    private var crossingData: CrossingData?
    private var loadedDirectory: URL?

    static func mayCover(_ point: RoutePoint) -> Bool {
        (-34.98 ... -34.87).contains(point.lat) && (138.55 ... 138.66).contains(point.lon)
    }

    func route(from start: RoutePoint, to end: RoutePoint, avoidHighways: Bool) async throws -> BikeRoute {
        guard Self.mayCover(start), Self.mayCover(end) else { throw PilotError.outsideArea }
        let directory = try await files()
        if directory != loadedDirectory {
            let data = try JSONDecoder().decode(
                CrossingData.self,
                from: Data(contentsOf: directory.appendingPathComponent("adelaide-crossings.json"))
            )
            let config = try ValhallaConfig(tileExtractTar: directory.appendingPathComponent("adelaide-tiles.tar"))
            engine = try Valhalla(config)
            index = AdelaideCrossings(data: data)
            crossingData = data
            loadedDirectory = directory
            removeOldDownloads(except: directory)
        }
        guard let engine, let index, let crossingData else { throw PilotError.invalidData }

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        var excluded: [RoutePoint] = []
        // Search again around new conflicts. Every candidate must pass the same check.
        for _ in 0..<6 {
            try Task.checkCancellation()
            var request: [String: Any] = [
                "locations": [["lat": start.lat, "lon": start.lon], ["lat": end.lat, "lon": end.lon]],
                "costing": "bicycle",
                "units": "kilometers"
            ]
            if avoidHighways {
                request["costing_options"] = ["bicycle": ["use_roads": 0]]
            }
            if !excluded.isEmpty {
                request["exclude_polygons"] = excluded.map { point in
                    let dLat = 6 / 111_195.0
                    let dLon = 6 / 91_240.0
                    return [
                        [point.lon - dLon, point.lat],
                        [point.lon, point.lat + dLat],
                        [point.lon + dLon, point.lat],
                        [point.lon, point.lat - dLat]
                    ]
                }
            }
            let payload = try JSONSerialization.data(withJSONObject: request)
            let reply: String
            do {
                reply = try engine.route(rawRequest: String(decoding: payload, as: UTF8.self))
            } catch let error as ValhallaError {
                if case let .valhallaError(code, _) = error, [170, 171, 442].contains(code) {
                    throw PilotError.noRoute
                }
                throw error
            }
            let trip = try decoder.decode(Response.self, from: Data(reply.utf8)).trip
            var points: [RoutePoint] = []
            var steps: [BikeRoute.Step] = []
            for leg in trip.legs {
                let line = try Self.decodeShape(leg.shape)
                guard !line.isEmpty else { throw PilotError.invalidData }
                points.append(contentsOf: line)
                for maneuver in leg.maneuvers where !maneuver.instruction.isEmpty {
                    guard line.indices.contains(maneuver.endShapeIndex) else { throw PilotError.invalidData }
                    let point = line[maneuver.endShapeIndex]
                    steps.append(BikeRoute.Step(
                        instructions: maneuver.instruction,
                        end: CLLocationCoordinate2D(latitude: point.lat, longitude: point.lon)
                    ))
                }
            }
            guard points.count >= 2, points.allSatisfy(crossingData.contains) else { throw PilotError.outsideArea }
            let conflicts = index.conflicts(in: points)
            if conflicts.isEmpty {
                return BikeRoute(distance: trip.summary.length * 1000,
                                 expectedTravelTime: trip.summary.time, points: points, steps: steps)
            }
            let newConflicts = conflicts.filter { point in
                !excluded.contains(where: { $0.distance(to: point) <= 4 })
            }
            guard !newConflicts.isEmpty, excluded.count + newConflicts.count <= 30 else { break }
            excluded.append(contentsOf: newConflicts)
        }
        throw PilotError.noRoute
    }

    private var cacheRoot: URL {
        URL.applicationSupportDirectory.appendingPathComponent("AdelaideRouting", isDirectory: true)
    }

    private func files() async throws -> URL {
        var root = cacheRoot
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)

        let pointer = root.appendingPathComponent("current")
        if let name = try? String(contentsOf: pointer, encoding: .utf8), UUID(uuidString: name) != nil {
            let current = root.appendingPathComponent(name, isDirectory: true)
            let expiryFile = current.appendingPathComponent("downloadedAt")
            if let rawDate = try? String(contentsOf: expiryFile, encoding: .utf8),
               let timestamp = Double(rawDate), Date().timeIntervalSince1970 - timestamp < cacheLifetime,
               fileManager.fileExists(atPath: current.appendingPathComponent("adelaide-tiles.tar").path),
               fileManager.fileExists(atPath: current.appendingPathComponent("adelaide-crossings.json").path) {
                return current
            }
        }

        let manifestLocation = remote.appendingPathComponent("adelaide-manifest.json")
        let (manifestBytes, response) = try await URLSession.shared.data(from: manifestLocation)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw PilotError.unavailable }
        let manifest = try JSONDecoder().decode(Manifest.self, from: manifestBytes)
        guard manifest.schema == 1 else { throw PilotError.invalidData }

        let name = UUID().uuidString
        let staging = root.appendingPathComponent(name, isDirectory: true)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: false)
        do {
            try await download("adelaide-tiles.tar", expected: manifest.graph.sha256, to: staging)
            try await download("adelaide-crossings.json", expected: manifest.crossings.sha256, to: staging)
            try String(Date().timeIntervalSince1970).write(
                to: staging.appendingPathComponent("downloadedAt"), atomically: true, encoding: .utf8
            )
            try name.write(to: pointer, atomically: true, encoding: .utf8)
            return staging
        } catch {
            try? fileManager.removeItem(at: staging)
            throw error
        }
    }

    private func download(_ file: String, expected: String, to directory: URL) async throws {
        let (temporary, response) = try await URLSession.shared.download(from: remote.appendingPathComponent(file))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw PilotError.unavailable }

        let handle = try FileHandle(forReadingFrom: temporary)
        defer { try? handle.close() }
        var hash = SHA256()
        while let bytes = try handle.read(upToCount: 1024 * 1024), !bytes.isEmpty {
            try Task.checkCancellation()
            hash.update(data: bytes)
        }
        let checksum = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard checksum == expected else { throw PilotError.invalidData }
        try fileManager.moveItem(at: temporary, to: directory.appendingPathComponent(file))
    }

    private func removeOldDownloads(except directory: URL) {
        guard let children = try? fileManager.contentsOfDirectory(at: cacheRoot, includingPropertiesForKeys: nil) else {
            return
        }
        for child in children where child.lastPathComponent != directory.lastPathComponent
            && UUID(uuidString: child.lastPathComponent) != nil {
            try? fileManager.removeItem(at: child)
        }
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
                guard (63...126).contains(next), shift <= 30 else { throw PilotError.invalidData }
                let chunk = Int(next) - 63
                value |= (chunk & 31) << shift
                if chunk < 32 { return value & 1 == 0 ? value >> 1 : ~(value >> 1) }
                shift += 5
                guard let following = iterator.next() else { throw PilotError.invalidData }
                next = following
            }
        }

        while let first = iterator.next() {
            latitude += try delta(startingWith: first)
            guard let next = iterator.next() else { throw PilotError.invalidData }
            longitude += try delta(startingWith: next)
            points.append(RoutePoint(lat: Double(latitude) / 1_000_000, lon: Double(longitude) / 1_000_000))
        }
        return points
    }
}

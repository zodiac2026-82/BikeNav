import Foundation

struct RoutePoint: Decodable, Hashable {
    let lat: Double
    let lon: Double

    init(lat: Double, lon: Double) {
        self.lat = lat
        self.lon = lon
    }

    init(from decoder: Decoder) throws {
        var values = try decoder.unkeyedContainer()
        lat = try values.decode(Double.self)
        lon = try values.decode(Double.self)
        guard (-90...90).contains(lat), (-180...180).contains(lon), values.isAtEnd else {
            throw DecodingError.dataCorruptedError(in: values, debugDescription: "Invalid coordinate")
        }
    }

    // Local equirectangular projection centred on the Adelaide pilot.
    var x: Double { (lon - 138.6) * 91_240 }
    var y: Double { (lat + 34.93) * 111_195 }

    func distance(to point: RoutePoint) -> Double {
        hypot(x - point.x, y - point.y)
    }
}

struct CrossingData: Decodable {
    struct Road: Decodable {
        let points: [RoutePoint]
        let signals: [Int]
        let junctions: [Int]
    }

    let bounds: [Double]
    let roads: [Road]

    func contains(_ point: RoutePoint) -> Bool {
        bounds.count == 4 && point.lat >= bounds[0] && point.lon >= bounds[1]
            && point.lat <= bounds[2] && point.lon <= bounds[3]
    }
}

struct AdelaideCrossings {
    private struct Cell: Hashable {
        let x: Int
        let y: Int
    }

    private struct Segment {
        let start: RoutePoint
        let end: RoutePoint
        let signals: [RoutePoint]
        let junctions: [RoutePoint]

        func offset(of point: RoutePoint) -> Double {
            let dx = end.x - start.x
            let dy = end.y - start.y
            return (dx * (point.y - start.y) - dy * (point.x - start.x)) / hypot(dx, dy)
        }

        func contains(_ point: RoutePoint) -> Bool {
            let dx = end.x - start.x
            let dy = end.y - start.y
            let length = hypot(dx, dy)
            let projection = ((point.x - start.x) * dx + (point.y - start.y) * dy) / length
            return projection >= -1 && projection <= length + 1
        }
    }

    private var segments: [Segment] = []
    private var cells: [Cell: [Int]] = [:]

    init(data: CrossingData) {
        for road in data.roads {
            let signals = road.signals.compactMap { road.points.indices.contains($0) ? road.points[$0] : nil }
            let junctions = road.junctions.compactMap { road.points.indices.contains($0) ? road.points[$0] : nil }
            for (a, b) in zip(road.points, road.points.dropFirst()) where a.distance(to: b) > 0.25 {
                let index = segments.count
                segments.append(Segment(start: a, end: b, signals: signals, junctions: junctions))
                for cell in Self.coveredCells(a, b) {
                    cells[cell, default: []].append(index)
                }
            }
        }
    }

    func conflicts(in path: [RoutePoint]) -> [RoutePoint] {
        var candidates = Set<Int>()
        for (a, b) in zip(path, path.dropFirst()) {
            for cell in Self.coveredCells(a, b) {
                if let indexes = cells[cell] {
                    candidates.formUnion(indexes)
                }
            }
        }

        var conflicts: [RoutePoint] = []
        for index in candidates.sorted() {
            let segment = segments[index]
            var previous: (point: RoutePoint, offset: Double)?
            var touch: RoutePoint?

            for point in path {
                let offset = segment.offset(of: point)
                if abs(offset) < 0.6 {
                    if segment.contains(point) {
                        touch = point
                    } else if touch == nil {
                        previous = nil
                    }
                    continue
                }

                if let previous, previous.offset.sign != offset.sign {
                    let fraction = previous.offset / (previous.offset - offset)
                    let hit = touch ?? RoutePoint(
                        lat: previous.point.lat + (point.lat - previous.point.lat) * fraction,
                        lon: previous.point.lon + (point.lon - previous.point.lon) * fraction
                    )
                    // A geometric overlap alone can be a bridge or tunnel.
                    if segment.contains(hit),
                       segment.junctions.contains(where: { $0.distance(to: hit) <= 2 }),
                       !segment.signals.contains(where: { $0.distance(to: hit) <= 3 }),
                       !conflicts.contains(where: { $0.distance(to: hit) <= 4 }) {
                        conflicts.append(hit)
                    }
                }
                previous = (point, offset)
                touch = nil
            }
        }
        return conflicts
    }

    private static func coveredCells(_ a: RoutePoint, _ b: RoutePoint) -> [Cell] {
        let minX = Int(floor((min(a.x, b.x) - 2) / 400))
        let maxX = Int(floor((max(a.x, b.x) + 2) / 400))
        let minY = Int(floor((min(a.y, b.y) - 2) / 400))
        let maxY = Int(floor((max(a.y, b.y) + 2) / 400))
        return (minX...maxX).flatMap { x in (minY...maxY).map { Cell(x: x, y: $0) } }
    }
}

struct AdelaideExclusions {
    private static let maxPolygons = 160
    private static let closedRingVertexCount = 5
    private var points: [RoutePoint] = []

    static func configuring(_ data: Data) throws -> Data {
        guard var config = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CocoaError(.coderReadCorrupt)
        }
        var limits = config["service_limits"] as? [String: Any] ?? [:]
        // Account for the closing point in every ring. Keep the separate perimeter limit intact.
        limits["max_exclude_polygons_vertices"] = maxPolygons * closedRingVertexCount
        config["service_limits"] = limits
        return try JSONSerialization.data(withJSONObject: config)
    }

    mutating func add(_ conflicts: [RoutePoint]) -> Bool {
        let originalCount = points.count
        for point in conflicts {
            if points.count == Self.maxPolygons { break }
            if !points.contains(where: { $0.distance(to: point) <= 4 }) {
                points.append(point)
            }
        }
        return points.count > originalCount
    }

    var polygons: [[[Double]]] {
        let dLat = 6 / 111_195.0
        let dLon = 6 / 91_240.0
        return points.map { point in
            let west = [point.lon - dLon, point.lat]
            return [
                west,
                [point.lon, point.lat + dLat],
                [point.lon + dLon, point.lat],
                [point.lon, point.lat - dLat],
                west
            ]
        }
    }
}

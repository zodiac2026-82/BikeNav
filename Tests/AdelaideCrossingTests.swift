import Foundation

@main
struct AdelaideCrossingTests {
    static func main() throws {
        try checkExclusionBudget()

        let west = RoutePoint(lat: -34.93, lon: 138.599)
        let centre = RoutePoint(lat: -34.93, lon: 138.600)
        let east = RoutePoint(lat: -34.93, lon: 138.601)
        let north = RoutePoint(lat: -34.929, lon: 138.600)
        let south = RoutePoint(lat: -34.931, lon: 138.600)
        let bounds = [-34.98, 138.55, -34.87, 138.66]

        func index(_ signals: [Int], junctions: [Int] = [1]) -> AdelaideCrossings {
            AdelaideCrossings(data: CrossingData(
                bounds: bounds,
                roads: [.init(points: [west, centre, east], signals: signals, junctions: junctions)]
            ))
        }

        let unsignalised = index([])
        precondition(unsignalised.conflicts(in: [south, north]).count == 1)
        precondition(unsignalised.conflicts(in: [south, centre, north]).count == 1)
        precondition(unsignalised.conflicts(in: [north, centre, south]).count == 1)
        precondition(unsignalised.conflicts(in: [south, centre, east]).isEmpty)
        precondition(unsignalised.conflicts(in: [west, centre, east]).isEmpty)
        precondition(index([1]).conflicts(in: [south, centre, north]).isEmpty)
        precondition(index([0]).conflicts(in: [south, centre, north]).count == 1)
        precondition(index([], junctions: []).conflicts(in: [south, centre, north]).isEmpty)

        let divided = AdelaideCrossings(data: CrossingData(
            bounds: bounds,
            roads: [
                .init(points: [west, centre, east], signals: [1], junctions: [1]),
                .init(
                    points: [138.599, 138.600, 138.601].map { RoutePoint(lat: -34.9302, lon: $0) },
                    signals: [],
                    junctions: [1]
                )
            ]
        ))
        precondition(divided.conflicts(in: [south, centre, north]).count == 1)
    }

    private static func checkExclusionBudget() throws {
        let original = Data(#"{"mjolnir":{"tile_extract":"adelaide-tiles.tar"},"service_limits":{"max_exclude_polygons_length":10000,"bicycle":{"max_distance":500000}}}"#.utf8)
        let configured = try AdelaideExclusions.configuring(original)
        let config = try JSONSerialization.jsonObject(with: configured) as? [String: Any]
        let limits = config?["service_limits"] as? [String: Any]
        precondition(limits?["max_exclude_polygons_length"] as? Int == 10_000)
        precondition((limits?["bicycle"] as? [String: Any])?["max_distance"] as? Int == 500_000)
        precondition((config?["mjolnir"] as? [String: Any])?["tile_extract"] as? String == "adelaide-tiles.tar")
        let vertexLimit = limits?["max_exclude_polygons_vertices"] as? Int ?? 0

        let points = (0..<170).map { RoutePoint(lat: -34.93, lon: 138.56 + Double($0) / 10_000) }
        var exclusions = AdelaideExclusions()
        let addedInitial = exclusions.add(Array(points.prefix(30)))
        precondition(addedInitial)
        precondition(exclusions.polygons.count == 30)
        precondition(exclusions.polygons.flatMap { $0 }.count > 100)
        let addedMore = exclusions.add(points)
        precondition(addedMore)
        precondition(exclusions.polygons.allSatisfy { $0.count == 5 && $0.first == $0.last })
        precondition(exclusions.polygons.flatMap { $0 }.count == vertexLimit)
        let addedAfterLimit = exclusions.add(points)
        precondition(!addedAfterLimit)
    }
}

import Foundation

@main
struct AdelaideCrossingTests {
    static func main() {
        let west = RoutePoint(lat: -34.93, lon: 138.599)
        let centre = RoutePoint(lat: -34.93, lon: 138.600)
        let east = RoutePoint(lat: -34.93, lon: 138.601)
        let north = RoutePoint(lat: -34.929, lon: 138.600)
        let south = RoutePoint(lat: -34.931, lon: 138.600)
        let bounds = [-34.98, 138.55, -34.87, 138.66]

        func index(_ signals: [Int]) -> AdelaideCrossings {
            AdelaideCrossings(data: CrossingData(
                bounds: bounds,
                roads: [.init(points: [west, centre, east], signals: signals)]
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

        let divided = AdelaideCrossings(data: CrossingData(
            bounds: bounds,
            roads: [
                .init(points: [west, centre, east], signals: [1]),
                .init(
                    points: [138.599, 138.600, 138.601].map { RoutePoint(lat: -34.9302, lon: $0) },
                    signals: []
                )
            ]
        ))
        precondition(divided.conflicts(in: [south, centre, north]).count == 1)
    }
}

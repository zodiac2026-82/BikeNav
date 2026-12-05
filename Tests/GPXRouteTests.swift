import Foundation

@main
struct GPXRouteTests {
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("route.gpx")
        let start = RoutePoint(lat: -34.96, lon: 138.57)
        let end = RoutePoint(lat: -34.94, lon: 138.6)
        let outgoing = SavedRideRoute(name: "Creek & park <loop>", points: [start, end], distance: 3_000,
                                      expectedTime: 700, destination: RideWaypoint(name: "Park", point: end))
        try GPXRouteDocument(route: outgoing).data.write(to: url)
        let incoming = try GPXRouteReader.importRoute(from: url)
        precondition(incoming.name == outgoing.name)
        precondition(incoming.points == outgoing.points)
        precondition(incoming.fixedTrack)
        precondition(incoming.distance > 0)

        try Data("""
        <gpx><trk><trkseg><trkpt lat="0" lon="0"/><trkpt lat="0" lon="0.01"/></trkseg>
        <trkseg><trkpt lat="1" lon="1"/><trkpt lat="1" lon="2"/></trkseg></trk></gpx>
        """.utf8).write(to: url)
        do {
            _ = try GPXRouteReader.importRoute(from: url)
            fatalError("Disconnected tracks must not be joined by an invented segment")
        } catch GPXRouteReader.ImportError.multiple {
            print("GPX round-trip and disconnected-track validation passed.")
        }
    }
}

import Foundation
import MapKit

struct RoutePoint: Codable, Hashable, Sendable {
    let lat: Double
    let lon: Double

    init(lat: Double, lon: Double) {
        self.lat = lat
        self.lon = lon
    }

    init(_ coordinate: CLLocationCoordinate2D) {
        self.init(lat: coordinate.latitude, lon: coordinate.longitude)
    }

    var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }

    var mapItem: MKMapItem { MKMapItem(placemark: MKPlacemark(coordinate: coordinate)) }
}

struct RideWaypoint: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    let name: String
    let point: RoutePoint

    var mapItem: MKMapItem {
        let item = point.mapItem
        item.name = name
        return item
    }
}

enum OSMRouteProfile: String, CaseIterable, Codable, Identifiable, Sendable {
    case balanced = "Balanced"
    case direct = "Direct"
    case quieter = "Quieter"

    var id: Self { self }

    var roadPreference: Double {
        switch self {
        case .balanced: 0.5
        case .direct: 1
        case .quieter: 0
        }
    }
}

enum ValhallaBicycleType: String, CaseIterable, Codable, Identifiable, Sendable {
    case hybrid = "Hybrid"
    case road = "Road"
    case cross = "Cross"
    case mountain = "Mountain"
    var id: Self { self }
}

enum ValhallaRouteStyle: String, CaseIterable, Codable, Identifiable, Sendable {
    case bikeFriendly = "Bike-friendly"
    case fastest = "Fastest"
    case shortest = "Shortest"
    var id: Self { self }
}

struct RouteSurface: Codable, Sendable {
    var cyclePaths = 0.0
    var roadsWithBikeLanes = 0.0
    var paved = 0.0
    var unpaved = 0.0
    var unknown = 0.0

    var hasData: Bool { cyclePaths + roadsWithBikeLanes + paved + unpaved + unknown > 0 }
}

struct SavedRideRoute: Codable, Identifiable, Sendable {
    struct Cue: Codable, Sendable {
        let instructions: String
        let end: RoutePoint
    }

    var id = UUID()
    var name: String
    let points: [RoutePoint]
    var cues: [Cue] = []
    var distance: Double
    var expectedTime: Double
    var destination: RideWaypoint
    var waypoints: [RideWaypoint] = []
    var legEnds: [RoutePoint] = []
    var usesOpenStreetMap = false
    var profiles: [OSMRouteProfile] = []
    var surface: RouteSurface?
    var fixedTrack = false
    var isLoop: Bool?
    var loopRequiredWaypoints: [RideWaypoint]?

    private static var file: URL {
        URL.applicationSupportDirectory.appendingPathComponent("BikeNav-saved-routes.json")
    }

    static func load() -> [Self] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([Self].self, from: data)) ?? []
    }

    static func save(_ routes: [Self]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(routes).write(to: file, options: .atomic)
    }

    var bikeRoute: BikeRoute {
        var route = BikeRoute(distance: distance, expectedTravelTime: expectedTime,
                  points: points, steps: cues.map { .init(instructions: $0.instructions, end: $0.end.coordinate) },
                  name: name, usesOpenStreetMap: usesOpenStreetMap, profiles: profiles,
                  legEnds: legEnds, surface: surface, fixedTrack: fixedTrack)
        route.isLoop = isLoop == true
        if route.isLoop { route.loopCheckpoints = waypoints }
        return route
    }
}

enum OfflineRide {
    static let root = URL.applicationSupportDirectory.appendingPathComponent("BikeNav-offline-rides-v1", isDirectory: true)

    static func folder(for id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    static func graph(for id: UUID) -> URL {
        folder(for: id).appendingPathComponent("graph", isDirectory: true)
    }

    static func downloadedIDs() -> Set<UUID> {
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
        )) ?? []
        return Set(folders.compactMap { folder in
            guard FileManager.default.fileExists(atPath: folder.appendingPathComponent("route.json").path) else { return nil }
            return UUID(uuidString: folder.lastPathComponent)
        })
    }

    static func load(_ id: UUID) throws -> SavedRideRoute {
        let file = folder(for: id).appendingPathComponent("route.json")
        let route = try JSONDecoder().decode(SavedRideRoute.self, from: Data(contentsOf: file))
        guard route.id == id, route.points.count >= 2,
              route.fixedTrack || FileManager.default.fileExists(atPath: graph(for: id).appendingPathComponent("graph.json").path)
        else { throw CocoaError(.fileReadCorruptFile) }
        return route
    }

    static func remove(_ id: UUID) throws {
        let folder = folder(for: id)
        if FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.removeItem(at: folder)
        }
    }
}

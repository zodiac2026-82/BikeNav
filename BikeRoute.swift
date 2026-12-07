import MapKit

struct BikeRoute {
    struct Step {
        let instructions: String
        let end: CLLocationCoordinate2D
    }

    let id = UUID()
    let name: String
    let distance: Double
    let expectedTravelTime: TimeInterval
    let polyline: MKPolyline
    let steps: [Step]
    let hasHighways: Bool?
    let advisoryNotices: [String]
    let usesOpenStreetMap: Bool
    var profiles: [OSMRouteProfile] = []
    var legEnds: [RoutePoint] = []
    var graph: URL?
    var traceShapes: [String] = []
    var surface: RouteSurface?
    var fixedTrack = false
    var usesLearnedDetours = false
    var isLoop = false
    var loopCheckpoints: [RideWaypoint] = []
    var loopBacktracking: Double?


    var points: [RoutePoint] {
        UnsafeBufferPointer(start: polyline.points(), count: polyline.pointCount)
            .map { RoutePoint($0.coordinate) }
    }

    init(apple route: MKRoute, intermediateWaypoint: String? = nil, endsAtShapingPoint: Bool = false) {
        name = route.name
        distance = route.distance
        expectedTravelTime = route.expectedTravelTime
        polyline = route.polyline
        var routeSteps = route.steps.enumerated().compactMap { index, step -> Step? in
            guard !step.instructions.isEmpty, step.polyline.pointCount > 0 else { return nil }
            if endsAtShapingPoint, index == route.steps.count - 1, step.distance <= 25 { return nil }
            let instruction: String
            if let waypoint = intermediateWaypoint, index == route.steps.count - 1, step.distance <= 25 {
                instruction = "Reach waypoint \(waypoint)"
            } else {
                instruction = step.instructions
            }
            return Step(instructions: instruction,
                        end: step.polyline.points()[step.polyline.pointCount - 1].coordinate)
        }
        if let waypoint = intermediateWaypoint, let last = route.steps.last, last.distance > 25,
           route.polyline.pointCount > 0 {
            routeSteps.append(Step(instructions: "Reach waypoint \(waypoint)",
                                   end: route.polyline.points()[route.polyline.pointCount - 1].coordinate))
        }
        steps = routeSteps
        hasHighways = route.hasHighways
        advisoryNotices = route.advisoryNotices
        usesOpenStreetMap = false
    }

    init(distance: Double, expectedTravelTime: TimeInterval, points: [RoutePoint], steps: [Step],
         name: String = "", usesOpenStreetMap: Bool = true, profiles: [OSMRouteProfile] = [],
         legEnds: [RoutePoint] = [], graph: URL? = nil, surface: RouteSurface? = nil,
         fixedTrack: Bool = false, hasHighways: Bool? = nil, advisoryNotices: [String] = []) {
        self.name = name
        self.distance = distance
        self.expectedTravelTime = expectedTravelTime
        let coordinates = points.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
        polyline = MKPolyline(coordinates: coordinates, count: coordinates.count)
        self.steps = steps
        self.hasHighways = hasHighways
        self.advisoryNotices = advisoryNotices
        self.usesOpenStreetMap = usesOpenStreetMap
        self.profiles = profiles
        self.legEnds = legEnds
        self.graph = graph
        self.surface = surface
        self.fixedTrack = fixedTrack
    }
}

struct RideProgress {
    private struct Segment {
        let start: MKMapPoint
        let end: MKMapPoint
        let length: Double
        let distanceAtStart: Double
    }

    private let segments: [Segment]
    private let length: Double
    private(set) var distanceCovered = 0.0

    var fractionComplete: Double {
        length > 0 ? distanceCovered / length : 0
    }

    init(polyline: MKPolyline) {
        let points = UnsafeBufferPointer(start: polyline.points(), count: polyline.pointCount)
        var segments: [Segment] = []
        var distance = 0.0
        for (start, end) in zip(points, points.dropFirst()) {
            let length = start.distance(to: end)
            guard length > 0 else { continue }
            segments.append(Segment(start: start, end: end, length: length, distanceAtStart: distance))
            distance += length
        }
        self.segments = segments
        length = distance
    }

    mutating func update(with point: MKMapPoint) -> Double? {
        guard !segments.isEmpty else { return nil }
        var nearestDistance = Double.infinity
        var bestScore = Double.infinity
        var bestDistance = distanceCovered
        for segment in segments {
            let dx = segment.end.x - segment.start.x
            let dy = segment.end.y - segment.start.y
            let projection = ((point.x - segment.start.x) * dx + (point.y - segment.start.y) * dy)
                / (dx * dx + dy * dy)
            let fraction = min(1, max(0, projection))
            let projected = MKMapPoint(x: segment.start.x + dx * fraction,
                                       y: segment.start.y + dy * fraction)
            let position = segment.distanceAtStart + segment.length * fraction
            // Prefer nearby progress when two sections of a route cross or overlap.
            let distance = point.distance(to: projected)
            nearestDistance = min(nearestDistance, distance)
            let score = distance + min(30, abs(distanceCovered - position) * 0.02)
            if score < bestScore {
                bestScore = score
                bestDistance = position
            }
        }
        distanceCovered = bestDistance
        return nearestDistance
    }
}

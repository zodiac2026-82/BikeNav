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

    init(apple route: MKRoute) {
        name = route.name
        distance = route.distance
        expectedTravelTime = route.expectedTravelTime
        polyline = route.polyline
        steps = route.steps.compactMap { step in
            guard !step.instructions.isEmpty, step.polyline.pointCount > 0 else { return nil }
            return Step(instructions: step.instructions,
                        end: step.polyline.points()[step.polyline.pointCount - 1].coordinate)
        }
        hasHighways = route.hasHighways
        advisoryNotices = route.advisoryNotices
        usesOpenStreetMap = false
    }

    init(distance: Double, expectedTravelTime: TimeInterval, points: [RoutePoint], steps: [Step],
         name: String = "") {
        self.name = name
        self.distance = distance
        self.expectedTravelTime = expectedTravelTime
        let coordinates = points.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
        polyline = MKPolyline(coordinates: coordinates, count: coordinates.count)
        self.steps = steps
        hasHighways = nil
        advisoryNotices = []
        usesOpenStreetMap = true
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
    private var distanceCovered = 0.0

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

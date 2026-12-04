import MapKit

struct BikeRoute {
    struct Step {
        let instructions: String
        let end: CLLocationCoordinate2D
    }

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

    init(distance: Double, expectedTravelTime: TimeInterval, points: [RoutePoint], steps: [Step]) {
        name = "Adelaide pilot"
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

import MapKit

@main
struct LearnedRideRoutesTests {
    static func main() {
        let original = route([point(0, 0), point(0, 0.004)])
        let trace = [
            point(0, 0.0007), point(0.00025, 0.0008), point(0.0006, 0.0010),
            point(0.0007, 0.0014), point(0.0007, 0.0018), point(0.0007, 0.0022),
            point(0.0006, 0.0026), point(0.00028, 0.0028), point(0, 0.0030)
        ]
        var ride = RouteLearningRide(route: original)
        let started = Date().addingTimeInterval(-12)
        for (index, sample) in trace.enumerated() {
            ride.observe(CLLocation(coordinate: sample.coordinate, altitude: 0, horizontalAccuracy: 5,
                                    verticalAccuracy: -1, timestamp: started.addingTimeInterval(Double(index))))
        }
        precondition(ride.observations.count == 1, "A forward detour that rejoins the route should be captured")

        let detour = ride.observations[0]
        var learned: [LearnedDetour] = []
        LearnedDetour.record([detour, detour], in: &learned)
        precondition(learned.count == 1 && learned[0].rideCount == 1)
        for _ in 0..<2 { LearnedDetour.record([detour], in: &learned) }
        precondition(LearnedRoutePlan(learned: learned, route: original, waypoints: []) == nil)
        LearnedDetour.record([detour], in: &learned)
        let plan = LearnedRoutePlan(learned: learned, route: original, waypoints: [])
        precondition(plan?.detours.count == 1 && !(plan?.shapingIDs.isEmpty ?? true))
        precondition(!detour.follows(original) && detour.follows(route(trace)))
        precondition(LearnedRoutePlan(learned: learned, route: route(Array(original.points.reversed())), waypoints: []) == nil)
        let stop = RideWaypoint(name: "Required stop", point: point(0, 0.002))
        precondition(LearnedRoutePlan(learned: learned, route: original, waypoints: [stop]) == nil)
        let stored = try! JSONEncoder().encode(learned)
        let restored = try! JSONDecoder().decode([LearnedDetour].self, from: stored)
        precondition(restored[0].rideCount == 4 && restored[0].matches(detour))
        print("Learned detour recording, four-ride threshold, direction, waypoint preservation and storage passed")
    }

    private static func point(_ lat: Double, _ lon: Double) -> RoutePoint {
        RoutePoint(lat: lat, lon: lon)
    }

    private static func route(_ points: [RoutePoint]) -> BikeRoute {
        BikeRoute(distance: 450, expectedTravelTime: 120, points: points, steps: [])
    }
}

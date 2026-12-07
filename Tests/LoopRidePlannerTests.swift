import MapKit

@main
struct LoopRidePlannerTests {
    static func main() throws {
        let start = CLLocationCoordinate2D(latitude: 0, longitude: 0)
        let planner = LoopRidePlanner(start: start, target: 10_000)
        let origin = RoutePoint(start)
        let first = point(0, 0.020)
        let second = point(0.025, 0.020)
        let third = point(0.025, 0)
        let cycle = [origin, first, second, third, origin]
        let round = route(cycle)
        let retraced = route([origin, first, second, first, origin])
        let reversed = route(Array(cycle.reversed()))
        let northWest = route([origin, point(0, -0.020), point(-0.025, -0.020), point(-0.025, 0), origin])

        let loop = LoopRidePlanner.Candidate(route: round, start: start)
        let backtrack = LoopRidePlanner.Candidate(route: retraced, start: start)
        let reverse = LoopRidePlanner.Candidate(route: reversed, start: start)
        let distinct = LoopRidePlanner.Candidate(route: northWest, start: start)
        precondition(loop.backtracking < backtrack.backtracking)
        precondition(loop.isSimilar(to: reverse))
        precondition(!loop.isSimilar(to: distinct))
        let ranked = planner.ranked([backtrack, loop, reverse, distinct])
        precondition(ranked.count == 3 && ranked[0].id != retraced.id)

        let original = planner.checkpoints(bearing: 15)
        let expanded = planner.checkpoints(bearing: 15, scale: 1.45)
        precondition(original.count == 2 && original != expanded)
        precondition(expanded.allSatisfy { planner.coverage.contains(MKMapPoint($0.point.coordinate)) })

        let required = [
            RideWaypoint(name: "First", point: point(0.08, 0.02)),
            RideWaypoint(name: "Second", point: point(-0.08, -0.02))
        ]
        let constrained = LoopRidePlanner(start: start, target: 5_000, requiredWaypoints: required)
        for bearing in LoopRidePlanner.bearings {
            let stops = constrained.checkpoints(bearing: bearing, scale: 1.45)
            precondition(stops.count == required.count + 2)
            precondition(stops.filter { required.contains($0) } == required)
            precondition(stops.allSatisfy { constrained.coverage.contains(MKMapPoint($0.point.coordinate)) })
        }
        precondition(!constrained.isNearTarget(round.distance))
        precondition(constrained.ranked([loop]).first?.id == round.id)

        precondition(!LoopRidePlanner.canFinish(checkpointsRemaining: 0, fraction: 0.01, distanceToFinish: 2))
        precondition(!LoopRidePlanner.canFinish(checkpointsRemaining: 1, fraction: 0.99, distanceToFinish: 2))
        precondition(!LoopRidePlanner.canFinish(checkpointsRemaining: 0, fraction: 0.99, distanceToFinish: 45))
        precondition(LoopRidePlanner.canFinish(checkpointsRemaining: 0, fraction: 0.99, distanceToFinish: 2))

        let saved = SavedRideRoute(name: "Evening loop", points: cycle, distance: round.distance,
                                  expectedTime: 1800, destination: RideWaypoint(name: "Start", point: origin),
                                  waypoints: original + required, isLoop: true, loopRequiredWaypoints: required)
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let restored = try decoder.decode(SavedRideRoute.self, from: encoder.encode(saved))
        precondition(restored.bikeRoute.isLoop && restored.bikeRoute.loopCheckpoints == original + required)
        precondition(restored.loopRequiredWaypoints == required)
        var earlier = saved
        earlier.loopRequiredWaypoints = nil
        let legacy = try decoder.decode(SavedRideRoute.self, from: encoder.encode(earlier))
        precondition(legacy.bikeRoute.isLoop && legacy.loopRequiredWaypoints == nil)
        print("Loop ranking, duplicate filtering, checkpoint coverage, finish gating and saved round-trip passed")
    }

    private static func point(_ lat: Double, _ lon: Double) -> RoutePoint {
        RoutePoint(lat: lat, lon: lon)
    }

    private static func route(_ points: [RoutePoint]) -> BikeRoute {
        BikeRoute(distance: 10_000, expectedTravelTime: 1800, points: points, steps: [])
    }
}

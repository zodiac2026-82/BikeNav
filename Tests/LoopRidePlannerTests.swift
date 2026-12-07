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

        precondition(!LoopRidePlanner.canFinish(checkpointsRemaining: 0, fraction: 0.01, distanceToFinish: 2))
        precondition(!LoopRidePlanner.canFinish(checkpointsRemaining: 1, fraction: 0.99, distanceToFinish: 2))
        precondition(!LoopRidePlanner.canFinish(checkpointsRemaining: 0, fraction: 0.99, distanceToFinish: 45))
        precondition(LoopRidePlanner.canFinish(checkpointsRemaining: 0, fraction: 0.99, distanceToFinish: 2))

        let saved = SavedRideRoute(name: "Evening loop", points: cycle, distance: round.distance,
                                  expectedTime: 1800, destination: RideWaypoint(name: "Start", point: origin),
                                  waypoints: original, isLoop: true)
        let restored = try JSONDecoder().decode(SavedRideRoute.self, from: JSONEncoder().encode(saved)).bikeRoute
        precondition(restored.isLoop && restored.loopCheckpoints == original)
        print("Loop ranking, duplicate filtering, checkpoint coverage, finish gating and saved round-trip passed")
    }

    private static func point(_ lat: Double, _ lon: Double) -> RoutePoint {
        RoutePoint(lat: lat, lon: lon)
    }

    private static func route(_ points: [RoutePoint]) -> BikeRoute {
        BikeRoute(distance: 10_000, expectedTravelTime: 1800, points: points, steps: [])
    }
}

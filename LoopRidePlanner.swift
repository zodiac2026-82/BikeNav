import MapKit

struct LoopRidePlanner {
    static let presets = [15, 25, 40]
    static let distanceRange = 5.0...160.0
    static let bearings = [15.0, 105, 195, 285]
    private static let maximumScale = 1.45
    let start: CLLocationCoordinate2D
    let target: CLLocationDistance

    var coverage: MKMapRect {
        // Include every trial and its distance adjustment so OSM can reuse one graph.
        let span = target * 0.22 * Self.maximumScale * MKMapPointsPerMeterAtLatitude(start.latitude)
        let center = MKMapPoint(start)
        return MKMapRect(x: center.x - span, y: center.y - span, width: 2 * span, height: 2 * span)
    }

    func checkpoints(bearing: Double, scale: Double = 1) -> [RideWaypoint] {
        let radius = target * 0.22 * min(Self.maximumScale, max(0.65, scale))
        return [-52.0, 52].enumerated().map { index, offset in
            let angle = (bearing + offset) * .pi / 180
            let latitude = start.latitude * .pi / 180
            let longitude = start.longitude * .pi / 180
            let arc = radius / 6_371_000
            let destinationLatitude = asin(sin(latitude) * cos(arc) + cos(latitude) * sin(arc) * cos(angle))
            let destinationLongitude = longitude + atan2(sin(angle) * sin(arc) * cos(latitude),
                                                          cos(arc) - sin(latitude) * sin(destinationLatitude))
            let lon = ((destinationLongitude * 180 / .pi) + 540).truncatingRemainder(dividingBy: 360) - 180
            let point = RoutePoint(lat: destinationLatitude * 180 / .pi, lon: lon)
            return RideWaypoint(name: "Loop checkpoint \(index + 1)", point: point)
        }
    }

    struct Candidate {
        var route: BikeRoute
        let cells: Set<Cell>
        let backtracking: Double

        init(route: BikeRoute, start: CLLocationCoordinate2D) {
            self.route = route
            let center = MKMapPoint(start)
            let cellSize = 35 * MKMapPointsPerMeterAtLatitude(start.latitude)
            let coordinates = route.points.map { MKMapPoint($0.coordinate) }
            var visits: [Cell] = []
            var distance = 0.0
            var nextSample = 0.0
            for (first, second) in zip(coordinates, coordinates.dropFirst()) {
                let metres = first.distance(to: second)
                guard metres > 0 else { continue }
                while nextSample < distance + metres {
                    let t = (nextSample - distance) / metres
                    if nextSample >= 180, nextSample <= route.distance - 180 {
                        let cell = Cell(x: Int(floor((first.x + (second.x - first.x) * t - center.x) / cellSize)),
                                        y: Int(floor((first.y + (second.y - first.y) * t - center.y) / cellSize)))
                        if visits.last != cell { visits.append(cell) }
                    }
                    nextSample += 25
                }
                distance += metres
            }
            cells = Set(visits)
            backtracking = visits.isEmpty ? 1 : Double(visits.count - cells.count) / Double(visits.count)
        }

        func isSimilar(to other: Self) -> Bool {
            let union = cells.union(other.cells).count
            return union == 0 || Double(cells.intersection(other.cells).count) / Double(union) >= 0.76
        }
    }

    struct Cell: Hashable {
        let x: Int
        let y: Int
    }

    func ranked(_ candidates: [Candidate]) -> [BikeRoute] {
        let usable = candidates.filter { (0.55...1.55).contains($0.route.distance / target) }
        let sorted = usable.sorted { score($0) < score($1) }
        var distinct: [Candidate] = []
        for candidate in sorted where !distinct.contains(where: { $0.isSimilar(to: candidate) }) {
            distinct.append(candidate)
            if distinct.count == 3 { break }
        }
        return distinct.map(\.route)
    }

    private func score(_ candidate: Candidate) -> Double {
        abs(candidate.route.distance / target - 1) + candidate.backtracking * 0.85
    }

    static func canFinish(checkpointsRemaining: Int, fraction: Double, distanceToFinish: Double) -> Bool {
        checkpointsRemaining == 0 && fraction >= 0.9 && distanceToFinish < 30
    }
}

import MapKit

struct LearnedDetour: Codable {
    static let requiredRides = 4
    let samples: [RoutePoint]
    private(set) var rideCount = 1

    init(samples: [RoutePoint]) {
        self.samples = samples
    }

    static func record(_ observations: [Self], in saved: inout [Self]) {
        var unmatched = saved
        var updated: [Self] = []
        for observation in observations {
            guard !updated.contains(where: { $0.matches(observation) }) else { continue }
            if let index = unmatched.firstIndex(where: { $0.matches(observation) }) {
                var existing = unmatched.remove(at: index)
                existing.rideCount = min(requiredRides, existing.rideCount + 1)
                updated.append(existing)
            } else {
                updated.append(observation)
            }
        }
        // Keep the most recent detours so the on-device store stays small.
        saved = Array((unmatched + updated).suffix(100))
    }

    func matches(_ other: Self) -> Bool {
        guard samples.count == other.samples.count,
              let start = samples.first, let end = samples.last,
              let otherStart = other.samples.first, let otherEnd = other.samples.last,
              start.distance(to: otherStart) <= 45, end.distance(to: otherEnd) <= 45 else { return false }
        let nearby = zip(samples, other.samples).filter { first, second in
            first.distance(to: second) <= 40
        }.count
        return nearby >= samples.count - 1
    }

    func follows(_ route: BikeRoute) -> Bool {
        var progress = RideProgress(polyline: route.polyline)
        var lastDistance = 0.0
        for point in samples {
            guard let offset = progress.update(with: MKMapPoint(point.coordinate)), offset <= 35,
                  progress.distanceCovered >= lastDistance - 12 else { return false }
            lastDistance = max(lastDistance, progress.distanceCovered)
        }
        return true
    }
}

struct RouteLearningRide {
    private var original: RideProgress
    private var lastFix: CLLocation?
    private var departure: (point: RoutePoint, distance: Double)?
    private var excursion: [RoutePoint] = []
    private var clearDeviations = 0
    private(set) var observations: [LearnedDetour] = []

    init(route: BikeRoute) {
        original = RideProgress(polyline: route.polyline)
    }

    mutating func observe(_ fix: CLLocation) {
        guard (0...20).contains(fix.horizontalAccuracy),
              abs(Date().timeIntervalSince(fix.timestamp)) <= 15 else { return }
        if let lastFix {
            let elapsed = fix.timestamp.timeIntervalSince(lastFix.timestamp)
            guard elapsed > 0 else { return }
            if elapsed > 30 || fix.distance(from: lastFix) > max(60, elapsed * 18) {
                departure = nil
                excursion.removeAll()
                clearDeviations = 0
            }
        }
        lastFix = fix

        let point = RoutePoint(fix.coordinate)
        guard let distance = original.update(with: MKMapPoint(fix.coordinate)) else { return }
        if distance <= 22 {
            if let departure, clearDeviations >= 2, original.distanceCovered - departure.distance >= 60 {
                let track = [departure.point] + excursion + [point]
                if let samples = Self.sample(track) {
                    let detour = LearnedDetour(samples: samples)
                    if !observations.contains(where: { $0.matches(detour) }) {
                        observations.append(detour)
                    }
                }
            }
            departure = (point, original.distanceCovered)
            excursion.removeAll()
            clearDeviations = 0
        } else if let departure {
            let previous = excursion.last ?? departure.point
            if previous.distance(to: point) >= 8 {
                excursion.append(point)
                if distance >= 38 { clearDeviations += 1 }
            }
        }
    }

    private static func sample(_ track: [RoutePoint]) -> [RoutePoint]? {
        var lengths = [0.0]
        for (start, end) in zip(track, track.dropFirst()) {
            lengths.append((lengths.last ?? 0) + start.distance(to: end))
        }
        guard let total = lengths.last, total >= 70 else { return nil }
        var index = 0
        return (0...8).map { step in
            let target = total * Double(step) / 8
            while index + 1 < track.count, abs(lengths[index + 1] - target) < abs(lengths[index] - target) {
                index += 1
            }
            return track[index]
        }
    }
}

struct LearnedRoutePlan {
    var stops: [RideWaypoint] = []
    var shapingIDs: Set<UUID> = []
    var detours: [LearnedDetour] = []

    init?(learned: [LearnedDetour], route: BikeRoute, waypoints: [RideWaypoint]) {
        let legs = projectedStops(on: route, waypoints: waypoints)
        guard legs.count == waypoints.count else { return nil }
        var candidates: [Candidate] = []

        for detour in learned.reversed() where detour.rideCount >= LearnedDetour.requiredRides {
            guard let start = detour.samples.first, let end = detour.samples.last else { continue }
            var progress = RideProgress(polyline: route.polyline)
            guard let startOffset = progress.update(with: MKMapPoint(start.coordinate)), startOffset <= 30 else { continue }
            let departure = progress.distanceCovered
            guard let endOffset = progress.update(with: MKMapPoint(end.coordinate)), endOffset <= 30 else { continue }
            let rejoin = progress.distanceCovered
            guard rejoin - departure >= 55,
                  !legs.contains(where: { (departure...rejoin).contains($0) }), !detour.follows(route) else { continue }

            let interior = detour.samples.dropFirst().dropLast().filter {
                (progress.update(with: MKMapPoint($0.coordinate)) ?? 0) > 30
            }
            guard !interior.isEmpty else { continue }
            let indexes = [0, interior.count / 2, interior.count - 1]
            let points = Set(indexes).sorted().map { interior[$0] }
            candidates.append(Candidate(detour: detour, departure: departure, rejoin: rejoin, points: points))
        }

        var waypointIndex = 0
        var previousRejoin = -Double.infinity
        for candidate in candidates.sorted(by: { $0.departure < $1.departure }) where candidate.departure >= previousRejoin {
            while waypointIndex < legs.count, legs[waypointIndex] < candidate.departure {
                stops.append(waypoints[waypointIndex])
                waypointIndex += 1
            }
            for point in candidate.points {
                let shape = RideWaypoint(name: "", point: point)
                stops.append(shape)
                shapingIDs.insert(shape.id)
            }
            detours.append(candidate.detour)
            previousRejoin = candidate.rejoin
        }
        guard !detours.isEmpty else { return nil }
        stops.append(contentsOf: waypoints.dropFirst(waypointIndex))
    }

    private struct Candidate {
        let detour: LearnedDetour
        let departure: Double
        let rejoin: Double
        let points: [RoutePoint]
    }

    private func projectedStops(on route: BikeRoute, waypoints: [RideWaypoint]) -> [Double] {
        var progress = RideProgress(polyline: route.polyline)
        return waypoints.enumerated().compactMap { index, waypoint in
            let point = route.legEnds.indices.contains(index) ? route.legEnds[index] : waypoint.point
            guard let offset = progress.update(with: MKMapPoint(point.coordinate)), offset <= 40 else { return nil }
            return progress.distanceCovered
        }
    }
}

private extension RoutePoint {
    func distance(to other: Self) -> CLLocationDistance {
        CLLocation(latitude: lat, longitude: lon).distance(from: CLLocation(latitude: other.lat, longitude: other.lon))
    }
}

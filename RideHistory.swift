import CoreLocation
import Foundation

struct RideRecord: Codable, Identifiable {
    let id: UUID
    let name: String
    let start: Date
    let end: Date
    let arrived: Bool
    let segments: [[RoutePoint]]
    let distance: CLLocationDistance
    let movingTime: TimeInterval
    let topSpeed: CLLocationSpeed?

    var elapsedTime: TimeInterval { max(0, end.timeIntervalSince(start)) }
    var averageMovingSpeed: CLLocationSpeed? { movingTime > 0 ? distance / movingTime : nil }
}

struct RideRecording {
    let name: String
    let start: Date
    private let id = UUID()
    private var segments: [[RoutePoint]] = []
    private var lastFix: CLLocation?
    private var anchor: CLLocation?
    private var distance: CLLocationDistance = 0
    private var movingTime: TimeInterval = 0
    private var topSpeed: CLLocationSpeed?

    init(name: String, start: Date = .now) {
        self.name = name
        self.start = start
    }

    mutating func record(_ fix: CLLocation, receivedAt: Date = .now) {
        guard CLLocationCoordinate2DIsValid(fix.coordinate), (0...30).contains(fix.horizontalAccuracy),
              fix.timestamp >= start.addingTimeInterval(-15),
              (-2...15).contains(receivedAt.timeIntervalSince(fix.timestamp)) else { return }
        let point = RoutePoint(fix.coordinate)
        guard let lastFix, let anchor else {
            self.lastFix = fix
            startSegment(at: point, fix: fix)
            return
        }

        let fixInterval = fix.timestamp.timeIntervalSince(lastFix.timestamp)
        guard fixInterval > 0 else { return }
        self.lastFix = fix
        let jump = fix.distance(from: lastFix)
        if fixInterval > 30 || jump > max(45, fixInterval * 30) {
            // A gap or implausible jump is shown as a break in the recorded line.
            startSegment(at: point, fix: fix)
            return
        }

        let metres = fix.distance(from: anchor)
        let interval = fix.timestamp.timeIntervalSince(max(anchor.timestamp, start))
        let minimumMovement = max(3, min(8, (anchor.horizontalAccuracy + fix.horizontalAccuracy) / 4))
        let measuredSpeed = (0...3).contains(fix.speedAccuracy) && (0...30).contains(fix.speed) ? fix.speed : nil
        if let measuredSpeed, measuredSpeed < 0.65, metres < 15 {
            self.anchor = fix
            return
        }
        guard interval > 0, metres >= minimumMovement, metres / interval >= 0.65 else { return }
        if interval > 30 || metres / interval > 30 {
            startSegment(at: point, fix: fix)
            return
        }
        segments[segments.count - 1].append(point)
        distance += metres
        movingTime += interval
        topSpeed = max(topSpeed ?? 0, measuredSpeed ?? metres / interval)
        self.anchor = fix
    }

    private mutating func startSegment(at point: RoutePoint, fix: CLLocation) {
        if segments.last?.count == 1 { segments[segments.count - 1] = [point] }
        else { segments.append([point]) }
        anchor = fix
    }

    func finish(arrived: Bool, end: Date = .now) -> RideRecord {
        let elapsed = max(0, end.timeIntervalSince(start))
        let tracks = segments.filter { $0.count > 1 }
        return RideRecord(id: id, name: name, start: start, end: end, arrived: arrived,
                          segments: tracks, distance: distance, movingTime: min(elapsed, movingTime), topSpeed: topSpeed)
    }
}

struct RideHistoryStore {
    var file = URL.applicationSupportDirectory.appendingPathComponent("BikeNav-ride-history-v1.json")

    func load() throws -> [RideRecord] {
        do {
            return try JSONDecoder().decode([RideRecord].self, from: Data(contentsOf: file))
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
    }

    func saving(_ ride: RideRecord) throws -> [RideRecord] {
        let updated = [ride] + (try load()).filter { $0.id != ride.id }
        try write(updated)
        return updated
    }

    func deleting(_ id: UUID) throws -> [RideRecord] {
        let updated = try load().filter { $0.id != id }
        try write(updated)
        return updated
    }

    private func write(_ rides: [RideRecord]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        let options: Data.WritingOptions = .atomic
        #endif
        try JSONEncoder().encode(rides).write(to: file, options: options)
    }
}

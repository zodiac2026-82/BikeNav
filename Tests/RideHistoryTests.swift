import CoreLocation
import Foundation

@main
struct RideHistoryTests {
    static func main() throws {
        let start = Date(timeIntervalSince1970: 1000)
        var recording = RideRecording(name: "Morning ride", start: start)
        func add(_ longitude: Double, at seconds: Double, accuracy: Double = 5) {
            let date = start.addingTimeInterval(seconds)
            let fix = CLLocation(coordinate: .init(latitude: 0, longitude: longitude), altitude: 0,
                                 horizontalAccuracy: accuracy, verticalAccuracy: -1, timestamp: date)
            recording.record(fix, receivedAt: date)
        }
        add(0, at: 0)
        add(0.0001, at: 4)
        add(0.003, at: 6, accuracy: 80)
        add(0.0040, at: 45)
        add(0.0041, at: 49)
        add(0.0044, at: 49)
        let ride = recording.finish(arrived: false, end: start.addingTimeInterval(60))
        precondition(ride.segments.map(\.count) == [2, 2])
        precondition((20...25).contains(ride.distance))
        precondition(ride.elapsedTime == 60 && ride.movingTime == 8)
        precondition(ride.topSpeed != nil && ride.averageMovingSpeed != nil && !ride.arrived)
        precondition(recording.finish(arrived: true, end: start.addingTimeInterval(60)).arrived)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = RideHistoryStore(file: folder.appendingPathComponent("rides.json"))
        let empty = try store.load()
        precondition(empty.isEmpty)
        _ = try store.saving(ride)
        let resaved = try store.saving(ride)
        precondition(resaved.count == 1)
        let saved = try store.load()
        precondition(saved.first?.segments == ride.segments && saved.first?.elapsedTime == 60)
        _ = try store.deleting(ride.id)
        let deleted = try store.load()
        precondition(deleted.isEmpty)
        print("Ride GPS gaps, measured statistics, save, reopen and delete passed")
    }
}

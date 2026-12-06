import Foundation

@main
struct OffRouteDetectorTests {
    static func main() {
        var detector = OffRouteDetector()
        let start = Date(timeIntervalSince1970: 1_000)
        func fix(_ time: Double, _ distance: Double, _ accuracy: Double = 10) -> Bool {
            detector.observe(distance: distance, accuracy: accuracy, at: start.addingTimeInterval(time))
        }

        precondition(!fix(0, 95))
        precondition(!fix(2, 95))
        precondition(!fix(4, 95, 100))
        precondition(!fix(5, 95))
        precondition(!fix(7, 95))
        precondition(fix(10, 95))
        precondition(!fix(11, 95))
        precondition(!fix(13, 95))
        precondition(!fix(16, 95))
        precondition(!fix(20, 15))
        precondition(!fix(30, 65, 34))
        precondition(!fix(31, 95))
        precondition(!fix(33, 95))
        precondition(fix(36, 95))
        precondition(!fix(60, 95))
        precondition(!fix(60, 95))
        precondition(!fix(65, 95))
        precondition(fix(66, 95))
    }
}

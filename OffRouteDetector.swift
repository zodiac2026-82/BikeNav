import Foundation

struct OffRouteDetector {
    private var firstDeviation: Date?
    private var lastFix: Date?
    private var lastAttempt: Date?
    private var fixesOutsideRoute = 0

    mutating func observe(distance: Double, accuracy: Double, at time: Date) -> Bool {
        if let lastFix {
            guard time > lastFix else { return false }
            if time.timeIntervalSince(lastFix) > 15 { resetDeviation() }
        }
        lastFix = time

        guard (0...35).contains(accuracy), distance.isFinite,
              distance > max(50, 2 * accuracy) else {
            resetDeviation()
            return false
        }

        fixesOutsideRoute += 1
        let started = firstDeviation ?? time
        firstDeviation = started
        guard fixesOutsideRoute >= 3, time.timeIntervalSince(started) >= 5,
              lastAttempt.map({ time.timeIntervalSince($0) >= 25 }) ?? true else {
            return false
        }

        lastAttempt = time
        resetDeviation()
        return true
    }

    private mutating func resetDeviation() {
        firstDeviation = nil
        fixesOutsideRoute = 0
    }
}

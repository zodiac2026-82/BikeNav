@main
struct TurnCueProgressTests {
    static func main() {
        var guidance = TurnCueProgress()
        precondition(guidance.next(current: 0, count: 3, distance: 150) == nil)
        precondition(guidance.next(current: 0, count: 3, distance: 112) == .approaching(step: 1, metres: 110))
        precondition(guidance.next(current: 0, count: 3, distance: 90) == nil)
        precondition(guidance.next(current: 0, count: 3, distance: 41) == .approaching(step: 1, metres: 40))
        precondition(guidance.next(current: 1, count: 3, distance: 210) == nil)
        precondition(guidance.next(current: 2, count: 3, distance: 100) == .turn(step: 2))
        precondition(guidance.next(current: 2, count: 3, distance: 20) == nil)

        guidance = TurnCueProgress()
        precondition(guidance.next(current: 0, count: 2, distance: 39) == .approaching(step: 1, metres: 40))
        precondition(guidance.next(current: 1, count: 2, distance: 10) == nil)
        print("Turn cue thresholds, route advancement and duplicate suppression passed.")
    }
}

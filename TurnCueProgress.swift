struct TurnCueProgress {
    enum Cue: Equatable {
        case approaching(step: Int, metres: Int)
        case turn(step: Int)
    }

    private var previousStep = 0
    private var previewedStep: Int?
    private var announcedStep: Int?

    mutating func next(current: Int, count: Int, distance: Double) -> Cue? {
        let advanced = current > previousStep
        previousStep = current
        if advanced, announcedStep != current {
            announcedStep = current
            return .turn(step: current)
        }

        let upcoming = current + 1
        guard upcoming < count, distance.isFinite, distance >= 0, distance <= 120 else { return nil }
        if distance <= 45, announcedStep != upcoming {
            announcedStep = upcoming
            previewedStep = upcoming
            return .approaching(step: upcoming, metres: max(10, Int((distance / 10).rounded()) * 10))
        }
        if previewedStep != upcoming {
            previewedStep = upcoming
            return .approaching(step: upcoming, metres: Int((distance / 10).rounded()) * 10)
        }
        return nil
    }
}

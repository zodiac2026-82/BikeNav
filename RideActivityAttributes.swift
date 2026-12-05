import ActivityKit

struct RideActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        let instruction: String
        let distance: String?
        let symbol: String
    }
}

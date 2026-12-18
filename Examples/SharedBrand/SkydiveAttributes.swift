import ActivityKit

struct SkydiveAttributes: ActivityAttributes {
    enum ContentState: String, Codable, Hashable {
        case ready, sharing, paused
        var title: String {
            switch self {
            case .ready: "Ready to share"
            case .sharing: "Sharing screen and microphone"
            case .paused: "Sharing paused"
            }
        }
    }
}

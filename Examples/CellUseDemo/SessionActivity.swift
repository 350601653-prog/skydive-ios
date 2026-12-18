@preconcurrency import ActivityKit

@MainActor final class SessionActivity {
    private var current: Activity<SkydiveAttributes>?
    private var pending: Task<Void,Never>?

    static func clearPreviousSessions() {
        for activity in Activity<SkydiveAttributes>.activities {
            Task { await activity.end(nil,dismissalPolicy:.immediate) }
        }
    }

    func start() {
        guard current == nil, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        current = try? Activity.request(attributes:SkydiveAttributes(),
            content:ActivityContent(state:.ready,staleDate:nil),pushType:nil)
    }

    func update(_ state:SkydiveAttributes.ContentState) {
        guard let current else { return }
        let previous = pending
        pending = Task {
            await previous?.value
            await current.update(ActivityContent(state:state,staleDate:nil))
        }
    }

    func end() {
        guard let current else { return }
        self.current = nil
        let previous = pending
        pending = nil
        Task {
            await previous?.value
            await current.end(nil,dismissalPolicy:.immediate)
        }
    }
}

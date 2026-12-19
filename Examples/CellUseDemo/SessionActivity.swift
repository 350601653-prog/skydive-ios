@preconcurrency import ActivityKit
import Foundation

@MainActor final class SessionActivity {
    private var current: Activity<SkydiveAttributes>?
    private var state = SkydiveAttributes.ContentState()
    private var waveform: Task<Void,Never>?
    private var replies: [SkydiveAttributes.ContentState] = []
    private var pending: Task<Void,Never>?

    static func clearPreviousSessions() {
        for activity in Activity<SkydiveAttributes>.activities {
            Task { await activity.end(nil,dismissalPolicy:.immediate) }
        }
    }

    func start() {
        guard current == nil, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        state = .init()
        current = try? Activity.request(attributes:SkydiveAttributes(),
            content:ActivityContent(state:state,staleDate:nil),pushType:nil)
    }

    func update(_ phase:SkydiveAttributes.Phase) {
        guard phase != state.phase else { return }
        state.phase = phase
        if !phase.sharingActive {
            replies.removeAll()
            state.issue = nil
        }
        if phase == .paused {
            waveform?.cancel()
            waveform = nil
        }
        if !phase.sharingActive {
            state.levels = Array(repeating:0,count:5)
        }
        if case .feedback(let note) = phase, note.kind == .progress { /* Keep the badge steady. */ }
        else { state.turns += 1 }
        publish()
    }

    func setIssue(_ issue: ControlIssue?) {
        guard current != nil, state.issue != issue else { return }
        state.issue = issue
        publish()
    }

    // ActivityKit decides whether to expand. Capture the reply with its alert
    // so waveform and progress changes can't replace it while an update awaits.
    func requestReply(_ note: SessionNote) -> Bool {
        guard let current, current.activityState == .active || current.activityState == .stale else { return false }
        state.phase = .feedback(note)
        state.turns += 1
        replies.append(state)
        publish()
        return true
    }

    func follow(_ audio:SkydiveAudio) {
        waveform?.cancel()
        guard current != nil else { return }
        waveform = Task { [weak self, weak audio] in
            var meter = VoiceMeter()
            var envelope = IslandEnvelope()
            while !Task.isCancelled {
                do { try await Task.sleep(for:.milliseconds(40),tolerance:.milliseconds(5),clock:.continuous) } catch { return }
                guard !Task.isCancelled, let self, let audio, current != nil else { return }
                guard state.sharingActive else { envelope = IslandEnvelope(); continue }
                guard let next = envelope.update(meter.sample(audio.waveformSnapshot)),
                      next != state.levels else { continue }
                state.levels = next
                publish()
            }
        }
    }

    func performedAction() {
        guard current != nil, state.sharingActive else { return }
        state.turns += 1
        publish()
    }

    // Coalesce samples if ActivityKit is still publishing the prior state.
    private func publish() {
        guard let current, pending == nil else { return }
        pending = Task {
            while self.current === current {
                let alert = replies.isEmpty ? nil : AlertConfiguration(
                    title:"Skydive replied",body:"Open Skydive to read the reply.",sound:.default)
                let sent = replies.isEmpty ? state : replies.removeFirst()
                await current.update(ActivityContent(state:sent,staleDate:nil),alertConfiguration:alert)
                if state == sent && replies.isEmpty { break }
            }
            if self.current === current { pending = nil }
        }
    }

    func end(issue: ControlIssue? = nil) {
        replies.removeAll()
        waveform?.cancel()
        waveform = nil
        guard let current else { return }
        self.current = nil
        let previous = pending
        pending = nil
        Task {
            await previous?.value
            if let issue {
                var final = SkydiveAttributes.ContentState(phase:.paused)
                final.issue = issue
                await current.end(ActivityContent(state:final,staleDate:nil),dismissalPolicy:.after(Date().addingTimeInterval(15)))
            } else {
                await current.end(nil,dismissalPolicy:.immediate)
            }
        }
    }
}

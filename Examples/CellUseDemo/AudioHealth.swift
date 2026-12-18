import Foundation

// Reduce WebRTC's transient counters before crossing back to the main actor.
// Never store audio, device names, track IDs, addresses or the raw stats report.
struct MediaCounters: Sendable {
    var audioPackets = 0
    var videoPackets = 0
    var reportsVideo = false
    var sampledSeconds: Double?
    var energy: Double?
    var rawSignal: Bool?
    var deliveredFrames: UInt?

    mutating func include(type: String, values: [String:NSObject]) {
        let kind = (values["kind"] ?? values["mediaType"]) as? String
        if type == "outbound-rtp" {
            let packets = (values["packetsSent"] as? NSNumber)?.intValue ?? 0
            if kind == "audio" { audioPackets += packets }
            if kind == "video" { reportsVideo = true; videoPackets += packets }
        } else if type == "media-source" && kind == "audio" {
            sampledSeconds = (values["totalSamplesDuration"] as? NSNumber)?.doubleValue
            energy = (values["totalAudioEnergy"] as? NSNumber)?.doubleValue
        }
    }
}

struct AudioHealth {
    enum Action { case pending, flowing, quiet, restart, stalled, noVideo }
    private var videoStart: Double
    private var previous: MediaCounters?
    private var since: Double
    private var lastSamples: Double
    private var lastPackets: Double
    private var recovered = false
    private var started = false
    private var signalSeen = false

    init(now: Double) {
        videoStart = now
        since = now
        lastSamples = now
        lastPackets = now
    }

    mutating func update(_ current: MediaCounters, now: Double) -> Action {
        defer { previous = current }
        if current.reportsVideo && current.videoPackets == 0 && now-videoStart >= 6 { return .noVideo }
        guard let previous else { return .pending }
        if let energy = current.energy, let prior = previous.energy, energy > prior { signalSeen = true }
        if current.audioPackets > previous.audioPackets { lastPackets = now }
        if let frames = current.deliveredFrames {
            if frames > (previous.deliveredFrames ?? frames) { lastSamples = now }
        } else if let value = current.sampledSeconds, value > (previous.sampledSeconds ?? value) {
            lastSamples = now
        }
        // A quiet room can produce zero energy, and Opus can suppress silence.
        // Treat a stopped sample clock differently from quiet, advancing input.
        let samplesKnown = current.deliveredFrames != nil || current.sampledSeconds != nil
        if lastPackets > since && (!samplesKnown || lastSamples > since) { started = true }
        // Packet and sample counters advance even when iOS supplies digital
        // silence. Give the route one restart, then wait for real input.
        let silent = started && (current.rawSignal.map { !$0 } ?? (current.energy != nil && !signalSeen))
        let lost = (samplesKnown && now-lastSamples >= 3) || (!started && now-since >= 4)
            || now-lastPackets >= 6
        if lost || (silent && !recovered && now-since >= 2) {
            if recovered { return .stalled }
            recovered = true
            started = false
            signalSeen = false
            since = now
            lastPackets = now
            lastSamples = now
            return .restart
        }
        if silent { return recovered && now-since >= 2 ? .quiet : .pending }
        return started ? .flowing : .pending
    }
}

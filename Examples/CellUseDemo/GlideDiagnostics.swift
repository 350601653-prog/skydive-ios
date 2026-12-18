import Foundation

// Only fixed categories and relative timings cross the persistence boundary.
struct GlideReport: Codable {
    enum End: String, Codable {
        case stopped, setupInterrupted, connectionFailed, phoneDisconnected, channelClosed
        case serviceEnded, serviceError, confirmation, safetyBlocked, hangup, invalidEvent, replyFailed
    }
    enum Kind: String, Codable {
        case home, move, click, drag, hold, scroll, hotkey, press, text, release
        case wait, sleep, inspect, confirm, hangup, unknown
        init(command: String?) {
            guard let command, command.hasPrefix("computer.") else { self = .unknown; return }
            self = Kind(rawValue:String(command.dropFirst(9))) ?? .unknown
        }
    }
    enum Result: String, Codable {
        case accepted, processed, ended, paused, oldView, frameTimeout, screenChanged, safetyCheck
        case inputUnavailable, invalidAction, unsupported, deliveryFailed, contextChanged
    }
    struct Action: Codable {
        let atMs: Int
        let durationMs: Int
        let kind: Kind
        let result: Result
    }
    var usageChange: [AccountUsage.Change]?
    struct Performance: Codable {
        var rendered = 0, skipped = 0, renderMs = 0
        var batches = 0, frameWaitMs = 0, commandMs = 0, sleepMs = 0
        var navigationFrames: Int?
        var navigationDelayMs: Int?
        var navigationTimeouts: Int?
        var firstInputMs: Int?
        var lastInputMs: Int?
        var inputSpanMs: Int? {
            guard let firstInputMs, let lastInputMs, lastInputMs > firstInputMs else { return nil }
            return lastInputMs - firstInputMs
        }
    }
    var performance: Performance?
    var end: End?
    var durationMs = 0, sharingMs = 0, frames = 0, maxFrameAgeMs = 0
    var connectionMs: Int?
    var frameAgeTotalMs = 0, interruptions = 0, pauses = 0, stalls = 0
    var accepted = 0, declined = 0, omitted = 0
    var actions = [Action]()
    var fps: Double { sharingMs > 0 ? Double(frames)*1000/Double(sharingMs) : 0 }
    var meanFrameAgeMs: Int { frames > 0 ? frameAgeTotalMs/frames : 0 }
}

@MainActor final class GlideDiagnostics {
    private let file: URL
    private var usageTask: Task<Void,Never>?
    private var baseline: AccountUsage?

    func waitForUsage() async { await usageTask?.value }

    func measureStart(_ meter: Task<AccountUsage?,Never>) {
        usageTask?.cancel()
        baseline = nil
        usageTask = Task {
            let snapshot = await meter.value
            guard !Task.isCancelled, report.connectionMs == nil else { return }
            baseline = snapshot
        }
    }

    func measureEnd(_ account: GlideAccount) {
        usageTask?.cancel()
        guard let baseline else { return }
        usageTask = Task {
            do { try await Task.sleep(for:.seconds(2)) } catch { return }
            guard let after = await account.usage(), !Task.isCancelled else { return }
            report.usageChange = after.changes(since:baseline)
            persist(report)
        }
    }
    private var report = GlideReport()
    private var origin = 0.0, lastWrite = 0.0
    private var sharingSince: Int?
    private var stalled = false
    private var elapsed: Int { Int((ProcessInfo.processInfo.systemUptime-origin)*1000) }

    init(directory: URL = URL.applicationSupportDirectory.appending(path:"Glide")) {
        file = directory.appending(path:"last-run.json")
    }
    func load() -> GlideReport? {
        guard let data = try? Data(contentsOf:file) else { return nil }
        return try? JSONDecoder().decode(GlideReport.self,from:data)
    }
    func delete() throws { usageTask?.cancel(); try FileManager.default.removeItem(at:file) }
    func start(at uptime: Double) {
        origin = uptime
        report = GlideReport()
        report.performance = .init()
        sharingSince = nil
        stalled = false
        save()
    }
    func connected() { report.connectionMs = elapsed }
    func interruption() { report.interruptions += 1; save() }
    func sharing(_ on: Bool) {
        if on { sharingSince = elapsed }
        else if let start = sharingSince {
            report.sharingMs += elapsed-start
            sharingSince = nil
            report.pauses += 1
            save()
        }
    }
    func tick(unavailable: Bool) {
        if unavailable && !stalled && sharingSince != nil { report.stalls += 1 }
        stalled = unavailable
        if ProcessInfo.processInfo.systemUptime-lastWrite >= 5 { save() }
    }
    func render(since start: Double, skipped: Bool) {
        report.performance?.rendered += 1
        report.performance?.renderMs += Int((ProcessInfo.processInfo.systemUptime-start)*1000)
        if skipped { report.performance?.skipped += 1 }
    }
    func navigationFrame(delay:TimeInterval) {
        guard var perf = report.performance else { return }
        perf.navigationFrames = (perf.navigationFrames ?? 0)+1
        perf.navigationDelayMs = (perf.navigationDelayMs ?? 0)+Int(max(0,delay)*1000)
        report.performance = perf
    }
    func navigationTimeout() {
        let count = report.performance?.navigationTimeouts ?? 0
        report.performance?.navigationTimeouts = count+1
    }
    func batch() { report.performance?.batches += 1 }
    func frameWait(since start: Double) {
        report.performance?.frameWaitMs += Int((ProcessInfo.processInfo.systemUptime-start)*1000)
    }
    func frame(age: TimeInterval) {
        let ms = Int(max(0,age)*1000)
        report.frames += 1
        report.frameAgeTotalMs += ms
        report.maxFrameAgeMs = max(ms,report.maxFrameAgeMs)
    }
    func record(_ kind: GlideReport.Kind, _ result: GlideReport.Result, since start: Double) {
        let at = Int((start-origin)*1000)
        let end = elapsed
        report.performance?.commandMs += end-at
        if (kind == .sleep || kind == .wait) && result == .processed {
            report.performance?.sleepMs += end-at
        }
        switch result {
        case .accepted:
            report.accepted += 1
            if report.performance?.firstInputMs == nil { report.performance?.firstInputMs = at }
            report.performance?.lastInputMs = end
        case .processed, .ended: break
        default: report.declined += 1
        }
        if report.actions.count >= 512 { report.actions.removeFirst(); report.omitted += 1 }
        report.actions.append(.init(atMs:at,durationMs:elapsed-at,kind:kind,result:result))
    }
    func finish(_ reason: GlideReport.End) {
        report.end = reason
        report.durationMs = elapsed
        if let start = sharingSince { report.sharingMs += report.durationMs-start }
        sharingSince = nil
        persist(report)
    }
    private func save() {
        lastWrite = ProcessInfo.processInfo.systemUptime
        var snapshot = report
        snapshot.durationMs = elapsed
        if let start = sharingSince { snapshot.sharingMs += snapshot.durationMs-start }
        persist(snapshot)
    }
    private func persist(_ snapshot: GlideReport) {
        do {
            var directory = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
            var attributes = URLResourceValues()
            attributes.isExcludedFromBackup = true
            try directory.setResourceValues(attributes)
            let data = try JSONEncoder().encode(snapshot)
            #if os(iOS)
            try data.write(to:file,options:[.atomic,.completeFileProtection])
            #else
            try data.write(to:file,options:.atomic)
            #endif
        } catch {
            // A storage failure must never interrupt phone control.
            print("Glide could not save local diagnostics.")
        }
    }
}

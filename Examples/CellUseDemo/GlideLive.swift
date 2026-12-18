import AVFoundation
import CellUse
import CellUseRuntime
import DeviceHubClient
import DeviceHubCore
import DeviceHubMedia
import Foundation
@preconcurrency import WebRTC

private struct IncomingEvent: Sendable {
    let data: Data
    let arrival: Double
}

private final class Events: NSObject, RTCDataChannelDelegate {
    let stream: AsyncStream<IncomingEvent>
    private let sink: AsyncStream<IncomingEvent>.Continuation
    override init() {
        (stream,sink) = AsyncStream.makeStream(of:IncomingEvent.self,bufferingPolicy:.bufferingOldest(32))
        super.init()
    }
    func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        if dataChannel.readyState == .closed { sink.finish() }
    }
    func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        if case .dropped = sink.yield(IncomingEvent(data:buffer.data,arrival:ProcessInfo.processInfo.systemUptime)) { sink.finish() }
    }
    func finish() { sink.finish() }
}

@MainActor @Observable final class GlideLive {
    private static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory(encoderFactory:RTCDefaultVideoEncoderFactory(),decoderFactory:RTCDefaultVideoDecoderFactory())
    }()
    private(set) var active = false
    private(set) var connected = false
    private(set) var message = ""
    private(set) var inputs = 0
    @ObservationIgnored private let activity = SessionActivity()
    private var run: Task<Void,Never>?
    private var pump: Task<Void,Never>?
    private var heartbeat: Task<Void,Never>?
    private weak var frameModel: ProbeModel?
    private var peer: RTCPeerConnection?
    private var channel: RTCDataChannel?
    private var events: Events?
    private var cursor = GlideCursor(width:720,height:1560)
    private var receipts: [String:[String:Any]] = [:]
    @ObservationIgnored let diagnostics = GlideDiagnostics()
    @ObservationIgnored private var audioObserver: NSObjectProtocol?
    private var failure: GlideReport.End = .connectionFailed
    private var origin = 0.0
    private var frameTime = Date.distantPast
    private var lastAction = Date.distantPast
    private var checking = false
    private var generation = UUID()
    private var device: DeviceSession?
    private var originalSize = CGSize.zero
    private var leftApp = false
    private var shareAfter = Date.distantFuture

    private(set) var paused = false
    private(set) var failedInputs = 0
    private var transition = UUID()
    private var microphone: RTCAudioTrack?
    private var contactTimeout: Task<Void,Never>?
    private var feedback = NavigationFeedback()
    private var contactStart = 0.0
    private var lastMovement = 0.0
    private var touching = false

    private func cancelContact() {
        contactTimeout?.cancel()
        contactTimeout = nil
        guard touching || cursor.dragStart != nil else { return }
        cursor = GlideCursor(width:cursor.width,height:cursor.height)
        transition = UUID()
        if touching, let device { Task { try? await device.command(.releaseAllInput) } }
        touching = false
    }

    private func resetTouchTimeout() {
        contactTimeout?.cancel()
        contactTimeout = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(6)) } catch { return }
            self?.cancelContact()
        }
    }

    private weak var usageAccount: GlideAccount?
    private var armed = false
    var streaming: Bool { connected && armed }

    func resume(_ model: ProbeModel) {
        guard connected, !leftApp, !armed, !model.backgrounded,
              let device, model.session?.id == device.id else { return }
        transition = UUID()
        paused = false
        armed = true
        shareAfter = Date()
        frameTime = .distantPast
        RTCAudioSession.sharedInstance().isAudioEnabled = true
        microphone?.isEnabled = true
        diagnostics.sharing(true)
        activity.update(.sharing)
        message = "What would you like to do?"
    }

    func pause() {
        guard streaming else { return }
        transition = UUID()
        cancelContact()
        armed = false
        paused = true
        shareAfter = .distantFuture
        frameTime = .distantPast
        microphone?.isEnabled = false
        RTCAudioSession.sharedInstance().isAudioEnabled = false
        diagnostics.sharing(false)
        activity.update(.paused)
        message = "Your screen and microphone are off."
    }

    func background(_ value: Bool) {
        guard active, leftApp != value else { return }
        cancelContact()
        leftApp = value
        guard connected else {
            if value { stop("Stay in Skydive while the session connects.", .setupInterrupted) }
            return
        }
        transition = UUID()
        frameTime = .distantPast
        cursor = GlideCursor(width:cursor.width,height:cursor.height)
        if armed { shareAfter = Date().addingTimeInterval(0.25) }
    }

    func stop(_ reason: String = "Session ended.", _ end: GlideReport.End = .stopped) {
        guard active else { return }
        if let audioObserver { NotificationCenter.default.removeObserver(audioObserver) }
        audioObserver = nil
        cancelContact()
        activity.end()
        diagnostics.finish(end)
        if let usageAccount { diagnostics.measureEnd(usageAccount) }
        active = false; connected = false; generation = UUID()
        armed = false; paused = false
        microphone?.isEnabled = false; microphone = nil
        transition = UUID()
        frameModel?.liveFrameSignal?.finish()
        frameModel?.liveFrameSignal = nil
        frameModel = nil
        heartbeat?.cancel(); heartbeat = nil
        run?.cancel(); pump?.cancel(); run = nil; pump = nil
        events?.finish(); events = nil
        channel?.delegate = nil; channel?.close(); channel = nil
        peer?.close(); peer = nil; device = nil
        RTCAudioSession.sharedInstance().isAudioEnabled = false
        try? AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation)
        message = end == .stopped || end == .hangup ? "" : reason
    }

    func start(_ model: ProbeModel, _ account: GlideAccount, meter: Task<AccountUsage?,Never>) {
        guard !active, model.canArmControlDemo, let session = model.session,
              let frame = model.latestFrame, frame.image.height > frame.image.width else {
            message = "Connect your iPhone in portrait first."; return
        }
        active = true; message = "Connecting…"; device = session
        origin = ProcessInfo.processInfo.systemUptime
        failedInputs = 0; frameTime = .distantPast; lastAction = .distantPast
        leftApp = false; checking = false; inputs = 0; receipts.removeAll()
        originalSize = CGSize(width:frame.image.width,height:frame.image.height)
        cursor = GlideCursor(width:720,height:2*Int((360*originalSize.height/originalSize.width).rounded()))
        let id = generation
        feedback = NavigationFeedback()
        diagnostics.start(at:origin)
        usageAccount = account
        diagnostics.measureStart(meter)
        failure = .connectionFailed
        audioObserver = NotificationCenter.default.addObserver(forName:AVAudioSession.interruptionNotification,
            object:AVAudioSession.sharedInstance(),queue:.main) { [weak self] note in
            guard let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  type == AVAudioSession.InterruptionType.began.rawValue else { return }
            Task { @MainActor in
                guard let self, self.generation == id else { return }
                self.diagnostics.interruption()
            }
        }
        run = Task {
            do {
                guard await AVAudioApplication.requestRecordPermission() else { throw GlideError("Allow microphone access in Settings.") }
                try Task.checkCancellation()
                try await connect(model,account)
            } catch { if generation == id { stop(error.localizedDescription, failure) } }
        }
    }

    private func connect(_ model: ProbeModel, _ account: GlideAccount) async throws {
        RTCAudioSession.sharedInstance().useManualAudio = true
        RTCAudioSession.sharedInstance().isAudioEnabled = false
        let rtcConfig = RTCAudioSessionConfiguration.webRTC()
        rtcConfig.categoryOptions.formUnion([.mixWithOthers,.defaultToSpeaker])
        RTCAudioSessionConfiguration.setWebRTC(rtcConfig)
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.playAndRecord,mode:.voiceChat,options:[.defaultToSpeaker,.allowBluetoothHFP,.mixWithOthers])
        try audio.setActive(true)
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        let factory = Self.factory
        let constraints = RTCMediaConstraints(mandatoryConstraints:nil,optionalConstraints:nil)
        guard let pc = factory.peerConnection(with:config,constraints:constraints,delegate:nil) else {
            throw GlideError("WebRTC could not start.")
        }
        peer = pc
        let mic = factory.audioTrack(withTrackId:"mic")
        let source = factory.videoSource(forScreenCast:true)
        let capturer = RTCVideoCapturer(delegate:source)
        let video = factory.videoTrack(with:source,trackId:"screen")
        let send = RTCRtpTransceiverInit()
        send.direction = .sendOnly
        mic.isEnabled = false
        microphone = mic
        guard pc.add(mic,streamIds:["glide"]) != nil else { throw GlideError("Microphone track unavailable.") }
        guard let screen = pc.addTransceiver(with:video,init:send) else { throw GlideError("Screen track unavailable.") }
        let dc = RTCDataChannelConfiguration()
        dc.isNegotiated = true; dc.channelId = 0; dc.isOrdered = true
        guard let data = pc.dataChannel(forLabel:"",configuration:dc) else { throw GlideError("No command channel.") }
        let listener = Events()
        events = listener; channel = data; data.delegate = listener
        let offer = try await pc.offer(for:constraints)
        try Task.checkCancellation()
        try await pc.setLocalDescription(offer)
        for _ in 0..<60 where pc.iceGatheringState != .complete { try await Task.sleep(for:.milliseconds(50)) }
        try Task.checkCancellation()
        let answer = try await account.answer(pc.localDescription?.sdp ?? offer.sdp,width:cursor.width,height:cursor.height)
        try Task.checkCancellation()
        try await pc.setRemoteDescription(RTCSessionDescription(type:.answer,sdp:answer))
        for _ in 0..<150 where data.readyState != .open { try await Task.sleep(for:.milliseconds(100)) }
        try Task.checkCancellation()
        guard data.readyState == .open else { throw GlideError("Could not open Skydive’s command channel.") }
        let parameters = screen.sender.parameters
        parameters.degradationPreference = NSNumber(value:RTCDegradationPreference.maintainResolution.rawValue)
        screen.sender.parameters = parameters
        activity.start()
        diagnostics.connected()
        connected = true
        resume(model)
        let renderer = SkydiveRenderer(width:cursor.width,height:cursor.height)
        let (signals,signal) = AsyncStream<Void>.makeStream(bufferingPolicy:.bufferingNewest(1))
        frameModel = model
        model.liveFrameSignal = signal
        // Also check for disconnection or a stalled stream without new frames.
        heartbeat = Task {
            while !Task.isCancelled {
                signal.yield(())
                do { try await Task.sleep(for:.milliseconds(150)) } catch { return }
            }
        }
        pump = Task {
            var processed = Date.distantPast
            for await _ in signals {
                guard !Task.isCancelled else { return }
                let frame = model.latestFrame
                let state = GlideControlState.evaluate(
                    sameDevice: device != nil && model.session?.id == device?.id,
                    channelOpen: data.readyState == .open,
                    background: streaming && leftApp == model.backgrounded && Date() > shareAfter,
                    inputReady: model.inputReady,
                    freshFrame: frame.map { valid($0) && $0.metadata.receivedAt > shareAfter } ?? false)
                diagnostics.tick(unavailable:state == .paused && streaming && Date() > shareAfter)
                switch state {
                case .disconnected:
                    stop(data.readyState == .open ? "Phone control disconnected." : "Live channel closed.",
                         data.readyState == .open ? .phoneDisconnected : .channelClosed)
                    return
                case .paused:
                    // A late frame must not erase the cursor between down and up.
                    if !model.inputReady || (frame != nil && frame?.metadata.orientation != .portrait) {
                        cancelContact()
                        if frameTime != .distantPast {
                            transition = UUID()
                            cursor = GlideCursor(width:cursor.width,height:cursor.height)
                        }
                    }
                    frameTime = .distantPast
                case .ready:
                    guard let f = frame, f.metadata.receivedAt > processed else { continue }
                    let stamp = f.metadata.receivedAt
                    let prior = model.previousFrameTime
                    guard feedback.ready(previous:prior,frame:stamp) else { continue }
                    let started = ProcessInfo.processInfo.systemUptime
                    let before = transition
                    // Always submit the first new frame after input, during a drag,
                    // or after one second of an unchanged screen.
                    let compare = feedback.pending == nil && !touching && frameTime > max(lastAction,shareAfter)
                        && stamp.timeIntervalSince(frameTime) < 1
                    let result = await renderer.prepare(f.image,time:stamp,compareWith:compare ? frameTime : nil)
                    guard !Task.isCancelled, before == transition, streaming,
                          leftApp == model.backgrounded, stamp > shareAfter,
                          model.inputReady, model.session?.id == device?.id,
                          data.readyState == .open, valid(f), model.latestFrame.map(valid) == true else { continue }
                    guard let result, feedback.ready(previous:prior,frame:stamp) else { continue }
                    if result.duplicate && frameTime > lastAction && !touching {
                        processed = stamp
                        diagnostics.render(since:started,skipped:true)
                        continue
                    }
                    let pixel = result.buffer
                    processed = stamp
                    diagnostics.render(since:started,skipped:false)
                    let rtc = RTCVideoFrame(buffer:RTCCVPixelBuffer(pixelBuffer:pixel),rotation:._0,
                        timeStampNs:Int64(ProcessInfo.processInfo.systemUptime*1e9))
                    source.capturer(capturer,didCapture:rtc)
                    if let lift = feedback.pending {
                        diagnostics.navigationFrame(delay:Date().timeIntervalSince(lift))
                        feedback.published(at:ProcessInfo.processInfo.systemUptime)
                    }
                    frameTime = stamp
                    diagnostics.frame(age:-frameTime.timeIntervalSinceNow)
                }
            }
        }
        for await bytes in listener.stream {
            try Task.checkCancellation()
            try await receive(bytes.data,model,arrival:bytes.arrival)
        }
        try Task.checkCancellation()
        stop("Channel closed.", .channelClosed)
    }

    private func valid(_ f: RemoteDisplayFrame) -> Bool {
        f.metadata.orientation == .portrait && f.image.width == Int(originalSize.width) &&
        f.image.height == Int(originalSize.height) && (0...1.5).contains(-f.metadata.receivedAt.timeIntervalSinceNow)
    }

    private func receive(_ bytes: Data, _ model: ProbeModel, arrival: Double) async throws {
        failure = .invalidEvent
        guard let event = try JSONSerialization.jsonObject(with:bytes) as? [String:Any] else { return }
        switch event["type"] as? String {
        case "computer.safety.started": cancelContact(); checking = true; return
        case "computer.safety.finished":
            guard event["outcome"] as? String != "blocked" else { failure = .safetyBlocked; throw GlideError("OpenAI blocked the action.") }
            checking = false; return
        case "session.closed","error":
            failure = event["type"] as? String == "error" ? .serviceError : .serviceEnded
            throw GlideError("Skydive ended the session.")
        case "computer.commands": diagnostics.batch()
        default: return
        }
        var results = [[String:Any]]()
        for item in event["updates"] as? [[String:Any]] ?? [] where item["op"] as? String == "ready" {
            try Task.checkCancellation()
            guard let id = item["command_id"] as? String, !id.isEmpty,
                  let body = item["command"] as? [String:Any] else { throw GlideError("Invalid command.") }
            if let result = receipts[id] { results.append(result); continue }
            let kind = body["type"] as? String
            let began = ProcessInfo.processInfo.systemUptime
            let actionKind: GlideReport.Kind = GlideCursor.requestsHome(body) ? .home : .init(command:kind)
            if kind == "computer.confirm" {
                diagnostics.record(actionKind,.ended,since:began)
                failure = .confirmation
                throw GlideError("Stopped for a request requiring confirmation.") }
            if kind == "computer.hangup" {
                diagnostics.record(actionKind,.ended,since:began)
                stop("Voice assistant ended the call.", .hangup); return
            }
            var navigated = false
            var issue: GlideReport.Result = .paused
            let before = inputs
            var receipt: [String:Any] = ["command_id":id,"status":"succeeded"]
            do {
                let current = transition
                guard streaming, leftApp == model.backgrounded,
                      GlideCursor.permitsCommand(body, outsideApp:leftApp) else { throw GlideError("Screen control paused.") }
                guard feedback.accepts(arrival:arrival,kind:kind) else {
                    issue = .oldView
                    throw GlideError("Waiting for a command based on the new screen.")
                }
                // The server can batch a tap and subsequent typing. Give the next
                // frame time to arrive instead of rejecting all but the first input.
                let until = ContinuousClock.now.advanced(by:.milliseconds(1200))
                while frameTime <= max(lastAction,shareAfter), transition == current, ContinuousClock.now < until {
                    try await Task.sleep(for:.milliseconds(15))
                }
                diagnostics.frameWait(since:began)
                issue = transition != current ? .screenChanged : (!model.inputReady ? .inputUnavailable : .frameTimeout)
                guard transition == current, streaming, leftApp == model.backgrounded,
                      frameTime > max(lastAction,shareAfter) else { throw GlideError("Screen changed.") }
                issue = actionKind == .unknown ? .unsupported : .invalidAction
                if kind == "computer.wait" || kind == "computer.sleep" {
                    let seconds = (body["duration"] ?? body["seconds"]) as? Double ?? ((body["ms"] as? Double ?? 250) / 1000)
                    try await Task.sleep(for:.seconds(min(2,max(0,seconds))))
                } else if kind == "computer.inspect" {
                    // Frames are sent continuously by the capture task.
                } else if let events = try cursor.contact(body) {
                    issue = checking ? .safetyCheck : .inputUnavailable
                    guard !checking, leftApp, model.backgrounded, let device, model.inputReady,
                          model.session?.id == device.id, model.latestFrame.map(valid) == true else {
                        throw GlideError("Touch unavailable.")
                    }
                    issue = .deliveryFailed
                    if !touching {
                        contactStart = began
                        lastMovement = 0
                    }
                    // Do not fling an icon at release. Briefly hold its landing
                    // point after a long press, but leave ordinary swipes alone.
                    if kind == "computer.release", lastMovement > 0, began-contactStart >= 0.5 {
                        let remaining = 0.16 - (began-lastMovement)
                        if remaining > 0 { try await Task.sleep(for:.seconds(remaining)) }
                        guard transition == current, touching else { throw GlideError("Drag cancelled.") }
                    }
                    touching = true
                    resetTouchTimeout()
                    let motionStart = ContinuousClock.now
                    for (i,event) in events.enumerated() {
                        // Schedule against the start of this segment so transport
                        // delays do not compound with an extra delay at every point.
                        if i > 0 {
                            try await Task.sleep(until:motionStart.advanced(by:.milliseconds(i*22)),clock:.continuous)
                        }
                        try Task.checkCancellation()
                        guard transition == current, streaming, leftApp, model.backgrounded, model.inputReady,
                              model.session?.id == device.id else { throw GlideError("Touch interrupted.") }
                        try await device.command(CellUseRuntime.nativeCommand(event,width:Int(originalSize.width),height:Int(originalSize.height)))
                    }
                    try Task.checkCancellation()
                    guard transition == current else { throw GlideError("Touch interrupted.") }
                    inputs += 1
                    if kind == "computer.move" { lastMovement = ProcessInfo.processInfo.systemUptime }
                    if kind == "computer.release" {
                        navigated = true
                        touching = false
                        contactTimeout?.cancel()
                        lastAction = Date()
                    }
                } else if GlideCursor.requestsHome(body) {
                    issue = checking ? .safetyCheck : .inputUnavailable
                    guard !checking, let device, model.session?.id == device.id, model.inputReady,
                          frameTime > lastAction,
                          Date().timeIntervalSince(frameTime) < 1.5, model.latestFrame.map(valid) == true
                    else { throw GlideError("Home unavailable.") }
                    issue = .deliveryFailed
                    try await device.command(.buttonTap(.home))
                    try Task.checkCancellation()
                    inputs += 1
                    lastAction = Date()
                    navigated = true
                    shareAfter = lastAction.addingTimeInterval(0.35)
                    frameTime = .distantPast
                    cursor = GlideCursor(width:cursor.width,height:cursor.height)
                } else if let action = try cursor.decode(body) {
                    issue = checking ? .safetyCheck : .inputUnavailable
                    guard !checking, let device, frameTime > lastAction else { throw GlideError("Input unavailable.") }
                    let size = originalSize
                    issue = .deliveryFailed
                    if case .swipe = action { navigated = true }
                    let pace = navigated ? 1.0 : 0.65
                    try await PhoneInputDelivery.deliver(action,contextIsValid:{
                        self.transition == current && self.streaming && self.leftApp && model.backgrounded && model.inputReady &&
                        model.session?.id == device.id && Date().timeIntervalSince(self.frameTime) < 1.5 &&
                        model.latestFrame.map(self.valid) == true
                    },send:{ event in
                        try await device.command(CellUseRuntime.nativeCommand(event,width:Int(size.width),height:Int(size.height)))
                    },sleep:{ delay in try await Task.sleep(for:.seconds(delay * pace)) })
                    try Task.checkCancellation()
                    inputs += 1; lastAction = Date()
                }
                try Task.checkCancellation()
                diagnostics.record(actionKind,inputs > before ? .accepted : .processed,since:began)
                if navigated && streaming {
                    feedback.began(at:lastAction)
                    cursor = GlideCursor(width:cursor.width,height:cursor.height)
                    // Never block mid-drag. Wait only after lift or Home. If
                    // capture stalls, retain the guard against stale input.
                    let timeout = ContinuousClock.now.advanced(by:.milliseconds(2600))
                    while feedback.pending != nil && streaming && ContinuousClock.now < timeout {
                        try await Task.sleep(for:.milliseconds(25))
                    }
                    if feedback.pending != nil && streaming { diagnostics.navigationTimeout() }
                }
            } catch {
                try Task.checkCancellation()
                cancelContact()
                if let delivery = error as? PhoneInputDelivery.Failure {
                    switch delivery {
                    case .contextChanged: issue = .contextChanged
                    case .invalidAction: issue = .invalidAction
                    }
                }
                diagnostics.record(actionKind,issue,since:began)
                failedInputs += 1
                receipt["status"] = "failed"; receipt["code"] = "execution_failed"
            }
            receipt["timestamp"] = Int((ProcessInfo.processInfo.systemUptime-origin)*1e6)
            receipts[id] = receipt; results.append(receipt)
        }
        if !results.isEmpty {
            failure = .replyFailed
            let reply: [String:Any] = ["type":"computer.command.results","event_id":UUID().uuidString,"results":results,"held_modifiers":[String]()]
            let buffer = RTCDataBuffer(data:try JSONSerialization.data(withJSONObject:reply),isBinary:false)
            guard channel?.sendData(buffer) == true else { throw GlideError("Could not acknowledge command.") }

        }
    }
}

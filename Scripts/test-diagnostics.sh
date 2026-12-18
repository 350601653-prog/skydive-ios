#!/bin/bash
set -eu
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/check.swift" <<'SWIFT'
import Foundation
@MainActor final class GlideAccount { func usage() async -> AccountUsage? { nil } }
@main struct Check {
    @MainActor static func main() throws {
        let dir = URL(fileURLWithPath:CommandLine.arguments[1])
        let d = GlideDiagnostics(directory:dir)
        let now = ProcessInfo.processInfo.systemUptime
        d.start(at:now,tappedAt:now-1.25)
        d.firstSound()
        d.render(since:now,skipped:true)
        d.media(audio:20,video:30,seconds:1.25,energy:0.01)
        d.input(frames:48000,forwarded:47000,signal:true,status:-50)
        d.route(muted:false,builtIn:false,recordingOnly:false,signal:false)
        d.restartedAudio()
        d.route(muted:false,builtIn:true,recordingOnly:true,signal:true)
        d.input(frames:96000,forwarded:95000,signal:false,status:0)
        d.render(since:now,skipped:true,moving:true)
        d.tapFrame(delay:0.25)
        d.batch()
        d.navigationFrame(delay:0.75)
        d.navigationTimeout()
        d.connected()
        d.sharing(true)
        d.frame(age:0.100)
        d.frame(age:0.200)
        d.tick(unavailable:true)
        d.tick(unavailable:true)
        d.record(.init(command:"computer.text"),.accepted,since:now)
        d.record(.init(command:"computer.SECRET"),.unsupported,since:now)
        d.interruption()
        d.sharing(false)
        d.finish(.channelClosed)
        let r = GlideDiagnostics(directory:dir).load()!
        precondition(r.phoneSetupMs == 1250 && (r.firstSoundMs ?? 0) >= 1250)
        precondition(r.performance?.audioPackets == 20 && r.performance?.videoPackets == 30 && r.performance?.signalDetected == true && r.performance?.audioSampleMs == 1250 && r.performance?.audioRestarts == 1)
        precondition(r.performance?.inputFrames == 96000 && r.performance?.deliveredFrames == 95000)
        precondition(r.performance?.microphoneSignal == true && r.performance?.inputStatus == -50)
        precondition(r.performance?.recordingOnlySignal == true && r.performance?.inputMuted == false && r.performance?.builtInInput == true)
        precondition(r.performance?.tapFrames == 1 && r.performance?.tapDelayMs == 250 && r.performance?.movingFrames == 1)
        precondition(r.performance?.skipped == 1 && r.performance?.batches == 1)
        precondition(r.performance?.navigationFrames == 1 && r.performance?.navigationDelayMs == 750 && r.performance?.navigationTimeouts == 1)
        precondition(r.actions.first?.kind == .text && r.actions.last?.kind == .unknown)
        precondition(r.accepted == 1 && r.declined == 1 && r.interruptions == 1)
        precondition(r.meanFrameAgeMs == 150 && r.stalls == 1 && r.pauses == 1 && r.end == .channelClosed)
        let data = try Data(contentsOf:dir.appending(path:"last-run.json"))
        precondition(!String(decoding:data,as:UTF8.self).contains("SECRET"))
        if CommandLine.arguments.count > 2 { try data.write(to:URL(fileURLWithPath:CommandLine.arguments[2])) }
        d.start(at:now)
        for _ in 0..<520 { d.record(.click,.frameTimeout,since:now) }
        d.finish(.stopped)
        let next = d.load()!
        precondition(next.firstSoundMs == nil && next.phoneSetupMs == nil)
        precondition(next.performance?.skipped == 0)
        precondition(next.accepted == 0 && next.declined == 520 && next.omitted == 8 && next.actions.count == 512)
        try d.delete()
        precondition(d.load() == nil)
        print("Diagnostics tests passed")
    }
}
SWIFT
swiftc -swift-version 6 Examples/CellUseDemo/{GlideDiagnostics,AccountUsage}.swift "$tmp/check.swift" -o "$tmp/check"
"$tmp/check" "$tmp/report" "$@"

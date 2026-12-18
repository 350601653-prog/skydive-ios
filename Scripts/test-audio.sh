#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/main.swift" <<'SWIFT'
import Foundation
func sample(_ packets:Int, _ seconds:Double, energy:Double = 0) -> MediaCounters {
    var c = MediaCounters()
    c.include(type:"outbound-rtp",values:["kind":"audio" as NSString,"packetsSent":NSNumber(value:packets)])
    c.include(type:"outbound-rtp",values:["kind":"video" as NSString,"packetsSent":100 as NSNumber])
    c.include(type:"media-source",values:["kind":"audio" as NSString,"totalSamplesDuration":NSNumber(value:seconds),"totalAudioEnergy":NSNumber(value:energy)])
    return c
}
let initial = sample(0,0)
precondition(initial.audioPackets == 0 && initial.videoPackets == 100 && initial.energy == 0)
var health = AudioHealth(now:0)
precondition(health.update(initial,now:0.4) == .pending)
precondition(health.update(sample(45,0.9),now:1) == .pending)
precondition(health.update(sample(100,2),now:2) == .restart)
precondition(health.update(sample(145,2.899),now:3) == .pending)
precondition(health.update(sample(200,4),now:4) == .quiet)
precondition(health.update(sample(250,5,energy:0.01),now:5) == .flowing)
precondition(health.update(sample(300,6,energy:0.01),now:6) == .flowing)
precondition(health.update(sample(350,6,energy:0.01),now:9) == .stalled)
var stalled = AudioHealth(now:0)
precondition(stalled.update(initial,now:0.1) == .pending)
precondition(stalled.update(sample(100,0),now:3) == .restart)
precondition(stalled.update(sample(120,1,energy:0.001),now:4) == .flowing)
var noVideo = AudioHealth(now:0)
precondition(noVideo.update(MediaCounters(reportsVideo:true),now:7) == .noVideo)
var muted = AudioHealth(now:0)
precondition(muted.update(initial,now:0.5) == .pending)
precondition(muted.update(sample(0,4),now:4) == .restart)
precondition(muted.update(sample(0,8),now:8) == .stalled)
var resumed = AudioHealth(now:50)
precondition(resumed.update(sample(10,5),now:50.1) == .pending)
precondition(resumed.update(sample(10,5),now:50.5) == .pending)
precondition(resumed.update(sample(15,5.5,energy:0.001),now:51) == .flowing)
var direct = AudioHealth(now:0)
var baseline = sample(0,0)
baseline.rawSignal = false
baseline.deliveredFrames = 0
precondition(direct.update(baseline,now:0.1) == .pending)
var audible = sample(45,0.9)
audible.rawSignal = true
audible.deliveredFrames = 43200
precondition(direct.update(audible,now:1) == .flowing)
var frozen = sample(200,4,energy:0.1)
frozen.rawSignal = true
frozen.deliveredFrames = 43200
precondition(direct.update(frozen,now:4) == .restart)
var silent = AudioHealth(now:0)
precondition(silent.update(baseline,now:0.1) == .pending)
frozen.rawSignal = false
precondition(silent.update(frozen,now:2) == .restart)
var limited = AudioHealth(now:0)
precondition(limited.update(MediaCounters(audioPackets:1),now:0.1) == .pending)
precondition(limited.update(MediaCounters(audioPackets:2),now:0.5) == .flowing)
print("Audio counters, quiet input, stalled source, no outbound packets, recovery, resume and missing optional stats passed")
SWIFT
swiftc -swift-version 6 Examples/CellUseDemo/AudioHealth.swift "$tmp/main.swift" -o "$tmp/test"
"$tmp/test"

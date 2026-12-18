#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/check.swift" <<'SWIFT'
import CoreGraphics
import CoreVideo
import Foundation

@main struct Test {
    static func picture(_ change:Bool) -> CGImage {
        let c = CGContext(data:nil,width:64,height:128,bitsPerComponent:8,bytesPerRow:256,
                          space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(gray:0.5,alpha:1))
        c.fill(CGRect(x:0,y:0,width:64,height:128))
        if change {
            c.setFillColor(CGColor(gray:1,alpha:1))
            c.fill(CGRect(x:42,y:78,width:1,height:1))
        }
        return c.makeImage()!
    }
    static func main() async {
        let renderer = SkydiveRenderer(width:64,height:128)
        let t = Date()
        let first = await renderer.prepare(picture(false),time:t,compareWith:nil)
        precondition(first?.duplicate == false)
        let repeatFrame = await renderer.prepare(picture(false),time:t+0.1,compareWith:t)
        precondition(repeatFrame?.duplicate == true)
        let changed = await renderer.prepare(picture(true),time:t+0.2,compareWith:t)
        precondition(changed?.duplicate == false)
        let forced = await renderer.prepare(picture(true),time:t+0.3,compareWith:nil)
        precondition(forced?.duplicate == false)
        let stale = await renderer.prepare(picture(true),time:t+0.4,compareWith:t)
        precondition(stale?.duplicate == false)
        print("Frame pool, identical screen, single-pixel change, forced update and stale reference passed")
    }
}
SWIFT
swiftc -swift-version 6 Examples/CellUseDemo/SkydiveRenderer.swift "$tmp/check.swift" -o "$tmp/check"
"$tmp/check"

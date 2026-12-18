import CoreGraphics
import CoreVideo
import Foundation

// Pace only the outgoing stream. A pending action or a new sharing
// boundary always takes priority over idle throttling.
struct ScreenPacing {
    private var lastAttempt = Date.distantPast
    private var unchanged = 0

    mutating func shouldRender(_ stamp: Date, urgent: Bool) -> Bool {
        let interval = urgent ? 0.08 : (unchanged >= 3 ? 0.32 : 0.125)
        guard stamp.timeIntervalSince(lastAttempt) >= interval else { return false }
        lastAttempt = stamp
        return true
    }

    mutating func rendered(duplicate: Bool) {
        unchanged = duplicate ? min(3,unchanged+1) : 0
    }
}

// The worker writes a pooled buffer once. From then on the app only reads it.
struct PreparedScreen: @unchecked Sendable {
    let buffer: CVPixelBuffer
    let duplicate: Bool
    var moving = false
}

actor SkydiveRenderer {
    private var pool: CVPixelBufferPool?
    private var previous: CVPixelBuffer?
    private var previousTime = Date.distantPast
    private let width: Int
    private let height: Int

    init(width:Int,height:Int) {
        self.width = width
        self.height = height
    }

    func prepare(_ image:CGImage, time:Date, compareWith:Date?, scrollEnded:Date? = nil) -> PreparedScreen? {
        guard !Task.isCancelled else { return nil }
        if pool == nil {
            let format: [CFString:Any] = [
                kCVPixelBufferIOSurfacePropertiesKey:[:] as CFDictionary,
                kCVPixelBufferWidthKey:width, kCVPixelBufferHeightKey:height,
                kCVPixelBufferPixelFormatTypeKey:kCVPixelFormatType_32BGRA,
                kCVPixelBufferCGImageCompatibilityKey:true,
                kCVPixelBufferCGBitmapContextCompatibilityKey:true
            ]
            guard CVPixelBufferPoolCreate(nil,nil,format as CFDictionary,&pool) == kCVReturnSuccess else { return nil }
        }
        var output: CVPixelBuffer?
        guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil,pool,&output) == kCVReturnSuccess,
              let pixel = output, CVPixelBufferLockBaseAddress(pixel,[]) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixel,[]) }
        let stride = CVPixelBufferGetBytesPerRow(pixel)
        guard let base = CVPixelBufferGetBaseAddress(pixel),
              let context = CGContext(data:base,width:width,height:height,bitsPerComponent:8,bytesPerRow:stride,
                space:CGColorSpaceCreateDeviceRGB(),
                bitmapInfo:CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        context.setBlendMode(.copy)
        context.draw(image,in:CGRect(x:0,y:0,width:width,height:height))
        context.flush()
        // Compare two distinct post-action captures. A short minimum gap
        // avoids treating a burst of identical decoder output as settled.
        if let lift = scrollEnded, time.timeIntervalSince(lift) < 2 {
            let spacing = 0.12
            if previousTime > lift, time.timeIntervalSince(previousTime) < spacing {
                return PreparedScreen(buffer:pixel,duplicate:false,moving:true)
            }
            var moving = true
            if previousTime > lift, let previous, CVPixelBufferGetBytesPerRow(previous) == stride,
               CVPixelBufferLockBaseAddress(previous,.readOnly) == kCVReturnSuccess {
                defer { CVPixelBufferUnlockBaseAddress(previous,.readOnly) }
                if let last = CVPixelBufferGetBaseAddress(previous) {
                    var changed = 0
                    var samples = 0
                    let inset = height/6
                    for y in Swift.stride(from:inset,to:height-inset/2,by:max(1,height/160)) {
                        for x in Swift.stride(from:width/32,to:width-width/32,by:max(1,width/96)) {
                            let offset = y * stride + x * 4
                            for channel in 0..<3 {
                                let a = Int(base.load(fromByteOffset:offset+channel,as:UInt8.self))
                                let b = Int(last.load(fromByteOffset:offset+channel,as:UInt8.self))
                                if abs(a-b) > 24 { changed += 1; break }
                            }
                            samples += 1
                        }
                    }
                    moving = changed * 100 > samples
                }
            }
            previous = pixel
            previousTime = time
            return PreparedScreen(buffer:pixel,duplicate:false,moving:moving)
        }
        if compareWith == previousTime, let previous, CVPixelBufferGetBytesPerRow(previous) == stride,
           CVPixelBufferLockBaseAddress(previous,.readOnly) == kCVReturnSuccess {
            defer { CVPixelBufferUnlockBaseAddress(previous,.readOnly) }
            // Ignore clock / Dynamic Island animation only for duplicate
            // suppression. Every submitted frame still includes the full UI.
            let offset = (height / 20) * stride
            if let last = CVPixelBufferGetBaseAddress(previous),
               memcmp(base.advanced(by:offset),last.advanced(by:offset),stride*height-offset) == 0 {
                return PreparedScreen(buffer:pixel,duplicate:true)
            }
        }
        previous = pixel
        previousTime = time
        return PreparedScreen(buffer:pixel,duplicate:false)
    }
}

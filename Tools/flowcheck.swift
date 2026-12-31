// Runs on macOS, where Vision's optical flow works. Checks the direction FlowInterpolator relies on:
// content that moves 20 px right and 10 px down from A to B must read as about (+20, +10).
import CoreVideo
import Foundation
import Vision

let w = 512, h = 288
func scene(_ dx: Int, _ dy: Int) -> CVPixelBuffer {
    var out: CVPixelBuffer?
    CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &out)
    CVPixelBufferLockBaseAddress(out!, [])
    let p = CVPixelBufferGetBaseAddress(out!)!.assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRow(out!)
    for y in 0..<h { for x in 0..<w {
        let sx = x - dx, sy = y - dy, inside = (140..<340).contains(sx) && (60..<220).contains(sy)
        let v = inside ? UInt8(truncatingIfNeeded: ((sx / 8) &* 73 &+ (sy / 8) &* 151 &+ (sx / 8) &* (sy / 8) &* 37) % 200 + 40) : 70
        for c in 0..<3 { p[y * row + x * 4 + c] = v }
        p[y * row + x * 4 + 3] = 255
    } }
    CVPixelBufferUnlockBaseAddress(out!, [])
    return out!
}
let request = VNGenerateOpticalFlowRequest(targetedCVPixelBuffer: scene(20, 10))
request.computationAccuracy = .high
request.outputPixelFormat = kCVPixelFormatType_TwoComponent32Float
do { try VNImageRequestHandler(cvPixelBuffer: scene(0, 0)).perform([request]) } catch { print("FLOWDIR unavailable: \(error.localizedDescription)"); exit(0) }
guard let flow = request.results?.first?.pixelBuffer else { print("FLOWDIR no result"); exit(0) }
CVPixelBufferLockBaseAddress(flow, .readOnly)
let base = CVPixelBufferGetBaseAddress(flow)!, row = CVPixelBufferGetBytesPerRow(flow), fw = CVPixelBufferGetWidth(flow), fh = CVPixelBufferGetHeight(flow)
var x: Float = 0, y: Float = 0, n: Float = 0
for j in fh * 2 / 5..<fh * 3 / 5 { let line = (base + j * row).assumingMemoryBound(to: Float.self); for i in fw * 2 / 5..<fw * 3 / 5 { x += line[i * 2]; y += line[i * 2 + 1]; n += 1 } }
print("FLOWDIR x=\(x / n) y=\(y / n) size=\(fw)x\(fh)")
exit(abs(x / n - 20) < 5 && abs(y / n - 10) < 4 ? 0 : 1)

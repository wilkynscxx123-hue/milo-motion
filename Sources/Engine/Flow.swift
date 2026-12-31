import CoreImage
import Vision

/// Makes in-between frames for slow motion by following the movement between two source frames, on the device.
final class FlowInterpolator {
    private static let width = 512.0
    private let lock = NSLock()

    func between(_ a: CIImage, _ b: CIImage, _ phase: Double, _ context: CIContext) -> CIImage? {
        lock.lock()
        defer { lock.unlock() }
        guard let kernel = Kernels.flow, let direction = direction(context), let field = field(a, b, context) else { return nil }
        let e = a.extent, size = CIVector(x: e.width, y: e.height), small = CIVector(x: field.extent.width, y: field.extent.height)
        let origin = CGAffineTransform(translationX: -e.minX, y: -e.minY), whole = CGRect(origin: .zero, size: e.size)
        return kernel.apply(extent: whole, roiCallback: { i, _ in i == 2 ? field.extent : whole },
                            arguments: [a.transformed(by: origin), b.transformed(by: origin), field, size, small, direction, phase])?
            .transformed(by: origin.inverted())
    }

    private var learned: CIVector??

    /// Measures a movement we made ourselves, so the sign of Vision's answer is never assumed.
    /// Without a believable answer the caller blends frames instead.
    private func direction(_ context: CIContext) -> CIVector? {
        if let learned { return learned }
        let area = CGRect(x: 0, y: 0, width: 512, height: 288)
        func scene(_ x: Double, _ y: Double) -> CIImage {
            CIFilter(name: "CIRandomGenerator")!.outputImage!.transformed(by: CGAffineTransform(scaleX: 7, y: 7))
                .applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
                .transformed(by: CGAffineTransform(translationX: x, y: y)).cropped(to: area)
        }
        var found: CIVector?
        if let f = field(scene(0, 0), scene(16, 10), context) {
            var v = [Float](repeating: 0, count: 4)
            let middle = f.extent.insetBy(dx: f.extent.width / 4, dy: f.extent.height / 4)
            context.render(f.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: middle)]), toBitmap: &v, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBAf, colorSpace: nil)
            if (8...24).contains(abs(v[0])), (5...15).contains(abs(v[1])) { found = CIVector(x: v[0] > 0 ? 1 : -1, y: v[1] > 0 ? 1 : -1) }
        }
        learned = .some(found)
        return found
    }

    private func field(_ a: CIImage, _ b: CIImage, _ context: CIContext) -> CIImage? {
        guard let from = Self.buffer(a, Self.width, context), let to = Self.buffer(b, Self.width, context) else { return nil }
        let request = VNGenerateOpticalFlowRequest(targetedCVPixelBuffer: to)
        request.computationAccuracy = .high
        request.outputPixelFormat = kCVPixelFormatType_TwoComponent32Float
        try? VNImageRequestHandler(cvPixelBuffer: from).perform([request])
        guard let out = request.results?.first?.pixelBuffer else { return nil }
        return CIImage(cvPixelBuffer: out, options: [.colorSpace: NSNull()])
    }

    /// A small upright copy for analysis.
    static func buffer(_ image: CIImage, _ width: Double, _ context: CIContext) -> CVPixelBuffer? {
        let e = image.extent, s = min(width / e.width, 1)
        let w = Int((e.width * s).rounded()), h = Int((e.height * s).rounded())
        guard w > 0, h > 0 else { return nil }
        var out: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary, &out)
        guard let out else { return nil }
        context.render(image.transformed(by: CGAffineTransform(scaleX: Double(w) / e.width, y: Double(h) / e.height).translatedBy(x: -e.minX, y: -e.minY)), to: out)
        return out
    }
}

import Accelerate
import AVFoundation

/// How loud each pitch in a sound file is, for the effects that move with sound. Worked out once for each file and kept in memory.
final class Hearing: @unchecked Sendable {
    static let shared = Hearing()
    static let bands = 32, perSecond = 50.0
    /// What the effect library shows, where nothing plays.
    static let sample: [Float] = (0..<bands).map { n in 0.35 + 0.3 * sin(Float(n) * 0.9) * cos(Float(n) * 0.37) + 0.3 * exp(-Float(n) / 7) }

    private let lock = NSLock()
    private var files: [String: [Float]] = [:]   // `bands` values for every step

    static func wanted(_ p: Project) -> Bool {
        p.layers.contains { $0.effects.contains { $0.enabled && ["Audio Spectrum", "Audio React"].contains($0.type) } }
    }

    func prepare(_ p: Project) async {
        guard Self.wanted(p) else { return }
        for name in Set(p.layers.filter { $0.hasSpeed && !$0.hidden }.compactMap(\.media)) where known(name) == nil {
            if let v = try? await Self.listen(Files.media(name)) { keep(v, name) }
        }
    }
    private func known(_ name: String) -> [Float]? { lock.withLock { files[name] } }
    func keep(_ v: [Float], _ name: String) { lock.withLock { files[name] = v } }

    /// All that sounds at this moment of the project, 0 to about 1 for each pitch from low to high.
    func levels(_ p: Project, _ time: Double) -> [Float] {
        var out = [Float](repeating: 0, count: Self.bands)
        for l in p.layers where l.hasSpeed && !l.hidden && time >= l.start && time < l.end {
            guard let name = l.media, let all = known(name) else { continue }
            let at = Int((l.sourceTime(time - l.start) * Self.perSecond).rounded()) * Self.bands, loud = Float(min(max(l[.volume].at(time - l.start) / 100, 0), 2))
            guard at >= 0, at + Self.bands <= all.count else { continue }
            for n in 0..<Self.bands { out[n] = max(out[n], all[at + n] * loud) }
        }
        return out
    }

    static func listen(_ url: URL) async throws -> [Float] {
        let rate = 22050.0, hop = Int(rate / perSecond), ear = Ear(rate: rate)
        var out: [Float] = [], waiting = [Float](repeating: 0, count: Ear.window / 2)   // the first step looks at the very beginning
        try await Sound.read(url, rate: rate) { new in
            waiting += new
            var at = 0
            while at + Ear.window <= waiting.count { out += ear.bands(Array(waiting[at..<at + Ear.window])); at += hop }
            waiting.removeFirst(at)
        }
        return out
    }

    /// Splits a short piece of sound into pitches.
    final class Ear {
        static let window = 2048
        private let setup = vDSP_create_fftsetup(11, FFTRadix(kFFTRadix2)), shape = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: window, isHalfWindow: false)
        private let edges: [Int]
        init(rate: Double) {
            edges = (0...Hearing.bands).map { Int((40 * pow(250, Double($0) / Double(Hearing.bands)) / rate * Double(Self.window)).rounded()) }   // 40 Hz to 10 kHz, as wide as they sound
        }
        deinit { if let setup { vDSP_destroy_fftsetup(setup) } }

        func bands(_ sound: [Float]) -> [Float] {
            let half = Self.window / 2, piece = vDSP.multiply(sound, shape)
            var real = [Float](repeating: 0, count: half), other = real, size = real
            guard let setup else { return [Float](repeating: 0, count: Hearing.bands) }
            real.withUnsafeMutableBufferPointer { r in
                other.withUnsafeMutableBufferPointer { o in
                    var split = DSPSplitComplex(realp: r.baseAddress!, imagp: o.baseAddress!)
                    piece.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(half)) }
                    vDSP_fft_zrip(setup, &split, 1, 11, FFTDirection(FFT_FORWARD))
                    vDSP_zvabs(&split, 1, &size, 1, vDSP_Length(half))
                }
            }
            return (0..<Hearing.bands).map { n in
                let from = min(max(edges[n], 1), half - 1), to = min(max(edges[n + 1], from + 1), half)
                let peak = size[from..<to].max()! / Float(half), octaves = Float(n) / Float(Hearing.bands) * 7.97
                // High notes carry less power and sound as loud, so they are lifted.
                return min(max((20 * log10(max(peak, 1e-7)) + 55 + 3 * octaves) / 50, 0), 1)
            }
        }
    }
}

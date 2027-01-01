import AVFoundation
import Speech

enum Sound {
    /// The first sound track as one channel, a piece at a time. Files without sound give nothing.
    static func read(_ url: URL, rate: Double, _ each: ([Float]) -> Void) async throws {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false])
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        while let sample = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample), CMBlockBufferGetDataLength(block) >= 4 else { continue }
            var data = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / 4)
            data.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
            each(data)
        }
        if reader.status == .failed { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
    }
}

enum Beats {
    static func find(in url: URL) async throws -> [Double] {
        let rate = 22050.0
        var meter = Meter()
        try await Sound.read(url, rate: rate) { $0.forEach { meter.add($0) } }
        return meter.beats(rate: rate)
    }

    /// Loudness of the low end in short windows; a beat is a sudden rise above its surroundings.
    struct Meter {
        static let hop = 512
        private var low: Float = 0, sum: Float = 0, count = 0
        private(set) var energy: [Float] = []

        mutating func add(_ x: Float) {
            low += 0.06 * (x - low)
            sum += low * low
            count += 1
            if count == Self.hop { energy.append((sum / Float(count)).squareRoot()); sum = 0; count = 0 }
        }

        func beats(rate: Double) -> [Double] {
            guard energy.count > 4 else { return [] }
            let rise = [0] + zip(energy.dropFirst(), energy).map { max($0 - $1, 0) }
            let step = Double(Self.hop) / rate, around = Int(0.6 / step), floor = (rise.max() ?? 0) * 0.12
            var out: [Double] = []
            for i in rise.indices {
                let near = rise[max(0, i - around)...min(rise.count - 1, i + around)]
                let mean = near.reduce(0, +) / Float(near.count)
                let peak = rise[max(0, i - 2)...min(rise.count - 1, i + 2)].max()!
                if rise[i] > floor, rise[i] >= peak, rise[i] > mean * 2.2, Double(i) * step - (out.last ?? -1) > 0.22 { out.append(Double(i) * step) }
            }
            return out
        }
    }
}

enum Captions {
    struct Line: Equatable { var text: String; var start, end: Double }

    enum Problem: LocalizedError {
        case denied, unavailable, silent
        var errorDescription: String? {
            switch self {
            case .denied: "Allow speech recognition for Milo Motion in the Settings app."
            case .unavailable: "This language has no on-device speech model on this phone. Add its keyboard and turn on Dictation in the Settings app, then try again."
            case .silent: "No speech was found in this clip."
            }
        }
    }

    static func make(for layer: Layer) async throws -> [Line] {
        guard let name = layer.media, let used = Self.used(by: layer) else { throw Problem.silent }
        let asset = AVURLAsset(url: Files.media(name))
        guard try await !asset.loadTracks(withMediaType: .audio).isEmpty else { throw Problem.silent }
        let end = min(used.upperBound, try await asset.load(.duration).seconds)
        guard end > used.lowerBound else { throw Problem.silent }
        let status = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } }
        guard status == .authorized else { throw Problem.denied }
        guard let recognizer = SFSpeechRecognizer(), recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else { throw Problem.unavailable }

        let audio = URL.temporaryDirectory.appending(path: UUID().uuidString + ".m4a")
        defer { try? FileManager.default.removeItem(at: audio) }
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else { throw Problem.silent }
        session.outputURL = audio
        session.outputFileType = .m4a
        session.timeRange = CMTimeRange(start: cm(used.lowerBound), end: cm(end))   // not an hour of film for a cut of ten seconds
        await session.export()
        if session.status != .completed { throw session.error ?? Problem.silent }

        let request = SFSpeechURLRecognitionRequest(url: audio)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        let words: [Line] = try await withCheckedThrowingContinuation { c in
            var finished = false
            recognizer.recognitionTask(with: request) { result, error in
                guard !finished else { return }
                if let result, result.isFinal {
                    finished = true
                    c.resume(returning: result.bestTranscription.segments.map { Line(text: $0.substring, start: used.lowerBound + $0.timestamp, end: used.lowerBound + $0.timestamp + $0.duration) })
                } else if let error { finished = true; c.resume(throwing: error) }
            }
        }
        let lines = Self.lines(words, in: layer)
        if lines.isEmpty { throw Problem.silent }
        return lines
    }

    /// The part of the file this layer plays, with a little around it so a word at the cut is heard whole.
    static func used(by layer: Layer) -> ClosedRange<Double>? {
        guard let first = layer.segments().first, let last = layer.segments().last else { return nil }
        return max(first.source - 0.5, 0)...max(last.source + last.length * last.rate + 0.5, 0.5)
    }

    /// Back to timeline time, keeping the words the trimmed clip actually plays. Words first, so a cut never costs a whole line.
    static func lines(_ words: [Line], in layer: Layer) -> [Line] {
        group(words.compactMap { w in
            guard let a = local(w.start, layer), let b = local(w.end, layer), b > a else { return nil }
            return Line(text: w.text, start: layer.start + a, end: layer.start + b)
        })
    }

    static func group(_ words: [Line]) -> [Line] {
        var out: [Line] = [], count = 0
        for w in words {
            if let last = out.last, count < 5, w.start - last.end < 0.5, w.end - last.start < 2.2 {
                out[out.count - 1].text += " " + w.text
                out[out.count - 1].end = w.end
                count += 1
            } else { out.append(w); count = 1 }
        }
        return out
    }

    private static func local(_ source: Double, _ layer: Layer) -> Double? {
        for s in layer.segments() where source >= s.source - 0.01 && source <= s.source + s.length * s.rate + 0.01 {
            return s.local + min(max(source - s.source, 0) / s.rate, s.length)
        }
        return nil
    }
}

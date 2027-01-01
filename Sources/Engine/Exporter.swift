import AVFoundation
import Observation
import Photos
import UIKit

@MainActor @Observable
final class Exporter {
    enum State: Equatable { case idle, running(Double), done(URL), failed(String) }
    private(set) var state = State.idle
    private(set) var remaining: String?
    private var session: AVAssetExportSession?
    private var task: Task<Void, Never>?

    func start(_ project: Project, height: Int, fps: Int, hevc: Bool) {
        let before = task
        cancel()
        state = .running(0)
        // A cancelled export still has to put its file away, and that file has the same name.
        task = Task { await before?.value; if !Task.isCancelled { await run(project, height, fps, hevc) } }
    }

    func cancel() {
        task?.cancel()
        session?.cancelExport()
        session = nil
        state = .idle
        remaining = nil
    }

    private func run(_ project: Project, _ height: Int, _ fps: Int, _ hevc: Bool) async {
        UIApplication.shared.isIdleTimerDisabled = true
        defer { UIApplication.shared.isIdleTimerDisabled = false }
        let url = URL.temporaryDirectory.appending(path: "\(Files.title(project.name))-\(height)p.mp4")
        do {
            let timeline = try await Timeline.build(project)
            try Task.checkCancellation()
            for attempt in 0..<3 {
                try? FileManager.default.removeItem(at: url)
                guard let s = AVAssetExportSession(asset: timeline.composition, presetName: hevc ? AVAssetExportPresetHEVCHighestQuality : AVAssetExportPresetHighestQuality) else {
                    throw CocoaError(.featureUnsupported)
                }
                s.outputURL = url
                s.outputFileType = .mp4
                s.videoComposition = timeline.video(project, height: height, fps: fps, final: true)
                s.audioMix = timeline.audioMix
                s.audioTimePitchAlgorithm = .spectral
                s.timeRange = CMTimeRange(start: .zero, duration: cm(timeline.duration))
                session = s
                let began = Date()
                let ticker = Task { [weak self] in
                    while !Task.isCancelled, self?.session === s {   // a cancelled export must not report again
                        let p = Double(s.progress)
                        self?.state = .running(p)
                        self?.remaining = p > 0.02 ? Self.clock(Date().timeIntervalSince(began) * (1 - p) / p) : nil
                        try? await Task.sleep(for: .milliseconds(250))
                    }
                }
                await s.export()
                ticker.cancel()
                await ticker.value
                if Task.isCancelled || s.status == .cancelled { try? FileManager.default.removeItem(at: url); return }
                if s.status == .completed { state = .done(url); return }
                // iOS stops the GPU when the app leaves the screen. Wait for it to return and start again.
                guard attempt < 2, (s.error as? AVError)?.code == .operationInterrupted else { throw s.error ?? CocoaError(.fileWriteUnknown) }
                while UIApplication.shared.applicationState != .active { try await Task.sleep(for: .milliseconds(300)) }
            }
        } catch is CancellationError {
        } catch {
            try? FileManager.default.removeItem(at: url)
            if Task.isCancelled { return }
            state = .failed((error as NSError).code == NSFileWriteOutOfSpaceError || (error as? AVError)?.code == .diskFull
                ? "The phone ran out of storage. Free some space or pick a smaller size." : error.localizedDescription)
        }
    }

    static func clock(_ s: Double) -> String {
        let n = max(Int(s.rounded(.up)), 1)
        return n < 60 ? "\(n)s left" : "\(n / 60)m \(n % 60)s left"
    }

    static func saveToPhotos(_ change: @escaping () -> Void) async throws {
        guard await PHPhotoLibrary.requestAuthorization(for: .addOnly) != .denied else {
            throw NSError(domain: "Milo", code: 1, userInfo: [NSLocalizedDescriptionKey: "Allow Milo Motion to add to Photos in the Settings app."])
        }
        try await PHPhotoLibrary.shared().performChanges(change)
    }
}

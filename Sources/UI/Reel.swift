import AVFoundation
import SwiftUI

/// Small frames and loudness of each media file, so the timeline shows what is inside a clip. Made once, kept in memory only.
@MainActor @Observable
final class Reel {
    struct Strip { var frames: [CGImage]; var step: Double; var aspect: Double }

    static let shared = Reel()
    nonisolated static let perSecond = 50.0   // loudness values
    private(set) var strips: [String: Strip] = [:]
    private(set) var waves: [String: [Float]] = [:]
    @ObservationIgnored private var asked: Set<String> = []

    /// Its own task: a clip scrolling away or a panel opening must not stop it halfway.
    func load(_ l: Layer) {
        guard let name = l.media, l.isVisual || l.kind == .audio else { return }
        let key = "\(name)|\(l.kind == .audio)", url = Files.media(name), length = l.mediaDuration, still = l.kind == .image, sound = l.kind == .audio
        guard asked.insert(key).inserted else { return }
        let crowded = strips.values.reduce(0) { $0 + $1.frames.count } > 1200   // about 70 MB
        Task {
            if sound { waves[name] = try? await Self.wave(url) } else { strips[name] = still ? Self.photo(url) : await Self.film(url, length, most: crowded ? 4 : 40) }
            if sound ? waves[name] == nil : strips[name] == nil { asked.remove(key) }   // not here yet, for example still in Drive
        }
    }

    nonisolated static func film(_ url: URL, _ length: Double, most: Int) async -> Strip? {
        guard length > 0 else { return nil }
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: url)), n = min(max(Int((length * 2).rounded(.up)), 1), most), step = length / Double(n)
        g.appliesPreferredTrackTransform = true
        g.maximumSize = CGSize(width: 170, height: 96)
        var frames: [CGImage] = []
        for await r in g.images(for: (0..<n).map { cm((Double($0) + 0.5) * step) }) { if let i = (try? r.image) ?? frames.last { frames.append(i) } }
        return frames.first.map { Strip(frames: frames, step: step, aspect: Double($0.width) / Double($0.height)) }
    }
    nonisolated static func photo(_ url: URL) -> Strip? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), let i = Upload.small(data, 170) else { return nil }
        return Strip(frames: [i], step: .infinity, aspect: Double(i.width) / Double(i.height))
    }
    nonisolated static func wave(_ url: URL) async throws -> [Float] {
        let rate = 22050.0, hop = Int(rate / perSecond)
        var out: [Float] = [], peak: Float = 0, n = 0
        try await Sound.read(url, rate: rate) { for x in $0 { peak = max(peak, abs(x)); n += 1; if n == hop { out.append(min(peak, 1)); peak = 0; n = 0 } } }
        return out
    }
}

/// What a clip looks like inside. Only the part on screen is drawn, since a zoomed-in clip can be wider than any texture.
struct ClipArt: View {
    var layer: Layer
    var zoom: Double
    var window: ClosedRange<CGFloat>   // the visible part, in points from the clip's start

    var body: some View {
        let from = window.lowerBound, span = window.upperBound - from
        Group {
            if span > 1, let name = layer.media {
                if layer.kind == .audio, let wave = Reel.shared.waves[name] { bars(wave, from) }
                else if layer.kind != .audio, let strip = Reel.shared.strips[name] { film(strip, from) }
            }
        }.frame(width: max(span, 0)).offset(x: from).allowsHitTesting(false)
    }

    private func film(_ strip: Reel.Strip, _ from: CGFloat) -> some View {
        let layer = layer, zoom = zoom
        return Canvas { ctx, size in
            let w = max(size.height * strip.aspect, 12)
            var x = (from / w).rounded(.down) * w
            while x < from + size.width {
                let at = layer.sourceTime(min((x + w / 2) / zoom, layer.duration)) / strip.step
                let frame = strip.frames[min(max(Int(at), 0), strip.frames.count - 1)]
                ctx.draw(Image(decorative: frame, scale: 1), in: CGRect(x: x - from, y: 0, width: w + 0.5, height: size.height))
                x += w
            }
        }
    }

    private func bars(_ wave: [Float], _ from: CGFloat) -> some View {
        let pieces = layer.segments(), zoom = zoom
        return Canvas { ctx, size in
            var k = 0
            func index(_ x: Double) -> Int {   // x only grows, so the pieces are walked once
                let t = max(x, 0) / zoom
                while k + 1 < pieces.count, pieces[k + 1].local <= t { k += 1 }
                return Int((pieces[k].source + (t - pieces[k].local) * pieces[k].rate) * Reel.perSecond)
            }
            guard !pieces.isEmpty else { return }
            var path = Path(), x = (from / 3).rounded(.down) * 3
            while x < from + size.width {
                let a = max(index(x), 0), b = max(index(x + 3), a)
                if a < wave.count, let peak = wave[a...min(b, wave.count - 1)].max() {
                    let h = max(CGFloat(peak) * size.height * 0.9, 1)
                    path.addRect(CGRect(x: x - from, y: (size.height - h) / 2, width: 2, height: h))
                }
                x += 3
            }
            ctx.fill(path, with: .color(.paper.opacity(0.6)))
        }
    }
}

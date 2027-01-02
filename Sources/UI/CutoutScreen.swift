import AVFoundation
import SwiftUI

/// Mark, then Render. Nothing runs until Render is tapped, and Stop keeps every finished frame.
struct CutoutScreen: View {
    var model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var job = CutoutJob()
    @State private var frame = 0
    @State private var picture: UIImage?
    @State private var size = CGSize(width: 16, height: 9)
    @State private var keep = true
    @State private var radius = 0.03
    @State private var stroke: [Cutout.Point] = []
    @GestureState private var painting = false
    @State private var zoom: CGFloat = 1
    @State private var pan = CGSize.zero
    @State private var pinchFrom: (zoom: CGFloat, pan: CGSize)?
    @State private var pinched = false       // two fingers are zooming, so the first one is not painting
    @State private var marked = Date.distantPast
    @GestureState private var pinching = false
    @State private var confirmClear = false
    @State private var playing = false
    @State private var player = AVPlayer()
    @State private var heading = CutoutJob.Direction.forward
    @State private var away: CutoutJob.Direction?   // a render to carry on with when the app is back
    @Environment(\.scenePhase) private var phase

    private var layer: Layer { model.layer ?? Layer(name: "", kind: .image) }
    private var cut: Cutout { layer.cutout ?? Cutout() }
    private var range: ClosedRange<Int> {
        guard layer.kind == .video else { return 0...0 }
        let a = layer.sourceFrame(0)
        return a...max(a, layer.sourceFrame(max(layer.duration - 0.001, 0)))
    }
    private var strokes: [Cutout.Stroke] { cut.marks.first { $0.frame == frame }?.strokes ?? [] }
    private var running: Bool { job.state == .running }

    var body: some View {
        VStack(spacing: Gap.one) {
            HStack {
                Button("Done") { job.pause(); model.redraw(); dismiss() }.buttonStyle(Chip())
                Spacer()
                Text("Cutout").font(.sheetTitle)
                Spacer()
                Toggle("On", isOn: Binding(get: { cut.enabled }, set: { v in change { $0.enabled = v } })).labelsHidden().tint(.accent).accessibilityLabel("Use cutout")
            }
            GeometryReader { geo in
                if geo.size.width > geo.size.height * 1.2 {   // side by side, or the picture has no room
                    HStack(spacing: Gap.two) { image; ScrollView { controls }.frame(width: min(geo.size.width * 0.45, 400)) }
                } else { VStack(spacing: Gap.one) { image; controls } }
            }
        }
        .padding(Gap.two)
        .background(Color.ink.ignoresSafeArea())
        .foregroundStyle(Color.paper)
        .overlay(alignment: .top) { Notice(model: model) }
        .task {
            job.show(layer)
            frame = min(max(layer.kind == .video ? layer.sourceFrame(model.local) : 0, range.lowerBound), range.upperBound)
        }
        .task(id: Shown(frame: playing ? -1 : frame, cut: cut, ready: !playing && job.ready.contains(frame))) { if !playing { await load() } }
        .task(id: playing) { if playing { await play() } }
        .onChange(of: job.frame) { _, f in if running { frame = f } }
        // iOS takes the GPU from an app that leaves the screen, and frames rendered without it are empty.
        .onChange(of: phase) { _, p in
            if p != .active { if running { away = heading; job.pause() } }
            else if let d = away {
                away = nil
                Task { await job.finish(); if case .paused(let at) = job.state { frame = at; start(d) } }
            }
        }
        .confirmationDialog("Remove this cutout and its rendered frames?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Remove cutout", role: .destructive) { clear() }
        }
    }

    private var controls: some View {
        VStack(spacing: Gap.one) {
            status
            if range.count > 1 { frames }
            brush
            HStack {
                if running {
                    Button { job.pause() } label: { Label("Stop here", systemImage: "stop.fill").frame(maxWidth: .infinity) }.buttonStyle(Chip(on: true)).accessibilityIdentifier("stop")
                } else {
                    if range.count > 1 {
                        Button { start(.backward) } label: { Label("Render back", systemImage: "backward.fill").frame(maxWidth: .infinity) }.buttonStyle(Chip()).accessibilityIdentifier("render back")
                    }
                    Button { start(.forward) } label: { Label(range.count > 1 && frame > range.lowerBound ? "Render from here" : "Render", systemImage: "forward.fill").frame(maxWidth: .infinity) }
                        .buttonStyle(Chip(on: true)).accessibilityIdentifier("render")
                }
            }
            edge
        }
    }

    private struct Shown: Equatable { var frame: Int; var cut: Cutout; var ready: Bool }

    private var image: some View {
        GeometryReader { geo in
            let s = min(geo.size.width / size.width, geo.size.height / size.height), w = size.width * s, h = size.height * s
            ZStack {
                if let picture { Image(uiImage: picture).resizable() } else { ProgressView() }
                if playing { PlayerSurface(player: player) {} }
                Canvas { ctx, box in
                    for k in (playing ? [] : strokes) + (stroke.isEmpty ? [] : [Cutout.Stroke(keep: keep, radius: radius / zoom, points: stroke)]) {
                        let color = GraphicsContext.Shading.color((k.keep ? Color.good : .danger).opacity(0.6))
                        if k.isTap, let p = k.points.first {
                            ctx.stroke(Path(ellipseIn: CGRect(x: p.x * box.width, y: p.y * box.height, width: 0, height: 0).insetBy(dx: -11 / zoom, dy: -11 / zoom)), with: color, lineWidth: 4 / zoom)
                        } else {
                            var path = Path()
                            path.addLines(k.points.map { CGPoint(x: $0.x * box.width, y: $0.y * box.height) })
                            ctx.stroke(path, with: color, style: StrokeStyle(lineWidth: k.radius * 2 * box.width, lineCap: .round, lineJoin: .round))
                        }
                    }
                }
            }
            .frame(width: w, height: h)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).marks($painting).onChanged { v in
                guard !running, !playing, !pinched else { return }
                stroke.append(.init(x: min(max(v.location.x / w, 0), 1), y: min(max(v.location.y / h, 0), 1)))
            }.onEnded { _ in finishStroke() })
            .whenOver(painting) { finishStroke(); if !pinching { pinched = false } }
            .scaleEffect(zoom).offset(pan)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle()).clipped()
            .simultaneousGesture(MagnifyGesture().marks($pinching).onChanged { v in
                if pinchFrom == nil {
                    pinchFrom = (zoom, pan)
                    pinched = true
                    stroke = []
                    // The first finger may have left a mark before the second one landed.
                    if Date().timeIntervalSince(marked) < 0.4 { undoStroke(); marked = .distantPast }
                }
                let from = pinchFrom ?? (zoom, pan)
                let z: CGFloat = min(max(from.zoom * v.magnification, 1), 8), k: CGFloat = z / from.zoom
                // What lies under the fingers stays under them, and the picture never leaves its frame.
                let x = v.startLocation.x - geo.size.width / 2, y = v.startLocation.y - geo.size.height / 2
                let roomX: CGFloat = max((w * z - geo.size.width) / 2, 0), roomY: CGFloat = max((h * z - geo.size.height) / 2, 0)
                let toX: CGFloat = x - (x - from.pan.width) * k, toY: CGFloat = y - (y - from.pan.height) * k
                zoom = z
                pan = CGSize(width: min(max(toX, -roomX), roomX), height: min(max(toY, -roomY), roomY))
            }.onEnded { _ in pinchFrom = nil })
            .whenOver(pinching) { pinchFrom = nil; if !painting { pinched = false } }
        }
        .accessibilityLabel("Frame \(frame). Tap a subject to select it, or drag to paint.")
        .accessibilityIdentifier("cutout image")
        .overlay(alignment: .topTrailing) {
            if zoom > 1 { Button { zoom = 1; pan = .zero } label: { Label("Reset view", systemImage: "arrow.down.right.and.arrow.up.left") }.buttonStyle(Chip()).padding(Gap.one) }
        }
    }

    private var status: some View {
        VStack(spacing: Gap.half) {
            let done = job.ready.filter(range.contains).count, all = range.count
            Text(message(done, all)).font(.note).multilineTextAlignment(.center).foregroundStyle(failed ? Color.danger : .paper)
            if !job.missed.isEmpty { Text("No subject found in \(job.missed.count) frames. Go to one and drag with Keep to paint it in.").font(.note).multilineTextAlignment(.center).foregroundStyle(Color.sand) }
            Text("Tap a subject to \(keep ? "keep" : "drop") all of it. Drag to paint \(keep ? "parts back in" : "parts away"). Pinch to zoom.").font(.micro).foregroundStyle(Color.muted)
        }.accessibilityIdentifier("cutout status")
    }
    private var failed: Bool { if case .failed = job.state { true } else { false } }
    private func message(_ done: Int, _ all: Int) -> String {
        switch job.state {
        case .running:
            let left = job.perFrame.map { " · " + Exporter.clock($0 * Double(max(all - done, 1))) } ?? ""
            return "Rendering frame \(job.frame - range.lowerBound + 1) of \(all)\(left)"
        case .paused(let f): return "Stopped at frame \(f - range.lowerBound + 1). \(done) of \(all) are kept. Fix this frame, then render from here."
        case .failed(let why): return "Stopped: \(why) Finished frames are kept."
        case .done, .idle: return done == 0 ? "Nothing rendered yet" : done >= all ? "All \(all) frames rendered" : "\(done) of \(all) frames rendered"
        }
    }

    private var frames: some View {
        VStack(spacing: Gap.hair) {
            Canvas { ctx, box in
                let n = Double(range.count)
                ctx.fill(Path(CGRect(origin: .zero, size: box)), with: .color(.raised))
                for f in job.ready where range.contains(f) { ctx.fill(Path(CGRect(x: Double(f - range.lowerBound) / n * box.width, y: 0, width: max(box.width / n, 1) + 0.5, height: box.height)), with: .color(.good)) }
                for m in cut.marks where range.contains(m.frame) { ctx.fill(Path(CGRect(x: Double(m.frame - range.lowerBound) / n * box.width - 1, y: 0, width: 3, height: box.height)), with: .color(.accent)) }
            }.frame(height: 8).clipShape(Capsule()).accessibilityHidden(true)
            HStack {
                IconButton(symbol: playing ? "pause.fill" : "play.fill", label: playing ? "Pause clip" : "Play clip") { playing.toggle() }
                IconButton(symbol: "chevron.left", label: "Previous frame") { playing = false; frame = max(frame - 1, range.lowerBound) }
                Fader(value: Binding(get: { Double(frame) }, set: { playing = false; frame = Int($0.rounded()) }), range: Double(range.lowerBound)...Double(range.upperBound), label: "Frame", step: 1)
                IconButton(symbol: "chevron.right", label: "Next frame") { playing = false; frame = min(frame + 1, range.upperBound) }
            }
        }.disabled(running)
    }

    private var brush: some View {
        HStack(spacing: Gap.one) {
            Button("Keep") { keep = true }.buttonStyle(Chip(on: keep)).fixedSize()
            Button("Remove") { keep = false }.buttonStyle(Chip(on: !keep)).fixedSize()
            Fader(value: $radius, range: 0.005...0.12, label: "Brush size")
            IconButton(symbol: "arrow.uturn.backward", label: "Undo stroke") { undoStroke() }.disabled(strokes.isEmpty)
            IconButton(symbol: "trash", label: "Remove cutout") { confirmClear = true }.disabled(layer.cutout == nil)
        }.disabled(running)
    }

    private var edge: some View {
        VStack(spacing: 0) {
            slider("Soften", cut.feather, 0...20) { v in change("feather") { $0.feather = v } }
            slider("Grow", cut.grow, -20...20) { v in change("grow") { $0.grow = v } }
        }
    }
    private func slider(_ t: String, _ v: Double, _ r: ClosedRange<Double>, _ set: @escaping (Double) -> Void) -> some View {
        HStack { Text(t).font(.label).frame(width: 60, alignment: .leading); Fader(value: Binding(get: { v }, set: set), range: r, label: t); Text(String(format: "%.1f", v)).font(.label).frame(width: 40) }
    }

    private func change(_ tag: String? = nil, _ body: (inout Cutout) -> Void) {
        var c = cut
        body(&c)
        model.editLayer(tag.map { "cut" + $0 }) { $0.cutout = c }
    }

    private func finishStroke() {
        guard !stroke.isEmpty, !running else { stroke = []; return }
        let s = Cutout.Stroke(keep: keep, radius: radius / zoom, points: stroke).settled(zoom: zoom)   // the brush stays as wide as it looks
        stroke = []
        marked = Date()
        change { c in
            if let i = c.marks.firstIndex(where: { $0.frame == frame }) { c.marks[i].strokes.append(s) }
            else { c.marks = (c.marks + [.init(frame: frame, strokes: [s])]).sorted { $0.frame < $1.frame } }
        }
    }

    private func undoStroke() {
        change { c in
            guard let i = c.marks.firstIndex(where: { $0.frame == frame }) else { return }
            c.marks[i].strokes.removeLast()
            if c.marks[i].strokes.isEmpty { c.marks.remove(at: i) }
        }
    }

    private func start(_ d: CutoutJob.Direction) {
        playing = false
        if layer.cutout == nil { change { _ in } }
        heading = d
        job.render(layer, from: frame, d)
    }

    private func clear() {
        let id = cut.id
        let shared = model.project.layers.contains { $0.id != layer.id && $0.cutout?.id == id }
        model.editLayer { $0.cutout = nil }
        // Undo can bring the cutout back, so its frames stay until the next launch tidies up.
        if !shared { job.show(layer) }
    }

    /// Plays the clip with the frames that are rendered so far, from this frame or again from the start.
    private func play() async {
        guard let name = layer.media else { playing = false; return }
        let l = layer, fps = l.mediaFPS, range = range, asset = AVURLAsset(url: Files.media(name)), from = frame >= range.upperBound ? range.lowerBound : frame
        do {
            let look = try await AVMutableVideoComposition.videoComposition(with: asset, applyingCIFiltersWithHandler: { r in
                r.finish(with: Self.shown(r.sourceImage, l, Int(r.compositionTime.seconds * fps + 0.25)), context: Renderer.shared.context)
            })
            let full = look.renderSize, s = min(1000 / full.width, 1)
            look.renderSize = CGSize(width: (full.width * s).rounded(), height: (full.height * s).rounded())
            let item = AVPlayerItem(asset: asset)
            item.videoComposition = look
            item.forwardPlaybackEndTime = cm(Double(range.upperBound + 1) / fps)
            player.replaceCurrentItem(with: item)
            await player.seek(to: cm(Double(from) / fps), toleranceBefore: .zero, toleranceAfter: .zero)
            if !Task.isCancelled { player.play() }
            while !Task.isCancelled, player.timeControlStatus != .paused {
                if let e = item.error { throw e }
                frame = min(max(Int(player.currentTime().seconds * fps + 0.25), range.lowerBound), range.upperBound)
                try await Task.sleep(for: .milliseconds(40))
            }
        } catch { if !(error is CancellationError), !Task.isCancelled { model.message = error.localizedDescription } }
        player.pause()
        if !Task.isCancelled { playing = false }
    }

    private func load() async {
        guard let name = layer.media else { return }
        let l = layer, f = frame
        do {
            let source: CIImage
            if l.kind == .image {
                guard let i = CIImage(contentsOf: Files.media(name), options: [.applyOrientationProperty: true]) else { return }
                source = i
            } else {
                source = CIImage(cgImage: try await EditorModel.still(name, (Double(f) + 0.25) / l.mediaFPS))
            }
            guard !Task.isCancelled else { return }
            picture = await Task.detached { Self.show(source, l, f) }.value
            size = source.extent.size
        } catch { if !(error is CancellationError), !Task.isCancelled { model.message = error.localizedDescription } }
    }

    /// The subject at full brightness, everything the cutout drops dimmed.
    nonisolated private static func show(_ source: CIImage, _ l: Layer, _ frame: Int) -> UIImage? {
        let out = shown(source, l, frame)
        return Renderer.shared.context.createCGImage(out, from: out.extent).map(UIImage.init)
    }
    nonisolated private static func shown(_ source: CIImage, _ l: Layer, _ frame: Int) -> CIImage {
        let s = min(1000 / source.extent.width, 1), image = source.transformed(by: CGAffineTransform(scaleX: s, y: s))
        var out = image
        if let c = l.cutout, let m = MatteStore(c.id).load(frame) {
            let mask = m.transformed(by: CGAffineTransform(scaleX: image.extent.width / m.extent.width, y: image.extent.height / m.extent.height))
            let dim = image.applyingFilter("CIColorControls", parameters: ["inputSaturation": 0.1]).applyingFilter("CIExposureAdjust", parameters: ["inputEV": -2.2])
            out = image.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: dim, kCIInputMaskImageKey: mask])
        }
        return out.cropped(to: image.extent)
    }
}

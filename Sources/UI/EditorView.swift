import AVFoundation
import SwiftUI

/// Arranges the shared panels the way the project's workspace asks for.
struct EditorView: View {
    @State var model: EditorModel
    var drive: DriveSync
    var close: () -> Void
    @State private var sheet: Sheet?
    @State private var dock = Dock.inspector
    @State private var open = false          // tool panel over the timeline in tool-bar workspaces
    @Environment(\.scenePhase) private var phase

    enum Sheet: String, Identifiable { case layout, export, project; var id: String { rawValue } }
    enum Dock: String { case inspector = "Inspector", graph = "Graph", nodes = "Nodes" }

    private var work: Workspace { model.project.layout }
    private var docks: [Dock] { (work.inspector ? [.inspector] : []) + (work.graph ? [.graph] : []) + (work.nodes ? [.nodes] : []) }

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                top
                if geo.size.width > geo.size.height {
                    HStack(spacing: 0) {
                        VStack(spacing: 0) { Preview(model: model); transport; timeline }
                        VStack(spacing: 0) { side; if !work.inspector { tools } }.frame(width: min(max(geo.size.width * 0.4, 320), 460))
                    }
                } else {
                    Preview(model: model)
                    transport
                    if work.quickBar { quickBar }
                    if open && !work.inspector {
                        panel.frame(height: geo.size.height * 0.34)
                    } else {
                        timeline.frame(height: geo.size.height * (docks.isEmpty ? 0.3 : 0.18))
                        if !docks.isEmpty { dockView.frame(height: geo.size.height * 0.3) }
                    }
                    if !work.inspector { tools }
                }
            }
        }
        .background(Color.ink.ignoresSafeArea())
        .foregroundStyle(.white)
        .overlay(alignment: .top) { notice }
        .sheet(item: $sheet) { s in
            Group {
                switch s {
                case .layout: LayoutSheet(model: model)
                case .export: ExportSheet(project: model.project) { Task { await model.saveFrame() } }
                case .project: ProjectSheet(model: model)
                }
            }.presentationDetents([.medium, .large]).preferredColorScheme(.dark)
        }
        .onAppear { drive.editing = model.project.id }
        .onDisappear { drive.editing = nil }
        .onChange(of: phase) { _, p in if p != .active { model.pause(); model.saveNow() } }
    }

    private var top: some View {
        HStack(spacing: 2) {
            IconButton(symbol: "chevron.left", label: "Close project") { model.close(); close() }
            Text(model.project.name).font(.headline).lineLimit(1)
            Spacer()
            IconButton(symbol: "arrow.uturn.backward", label: "Undo") { model.undo() }.disabled(model.undoStack.isEmpty).opacity(model.undoStack.isEmpty ? 0.35 : 1)
            IconButton(symbol: "arrow.uturn.forward", label: "Redo") { model.redo() }.disabled(model.redoStack.isEmpty).opacity(model.redoStack.isEmpty ? 0.35 : 1)
            IconButton(symbol: "rectangle.3.group", label: "Workspace") { sheet = .layout }
            IconButton(symbol: "slider.horizontal.3", label: "Project settings") { sheet = .project }
            Button("Export") { model.pause(); sheet = .export }.buttonStyle(Chip(on: true)).accessibilityIdentifier("Export")
        }.padding(.horizontal, 8).padding(.vertical, 4)
    }

    private var transport: some View {
        HStack(spacing: 0) {
            Text(clock(model.time, model.project.fps)).font(.footnote.monospacedDigit()).frame(width: 72, alignment: .leading).accessibilityIdentifier("time")
            Spacer()
            IconButton(symbol: "backward.end", label: "Go to start") { model.scrub(0) }
            IconButton(symbol: "backward.frame", label: "Back one frame") { model.step(-1) }
            IconButton(symbol: model.playing ? "pause.fill" : "play.fill", label: model.playing ? "Pause" : "Play") { model.toggle() }
            IconButton(symbol: "forward.frame", label: "Forward one frame") { model.step(1) }
            IconButton(symbol: "mappin.and.ellipse", label: "Beat marker") { model.toggleBeat() }
            Spacer()
            IconButton(symbol: "scissors", label: "Split at playhead") { model.split() }.disabled(model.layer == nil).opacity(model.layer == nil ? 0.35 : 1)
            if work.inspector {   // the other layouts have Add in the bottom bar
                Button { model.panel = .add; dock = .inspector } label: {
                    Image(systemName: "plus").font(.headline.weight(.bold)).foregroundStyle(Color.ink).frame(width: 44, height: 34).background(Color.coral, in: Capsule()).contentShape(Rectangle())
                }.accessibilityLabel("Add layer").accessibilityIdentifier("Add layer")
            }
        }.padding(.horizontal, 12).background(Color.panel)
    }

    private var timeline: some View {
        EditorTimeline(model: model, style: work.timeline)
    }

    private var panel: some View {
        VStack(spacing: 0) {
            HStack { Text(model.panel.rawValue).font(.subheadline.weight(.semibold)); Spacer(); IconButton(symbol: "chevron.down", label: "Close panel") { open = false } }.padding(.horizontal, 12).background(Color.panel)
            PanelView(model: model)
        }
    }

    @ViewBuilder private var side: some View { if open || docks.isEmpty { panel } else { dockView } }

    private var dockView: some View {
        let shown = docks.contains(dock) ? dock : docks[0]
        return VStack(spacing: 0) {
            if docks.count > 1 {
                HStack { ForEach(docks, id: \.self) { d in Button(d.rawValue) { dock = d }.buttonStyle(Chip(on: d == shown)) }; Spacer() }.padding(8).background(Color.panel)
            }
            switch shown {
            case .inspector:
                VStack(spacing: 0) {
                    if model.layer != nil, model.panel != .tools {
                        HStack { IconButton(symbol: "square.grid.2x2", label: "All tools") { model.panel = .tools }; Text(model.panel.rawValue).font(.subheadline.weight(.semibold)); Spacer() }.padding(.horizontal, 8).background(Color.panel)
                    }
                    PanelView(model: model)
                }
            case .graph: GraphPanel(model: model)
            case .nodes: NodePanel(model: model)
            }
        }
    }

    private var tools: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                ForEach(Panel.allCases.filter { $0 != .tools && $0.fits(model.layer) }) { p in
                    let on = model.panel == p && (open || work.inspector)
                    Button {
                        if work.inspector { model.panel = p; dock = .inspector } else { open = !(open && model.panel == p); model.panel = p }
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: p.symbol).font(.system(size: 18))
                            if work.tools || work.inspector { Text(p.rawValue).font(.system(size: 10, weight: .medium)) }
                        }.frame(minWidth: 58, minHeight: work.tools || work.inspector ? 50 : 42).contentShape(Rectangle())
                    }.foregroundStyle(on ? Color.coral : .white).accessibilityLabel(p.rawValue).accessibilityIdentifier("tool-\(p.rawValue)")
                }
            }.padding(.horizontal, 8)
        }.background(Color.panel.ignoresSafeArea(edges: .bottom))
    }

    private var quickBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                Button { model.rigAll() } label: { Label("Camera rig", systemImage: "scope") }.buttonStyle(Chip())
                Button { Task { await model.findBeats() } } label: { Label("Beats", systemImage: "metronome") }.buttonStyle(Chip())
                Button { model.cutToBeats() } label: { Label("Cut to beats", systemImage: "scissors") }.buttonStyle(Chip()).disabled(model.layer == nil)
                ForEach(Presets.builtIn + Presets.shared.looks) { k in Button(k.name) { model.editLayer { $0.apply(k) } }.buttonStyle(Chip()).disabled(model.layer?.isVisual != true) }
            }.padding(.horizontal, 10).padding(.vertical, 6)
        }.background(Color.panel)
    }

    @ViewBuilder private var notice: some View {
        if let text = model.busy ?? model.message {
            HStack { if model.busy != nil { ProgressView().tint(.ink) }; Text(text).font(.footnote.weight(.medium)) }
                .foregroundStyle(Color.ink).padding(12).background(Color.sand, in: RoundedRectangle(cornerRadius: 12)).padding(.top, 52).padding(.horizontal, 20)
                .onTapGesture { model.message = nil }
                .task(id: text) { guard model.busy == nil else { return }; try? await Task.sleep(for: .seconds(4)); if !Task.isCancelled, model.message == text { model.message = nil } }
                .accessibilityIdentifier("notice")
        }
    }
}

/// The picture, with direct dragging of the selected layer and its own zoom.
struct Preview: View {
    var model: EditorModel
    @State private var zoom = 1.0
    @State private var pan = CGSize.zero
    @State private var from: (x: Double, y: Double, scale: Double)?
    @State private var zoomFrom: Double?
    @State private var panFrom: CGSize?

    var body: some View {
        GeometryReader { geo in
            let c = model.project.canvas, s = min(geo.size.width / c.width, geo.size.height / c.height), size = CGSize(width: c.width * s, height: c.height * s)
            ZStack {
                PlayerSurface(player: model.player).accessibilityIdentifier("preview")
                if let l = model.layer, l.kind != .audio, l.kind != .adjustment { outline(l, s, size) }
            }
            .frame(width: size.width, height: size.height)
            .scaleEffect(zoom).offset(pan)
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .onTapGesture { p in pick(p, geo.size, s) }
            .gesture(DragGesture(minimumDistance: 5).onChanged { v in
                if let l = model.layer, l.kind != .audio, l.kind != .adjustment {
                    if from == nil { from = (model.value(.prop(.x)), model.value(.prop(.y)), 0) }
                    let d = unparent(l, CGSize(width: v.translation.width / s / zoom, height: v.translation.height / s / zoom))
                    move(from!.x + d.width, from!.y + d.height)
                } else {
                    if panFrom == nil { panFrom = pan }
                    pan = CGSize(width: panFrom!.width + v.translation.width, height: panFrom!.height + v.translation.height)
                }
            }.onEnded { _ in from = nil; panFrom = nil })
            .simultaneousGesture(MagnifyGesture().onChanged { v in
                if zoomFrom == nil { zoomFrom = zoom }
                zoom = min(max(zoomFrom! * v.magnification, 0.3), 8)
            }.onEnded { _ in zoomFrom = nil })
            .overlay(alignment: .topTrailing) {
                if zoom != 1 || pan != .zero { Button { zoom = 1; pan = .zero } label: { Label("Reset view", systemImage: "arrow.down.right.and.arrow.up.left") }.buttonStyle(Chip()).padding(8) }
            }
            .overlay(alignment: .topLeading) { if model.loading { ProgressView().padding(10) } }
        }
        .clipped()
        .frame(minHeight: 120)
    }

    private func move(_ x: Double, _ y: Double) {
        let t = model.local, tol = model.tolerance
        // Settle on the centre lines when close to them.
        let nx = abs(x) < 12 ? 0 : x, ny = abs(y) < 12 ? 0 : y
        model.editLayer("move") { l in l[.x].set(nx, at: t, tolerance: tol); l[.y].set(ny, at: t, tolerance: tol) }
    }

    /// Finger movement in the space of the layer's parent.
    private func unparent(_ l: Layer, _ d: CGSize) -> CGSize {
        guard let p = l.parent.flatMap({ model.project[$0] }) else { return d }
        let m = Renderer.matrix(p, model.time, model.project)
        guard abs(m.a * m.d - m.b * m.c) > 1e-9 else { return d }
        return d.applying(m.inverted())
    }

    private func box(_ l: Layer) -> CGSize {
        switch l.kind {
        case .text:
            let lines = l.text.split(separator: "\n", omittingEmptySubsequences: false)
            return CGSize(width: Double(max(lines.map(\.count).max() ?? 1, 2)) * l.size * 0.62, height: Double(max(lines.count, 1)) * l.size * 1.25)
        case .shape: return CGSize(width: l.size * 2, height: l.size * 2)
        case .null: return CGSize(width: 120, height: 120)
        default: return model.project.canvas
        }
    }

    private func outline(_ l: Layer, _ s: Double, _ size: CGSize) -> some View {
        let b = box(l), m = Renderer.matrix(l, model.time, model.project)
        let corners = [(-0.5, -0.5), (0.5, -0.5), (0.5, 0.5), (-0.5, 0.5)].map { c -> CGPoint in
            let p = CGPoint(x: c.0 * b.width, y: c.1 * b.height).applying(m)
            return CGPoint(x: p.x * s + size.width / 2, y: p.y * s + size.height / 2)
        }
        return Path { $0.addLines(corners); $0.closeSubpath() }.stroke(Color.coral, style: StrokeStyle(lineWidth: 1.5 / zoom, dash: l.kind == .null ? [5, 4] : [])).allowsHitTesting(false)
    }

    private func pick(_ at: CGPoint, _ area: CGSize, _ s: Double) {
        let p = CGPoint(x: (at.x - area.width / 2 - pan.width) / zoom / s, y: (at.y - area.height / 2 - pan.height) / zoom / s)
        let hit = model.project.layers.last { l in
            guard l.isVisual, l.kind != .adjustment, !l.hidden, !l.locked, l.group == nil, model.time >= l.start, model.time < l.end else { return false }
            let m = Renderer.matrix(l, model.time, model.project), b = box(l)
            guard abs(m.a * m.d - m.b * m.c) > 1e-9 else { return false }
            let q = p.applying(m.inverted())
            return abs(q.x) <= b.width / 2 && abs(q.y) <= b.height / 2
        }
        model.selection = hit?.id
    }
}

private extension CGSize {
    /// Direction only: rotation and scale without the offset.
    func applying(_ m: CGAffineTransform) -> CGSize { CGSize(width: width * m.a + height * m.c, height: width * m.b + height * m.d) }
}

struct PlayerSurface: UIViewRepresentable {
    var player: AVPlayer
    final class Surface: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var video: AVPlayerLayer { layer as! AVPlayerLayer }
    }
    func makeUIView(context: Context) -> Surface { let v = Surface(); v.video.player = player; v.video.videoGravity = .resizeAspect; v.backgroundColor = .black; return v }
    func updateUIView(_ v: Surface, context: Context) { v.video.player = player }
}

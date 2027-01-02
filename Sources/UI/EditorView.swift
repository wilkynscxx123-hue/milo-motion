import AVFoundation
import SwiftUI

/// Arranges the shared panels the way the project's workspace asks for.
struct EditorView: View {
    @State var model: EditorModel
    var drive: DriveSync
    var stage: Namespace.ID
    var from: String   // the home picture this grew out of
    var close: () -> Void
    @State private var sheet: Sheet?
    @State private var dock = Dock.inspector
    @State private var open = false          // a panel lies over the timeline. In Layer Stack and Node Lab it is the menu with things to add
    @State private var full = false          // nothing but the picture and its controls
    @State private var grid = false
    @State private var canvas = false        // Node Lab shows its effects as nodes
    @State private var fit = 0
    @State private var whole = CGSize.zero   // the space without a keyboard, so typing never turns the layout
    @Namespace private var tool
    @Environment(\.scenePhase) private var phase

    enum Sheet: String, Identifiable { case layout, export, project; var id: String { rawValue } }
    enum Dock: String { case inspector = "Inspector", graph = "Graph", nodes = "Nodes" }

    private var work: Workspace { model.project.layout }
    private var docks: [Dock] { (work.inspector ? [.inspector] : []) + (work.graph ? [.graph] : []) + (work.nodes ? [.nodes] : []) }

    /// Four workspaces have bars, rows and tools of their own, in Stack, Cut, Beat and Lab.swift. Everything that is mixed by hand is put together here.
    private enum Face { case mixed, stack, cut, beat, lab }
    private var face: Face {
        switch work.mode {
        case .quick: .cut
        case .layers: docks == [.inspector] ? .stack : .mixed
        case .beat: .beat
        case .nodes: .lab
        case .hybrid: .mixed
        }
    }
    private var stack: Bool { face == .stack }
    private var adding: Bool { stack && open && model.layer == nil }
    private func leave() {
        #if DEBUG
        NSLog("DEMO close tapped")
        #endif
        Desk.shared.white = false
        model.close(); close()
    }

    var body: some View {
        GeometryReader { geo in
            let same = whole.width == geo.size.width, wide = geo.size.width > (same ? whole.height : geo.size.height), typing = same && whole.height - geo.size.height > 120
            VStack(spacing: 0) {
                if !full { header.arrive(1) }
                // The picture stays the same view when the device turns: a fresh one could miss the frame it should show.
                (wide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))) {
                    VStack(spacing: 0) {
                        picture.overlay { if stack { StackOverlay(model: model) } else if face == .beat { BeatOverlay(model: model, grid: grid) } }
                        if wide || !typing || face == .mixed { controls.arrive(2) }
                        if wide, !full { timeline.arrive(3) }
                    }
                    if !full {
                        switch face {
                        case .mixed: mixedBelow(geo.size, wide: wide, typing: typing)
                        case .stack: stackBelow(geo.size, wide: wide, typing: typing)
                        case .cut: cutBelow(geo.size, wide: wide, typing: typing)
                        case .beat: beatBelow(geo.size, wide: wide, typing: typing)
                        case .lab: labBelow(geo.size, wide: wide, typing: typing)
                        }
                    }
                }
            }
        }
        .background { GeometryReader { g in Color.clear.onChange(of: g.size, initial: true) { whole = $1 } }.ignoresSafeArea(.keyboard) }
        .background(Color.ink.ignoresSafeArea())
        .foregroundStyle(Color.paper)
        .overlay(alignment: .top) { Notice(model: model) }
        .sheet(item: $sheet) { s in
            Group {
                switch s {
                case .layout: LayoutSheet(model: model)
                case .export: ExportSheet(project: model.project) { Task { await model.saveFrame() } }
                case .project: ProjectSheet(model: model)
                }
            }.presentationDetents([.medium, .large]).preferredColorScheme(Desk.shared.scheme)
        }
        .fullScreenCover(isPresented: $model.cutting) { CutoutScreen(model: model) }
        .onChange(of: work.mode) { open = false; full = false; canvas = false; model.curving = false; if face != .mixed { model.selection = nil } }   // each one begins with all its rows
        .onChange(of: face == .beat, initial: true) { Desk.shared.white = $1 }
        .onChange(of: model.selection) { _, now in
            // A new title or shape opens its own settings. Anything else that was added or chosen shows the bar with its tools.
            if stack || (face == .cut || face == .beat) && (now == nil || model.panel == .tools || model.panel == .add) { open = false; model.curving = false }
        }
        .onAppear { drive.editing = model.project.id }
        .onDisappear { drive.editing = nil; Desk.shared.white = false }
        .onChange(of: phase) { _, p in if p != .active { model.pause(); model.saveNow() } }
    }

    private var picture: some View { Preview(model: model, poster: Thumbs.shared.image(model.project.id)).matchedGeometryEffect(id: from, in: stage) }

    @ViewBuilder private var header: some View {
        switch face {
        case .mixed: top
        case .stack: StackTop(model: model, sheet: { sheet = $0 }) { leave() }
        case .cut: CutTop(model: model, sheet: { sheet = $0 }) { leave() }
        case .beat: BeatTop(model: model, sheet: { sheet = $0 }) { leave() }
        case .lab: EmptyView()
        }
    }

    @ViewBuilder private var controls: some View {
        switch face {
        case .mixed: transport
        case .stack: StackControls(model: model) { fit += 1 }
        case .cut: CutControls(model: model, full: $full) { fit += 1 }
        case .beat: BeatControls(model: model, full: $full, grid: $grid) { fit += 1 }
        case .lab: LabBar(model: model, nodes: $canvas, sheet: { sheet = $0 }) { fit += 1 }
        }
    }

    private var top: some View {
        HStack(spacing: 0) {
            Button { leave() } label: {
                HStack(spacing: Gap.half) { Image(systemName: "chevron.left").font(.icon(16)); Text(model.project.name).font(.strong).lineLimit(1) }.frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(Press()).accessibilityLabel("Close project").accessibilityIdentifier("Close project")
            Spacer(minLength: 8)
            IconButton(symbol: "arrow.uturn.backward", label: "Undo", width: 38) { model.undo() }.disabled(model.undoStack.isEmpty).opacity(model.undoStack.isEmpty ? 0.35 : 1)
            IconButton(symbol: "arrow.uturn.forward", label: "Redo", width: 38) { model.redo() }.disabled(model.redoStack.isEmpty).opacity(model.redoStack.isEmpty ? 0.35 : 1)
            IconButton(symbol: "rectangle.3.group", label: "Workspace", width: 38) { sheet = .layout }
            IconButton(symbol: "slider.horizontal.3", label: "Project settings", width: 38) { sheet = .project }
            Button { model.pause(); sheet = .export } label: {
                Text("Export").font(.section).foregroundStyle(Color.ink).padding(.horizontal, Gap.two).frame(height: 32).background(Color.accent, in: RoundedRectangle(cornerRadius: Round.control)).frame(minHeight: 44).contentShape(Rectangle())
            }.padding(.leading, Gap.one).buttonStyle(Press()).accessibilityIdentifier("Export")
        }.padding(.horizontal, Gap.two).frame(height: 48)
    }

    private var transport: some View {
        let l = model.layer, canKey = l.map { Panel.move.fits($0) || model.param != .prop(.x) } ?? false
        let onKey = l?[model.param]?.keyIndex(at: model.local, tolerance: model.tolerance) != nil
        return HStack(spacing: 0) {
            Text(clock(model.time, model.project.fps)).font(.label).lineLimit(1).frame(minWidth: 56, alignment: .leading).accessibilityIdentifier("time")
            Spacer(minLength: 0)
            IconButton(symbol: "backward.end", label: "Go to start") { model.scrub(0) }
            IconButton(symbol: "backward.frame", label: "Back one frame") { model.step(-1) }
            IconButton(symbol: model.playing ? "pause.fill" : "play.fill", label: model.playing ? "Pause" : "Play") { model.toggle() }
            IconButton(symbol: "forward.frame", label: "Forward one frame") { model.step(1) }
            Spacer(minLength: 0)
            IconButton(symbol: onKey ? "diamond.fill" : "diamond", label: "Keyframe", on: onKey, width: 32) { model.toggleKey(model.param) }.disabled(!canKey).opacity(canKey ? 1 : 0.35)
            IconButton(symbol: "metronome", label: "Beat marker", width: 32) { model.toggleBeat() }
            IconButton(symbol: "scissors", label: "Split at playhead", width: 32) { model.split() }.disabled(l == nil).opacity(l == nil ? 0.35 : 1)
            IconButton(symbol: "arrow.left.and.right.square", label: "Fit timeline", width: 32) { fit += 1 }
        }.padding(.horizontal, Gap.one).frame(height: 44).background(Color.panel, ignoresSafeAreaEdges: []).hairline(.top)
    }

    private var timeline: some View {
        let looks: [Face: EditorTimeline.Look] = [.stack: .stack, .cut: .cut, .beat: .beat, .lab: .lab]
        return EditorTimeline(model: model, style: work.timeline, look: looks[face] ?? .rows, fit: fit, room: stack && model.layer == nil ? 72 : 0, reveal: { open = !stack && (face != .lab || model.layer == nil) }) { model.selection = nil; open = false }
            .overlay(alignment: .bottomTrailing) { if stack, !open, model.layer == nil { plus } }
    }

    private var plus: some View {
        Button { Motion.run(Motion.slide) { open = true } } label: {
            Image(systemName: "plus").font(.system(size: 24, weight: .medium)).foregroundStyle(Color.plus).frame(width: 52, height: 52)
                .background(Color.black, in: Circle()).overlay { Circle().strokeBorder(Color.plus, lineWidth: 2) }.shadow(color: .black.opacity(0.4), radius: 6, y: 3).contentShape(Circle())
        }.buttonStyle(Press()).padding(10).accessibilityLabel("Add").accessibilityIdentifier("open menu")
    }

    /// Panels that were mixed by hand, and the bar with names.
    @ViewBuilder private func mixedBelow(_ size: CGSize, wide: Bool, typing: Bool) -> some View {
        // With nothing selected the panel only offers a row of things to add, so the timeline gets the rest.
        let panel = docks == [.inspector] && model.layer == nil ? max(size.height * 0.18, 136) : size.height * 0.26
        // Wide pictures leave bars in portrait. A strip of the timeline takes that room, so keyframes stay in reach while a tool is open.
        let strip: CGFloat = 78, bars: CGFloat = work.quickBar ? 216 : 166, tall: CGFloat = size.width * model.project.canvas.height / model.project.canvas.width
        let spare: CGFloat = size.height * 0.66 - bars - tall
        let lower = docks.isEmpty ? size.height * 0.34 + (spare >= strip ? min(spare, 120) : 0) : size.height * 0.48
        let using = open && !work.inspector, peek = !docks.isEmpty || spare >= strip ? strip : 0
        if wide {
            VStack(spacing: 0) {
                if work.quickBar { quickBar.arrive(3) }
                side.arrive(3)
                if !work.inspector, !typing { tools(fixed: docks.isEmpty).arrive(4) }
            }.frame(width: min(max(size.width * 0.4, 320), 460))
        } else {
            VStack(spacing: 0) {
                if work.quickBar, !typing { quickBar.arrive(3) }
                // Together always as tall, so the picture never jumps.
                if !typing, !using || peek > 0 { timeline.frame(height: using ? peek : docks.isEmpty ? lower : lower - panel).arrive(3) }
                if using { self.panel().frame(height: typing ? 150 : lower - peek) }
                else if !docks.isEmpty { dockView.frame(height: typing ? 170 : panel).arrive(4) }
                if !work.inspector, !typing { tools().arrive(4) }
            }
        }
    }

    /// The film keeps its row while a panel is open, and the bar gives way to it.
    @ViewBuilder private func cutBelow(_ size: CGSize, wide: Bool, typing: Bool) -> some View {
        let bar = CutBar(model: model, sheet: { sheet = $0 }, show: { model.panel = $0; open = true }, add: { model.source = $0; model.panel = .add; open = true })
        if wide {
            VStack(spacing: 0) { cutPanel(fixed: true); if !typing { bar } }.frame(width: min(max(size.width * 0.4, 320), 460))
        } else {
            VStack(spacing: 0) {
                if !typing { timeline.frame(height: open ? 92 : nil).arrive(3) }
                if open { cutPanel() } else if !typing { bar.arrive(4) }
            }.frame(height: typing ? (open ? 210 : 0) : max(size.height * 0.43, 300)).clipped()
        }
    }

    private func cutPanel(fixed: Bool = false) -> some View {
        VStack(spacing: 0) {
            ZStack {
                if model.panel == .add { SourceTabs(model: model).padding(.leading, Gap.two).padding(.trailing, 52) }
                else { Text(CutBar.names[model.panel] ?? model.panel.rawValue).font(.section) }
                if !fixed { HStack { Spacer(); IconButton(symbol: "checkmark", label: "Close panel", width: 52) { open = false } } }
            }.frame(maxWidth: .infinity).frame(height: 44).background(Color.panel).hairline(.top)
            PanelView(model: model, tabs: false)
        }
    }

    @ViewBuilder private func beatBelow(_ size: CGSize, wide: Bool, typing: Bool) -> some View {
        let all = max(size.height * 0.48, 330)
        if wide { BeatTools(model: model, open: $open).frame(width: min(max(size.width * 0.4, 320), 440)) } else {
            VStack(spacing: 0) {
                if !typing { timeline.frame(height: max(all * 0.4, 130)).arrive(3) }
                BeatTools(model: model, open: $open).arrive(4)
            }.frame(height: typing ? (open ? 200 : 0) : all).clipped()
        }
    }

    @ViewBuilder private func labBelow(_ size: CGSize, wide: Bool, typing: Bool) -> some View {
        let all = LabBelow(model: model, nodes: $canvas, adding: $open, wide: wide, typing: typing, sheet: { sheet = $0 }, leave: { leave() }) { timeline }
        if wide { all.frame(width: min(max(size.width * 0.42, 320), 460)) } else { all.frame(height: typing ? 200 : max(size.height * 0.53, 380)).clipped() }
    }

    /// Everything below the controls. Its height never changes, so neither does the picture.
    @ViewBuilder private func stackBelow(_ size: CGSize, wide: Bool, typing: Bool) -> some View {
        let all = max(size.height * 0.367, 272), tools = min(max(200, all * 0.6), 280)
        if wide {
            if model.layer != nil { StackTools(model: model).frame(width: min(max(size.width * 0.4, 320), 420)) }
            else if adding { StackAdd(model: model) { open = false }.frame(width: min(max(size.width * 0.44, 340), 420)) }
        } else {
            // The tools stay the same view while the keyboard is up, or the box being typed in would lose it again.
            VStack(spacing: 0) {
                if !typing { timeline.arrive(3) }
                if model.layer != nil { StackTools(model: model).frame(height: typing ? 170 : tools) }
            }.frame(height: !typing ? all : model.layer == nil ? 0 : 170).clipped()
                .overlay(alignment: .bottom) { if adding, !typing { StackAdd(model: model) { Motion.run(Motion.slide) { open = false } }.frame(height: all - 36).transition(.move(edge: .bottom)) } }
        }
    }

    /// `fixed` when nothing else could take its place, so there is nothing to close.
    private func panel(fixed: Bool = false) -> some View {
        VStack(spacing: 0) {
            HStack { if model.panel == .add { SourceTabs(model: model) } else { Text(model.panel.rawValue).font(.section); Spacer() }; if !fixed { IconButton(symbol: "chevron.down", label: "Close panel") { open = false } } }.frame(minHeight: 44).padding(.horizontal, Gap.two).background(Color.panel)
            PanelView(model: model, tabs: false)
        }
    }

    @ViewBuilder private var side: some View { if open || docks.isEmpty { panel(fixed: docks.isEmpty) } else { dockView } }

    private var dockView: some View {
        let shown = docks.contains(dock) ? dock : docks[0]
        return VStack(spacing: 0) {
            if docks.count > 1 {
                HStack { Tabs(items: docks, selection: Binding(get: { shown }, set: { dock = $0 })) { $0.rawValue }; Spacer() }.padding(.horizontal, Gap.two).background(Color.panel).hairline(.bottom)
            }
            switch shown {
            case .inspector:
                VStack(spacing: 0) {
                    let deep = model.layer != nil && model.panel != .tools   // one step in from the tools
                    if deep {
                        HStack { IconButton(symbol: "square.grid.2x2", label: "All tools") { model.panel = .tools }; if model.panel == .add { SourceTabs(model: model) } else { Text(model.panel.rawValue).font(.section); Spacer() }; if model.panel != .add { Button { model.panel = .add } label: { Label("Add", systemImage: "plus") }.buttonStyle(Chip(height: 30)).accessibilityLabel("Add layer").accessibilityIdentifier("Add layer") } }.frame(minHeight: 44).padding(.leading, Gap.one).padding(.trailing, Gap.one).background(Color.panel)
                    }
                    PanelView(model: model, tabs: model.layer == nil)
                }
            case .graph: GraphPanel(model: model)
            case .nodes: NodePanel(model: model)
            }
        }
    }

    /// Add stays put on the left; the tools for the selected layer scroll beside it.
    private func tools(fixed: Bool = false) -> some View {
        let named = work.tools, open = self.open || fixed
        return HStack(spacing: Gap.one) {
            if model.layer != nil { Button { choose(.add, fixed) } label: { Tile(title: "Add", symbol: "plus", color: .accent, on: open && model.panel == .add, named: named, slide: tool).frame(width: 60) }.buttonStyle(Press()).accessibilityLabel("Add").accessibilityIdentifier("tool-Add") }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Gap.one) {
                    if model.layer == nil {   // nothing selected, so offer everything that can be added
                        ForEach(Source.allCases, id: \.self) { s in
                            let on = open && model.panel == .add && model.source == s
                            Button { self.open = fixed || !on; model.source = s; model.panel = .add } label: { Tile(title: s.rawValue, symbol: s.symbol, on: on, named: named, slide: tool).frame(width: 64) }.buttonStyle(Press()).accessibilityLabel(s.rawValue).accessibilityIdentifier("tool-\(s.rawValue)")
                        }
                    }
                    if model.canCut { action("AI cutout", "person.crop.rectangle") { model.openCutout() } }
                    ForEach(Panel.bar.filter { $0.fits(model.layer) }) { p in
                        Button { choose(p, fixed) } label: { Tile(title: p.rawValue, symbol: p.symbol, on: open && model.panel == p, named: named, slide: tool).frame(width: 60) }.buttonStyle(Press()).accessibilityLabel(p.rawValue).accessibilityIdentifier("tool-\(p.rawValue)")
                    }
                    if model.layer != nil {
                        action("Split", "square.split.2x1") { model.split() }
                        action("Duplicate", "plus.square.on.square") { model.duplicate() }
                        action("Delete", "trash", .danger) { model.delete() }
                    }
                }.padding(.trailing, Gap.one)
            }
        }.padding(.leading, Gap.one).padding(.vertical, Gap.one).background(Color.panel.ignoresSafeArea(edges: [.bottom, .trailing])).hairline(.top).motion(Motion.slide, value: open ? model.panel.rawValue + model.source.rawValue : "")
    }
    private func choose(_ p: Panel, _ fixed: Bool) { open = fixed || !(open && model.panel == p); model.panel = p }
    private func action(_ title: String, _ symbol: String, _ color: Color = .paper, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Tile(title: title, symbol: symbol, color: color, named: work.tools, slide: tool).frame(width: 60) }.buttonStyle(Press()).accessibilityLabel(title).accessibilityIdentifier("tool-\(title)")
    }

    private var quickBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                Button { model.rigAll() } label: { Label("Camera rig", systemImage: "scope") }.buttonStyle(Chip())
                Button { Task { await model.findBeats() } } label: { Label("Beats", systemImage: "metronome") }.buttonStyle(Chip())
                Button { model.cutToBeats() } label: { Label("Cut to beats", systemImage: "scissors") }.buttonStyle(Chip()).disabled(model.layer == nil)
                ForEach(Presets.builtIn + Presets.shared.looks) { k in Button(k.name) { model.editLayer { $0.apply(k) } }.buttonStyle(Chip()).disabled(model.layer?.isVisual != true) }
            }.padding(.horizontal, Gap.one).padding(.vertical, Gap.one)
        }.background(Color.panel)
    }
}

/// What just happened, or what is going on, in a few words. Every full screen needs its own, or words end up behind it.
struct Notice: View {
    var model: EditorModel
    var body: some View {
        if let text = model.busy ?? model.message {
            HStack { if model.busy != nil { ProgressView().tint(.accent) }; Text(text).font(.label) }
                .foregroundStyle(Color.paper).padding(Gap.two).surface(.pressed, radius: Round.card, line: .lineStrong).padding(.top, Gap.four + Gap.three).arrive().padding(.horizontal, Gap.three)
                .onTapGesture { if model.busy != nil { model.working?.cancel() } else { model.message = nil } }
                .task(id: text) { guard model.busy == nil else { return }; try? await Task.sleep(for: .seconds(4)); if !Task.isCancelled, model.message == text { model.message = nil } }
                .accessibilityIdentifier("notice")
        }
    }
}

/// The picture, with direct dragging of the selected layer and its own zoom.
struct Preview: View {
    var model: EditorModel
    var poster: UIImage?   // stands in until the player has its first frame
    @State private var ready = false
    @State private var zoom = 1.0
    @State private var pan = CGSize.zero
    private enum Hold { case move(x: Double, y: Double), size(scale: Double, turn: Double, pivot: CGPoint), stretch(Prop, from: Double, pivot: CGPoint), spot(UUID, x: Double, y: Double) }
    @State private var hold: Hold?
    @State private var centred = [false, false]   // shows the centre lines while a layer rests on them
    @State private var zoomFrom: Double?
    @State private var pinchFrom: Double?       // the selected layer's size when two fingers landed on it
    @State private var skip = CGSize.zero       // how far the finger went during a pinch, which is not a move
    @State private var panFrom: CGSize?
    @State private var began: CGPoint?          // where the finger of this drag landed
    @State private var letGo: Date?
    @GestureState private var touching = false
    @GestureState private var pinching = false

    var body: some View {
        GeometryReader { geo in
            let c = model.project.canvas, s = min(geo.size.width / c.width, geo.size.height / c.height), size = CGSize(width: c.width * s, height: c.height * s)
            ZStack {
                if !ready, let poster { Image(uiImage: poster).resizable().accessibilityHidden(true) }
                PlayerSurface(player: model.player, model: model) { ready = true }.accessibilityIdentifier("preview")
                Rectangle().strokeBorder(.white.opacity(0.1), lineWidth: 1 / zoom).allowsHitTesting(false)
                if centred[0] { Color.accent.frame(width: 1 / zoom).allowsHitTesting(false) }
                if centred[1] { Color.accent.frame(height: 1 / zoom).allowsHitTesting(false) }
                if let l = held { outline(l, s, size); if let e = Self.spotted(l) { spot(e, l, s, size) } }
            }
            .frame(width: size.width, height: size.height)
            .scaleEffect(zoom).offset(pan)
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .onTapGesture { p in pick(p, geo.size, s) }
            .gesture(DragGesture(minimumDistance: 5).marks($touching).onChanged { v in
                if began != v.startLocation { began = v.startLocation; letGo = nil; hold = nil; panFrom = nil; skip = .zero }
                if pinchFrom != nil { hold = nil; skip = v.translation; return }
                if let l = held {
                    if hold == nil { hold = skip == .zero ? grab(l, v.startLocation, geo.size, s) : .move(x: model.value(.prop(.x)), y: model.value(.prop(.y))) }
                    switch hold! {
                    case .move(let x, let y):
                        let d = unparent(l, CGSize(width: (v.translation.width - skip.width) / s / zoom, height: (v.translation.height - skip.height) / s / zoom))
                        move(x + d.width, y + d.height)
                    case .size(let scale, let turn, let pivot):
                        let new = Self.resized(scale, turn, around: pivot, from: v.startLocation, to: v.location), t = model.local, tol = model.tolerance
                        model.editLayer("resize") { l in l[.scale].set(new.scale, at: t, tolerance: tol); if new.turn != turn || l[.rotation].at(t) != turn { l[.rotation].set(new.turn, at: t, tolerance: tol) } }
                    case .stretch(let side, let from, let pivot):
                        let new = Self.stretched(from, around: pivot, from: v.startLocation, to: v.location), t = model.local, tol = model.tolerance
                        model.editLayer("resize") { $0[side].set(new, at: t, tolerance: tol) }
                    case .spot(let id, let x, let y):
                        let m = Renderer.matrix(l, model.time, model.project), b = picture(l), t = model.local, tol = model.tolerance
                        guard abs(m.a * m.d - m.b * m.c) > 1e-9 else { return }
                        let d = CGSize(width: (v.translation.width - skip.width) / s / zoom, height: (v.translation.height - skip.height) / s / zoom).applying(m.inverted())
                        model.editLayer("spot") { l in
                            l[.effect(id, "X")]?.set(min(max(x + d.width / b.width * 100, 0), 100), at: t, tolerance: tol); l[.effect(id, "Y")]?.set(min(max(y + d.height / b.height * 100, 0), 100), at: t, tolerance: tol)
                        }
                    }
                } else {
                    if panFrom == nil { panFrom = pan }
                    pan = CGSize(width: panFrom!.width + v.translation.width, height: panFrom!.height + v.translation.height)
                }
            }.onEnded { _ in began = nil; hold = nil; panFrom = nil; skip = .zero; centred = [false, false] })
            .whenOver(touching) { letGo = Date(); centred = [false, false] }   // `hold` stays a moment: a second finger ends the drag and still has to take it back
            .sensoryFeedback(.alignment, trigger: centred) { _, now in now.contains(true) }
            .simultaneousGesture(MagnifyGesture().marks($pinching).onChanged { v in
                // Two fingers size the selected layer. With nothing selected they zoom the view.
                if zoomFrom == nil, let l = held, !l.locked {
                    let t = model.local, tol = model.tolerance
                    if pinchFrom == nil {
                        pinchFrom = model.value(.prop(.scale))
                        if let letGo, Date().timeIntervalSince(letGo) > 0.5 { hold = nil }
                        // The first finger may have begun to drag before the second one landed. That is taken back.
                        switch hold {
                        case .move(let x, let y): model.editLayer("resize") { l in l[.x].set(x, at: t, tolerance: tol); l[.y].set(y, at: t, tolerance: tol) }
                        case .size(let scale, let turn, _):
                            pinchFrom = scale
                            if model.value(.prop(.rotation)) != turn { model.editLayer("resize") { $0[.rotation].set(turn, at: t, tolerance: tol) } }
                        case .stretch(let side, let from, _): model.editLayer("resize") { $0[side].set(from, at: t, tolerance: tol) }
                        case .spot, nil: break
                        }
                        hold = nil
                        centred = [false, false]
                    }
                    let size = min(max(pinchFrom! * v.magnification, 1), 2000)
                    model.editLayer("resize") { $0[.scale].set(size, at: t, tolerance: tol) }
                    #if DEBUG
                    NSLog("DEMO pinch %.2f from %.1f to %.1f", v.magnification, pinchFrom!, size)
                    #endif
                    return
                }
                if zoomFrom == nil { zoomFrom = zoom }
                zoom = min(max(zoomFrom! * v.magnification, 0.3), 8)
            }.onEnded { _ in zoomFrom = nil; pinchFrom = nil })
            .whenOver(pinching) { zoomFrom = nil; pinchFrom = nil }
            .overlay(alignment: .topTrailing) {
                if zoom != 1 || pan != .zero { Button { zoom = 1; pan = .zero } label: { Label("Reset view", systemImage: "arrow.down.right.and.arrow.up.left") }.buttonStyle(Chip()).padding(Gap.one) }
            }
            .overlay(alignment: .topLeading) { if model.loading { ProgressView().padding(Gap.one) } }
        }
        .clipped()
        .frame(minHeight: 120)
    }

    /// The selected layer, while it is on screen. Before its start and after its end there is nothing to take hold of.
    private var held: Layer? {
        guard !model.viewing, let l = model.layer, l.kind != .audio, l.kind != .adjustment, model.local > -model.tolerance, model.local < l.duration else { return nil }
        return l
    }

    private func move(_ x: Double, _ y: Double) {
        let t = model.local, tol = model.tolerance
        // Settle on the centre lines when close to them.
        let nx = abs(x) < 12 ? 0 : x, ny = abs(y) < 12 ? 0 : y
        if model.layer?.parent == nil, model.layer?.locked == false { centred = [nx == 0, ny == 0] }
        model.editLayer("move") { l in l[.x].set(nx, at: t, tolerance: tol); l[.y].set(ny, at: t, tolerance: tol) }
    }

    /// Finger movement in the space of the layer's parent.
    private func unparent(_ l: Layer, _ d: CGSize) -> CGSize {
        guard let p = l.parent.flatMap({ model.project[$0] }) else { return d }
        let m = Renderer.matrix(p, model.time, model.project)
        guard abs(m.a * m.d - m.b * m.c) > 1e-9 else { return d }
        return d.applying(m.inverted())
    }

    /// A corner resizes and turns, the middle of a side stretches, anywhere else moves. On small layers the corners give way, so there is always room to move.
    private func grab(_ l: Layer, _ at: CGPoint, _ area: CGSize, _ s: Double) -> Hold {
        let m = Renderer.matrix(l, model.time, model.project), t = model.local
        func screen(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * s * zoom + area.width / 2 + pan.width, y: p.y * s * zoom + area.height / 2 + pan.height) }
        if let e = Self.spotted(l) {
            let c = screen(place(e, l).applying(m))
            if hypot(c.x - at.x, c.y - at.y) < 30 { return .spot(e.id, x: l[.effect(e.id, "X")]?.at(t) ?? 50, y: l[.effect(e.id, "Y")]?.at(t) ?? 50) }
        }
        let pivot = screen(CGPoint(x: l[.anchorX].at(t), y: l[.anchorY].at(t)).applying(m))
        let corners = corners(l, m).map(screen)
        for c in corners where hypot(c.x - at.x, c.y - at.y) < min(28, hypot(c.x - pivot.x, c.y - pivot.y) / 2) {
            return .size(scale: model.value(.prop(.scale)), turn: model.value(.prop(.rotation)), pivot: pivot)
        }
        for (i, c) in Self.middles(corners).enumerated() where hypot(c.x - at.x, c.y - at.y) < min(22, hypot(c.x - pivot.x, c.y - pivot.y) / 3) {
            let side: Prop = i % 2 == 0 ? .height : .width
            return .stretch(side, from: model.value(.prop(side)), pivot: pivot)
        }
        return .move(x: model.value(.prop(.x)), y: model.value(.prop(.y)))
    }
    private func corners(_ l: Layer, _ m: CGAffineTransform) -> [CGPoint] {
        let b = box(l)
        return [(-0.5, -0.5), (0.5, -0.5), (0.5, 0.5), (-0.5, 0.5)].map { CGPoint(x: $0.0 * b.width, y: $0.1 * b.height).applying(m) }
    }
    /// Between each corner and the next: top, right, bottom, left.
    private static func middles(_ c: [CGPoint]) -> [CGPoint] { c.indices.map { i in let n = c[(i + 1) % c.count]; return CGPoint(x: (c[i].x + n.x) / 2, y: (c[i].y + n.y) / 2) } }
    /// Counts only how far the finger goes along the line from the pivot to where it started.
    nonisolated static func stretched(_ value: Double, around p: CGPoint, from a: CGPoint, to b: CGPoint) -> Double {
        let d = (a.x - p.x) * (a.x - p.x) + (a.y - p.y) * (a.y - p.y)
        guard d > 1 else { return value }
        return min(max(value * ((b.x - p.x) * (a.x - p.x) + (b.y - p.y) * (a.y - p.y)) / d, 1), 2000)
    }
    /// Pulling away from the pivot grows, going around it turns. Small turns are ignored and right angles catch, so resizing stays straight.
    nonisolated static func resized(_ scale: Double, _ turn: Double, around p: CGPoint, from a: CGPoint, to b: CGPoint) -> (scale: Double, turn: Double) {
        let before = hypot(a.x - p.x, a.y - p.y), after = hypot(b.x - p.x, b.y - p.y)
        guard before > 1 else { return (scale, turn) }
        var d = (atan2(b.y - p.y, b.x - p.x) - atan2(a.y - p.y, a.x - p.x)) * 180 / .pi
        d -= (d / 360).rounded() * 360
        var new = abs(d) < 4 || after < 1 ? turn : turn + d
        let square = (new / 90).rounded() * 90
        if new != turn, abs(new - square) < 4 { new = square }
        return (min(max(scale * after / before, 1), 2000), new)
    }

    /// The layer's size on the canvas before it is scaled, the same as it is drawn.
    private func box(_ l: Layer) -> CGSize {
        let canvas = model.project.canvas
        switch l.kind {
        case .text: return Renderer.text(l, 1, room: canvas.width).1
        case .video, .image:
            let room = l.box.map { CGSize(width: $0.width, height: $0.height) } ?? canvas
            guard l.box?.fill != true, let a = l.media.flatMap({ Reel.shared.strips[$0]?.aspect }) else { return room }
            let w = min(room.width, room.height * a)
            return CGSize(width: w, height: w / a)
        case .shape: return l.outline
        case .null: return CGSize(width: 120, height: 120)
        default: return l.box.map { CGSize(width: $0.width, height: $0.height) } ?? canvas
        }
    }

    // The box of Object Tracking, which a finger can put on what it should follow.
    private static func spotted(_ l: Layer) -> Effect? { l.kind == .video ? l.effects.first { $0.type == "Object Tracking" && $0.enabled } : nil }
    private func picture(_ l: Layer) -> CGSize { Follow.size(l, aspect: l.media.flatMap { Reel.shared.strips[$0]?.aspect } ?? model.project.canvas.width / model.project.canvas.height, canvas: model.project.canvas) }
    private func place(_ e: Effect, _ l: Layer) -> CGPoint {
        let b = picture(l), t = model.local
        return CGPoint(x: ((e.params["X"]?.at(t) ?? 50) / 100 - 0.5) * b.width, y: ((e.params["Y"]?.at(t) ?? 50) / 100 - 0.5) * b.height)
    }
    private func spot(_ e: Effect, _ l: Layer, _ s: Double, _ size: CGSize) -> some View {
        let m = Renderer.matrix(l, model.time, model.project), c = place(e, l), half = picture(l).width * (e.params["Box"]?.at(model.local) ?? 14) / 200
        let corners = [(-half, -half), (half, -half), (half, half), (-half, half)].map { d -> CGPoint in let p = CGPoint(x: c.x + d.0, y: c.y + d.1).applying(m); return CGPoint(x: p.x * s + size.width / 2, y: p.y * s + size.height / 2) }
        let frame = Path { p in p.addLines(corners); p.closeSubpath(); p.move(to: CGPoint(x: (corners[0].x + corners[1].x) / 2, y: (corners[0].y + corners[1].y) / 2)); p.addLine(to: CGPoint(x: (corners[2].x + corners[3].x) / 2, y: (corners[2].y + corners[3].y) / 2)); p.move(to: CGPoint(x: (corners[1].x + corners[2].x) / 2, y: (corners[1].y + corners[2].y) / 2)); p.addLine(to: CGPoint(x: (corners[3].x + corners[0].x) / 2, y: (corners[3].y + corners[0].y) / 2)) }
        return ZStack { frame.stroke(Color.black.opacity(0.6), lineWidth: 3.5 / zoom); frame.stroke(Color.accent, lineWidth: 1.8 / zoom) }.allowsHitTesting(false)
    }

    private func outline(_ l: Layer, _ s: Double, _ size: CGSize) -> some View {
        let corners = corners(l, Renderer.matrix(l, model.time, model.project)).map { CGPoint(x: $0.x * s + size.width / 2, y: $0.y * s + size.height / 2) }
        let dot = 11 / zoom, frame = Path { $0.addLines(corners); $0.closeSubpath() }, dash: [CGFloat] = l.kind == .null ? [5, 4] : []
        // White with a dark edge, so it shows on any picture.
        let dots = Path { p in for c in corners + Self.middles(corners) { p.addEllipse(in: CGRect(x: c.x - dot / 2, y: c.y - dot / 2, width: dot, height: dot)) } }
        return ZStack {
            frame.stroke(Color.black.opacity(0.6), style: StrokeStyle(lineWidth: 3.5 / zoom, dash: dash))
            frame.stroke(Color.white, style: StrokeStyle(lineWidth: 1.8 / zoom, dash: dash))
            if !l.locked { dots.fill(Color.white); dots.stroke(Color.black.opacity(0.75), lineWidth: 1.2 / zoom) }
        }.allowsHitTesting(false)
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
    var model: EditorModel?
    var ready: () -> Void
    final class Surface: UIView {
        var watch: NSKeyValueObservation?
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var video: AVPlayerLayer { layer as! AVPlayerLayer }
        private let still = CALayer()
        private var settled = true

        /// A player shows nothing between two items. The last picture covers that gap, or every cut would flash black.
        func hold(_ on: Bool) {
            settled = !on
            guard on else { return release() }
            guard let picture else { return }
            change {
                if still.superlayer == nil { still.contentsGravity = .resizeAspect; layer.addSublayer(still) }
                still.frame = bounds
                still.contents = picture
            }
        }
        var picture: CGImage? { video.displayedPixelBuffer().map { CIImage(cvPixelBuffer: $0) }.flatMap { Renderer.shared.context.createCGImage($0, from: $0.extent) } }
        func release() { if settled, video.isReadyForDisplay, still.contents != nil { change { still.contents = nil } } }
        override func layoutSubviews() { super.layoutSubviews(); change { still.frame = bounds } }
        private func change(_ c: () -> Void) { CATransaction.begin(); CATransaction.setDisableActions(true); c(); CATransaction.commit() }
    }
    func makeUIView(context: Context) -> Surface { let v = Surface(); v.video.player = player; v.video.videoGravity = .resizeAspect; v.backgroundColor = .clear
        v.watch = v.video.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak v] layer, _ in if layer.isReadyForDisplay { DispatchQueue.main.async { v?.release(); ready() } } }
        model?.hold = { [weak v] in v?.hold($0) }
        model?.shown = { [weak v] in v?.picture }
        return v
    }
    func updateUIView(_ v: Surface, context: Context) { v.video.player = player }
}

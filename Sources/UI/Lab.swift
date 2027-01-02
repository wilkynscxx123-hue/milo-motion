import SwiftUI

// Node Lab, arranged the way Node Video is: no bar on top, a blue bar under the picture, the layers as a strip of small pictures,
// every property as a full-width bar that opens in place, and the whole project as one ruler at the bottom.

/// The blue bar: the node view, what the chosen layer does, its name, and the way back.
struct LabBar: View {
    var model: EditorModel
    @Binding var nodes: Bool
    var sheet: (EditorView.Sheet) -> Void
    var fit: () -> Void
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        let l = model.layer, onKey = l?[model.param]?.keyIndex(at: model.local, tolerance: model.tolerance) != nil
        HStack(spacing: 0) {
            button("point.3.connected.trianglepath.dotted", "Node canvas", on: nodes) { nodes.toggle() }
            button(l?.hidden == true ? "eye.slash" : "eye", "Show or hide") { if let id = l?.id { model.edit { $0[id]?.hidden.toggle() } } }.disabled(l == nil)
            button(onKey ? "diamond.fill" : "diamond", "Keyframe") { model.toggleKey(model.param) }.disabled(l?[model.param] == nil)
            Menu { choices } label: { Image(systemName: "line.3.horizontal").font(.system(size: 16, weight: .medium)).foregroundStyle(.white).frame(width: 40, height: 34).contentShape(Rectangle()) }
                .accessibilityLabel("More").accessibilityIdentifier("More")
            Button { name = l?.name ?? model.project.name; naming = true } label: {
                HStack(spacing: 6) { Image(systemName: "pencil").font(.system(size: 14, weight: .medium)); Text(l?.name ?? model.project.name).font(.label).lineLimit(1) }.foregroundStyle(.white).frame(height: 34).contentShape(Rectangle())
            }.buttonStyle(Press()).padding(.leading, 6).accessibilityLabel("Rename").accessibilityIdentifier("Rename")
            Spacer(minLength: 4)
            button("arrow.uturn.backward", "Undo") { model.undo() }.disabled(model.undoStack.isEmpty)
            button("arrow.uturn.forward", "Redo") { model.redo() }.disabled(model.redoStack.isEmpty)
        }
        .frame(height: 34).background(Color(hex: 0x2C78E4))
        .alert(l == nil ? "Name of the project" : "Name of the layer", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Save") { let n = name; guard !n.trimmingCharacters(in: .whitespaces).isEmpty else { return }; if model.layer != nil { model.editLayer { $0.name = n } } else { model.edit { $0.name = n } } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func button(_ symbol: String, _ label: String, on: Bool = false, _ run: @escaping () -> Void) -> some View { LabIcon(symbol: symbol, label: label, on: on, run: run) }

    @ViewBuilder private var choices: some View {
        if let l = model.layer {
            Button("Split at playhead", systemImage: "scissors") { model.split() }
            Button("Duplicate", systemImage: "plus.square.on.square") { model.duplicate() }
            Button("Copy", systemImage: "doc.on.doc") { model.copy() }
            if !l.effects.isEmpty { Button("Copy effects", systemImage: "camera.filters") { model.copyEffects() } }
            if EditorModel.clipboard.look != nil, l.isVisual { Button("Paste effects", systemImage: "doc.on.clipboard") { model.pasteEffects() } }
            Divider()
            Button(l.locked ? "Unlock" : "Lock", systemImage: l.locked ? "lock.open" : "lock") { model.edit { $0[l.id]?.locked.toggle() } }
            Button("Bring forward", systemImage: "square.2.layers.3d.top.filled") { model.reorder(1) }
            Button("Send back", systemImage: "square.2.layers.3d.bottom.filled") { model.reorder(-1) }
            if model.canCut { Button("AI cutout", systemImage: "person.crop.rectangle") { model.openCutout() } }
            Divider()
            Button("Delete", systemImage: "trash", role: .destructive) { model.delete() }
        } else {
            Button("Project settings", systemImage: "slider.horizontal.3") { sheet(.project) }
            TimeChoices(model: model, fit: fit)
        }
    }
}

private struct LabIcon: View {
    var symbol: String
    var label: String
    var on = false
    var run: () -> Void
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        Button(action: run) {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium)).contentTransition(.symbolEffect(.replace)).foregroundStyle(.white.opacity(enabled ? 1 : 0.4)).frame(width: 40, height: 34)
                .background(on ? Color.black.opacity(0.28) : .clear).contentShape(Rectangle())
        }.buttonStyle(Press()).accessibilityLabel(label).accessibilityAddTraits(on ? .isSelected : []).accessibilityIdentifier(label)
    }
}

/// Everything under the blue bar.
struct LabBelow<Line: View>: View {
    var model: EditorModel
    @Binding var nodes: Bool
    @Binding var adding: Bool
    var wide: Bool
    var typing: Bool
    var sheet: (EditorView.Sheet) -> Void
    var leave: () -> Void
    @ViewBuilder var line: Line
    @State private var rows = true      // the timeline, also while a layer is chosen. Moving a clip chooses it, and the rows must not vanish under the finger.

    var body: some View {
        VStack(spacing: 0) {
            if !typing { LabStrip(model: model, adding: $adding, rows: $rows, wide: wide) }
            Group {
                if adding {
                    VStack(spacing: 0) {
                        HStack { SourceTabs(model: model); IconButton(symbol: "xmark", label: "Close menu") { adding = false } }.padding(.leading, 12).frame(height: 40).background(Color.raised)
                        PanelView(model: model, tabs: false)
                    }
                } else if nodes { NodePanel(model: model) } else if model.layer == nil || rows {
                    if wide {
                        // The rows lie under the picture there.
                        if model.layer == nil { PanelView(model: model) } else { LabProperties(model: model) }
                    } else {
                        VStack(spacing: 2) {
                            if let l = model.layer {
                                Button { rows = false } label: {
                                    Text("Properties of \(l.name)").font(.label).foregroundStyle(Color.paper).lineLimit(1).padding(.horizontal, 34).frame(maxWidth: .infinity)
                                        .overlay(alignment: .leading) { Image(systemName: "slider.horizontal.3").font(.system(size: 13, weight: .medium)).foregroundStyle(Color.soft).padding(.leading, 12) }
                                        .overlay(alignment: .trailing) { Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(Color.soft).padding(.trailing, 12) }
                                        .frame(height: 34).background(Color.pressed).contentShape(Rectangle())
                                }.buttonStyle(Press()).accessibilityIdentifier("Properties")
                            }
                            Text("Time Line").font(.label).foregroundStyle(Color.paper).frame(maxWidth: .infinity).frame(height: 26).background(Color.pressed)
                            line
                        }
                    }
                } else { LabProperties(model: model) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            if !typing { LabTime(model: model); LabFoot(model: model, sheet: sheet, leave: leave) }
        }
        .background(Color.ink)
        .onChange(of: model.project.layers.count) { old, new in if new > old { adding = false } }
        .onChange(of: model.selection) { _, now in if now == nil { rows = true } }
        // A new layer, or a tool asked for in a clip's own menu, shows its settings.
        .onChange(of: model.panel) { _, now in if now != .tools, now != .add { rows = false } }
    }
}

/// The layers as small pictures. What belongs to a group stands on a lighter ground.
private struct LabStrip: View {
    var model: EditorModel
    @Binding var adding: Bool
    @Binding var rows: Bool
    var wide: Bool   // the rows are always in sight then
    var body: some View {
        HStack(spacing: 0) {
            Button { adding = false; rows.toggle() } label: {
                VStack(spacing: 4) { Image(systemName: "list.bullet.rectangle").font(.system(size: 14)); Image(systemName: rows || model.layer == nil ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .bold)) }
                    .foregroundStyle(Color.soft).frame(width: 32, height: 56).contentShape(Rectangle())
            }.buttonStyle(Press()).disabled(model.layer == nil || wide).accessibilityLabel("Timeline rows").accessibilityIdentifier("Timeline rows")
            ScrollViewReader { list in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        Button { model.selection = nil; adding = false } label: { Text("Root").font(.badge).foregroundStyle(Color.paper).frame(width: 40, height: 44).background(Color.raised).overlay { if model.layer == nil { Rectangle().strokeBorder(Color.white, lineWidth: 1.5) } } }
                            .buttonStyle(Press()).accessibilityIdentifier("Back to layers")
                        ForEach(model.project.layers.reversed().filter { $0.group == nil }) { l in branch(l, 0) }
                        Button { model.selection = nil; adding.toggle() } label: {
                            Image(systemName: "plus").font(.system(size: 18, weight: .medium)).foregroundStyle(.white).frame(width: 44, height: 44).background(Color(hex: 0xE5484D), in: RoundedRectangle(cornerRadius: 4)).contentShape(Rectangle())
                        }.buttonStyle(Press()).accessibilityLabel("Add").accessibilityIdentifier("open menu")
                    }.padding(.trailing, 10)
                }.onChange(of: model.selection) { _, now in if let now { Motion.run(Motion.slide) { list.scrollTo(now) } } }
            }
        }.frame(height: 56).background(Color.panel)
    }

    private func branch(_ l: Layer, _ depth: Int) -> AnyView {
        let inner = depth < 4 && l.kind == .group ? Array(model.project.layers.reversed().filter { $0.group == l.id }) : []
        return inner.isEmpty ? AnyView(tile(l).id(l.id)) : AnyView(HStack(spacing: 3) { tile(l).id(l.id); ForEach(inner) { branch($0, depth + 1) } }.padding(3).background(Color.pressed))
    }

    private func tile(_ l: Layer) -> some View {
        let on = model.selection == l.id
        return Button { model.selection = l.id; adding = false; rows = false } label: {
            l.kind.deep.overlay { if l.isVisual, let n = l.media, let i = Reel.shared.strips[n]?.frames.first { Image(decorative: i, scale: 1).resizable().scaledToFill().allowsHitTesting(false); Color.black.opacity(0.3) } }
                .overlay { Text(l.name).font(.badge).foregroundStyle(.white).lineLimit(1).padding(.horizontal, 2).shadow(color: .black, radius: 1) }
                .overlay(alignment: .bottomLeading) { Image(systemName: l.kind.symbol).font(.system(size: 8, weight: .semibold)).foregroundStyle(.white.opacity(0.9)).padding(3) }
                .frame(width: 48, height: 44).clipped().overlay { if on { Rectangle().strokeBorder(Color.white, lineWidth: 1.5) } }.opacity(l.hidden ? 0.45 : 1).contentShape(Rectangle())
        }.buttonStyle(Press()).task { Reel.shared.load(l) }.accessibilityLabel(l.name).accessibilityAddTraits(on ? .isSelected : []).accessibilityIdentifier("node-\(l.name)")
    }
}

/// Each tool and each effect of the layer as a bar. The open one has a blue edge and its values under it.
private struct LabProperties: View {
    var model: EditorModel
    @State private var library = false

    private var bars: [(Panel, String, String)] {
        let all: [(Panel, String, String)] = [(.move, "Transform", "move.3d"), (.content, model.layer?.kind == .text ? "Text" : "Shape", model.layer?.kind == .text ? "textformat" : "square.on.circle"), (.speed, "Speed", "gauge.with.needle"), (.sound, "Audio", "speaker.wave.2"),
            (.blend, "Blending", "circle.lefthalf.filled"), (.color, "Color", "paintpalette"), (.shadow, "Border and Shadow", "square.on.square.squareshape.controlhandles"), (.link, "Parent and Group", "link"), (.looks, "Presets", "star"), (.edit, "Edit", "scissors")]
        return all.filter { $0.0.fits(model.layer) }
    }

    var body: some View {
        ScrollViewReader { list in
            ScrollView {
                LazyVStack(spacing: 2) {
                    if let l = model.layer {
                        ForEach(bars, id: \.0) { b in section(b.1, b.2, open: model.panel == b.0 && !model.curving, id: "tool-\(b.0.rawValue)") { turn(b.0) } inside: { PanelView(model: model, tabs: false, bare: true) } }
                        if l.isVisual { ForEach(l.effects) { e in effect(e, l) } }
                        section("Curves", "point.topleft.down.to.point.bottomright.curvepath", open: model.curving, id: "tool-Curves") { model.curving.toggle() } inside: { GraphPanel(model: model).frame(height: 230) }
                        if l.isVisual { section("Add effect", "plus", open: false, id: "Add effect") { library = true } inside: { EmptyView() } }
                    }
                }.padding(.vertical, 2)
            }.accessibilityIdentifier("panel")
                .onChange(of: model.panel) { _, now in if now != .tools { Motion.run(Motion.slide) { list.scrollTo("tool-\(now.rawValue)", anchor: .top) } } }
        }
        .sheet(isPresented: $library) { EffectLibrary(model: model).preferredColorScheme(Desk.shared.scheme).tint(.accent) }
    }

    private func turn(_ p: Panel) { model.node = nil; if model.panel == p, !model.curving { model.panel = .tools } else { model.curving = false; model.panel = p } }

    private func section<V: View>(_ title: String, _ symbol: String, open: Bool, id: String, _ tap: @escaping () -> Void, @ViewBuilder inside: () -> V) -> some View {
        VStack(spacing: 0) {
            Button(action: tap) {
                Text(title).font(.label).foregroundStyle(Color.paper).lineLimit(1).frame(maxWidth: .infinity).overlay(alignment: .leading) { Image(systemName: symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(Color.soft).frame(width: 24).padding(.leading, 8) }
                    .frame(height: 34).background(Color.pressed).contentShape(Rectangle())
            }.buttonStyle(Press()).accessibilityLabel(title).accessibilityAddTraits(open ? .isSelected : []).accessibilityIdentifier(id)
            if open { inside() }
        }.overlay { if open { Rectangle().strokeBorder(Color(hex: 0x2C78E4), lineWidth: 1.5).allowsHitTesting(false) } }.id(id)
    }

    private func effect(_ e: Effect, _ l: Layer) -> some View {
        let open = model.node == e.id, title = EffectSpec.title(e.type)
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                Button { model.editLayer { l in if let i = l.effects.firstIndex(where: { $0.id == e.id }) { l.effects[i].enabled.toggle() } } } label: { Image(systemName: e.enabled ? "eye" : "eye.slash").font(.system(size: 13, weight: .medium)).foregroundStyle(Color.soft).frame(width: 40, height: 34).contentShape(Rectangle()) }
                    .accessibilityLabel("Toggle \(title)")
                Button { model.curving = false; model.panel = .tools; model.node = open ? nil : e.id } label: { Text(title).font(.label).foregroundStyle(e.enabled ? Color.paper : .muted).lineLimit(1).frame(maxWidth: .infinity).frame(height: 34).contentShape(Rectangle()) }
                    .accessibilityIdentifier("fold-\(e.type)")
                Menu {
                    if l.chain != nil { Button("Move up", systemImage: "arrow.up") { model.editLayer { $0.moveEffect(e.id, by: -1) } }; Button("Move down", systemImage: "arrow.down") { model.editLayer { $0.moveEffect(e.id, by: 1) } } }
                    Button("Remove", systemImage: "trash", role: .destructive) { model.editLayer { $0.removeEffect(e.id) }; model.node = nil }
                } label: { Image(systemName: "line.3.horizontal").font(.system(size: 14, weight: .medium)).foregroundStyle(Color.paper).frame(width: 40, height: 34).contentShape(Rectangle()) }.accessibilityLabel("Options for \(title)")
            }.buttonStyle(Press()).background(Color.pressed)
            if open, let spec = EffectSpec.named(e.type) { VStack(spacing: 4) { EffectRows(model: model, effect: e, spec: spec) }.padding(.horizontal, 12).padding(.vertical, 8).background(Color.panel) }
        }.overlay { if open { Rectangle().strokeBorder(Color(hex: 0x2C78E4), lineWidth: 1.5).allowsHitTesting(false) } }
    }
}

/// The whole project from edge to edge. A finger anywhere on it goes there.
private struct LabTime: View {
    var model: EditorModel
    @GestureState private var scrubbing = false
    var body: some View {
        HStack(spacing: 0) {
            Button { model.scrub(0) } label: {
                Image(systemName: "backward.end").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.paper).frame(width: 30, height: 42).contentShape(Rectangle())
            }.buttonStyle(Press()).accessibilityLabel("Go to start").accessibilityIdentifier("Go to start")
            GeometryReader { g in
                let long = max(model.project.duration, 0.1), fps = model.project.fps
                Canvas { ctx, size in
                    ctx.fill(Path(CGRect(x: 0, y: 0, width: size.width * min(model.time / long, 1), height: size.height)), with: .color(.white.opacity(0.1)))
                    for n in 0...8 { ctx.fill(Path(CGRect(x: size.width * Double(n) / 8 - 0.5, y: size.height - (n % 4 == 0 ? 12 : 7), width: 1, height: n % 4 == 0 ? 12 : 7)), with: .color(.white.opacity(0.7))) }
                    let marks: [(Double, UnitPoint)] = [(0, .leading), (0.5, .center), (1, .trailing)]
                    for (at, anchor) in marks { ctx.draw(Text(clock(long * at, fps)).font(.badge).foregroundStyle(Color.white), at: CGPoint(x: size.width * at + (at == 0 ? 3 : at == 1 ? -3 : 0), y: 14), anchor: anchor) }
                    for b in model.project.beats { ctx.fill(Path(CGRect(x: size.width * b / long - 0.5, y: 0, width: 1, height: 5)), with: .color(.sand)) }
                    let x = size.width * min(model.time / long, 1)
                    ctx.fill(Path(CGRect(x: x - 0.75, y: 0, width: 1.5, height: size.height)), with: .color(.white))
                    ctx.fill(Path { p in p.addLines([CGPoint(x: x - 4, y: 0), CGPoint(x: x + 4, y: 0), CGPoint(x: x, y: 6)]); p.closeSubpath() }, with: .color(.white))
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).marks($scrubbing).onChanged { model.scrub(min(max($0.location.x / g.size.width, 0), 1) * (long - model.project.frame)) })
                .whenOver(scrubbing) {}
            }.background(Color(hex: 0x566B1F)).accessibilityElement().accessibilityLabel("Time").accessibilityValue(clock(model.time, model.project.fps)).accessibilityIdentifier("time")
        }.frame(height: 42).background(Color.raised)
    }
}

private struct LabFoot: View {
    var model: EditorModel
    var sheet: (EditorView.Sheet) -> Void
    var leave: () -> Void
    var body: some View {
        HStack(spacing: 0) {
            button("house", "Close project") { leave() }
            button("square.and.arrow.up", "Export") { model.pause(); sheet(.export) }
            button("backward.end.fill", "Previous key") { model.layer?.keyTimes.isEmpty == false ? model.jumpKey(-1) : model.goToEdge(start: true) }
            button(model.playing ? "pause.fill" : "play.fill", model.playing ? "Pause" : "Play", 22) { model.toggle() }
            button("forward.end.fill", "Next key") { model.layer?.keyTimes.isEmpty == false ? model.jumpKey(1) : model.goToEdge(start: false) }
            button("bookmark", "Beat marker") { model.toggleBeat() }
            button("rectangle.3.group", "Workspace") { sheet(.layout) }
        }.frame(height: 46).background(Color.ink.ignoresSafeArea(edges: .bottom))
    }
    private func button(_ symbol: String, _ label: String, _ size: CGFloat = 17, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Image(systemName: symbol).font(.system(size: size, weight: .regular)).contentTransition(.symbolEffect(.replace)).foregroundStyle(Color.paper).frame(maxWidth: .infinity).frame(height: 46).contentShape(Rectangle()) }
            .buttonStyle(Press()).accessibilityLabel(label).accessibilityIdentifier(label)
    }
}

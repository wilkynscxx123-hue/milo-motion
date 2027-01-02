import PhotosUI
import SwiftUI

// Beat Edit, arranged the way Blurrr is: a white screen, a needle over one line of marks, rounded tools,
// values as dials, and curves drawn over the picture itself.

struct BeatTop: View {
    var model: EditorModel
    var sheet: (EditorView.Sheet) -> Void
    var leave: () -> Void
    var body: some View {
        HStack(spacing: 0) {
            IconButton(symbol: "chevron.left", label: "Close project", width: 42, action: leave)
            Text(model.project.name).font(.strong).lineLimit(1)
            Spacer(minLength: 8)
            IconButton(symbol: "rectangle.3.group", label: "Workspace", width: 40) { sheet(.layout) }
            IconButton(symbol: "gearshape", label: "Project settings", width: 40) { sheet(.project) }
            Button { model.pause(); sheet(.export) } label: {
                Text("Export").font(.section).foregroundStyle(Color.ink).padding(.horizontal, 16).frame(height: 30).background(Color.accent, in: Capsule()).frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(Press()).padding(.leading, 6).accessibilityIdentifier("Export")
        }.padding(.trailing, 14).frame(height: 44)
    }
}

struct BeatControls: View {
    var model: EditorModel
    @Binding var full: Bool
    @Binding var grid: Bool
    var fit: () -> Void
    var body: some View {
        ZStack {
            HStack(spacing: 0) {
                IconButton(symbol: "arrow.uturn.backward", label: "Undo", width: 38) { model.undo() }.disabled(model.undoStack.isEmpty)
                IconButton(symbol: "arrow.uturn.forward", label: "Redo", width: 38) { model.redo() }.disabled(model.redoStack.isEmpty)
                Button { full.toggle() } label: {
                    Text("Full").font(.badge).foregroundStyle(full ? Color.ink : .paper).padding(.horizontal, 5).frame(height: 18).background(full ? Color.paper : .clear, in: RoundedRectangle(cornerRadius: 5))
                        .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(Color.paper, lineWidth: 1.5) }.frame(width: 44, height: 40).contentShape(Rectangle())
                }.buttonStyle(Press()).accessibilityLabel(full ? "Leave full view" : "Full view").accessibilityIdentifier("Full view")
                Spacer(minLength: 0)
                Menu { TimeChoices(model: model, fit: fit) } label: { Image(systemName: "ellipsis").font(.icon(16)).foregroundStyle(Color.paper).frame(width: 38, height: 40).contentShape(Rectangle()) }
                    .accessibilityLabel("Timeline options").accessibilityIdentifier("Timeline options")
                IconButton(symbol: "grid", label: "Grid", on: grid, width: 38) { grid.toggle() }
                IconButton(symbol: "flag.fill", label: "Beat marker", width: 38) { model.toggleBeat() }
            }.padding(.horizontal, 8)
            Button { model.toggle() } label: { Image(systemName: model.playing ? "pause.fill" : "play.fill").font(.system(size: 21)).contentTransition(.symbolEffect(.replace)).foregroundStyle(Color.paper).frame(width: 50, height: 40).contentShape(Rectangle()) }
                .buttonStyle(Press()).accessibilityLabel(model.playing ? "Pause" : "Play").accessibilityIdentifier(model.playing ? "Pause" : "Play")
        }.frame(height: 40)
    }
}

/// On the picture: lines to place things by, and the curve that is being shaped.
struct BeatOverlay: View {
    var model: EditorModel
    var grid: Bool
    var body: some View {
        ZStack {
            if grid {
                GeometryReader { g in
                    let c = model.project.canvas, s = min(g.size.width / c.width, g.size.height / c.height), w = c.width * s, h = c.height * s, x = (g.size.width - w) / 2, y = (g.size.height - h) / 2
                    Path { p in
                        for n in 1...2 {
                            let q = Double(n) / 3
                            p.move(to: CGPoint(x: x + w * q, y: y)); p.addLine(to: CGPoint(x: x + w * q, y: y + h))
                            p.move(to: CGPoint(x: x, y: y + h * q)); p.addLine(to: CGPoint(x: x + w, y: y + h * q))
                        }
                    }.stroke(Color.white.opacity(0.7), lineWidth: 1).shadow(color: .black.opacity(0.5), radius: 1)
                }.allowsHitTesting(false).accessibilityHidden(true)
            }
            if model.curving, model.span != nil {
                // Darker behind the curve, so white lines show on any picture.
                Color.black.opacity(0.28).allowsHitTesting(false)
                CurveBox(model: model, clear: true).padding(.horizontal, 28)
            }
        }
    }
}

struct BeatTools: View {
    var model: EditorModel
    @Binding var open: Bool
    @State private var picks: [PhotosPickerItem] = []

    var body: some View {
        Group { if open { opened } else { tiles } }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).background(Color.panel).hairline(.top)
            .onChange(of: picks) { _, new in guard !new.isEmpty else { return }; picks = []; Task { await model.importPicks(new) } }
    }

    // MARK: Rounded tiles

    private var tiles: some View {
        ScrollView {
            VStack(spacing: 10) {
                if model.layer != nil { keys }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) { if let l = model.layer { edits(l) } else { adds } }.buttonStyle(Press())
            }.padding(.horizontal, 14).padding(.vertical, 12).frame(maxWidth: 560).frame(maxWidth: .infinity)
        }.accessibilityIdentifier("tool bar")
    }

    @ViewBuilder private var adds: some View {
        PhotosPicker(selection: $picks, matching: .any(of: [.videos, .images])) { face("Media", "photo.on.rectangle") }.accessibilityIdentifier("tool-Photos")
        add("Audio", .audio); add("Text", .text); add("Shapes", .shape)
        tile("Camera rig", "video") { model.rigAll() }
        tile("Find beats", "metronome") { model.withClip(sound: true) { await model.findBeats() } }
        tile("Cut to beats", "scissors") { model.withClip(sound: true) { model.cutToBeats() } }
        tile("Effects", "camera.filters") { model.addAdjustment(); show(.effects) }
        add("Stickers", .sticker); tile("Null", "scope") { model.addNull() }; add("Files", .media)
        tile("Captions", "captions.bubble") { model.withClip(sound: true) { await model.caption() } }
    }
    private func add(_ title: String, _ s: Source) -> some View { tile(title, title == "Files" ? "folder" : s.symbol) { model.source = s; model.panel = .add; open = true } }

    @ViewBuilder private func edits(_ l: Layer) -> some View {
        tile("Curves", "point.topleft.down.to.point.bottomright.curvepath") { curves() }
        panel(.move, "Transform", l); panel(.effects, "Effects", l); panel(.color, "Color", l)
        panel(.content, l.kind == .text ? "Text" : "Shape", l); panel(.speed, "Speed", l); panel(.looks, "Presets", l)
        if model.canCut { tile("AI cutout", "person.crop.rectangle") { model.openCutout() } }
        tile("Split", "square.split.2x1") { model.split() }
        panel(.sound, "Volume", l); panel(.blend, "Blend", l); panel(.shadow, "Border", l); panel(.link, "Link", l)
        tile("Duplicate", "plus.square.on.square") { model.duplicate() }
        panel(.edit, "More", l)
        tile("Delete", "trash", .danger) { model.delete() }
    }
    @ViewBuilder private func panel(_ p: Panel, _ title: String, _ l: Layer) -> some View { if p.fits(l) { Button { show(p) } label: { face(title, p.symbol) }.accessibilityLabel(title).accessibilityIdentifier("tool-\(p.rawValue)") } }

    private func tile(_ title: String, _ symbol: String, _ color: Color = .paper, _ run: @escaping () -> Void) -> some View { Button(action: run) { face(title, symbol, color) }.accessibilityLabel(title).accessibilityIdentifier(title) }
    private func face(_ title: String, _ symbol: String, _ color: Color = .paper) -> some View {
        VStack(spacing: 6) { Image(systemName: symbol).font(.system(size: 19, weight: .medium)).frame(height: 22); Text(title).font(.badge).lineLimit(1).minimumScaleFactor(0.8) }
            .foregroundStyle(color).padding(.horizontal, 4).frame(maxWidth: .infinity).frame(height: 62).background(Color.raised, in: RoundedRectangle(cornerRadius: 16)).contentShape(Rectangle())
    }

    /// The wide dark button that holds a moment, with the way to its neighbours on both sides.
    private var keys: some View {
        let on = model.layer?[model.param]?.keyIndex(at: model.local, tolerance: model.tolerance) != nil
        return HStack(spacing: 10) {
            step("chevron.left.to.line", "Previous key", -1)
            Button { model.toggleKey(model.param) } label: {
                HStack(spacing: 7) { Image(systemName: on ? "diamond.fill" : "diamond").font(.system(size: 13, weight: .semibold)); Text(on ? "Remove keyframe" : "Add keyframe").font(.section) }
                    .foregroundStyle(Color.ink).frame(maxWidth: .infinity).frame(height: 42).background(Color.paper, in: RoundedRectangle(cornerRadius: 10)).contentShape(Rectangle())
            }.buttonStyle(Press()).accessibilityIdentifier("Keyframe")
            step("chevron.right.to.line", "Next key", 1)
        }
    }
    private func step(_ symbol: String, _ label: String, _ way: Int) -> some View {
        Button { model.jumpKey(way) } label: { Image(systemName: symbol).font(.icon(15)).foregroundStyle(Color.paper).frame(width: 48, height: 42).background(Color.ink, in: RoundedRectangle(cornerRadius: 10)).overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.lineStrong) }.contentShape(Rectangle()) }
            .buttonStyle(Press()).accessibilityLabel(label).accessibilityIdentifier(label)
    }

    private func show(_ p: Panel) { model.curving = false; model.panel = p; open = true }
    private func curves() {
        // Whatever already moves comes first: a value without keys has no curve.
        if model.span == nil, let first = model.moving.first(where: { (model.layer?[$0.1]?.keys.count ?? 0) > 1 }) ?? model.moving.first { model.param = first.1 }
        model.curving = true; open = true
    }

    // MARK: One tool

    private var opened: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                Button { open = false; model.curving = false } label: {
                    HStack(spacing: 7) { Image(systemName: "arrowtriangle.down.fill").font(.system(size: 8)); Text(model.curving ? "Curves" : model.panel == .add ? "Add" : Self.names[model.panel] ?? model.panel.rawValue).font(.section).lineLimit(1) }
                        .foregroundStyle(Color.paper).frame(minHeight: 42).contentShape(Rectangle())
                }.buttonStyle(Press()).accessibilityLabel("Close panel").accessibilityIdentifier("Close panel")
                if model.panel == .add, !model.curving { SourceTabs(model: model).padding(.leading, 14) }
                Spacer(minLength: 6)
                if model.curving { value } else if model.layer != nil, model.panel != .add, model.layer?[model.param] != nil {
                    let on = model.layer?[model.param]?.keyIndex(at: model.local, tolerance: model.tolerance) != nil
                    IconButton(symbol: "point.topleft.down.to.point.bottomright.curvepath", label: "Graph", width: 38) { curves() }.disabled(model.moving.isEmpty)
                    IconButton(symbol: on ? "diamond.fill" : "diamond", label: "Keyframe", on: on, width: 38) { model.toggleKey(model.param) }
                }
            }.padding(.horizontal, 16).frame(height: 42)
            if model.curving { BeatCurves(model: model) } else { PanelView(model: model, tabs: false).environment(\.dials, true) }
        }
    }
    private static let names: [Panel: String] = [.content: "Text and shape", .looks: "Presets", .sound: "Volume", .color: "Color grading", .edit: "More"]

    private var value: some View {
        Menu { ForEach(model.moving, id: \.1) { o in Button(o.0) { model.param = o.1 } } } label: {
            HStack(spacing: 5) { Text(model.moving.first { $0.1 == model.param }?.0 ?? "Choose a value").font(.label).lineLimit(1); Image(systemName: "chevron.up.chevron.down").font(.icon(10)) }.foregroundStyle(Color.paper).frame(minHeight: 40)
        }.disabled(model.moving.isEmpty).accessibilityIdentifier("curve value")
    }
}

/// Small pictures of curves, five in a row.
private struct BeatCurves: View {
    var model: EditorModel
    @State private var shelf = "Bezier"
    @State private var naming = false
    @State private var name = ""
    private static func wild(_ e: Ease) -> Bool { !e.hold && [e.y1, e.y2].contains { $0 < 0 || $0 > 1 } }

    var body: some View {
        if let i = model.span, let now = model.layer?[model.param]?.keys[i].ease {
            let own = Presets.shared.curves.map { ($0.name, $0.ease) }
            let shown = shelf == "Mine" ? own : Ease.presets.filter { Self.wild($0.1) == (shelf == "Bounce") }
            VStack(spacing: 0) {
                HStack { Tabs(["Bezier", "Bounce"] + (own.isEmpty ? [] : ["Mine"]), $shelf); Spacer()
                    IconButton(symbol: "square.and.arrow.down", label: "Save curve", width: 38) { name = ""; naming = true } }.padding(.horizontal, 16).frame(height: 40)
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 5), spacing: 12) {
                        ForEach(Array(shown.enumerated()), id: \.offset) { _, p in
                            let on = now == p.1
                            Button { model.setEase(p.1, i) } label: {
                                VStack(spacing: 5) {
                                    icon(p.1).aspectRatio(1, contentMode: .fit).overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(on ? Color.accent : .lineStrong, lineWidth: on ? 2 : 1) }
                                    Text(p.0).font(.badge).foregroundStyle(on ? Color.accent : .paper).lineLimit(1).minimumScaleFactor(0.7)
                                }.contentShape(Rectangle())
                            }.buttonStyle(Press()).accessibilityLabel(p.0).accessibilityAddTraits(on ? .isSelected : []).accessibilityIdentifier(p.0)
                        }
                    }.padding(.horizontal, 16).padding(.vertical, 8).frame(maxWidth: 560).frame(maxWidth: .infinity)
                }
            }
            .alert("Save curve", isPresented: $naming) {
                TextField("Name", text: $name)
                Button("Save") { Presets.shared.curves.append(NamedEase(name: name.isEmpty ? "Curve \(Presets.shared.curves.count + 1)" : name, ease: now)) }
                Button("Cancel", role: .cancel) {}
            }
        } else {
            Text("Add two keyframes to a value first. The curve between them then shows on the picture.").font(.note).foregroundStyle(Color.muted).multilineTextAlignment(.center).padding(Gap.three).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func icon(_ e: Ease) -> some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let at = { (x: Double, y: Double) in CGPoint(x: w * (0.22 + x * 0.56), y: h * (0.74 - y * 0.48)) }
            let line = Path { p in
                p.move(to: at(0, 0))
                if e.hold { p.addLine(to: at(1, 0)); p.addLine(to: at(1, 1)) } else { p.addCurve(to: at(1, 1), control1: at(e.x1, e.y1), control2: at(e.x2, e.y2)) }
            }
            ZStack {
                Color.ink
                Path { p in p.addPath(line); p.addLine(to: at(1, 0)); p.closeSubpath() }.fill(Color.pressed.opacity(0.8))
                line.stroke(Color.paper, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
            }.clipShape(RoundedRectangle(cornerRadius: 10))
        }
    }
}

import PhotosUI
import SwiftUI

// Layer Stack, arranged the way Alight Motion is: a name bar, the picture, one row of controls, thin layer rows and a plus.
// A selected layer swaps the name bar for its own and most of the rows for its tools.

/// Line drawings that SF Symbols does not have.
struct Glyph: Shape {
    enum Kind { case layout, start, end, trimStart, split, trimEnd, shapes, blur }
    var kind: Kind
    func path(in r: CGRect) -> Path {
        var p = Path()
        func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: r.minX + x * r.width, y: r.minY + y * r.height) }
        func line(_ points: (Double, Double)...) { p.move(to: at(points[0].0, points[0].1)); for q in points.dropFirst() { p.addLine(to: at(q.0, q.1)) } }
        func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> CGRect { CGRect(origin: at(x, y), size: CGSize(width: w * r.width, height: h * r.height)) }
        /// Half a clip with its open side away from the playhead. What gets cut off is drawn in pieces.
        func half(_ out: Double, _ inner: Double, gone: Bool) {
            if gone {
                for y in [0.22, 0.78] { line((out, y), (out + (inner - out) * 0.3, y)); line((out + (inner - out) * 0.65, y), (inner, y)) }
                line((inner, 0.4), (inner, 0.6))
            } else { line((out, 0.22), (inner, 0.22), (inner, 0.78), (out, 0.78)) }
        }
        switch kind {
        case .layout: p.addRect(box(0.04, 0.04, 0.92, 0.92)); line((0.04, 0.36), (0.96, 0.36)); line((0.38, 0.36), (0.38, 0.96))
        case .start: line((0, 0), (0, 1)); line((1, 0.26), (0.46, 0.26), (0.46, 0.74), (1, 0.74)); line((0.46, 0.5), (0.1, 0.5)); line((0.24, 0.36), (0.1, 0.5), (0.24, 0.64))
        case .end: line((1, 0), (1, 1)); line((0, 0.26), (0.54, 0.26), (0.54, 0.74), (0, 0.74)); line((0.54, 0.5), (0.9, 0.5)); line((0.76, 0.36), (0.9, 0.5), (0.76, 0.64))
        case .trimStart: line((0.5, 0), (0.5, 1)); half(0, 0.34, gone: true); half(1, 0.66, gone: false)
        case .split: line((0.5, 0), (0.5, 1)); half(0, 0.34, gone: false); half(1, 0.66, gone: false)
        case .trimEnd: line((0.5, 0), (0.5, 1)); half(0, 0.34, gone: false); half(1, 0.66, gone: true)
        case .shapes:
            p.addEllipse(in: box(0, 0, 0.42, 0.42)); p.addRect(box(0.03, 0.6, 0.36, 0.38)); line((0.79, 0.02), (1, 0.42), (0.58, 0.42), (0.79, 0.02))
            p.addPath(Path(ShapeKind.heart.path(in: box(0.57, 0.58, 0.43, 0.42)).cgPath))
        case .blur: p.addEllipse(in: box(0.4, 0.2, 0.6, 0.6)); line((0.06, 0.3), (0.34, 0.3)); line((0, 0.5), (0.28, 0.5)); line((0.06, 0.7), (0.34, 0.7))
        }
        return p
    }
}

/// An SF Symbol or one of the drawings above, always as heavy as the other.
struct Mark: View {
    enum Look { case symbol(String), glyph(Glyph.Kind) }
    var look: Look
    var size: CGFloat = 21
    var body: some View {
        switch look {
        case .symbol(let s): Image(systemName: s).font(.system(size: size, weight: .regular)).contentTransition(.symbolEffect(.replace))
        case .glyph(let g): Glyph(kind: g).stroke(style: StrokeStyle(lineWidth: max(size / 13, 1.4), lineCap: .round, lineJoin: .round)).frame(width: size, height: size)
        }
    }
}

// MARK: Name bar

/// The project with its settings, or the selected layer with what can be done to it as a whole.
struct StackTop: View {
    var model: EditorModel
    var sheet: (EditorView.Sheet) -> Void
    var leave: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            if let l = model.layer {
                button(.symbol("arrow.left"), "Back to layers") { model.selection = nil }
                NameField(name: l.name, label: "Layer name") { v in model.editLayer("name") { $0.name = v } }.id(l.id)
                if Panel.link.fits(l) {
                    let tied = l.parent != nil || l.group != nil
                    Button { model.panel = .link } label: {
                        Mark(look: .symbol("link"), size: 18).foregroundStyle(tied ? Color.accent : .paper).frame(width: 34, height: 32)
                            .background(tied ? Color.accent.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: Round.control)).frame(width: 46, height: 42).contentShape(Rectangle())
                    }.buttonStyle(Press()).accessibilityLabel("Parent and group").accessibilityIdentifier("Parent and group")
                }
                button(.symbol("trash"), "Delete") { model.delete() }
                more(l)
            } else {
                Button(action: leave) { Mark(look: .symbol("rectangle.portrait.and.arrow.right"), size: 20).scaleEffect(x: -1).frame(width: 42, height: 42).contentShape(Rectangle()) }
                    .buttonStyle(Press()).accessibilityLabel("Close project").accessibilityIdentifier("Close project")
                NameField(name: model.project.name, label: "Project name") { v in model.edit("name") { $0.name = v } }
                button(.glyph(.layout), "Workspace", size: 16) { sheet(.layout) }
                button(.symbol("gearshape"), "Project settings") { sheet(.project) }
                Button { model.pause(); sheet(.export) } label: {
                    Image(systemName: "square.and.arrow.up").font(.system(size: 17, weight: .medium)).foregroundStyle(Color.ink).offset(y: -1).frame(width: 32, height: 32)
                        .background(Color.accent, in: RoundedRectangle(cornerRadius: 7)).frame(width: 40, height: 42).contentShape(Rectangle())
                }.buttonStyle(Press()).accessibilityLabel("Export").accessibilityIdentifier("Export")
            }
        }.frame(height: 42).foregroundStyle(Color.paper)
    }

    private func button(_ look: Mark.Look, _ label: String, size: CGFloat = 20, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Mark(look: look, size: size).frame(width: 42, height: 42).contentShape(Rectangle()) }.buttonStyle(Press()).accessibilityLabel(label).accessibilityIdentifier(label)
    }

    private func more(_ l: Layer) -> some View {
        Menu {
            Button("Duplicate", systemImage: "plus.square.on.square") { model.duplicate() }
            Button("Copy", systemImage: "doc.on.doc") { model.copy() }
            if !l.effects.isEmpty { Button("Copy effects", systemImage: "camera.filters") { model.copyEffects() } }
            if EditorModel.clipboard.look != nil, l.isVisual { Button("Paste effects", systemImage: "doc.on.clipboard") { model.pasteEffects() } }
            Divider()
            Button(l.hidden ? "Show" : "Hide", systemImage: l.hidden ? "eye" : "eye.slash") { model.edit { $0[l.id]?.hidden.toggle() } }
            Button(l.locked ? "Unlock" : "Lock", systemImage: l.locked ? "lock.open" : "lock") { model.edit { $0[l.id]?.locked.toggle() } }
            Button("Bring forward", systemImage: "square.2.layers.3d.top.filled") { model.reorder(1) }
            Button("Send back", systemImage: "square.2.layers.3d.bottom.filled") { model.reorder(-1) }
            Divider()
            if model.canCut { Button("AI cutout", systemImage: "person.crop.rectangle") { model.openCutout() } }
            if l.kind == .video { Button("Extract audio", systemImage: "waveform") { model.extractAudio() } }
            Button("All edit tools", systemImage: "slider.horizontal.3") { model.panel = .edit }
        } label: { Mark(look: .symbol("ellipsis.circle"), size: 21).foregroundStyle(Color.paper).frame(width: 42, height: 42).contentShape(Rectangle()) }
            .accessibilityLabel("More").accessibilityIdentifier("More")
    }
}

/// A name that can be changed where it stands, on a thin line.
private struct NameField: View {
    var name: String
    var label: String
    var change: (String) -> Void
    var body: some View {
        TextField(label, text: Binding(get: { name }, set: change)).font(.strong).submitLabel(.done).lineLimit(1)
            .frame(maxWidth: .infinity).frame(height: 24).overlay(alignment: .bottom) { Color.lineStrong.frame(height: 1) }.padding(.top, 2).padding(.trailing, Gap.one)
            .accessibilityLabel(label).accessibilityIdentifier(label)
    }
}

// MARK: Controls under the picture

/// Seven controls, evenly spread.
struct StackControls: View {
    var model: EditorModel
    var fit: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            button(.symbol("arrow.uturn.backward"), "Undo") { model.undo() }.disabled(model.undoStack.isEmpty).opacity(model.undoStack.isEmpty ? 0.35 : 1)
            button(.symbol("arrow.uturn.forward"), "Redo") { model.redo() }.disabled(model.redoStack.isEmpty).opacity(model.redoStack.isEmpty ? 0.35 : 1)
            button(.glyph(.start), "Go to start", size: 23) { model.goToEdge(start: true) }
            button(.symbol(model.playing ? "pause.fill" : "play.fill"), model.playing ? "Pause" : "Play", size: 25) { model.toggle() }
            button(.glyph(.end), "Go to end", size: 23) { model.goToEdge(start: false) }
            copies
            view
        }.frame(height: 46).foregroundStyle(Color.paper)
    }

    private func button(_ look: Mark.Look, _ label: String, size: CGFloat = 20, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Mark(look: look, size: size).frame(maxWidth: .infinity).frame(height: 46).contentShape(Rectangle()) }.buttonStyle(Press()).accessibilityLabel(label).accessibilityIdentifier(label)
    }

    private var copies: some View {
        let board = EditorModel.clipboard, none = model.layer == nil && board.layers.isEmpty
        return Menu {
            if model.layer != nil {
                Button("Duplicate", systemImage: "plus.square.on.square") { model.duplicate() }
                Button("Copy", systemImage: "doc.on.doc") { model.copy() }
            }
            if !board.layers.isEmpty { Button("Paste layer", systemImage: "doc.on.clipboard") { model.paste() } }
        } label: { Mark(look: .symbol("plus.square.on.square"), size: 20).foregroundStyle(Color.paper).frame(maxWidth: .infinity).frame(height: 46).contentShape(Rectangle()) }
            .disabled(none).opacity(none ? 0.35 : 1).accessibilityLabel("Duplicate and paste").accessibilityIdentifier("Duplicate and paste")
    }

    private var view: some View {
        Menu {
            Button("Show the whole timeline", systemImage: "arrow.left.and.right.square", action: fit)
            Button("Back one frame", systemImage: "backward.frame") { model.step(-1) }
            Button("Forward one frame", systemImage: "forward.frame") { model.step(1) }
            Button("Beat marker", systemImage: "metronome") { model.toggleBeat() }
            Toggle("Snap in the timeline", systemImage: "dot.squareshape.split.2x2", isOn: Binding(get: { model.snapping }, set: { model.snapping = $0 }))
        } label: {
            Mark(look: .symbol("viewfinder"), size: 21).overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(lineWidth: 1.6).frame(width: 9, height: 7) }
                .overlay(alignment: .top) { Image(systemName: "triangle.fill").font(.system(size: 4)).offset(y: -6) }
                .foregroundStyle(Color.paper).frame(maxWidth: .infinity).frame(height: 46).contentShape(Rectangle())
        }.accessibilityLabel("Timeline options").accessibilityIdentifier("Timeline options")
    }
}

// MARK: On the picture

/// While a layer is selected: a magnifier that lets fingers move the view, and motion blur for that layer.
struct StackOverlay: View {
    var model: EditorModel
    var body: some View {
        if let l = model.layer, l.isVisual, l.kind != .adjustment { ZStack {
            Button { model.viewing.toggle() } label: {
                Image(systemName: "plus.magnifyingglass").font(.system(size: 15, weight: .medium)).foregroundStyle(model.viewing ? Color.ink : .paper).frame(width: 28, height: 28)
                    .background(model.viewing ? Color.accent : .pressed.opacity(0.85), in: RoundedRectangle(cornerRadius: 7)).frame(width: 44, height: 44).contentShape(Rectangle())
            }.buttonStyle(Press()).padding(.leading, 13).padding(.top, Gap.one).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .accessibilityLabel("Zoom the view").accessibilityAddTraits(model.viewing ? .isSelected : []).accessibilityIdentifier("Zoom the view")
            Button { model.editLayer { $0.motionBlur.toggle() } } label: {
                Mark(look: .glyph(.blur), size: 21).foregroundStyle(l.motionBlur ? Color.accent : .soft).frame(width: 48, height: 48)
                    .background(Color.raised, in: Circle()).overlay { Circle().strokeBorder(l.motionBlur ? Color.accent : .lineStrong, lineWidth: 2) }.contentShape(Circle())
            }.buttonStyle(Press()).padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .accessibilityLabel("Motion blur").accessibilityAddTraits(l.motionBlur ? .isSelected : []).accessibilityIdentifier("Motion blur")
        } }
    }
}

// MARK: Adding

/// What the plus opens: kinds along the top, their choices below, text and the way out on the right.
struct StackAdd: View {
    enum Kind: String, CaseIterable { case shape = "Shape", media = "Media", audio = "Audio", stickers = "Stickers", object = "Object", library = "Library", tools = "Tools" }
    var model: EditorModel
    var close: () -> Void
    @AppStorage("stack add") private var kind = Kind.shape
    @State private var picks: [PhotosPickerItem] = []
    @State private var songs: [PhotosPickerItem] = []
    @State private var files = false

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        ForEach(Kind.allCases, id: \.self) { k in
                            Button { kind = k } label: { label(k.rawValue, Self.look(k), on: kind == k).frame(width: 48, height: 58) }
                                .buttonStyle(Press()).accessibilityAddTraits(kind == k ? .isSelected : []).accessibilityIdentifier("add-\(k.rawValue)")
                        }
                    }.padding(.horizontal, Gap.half)
                }.background(Color.raised)
                choices.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).background(Color.panel)
            }
            VStack(spacing: 0) {
                side("Text", "textformat") { model.addText() }
                side("Title", "textformat.size.larger") { model.addText("TITLE", size: 280) }
                side("Caption", "captions.bubble") { model.addText("Caption", size: 84, y: model.project.canvas.height * 0.34) }
                Button(action: close) { Image(systemName: "xmark").font(.system(size: 17, weight: .medium)).frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle()) }
                    .buttonStyle(Press()).accessibilityLabel("Close menu").accessibilityIdentifier("Close menu")
            }.frame(width: 64).background(Color.raised)
        }
        .foregroundStyle(Color.paper)
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 18, topTrailingRadius: 18))
        .onChange(of: picks) { _, new in guard !new.isEmpty else { return }; picks = []; Task { await model.importPicks(new) } }
        .onChange(of: songs) { _, new in guard !new.isEmpty else { return }; songs = []; Task { await model.importPicks(new, sound: true) } }
        .pickFiles($files, kind == .audio ? [.audio, .movie] : [.movie, .image, .audio], several: true) { urls in
            let sound = kind == .audio
            Task { for u in urls { await model.importFile(u, title: u.deletingPathExtension().lastPathComponent, sound: sound) } }
        }
    }

    private static func look(_ k: Kind) -> Mark.Look {
        switch k {
        case .shape: .glyph(.shapes); case .media: .symbol("photo.on.rectangle"); case .audio: .symbol("music.note"); case .stickers: .symbol("face.smiling")
        case .object: .symbol("cube.transparent"); case .library: .symbol("books.vertical"); case .tools: .symbol("wrench.adjustable")
        }
    }
    private func label(_ title: String, _ look: Mark.Look, on: Bool = false) -> some View {
        VStack(spacing: 5) { Mark(look: look, size: 20).frame(height: 24); Text(title).font(.badge).lineLimit(1).minimumScaleFactor(0.8) }.foregroundStyle(on ? Color.accent : .paper).contentShape(Rectangle())
    }
    private func side(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { label(title, .symbol(symbol)).frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle()) }.buttonStyle(Press()).accessibilityIdentifier("add-\(title)")
    }

    @ViewBuilder private var choices: some View {
        switch kind {
        case .shape:
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 6), spacing: 0) {
                    ForEach(Self.shapes, id: \.self) { s in
                        Button { model.addShape(s) } label: {
                            Path(s.path(in: CGRect(x: 0, y: 0, width: 34, height: 34)).cgPath).fill(Color.soft, style: FillStyle(eoFill: true)).frame(width: 34, height: 34).frame(maxWidth: .infinity).frame(height: 58).contentShape(Rectangle())
                        }.buttonStyle(Press()).accessibilityLabel(s.rawValue.capitalized)
                    }
                }.padding(.horizontal, Gap.one).padding(.top, Gap.half)
            }
        case .media:
            HStack(spacing: Gap.one) {
                VStack(spacing: Gap.one) {
                    PhotosPicker(selection: $picks, matching: .any(of: [.videos, .images])) { tile("All photos", "square.grid.3x2.fill") }.accessibilityIdentifier("Photos")
                    Button { files = true } label: { tile("From Files", "folder") }.accessibilityIdentifier("Files")
                    if !EditorModel.clipboard.layers.isEmpty { Button { model.paste() } label: { tile("Paste", "doc.on.clipboard") } }
                }.buttonStyle(Press()).frame(width: 84)
                // The newest pictures right here. iOS draws them itself, so the app never sees what is not chosen.
                PhotosPicker(selection: $picks, maxSelectionCount: 1, selectionBehavior: .continuous, matching: .any(of: [.videos, .images])) { Text("Photos") }
                    .photosPickerStyle(.inline).photosPickerDisabledCapabilities([.search, .collectionNavigation, .selectionActions, .stagingArea]).photosPickerAccessoryVisibility(.hidden, edges: .all)
                    .clipShape(RoundedRectangle(cornerRadius: Round.control))
            }.padding(Gap.one)
        case .audio:
            grid {
                Button { files = true } label: { tile("From Files", "square.and.arrow.down", tall: true) }.accessibilityIdentifier("Music files")
                PhotosPicker(selection: $songs, maxSelectionCount: 1, matching: .videos) { tile("Sound of a video", "waveform", tall: true) }
            }
        case .stickers: StickerShelf(model: model)
        case .object:
            grid {
                Button { model.addNull() } label: { tile("Null", "scope", tall: true) }.accessibilityIdentifier("add-Null")
                Button { model.addAdjustment() } label: { tile("Adjustment", "circle.lefthalf.filled", tall: true) }.accessibilityIdentifier("add-Adjustment")
                Button { model.rigAll() } label: { tile("Camera rig", "video", tall: true) }
            }
        case .library:
            let used = model.mediaInUse
            if used.isEmpty { Text("Clips you add to this project show up here, ready to be used again.").font(.note).foregroundStyle(Color.muted).multilineTextAlignment(.center).padding(Gap.three).frame(maxHeight: .infinity) }
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Gap.one), count: 3), spacing: Gap.one) {
                    ForEach(used) { l in
                        Button { model.addAgain(l) } label: {
                            Color.raised.aspectRatio(16 / 10, contentMode: .fit)
                                .overlay { if let name = l.media, let i = Reel.shared.strips[name]?.frames.first, l.kind != .audio { Image(decorative: i, scale: 1).resizable().scaledToFill().allowsHitTesting(false) } else { Image(systemName: l.kind.symbol).foregroundStyle(l.kind.bright) } }
                                .overlay(alignment: .bottomLeading) { Text(l.name).font(.badge).lineLimit(1).padding(3).background(Color.ink.opacity(0.6)) }
                                .clipShape(RoundedRectangle(cornerRadius: 6)).contentShape(Rectangle())
                        }.buttonStyle(Press()).accessibilityLabel("Add \(l.name) again").task { Reel.shared.load(l) }
                    }
                }.padding(Gap.one)
            }
        case .tools:
            grid {
                Button { model.withClip(sound: true) { await model.caption() } } label: { tile("Captions", "captions.bubble", tall: true) }
                Button { model.withClip(sound: true) { await model.findBeats() } } label: { tile("Find beats", "metronome", tall: true) }
                Button { model.withClip(sound: false) { model.openCutout() } } label: { tile("AI cutout", "person.crop.rectangle", tall: true) }
                Button { model.withClip(sound: true) { model.cutToBeats() } } label: { tile("Cut to beats", "scissors", tall: true) }
            }
        }
    }

    private static let shapes: [ShapeKind] = [.ellipse, .rounded, .plus, .ring, .triangle, .bubble, .pie, .hexagon, .diamond, .pentagon, .octagon, .star, .heart, .burst, .flower, .rectangle, .arrow, .trapezoid]
    private func grid<V: View>(@ViewBuilder _ tiles: () -> V) -> some View {
        ScrollView { LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Gap.one), count: 4), spacing: Gap.one, content: tiles).padding(Gap.one) }.buttonStyle(Press())
    }
    private func tile(_ title: String, _ symbol: String, tall: Bool = false) -> some View {
        VStack(spacing: tall ? Gap.one : Gap.half) { Image(systemName: symbol).font(.system(size: tall ? 21 : 16, weight: .regular)).frame(height: tall ? 24 : 18); Text(title).font(.badge).multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.8) }
            .foregroundStyle(Color.paper).padding(Gap.half).frame(maxWidth: .infinity, minHeight: tall ? 78 : 44, maxHeight: tall ? 78 : 62).background(Color.tile, in: RoundedRectangle(cornerRadius: 6)).contentShape(Rectangle())
    }
}

/// Emoji by theme. Each one becomes a layer that can be moved and animated.
struct StickerShelf: View {
    var model: EditorModel
    var flat = false   // inside something that scrolls already
    @State private var shelf = "Hearts"
    private static let all: [(String, String)] = [
        ("Hearts", "❤️🧡💛💚💙💜🖤🤍🤎💔❣️💕💞💓💗💖💘💝💟❤️‍🔥"), ("Stars", "⭐️🌟💫🎆🌠🔥💥⚡️☄️🌈☀️🌙🌚🌍🪐❄️💧🌊🫧🎇"),
        ("Arrows and marks", "⬆️↗️➡️↘️⬇️↙️⬅️↖️🔄✅❌❗️❓‼️💯🔴🟡🟢🔵⚫️"), ("Faces", "😀😂🥹😍😎🥳😭😡🤯🥶🤔😴👀💀👻👽🤖😈👑🫶"), ("Music", "🎵🎶🎧🎤🎸🥁🎹🎬📸🎮🏆🎯🎉🎁🚀💎💸🧨🕹️📀"),
    ]

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) { Tabs(Self.all.map(\.0), $shelf).padding(.horizontal, Gap.two) }
            if flat { grid } else { ScrollView { grid } }
        }
    }
    private var grid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 5), spacing: 0) {
            ForEach(Array((Self.all.first { $0.0 == shelf } ?? Self.all[0]).1.map(String.init).enumerated()), id: \.offset) { _, s in
                Button { model.addSticker(s) } label: { Text(s).font(.system(size: 34)).frame(maxWidth: .infinity).frame(height: 54).contentShape(Rectangle()) }.buttonStyle(Press()).accessibilityIdentifier("sticker-\(s)")
            }
        }.padding(.horizontal, Gap.one).id(shelf)
    }
}

// MARK: The selected layer's tools

struct StackTools: View {
    var model: EditorModel
    @State private var page: Int? = 0
    @State private var graph = false

    var body: some View {
        Group { if model.panel == .tools || model.panel == .add || !model.panel.fits(model.layer) { home } else { opened } }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).background(Color.panel)
            .onChange(of: model.panel) { graph = false }.onChange(of: model.selection) { page = 0 }
    }

    // MARK: All tools

    private struct Tool: Identifiable { var title: String; var symbol: String; var panel: Panel?; var id: String { title } }
    private func tools(_ l: Layer) -> [Tool] {
        let words = l.kind == .text ? "Edit Text" : "Edit Shape"
        let all = [Tool(title: "Color & Fill", symbol: "paintpalette", panel: .color), Tool(title: "Border & Shadow", symbol: "square.on.square.squareshape.controlhandles", panel: .shadow),
                   Tool(title: "Blending & Opacity", symbol: "square.3.layers.3d.top.filled", panel: .blend), Tool(title: "Move & Transform", symbol: "move.3d", panel: .move),
                   Tool(title: words, symbol: l.kind == .text ? "textformat" : "square.on.circle", panel: .content)]
            + (model.canCut ? [Tool(title: "AI Cutout", symbol: "person.crop.rectangle", panel: nil)] : [])
            + [Tool(title: "Presets", symbol: "star", panel: .looks), Tool(title: "Effects", symbol: "rays", panel: .effects), Tool(title: "Parent & Group", symbol: "link", panel: .link),
               Tool(title: "Volume & Beats", symbol: "speaker.wave.2", panel: .sound), Tool(title: "Edit Clip", symbol: "slider.horizontal.3", panel: .edit)]
        return all.filter { $0.panel?.fits(l) ?? true }
    }

    @ViewBuilder private var home: some View {
        if let l = model.layer {
            let all = tools(l), first = Array(all.prefix(7)), second = Array(all.dropFirst(7))
            VStack(spacing: 10) {
                quick(l)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        sheet(first, top: 3).containerRelativeFrame(.horizontal).id(0)
                        if !second.isEmpty { sheet(second, top: 4).containerRelativeFrame(.horizontal).id(1) }
                    }.scrollTargetLayout()
                }.scrollTargetBehavior(.paging).scrollPosition(id: $page).scrollDisabled(second.isEmpty).frame(height: 120)
                if !second.isEmpty { HStack(spacing: Gap.one) { ForEach(0..<2, id: \.self) { i in Circle().fill(i == (page ?? 0) ? Color.paper : .faint).frame(width: 6, height: 6) } }.accessibilityHidden(true) }
            }.padding(.top, 15).frame(maxWidth: 560)
        }
    }

    /// Speed, the three cuts and mute, in one row of five equal parts.
    private func quick(_ l: Layer) -> some View {
        GeometryReader { geo in
            let w = (geo.size.width - 12) / 5
            HStack(spacing: 6) {
                key("Speed", .symbol("gauge.with.needle"), fits: l.hasSpeed) { show(.speed) }.frame(width: w).clipShape(RoundedRectangle(cornerRadius: 6))
                HStack(spacing: 1) {
                    key("Cut the start", .glyph(.trimStart)) { model.trim(start: true) }
                    key("Split", .glyph(.split)) { model.split() }
                    key("Cut the end", .glyph(.trimEnd)) { model.trim(start: false) }
                }.frame(width: w * 3).clipShape(RoundedRectangle(cornerRadius: 6))
                key(model.muted ? "Unmute" : "Mute", .symbol(model.muted ? "speaker.slash" : "speaker.wave.2"), fits: l.hasSpeed) { model.toggleMute() }.frame(width: w).clipShape(RoundedRectangle(cornerRadius: 6))
            }
        }.frame(height: 38).padding(.horizontal, 22)
    }
    private func key(_ label: String, _ look: Mark.Look, fits: Bool = true, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Mark(look: look, size: 20).foregroundStyle(Color.paper).opacity(fits ? 1 : 0.35).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.raised.opacity(fits ? 1 : 0.6)).contentShape(Rectangle()) }
            .buttonStyle(Press()).disabled(!fits).accessibilityLabel(label).accessibilityIdentifier(label)
    }

    /// Wide tiles on top and the rest below, as on the real thing.
    private func sheet(_ tools: [Tool], top: Int) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) { ForEach(tools.prefix(top)) { tile($0) } }
            HStack(spacing: 6) { ForEach(tools.dropFirst(top)) { tile($0) } }
            Spacer(minLength: 0)
        }.padding(.horizontal, 22).frame(height: 120)
    }
    private func tile(_ t: Tool) -> some View {
        Button { if let p = t.panel { show(p) } else { model.openCutout() } } label: {
            VStack(spacing: 6) { Image(systemName: t.symbol).font(.system(size: 20, weight: .regular)).foregroundStyle(Color.paper).frame(height: 24); Text(t.title).font(.badge).foregroundStyle(Color.soft).lineLimit(1).minimumScaleFactor(0.75) }
                .padding(.horizontal, Gap.half).frame(maxWidth: .infinity).frame(height: 57).background(Color.raised, in: RoundedRectangle(cornerRadius: 6)).contentShape(Rectangle())
        }.buttonStyle(Press()).accessibilityLabel(t.title).accessibilityIdentifier("tile-\(t.panel?.rawValue ?? "AI cutout")")
    }

    /// Opens a tool with the value in focus that its diamond and its graph belong to.
    private func show(_ p: Panel) {
        switch p {
        case .move: if case .prop(let q) = model.param, Prop.transform.contains(q) { } else { model.param = .prop(.x) }
        case .blend: model.param = .prop(.opacity)
        case .speed: model.param = .prop(.speed)
        case .sound: model.param = .prop(.volume)
        default: break
        }
        model.panel = p
    }

    // MARK: One tool

    /// The value the rail's diamond works on, if this tool shows it.
    private var focus: ParamRef? {
        guard let l = model.layer else { return nil }
        switch (model.panel, model.param) {
        case (.move, .prop(let p)): return Prop.transform.contains(p) ? model.param : nil
        case (.blend, .prop(.opacity)), (.speed, .prop(.speed)), (.sound, .prop(.volume)): return model.param
        case (.effects, .effect), (.color, .effect), (.shadow, .effect): return l[model.param] == nil ? nil : model.param
        default: return nil
        }
    }

    private var opened: some View {
        let ref = focus, keys = ref.flatMap { model.layer?[$0] }, on = keys?.keyIndex(at: model.local, tolerance: model.tolerance) != nil
        return HStack(spacing: 0) {
            VStack(spacing: 0) {
                rail("arrow.left", "All tools") { if graph { graph = false } else { model.panel = .tools } }
                if let ref {
                    rail(on ? "diamond.fill" : "diamond", "Keyframe", on: on) { model.toggleKey(ref) }
                    rail("chart.xyaxis.line", "Graph", on: graph) { graph.toggle() }
                }
                Spacer(minLength: 0)
                if let n = keys?.keys.count, n > 1 { HStack(spacing: 0) { step("chevron.left", "Previous key", -1); step("chevron.right", "Next key", 1) }.padding(.bottom, Gap.half) }
            }.frame(width: 52).background(Color.raised.opacity(0.6))
            if graph, ref != nil { GraphPanel(model: model) } else { PanelView(model: model, tabs: false) }
        }
    }
    private func rail(_ symbol: String, _ label: String, on: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 18, weight: .regular)).contentTransition(.symbolEffect(.replace)).foregroundStyle(on ? Color.accent : .paper).frame(width: 52, height: 48).contentShape(Rectangle()) }
            .buttonStyle(Press()).accessibilityLabel(label).accessibilityAddTraits(on ? .isSelected : []).accessibilityIdentifier(label)
    }
    private func step(_ symbol: String, _ label: String, _ way: Int) -> some View {
        Button { model.jumpKey(way) } label: { Image(systemName: symbol).font(.icon(13)).frame(width: 26, height: 40).contentShape(Rectangle()) }.buttonStyle(Press()).accessibilityLabel(label).accessibilityIdentifier(label)
    }
}

// MARK: What these screens ask of the editor

extension EditorModel {
    /// One of each file the project uses, newest first.
    var mediaInUse: [Layer] {
        var seen = Set<String>()
        return project.layers.reversed().filter { l in l.media.map { seen.insert("\($0)\(l.kind == .audio)").inserted } ?? false }
    }
    /// The same file once more, whole and without what was done to the first one.
    func addAgain(_ l: Layer) {
        guard let name = l.media else { return }
        Task {
            do {
                var new = try await Media.layer(for: name, title: l.name)
                if l.kind == .audio { new.kind = .audio }
                add(new)
            } catch { message = "Could not add \(l.name). \(error.localizedDescription)" }
        }
    }
    /// Runs a tool on the selected clip, or on the one under the playhead.
    func withClip(sound: Bool, _ run: @escaping () async -> Void) {
        func fits(_ l: Layer) -> Bool { sound ? l.hasSpeed : l.kind == .video || l.kind == .image }
        if layer.map(fits) != true {
            let all = project.layers.reversed().filter { fits($0) && !$0.hidden }
            guard let l = all.first(where: { time >= $0.start && time < $0.end }) ?? all.first else { message = sound ? "Add a song or a clip with sound first." : "Add a video or a picture first."; return }
            selection = l.id
        }
        Task { await run() }
    }
    func importPicks(_ items: [PhotosPickerItem], sound: Bool = false) async {
        for item in items {
            do {
                guard let f = try await item.loadTransferable(type: PickedFile.self) else { message = "That item could not be read."; continue }
                await importFile(f.url, title: "\(sound ? "Sound" : "Clip") \(project.layers.count + 1)", sound: sound)
                try? FileManager.default.removeItem(at: f.url)
            } catch { message = error.localizedDescription }
        }
    }
}

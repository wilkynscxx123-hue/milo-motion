import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// 100, 12.5 or 0.25: no digits that say nothing.
func short(_ v: Double) -> String {
    let text = String(format: abs(v) < 10 ? "%.2f" : abs(v) < 100 ? "%.1f" : "%.0f", v)
    guard text.contains(".") else { return text }
    let cut = text.replacing(#/\.?0+$/#, with: "")
    return cut == "-0" ? "0" : cut
}

/// One value: key button, slider, and a number you can tap to type.
struct ParamRow: View {
    var model: EditorModel
    var ref: ParamRef
    var title: String
    var range: ClosedRange<Double>
    @State private var typing = false
    @State private var text = ""
    @Environment(\.dials) private var dials

    var body: some View {
        let value = model.value(ref), animated = model.layer?[ref]
        let onKey = animated?.keyIndex(at: model.local, tolerance: model.tolerance) != nil
        HStack(spacing: Gap.one) {
            if dials {
                let on = model.param == ref
                Button { model.param = ref } label: {
                    Text(title).font(.badge).lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.8).foregroundStyle(on ? Color.ink : .paper).padding(.horizontal, Gap.half).frame(width: 74, height: 34)
                        .background(on ? Color.accent : .raised, in: RoundedRectangle(cornerRadius: 9))
                        .overlay(alignment: .topTrailing) { if animated?.keys.isEmpty == false { Image(systemName: onKey ? "diamond.fill" : "diamond").font(.system(size: 8, weight: .bold)).foregroundStyle(on ? Color.ink : .accent).padding(3) } }
                }.accessibilityLabel("Choose \(title)").accessibilityAddTraits(on ? .isSelected : [])
            } else { Button { model.toggleKey(ref) } label: {
                Image(systemName: onKey ? "diamond.fill" : animated?.keys.isEmpty == false ? "diamond.lefthalf.filled" : "diamond").frame(width: 32, height: 36).contentShape(Rectangle())
            }.foregroundStyle(animated?.keys.isEmpty == false ? Color.accent : .faint).accessibilityLabel("\(onKey ? "Remove" : "Add") key for \(title)")
            Button { model.param = ref } label: { Text(title).font(.label).lineLimit(1).minimumScaleFactor(0.8).frame(width: 82, alignment: .leading) }
                .foregroundStyle(model.param == ref ? Color.accent : .paper) }
            Fader(value: Binding(get: { min(max(value, range.lowerBound), range.upperBound) }, set: { model.set(ref, $0) }), range: range, label: title)
            Button { text = String(format: "%g", (value * 100).rounded() / 100); typing = true } label: {
                Text(short(value)).font(.label).frame(width: 52, height: 32).surface(radius: Round.control)
            }.foregroundStyle(Color.paper).accessibilityLabel("Type \(title)")
        }
        .alert(title, isPresented: $typing) {
            TextField("Value", text: $text).keyboardType(.numbersAndPunctuation)
            Button("Set") { if let v = Double(text.replacing(",", with: ".")), v.isFinite { model.set(ref, min(max(v, limits.lowerBound), limits.upperBound)) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    /// Typing may go past the slider for positions and angles, but not where that makes no sense.
    private var limits: ClosedRange<Double> {
        if case .prop(let p) = ref, [.x, .y, .rotation, .anchorX, .anchorY, .scale, .width, .height].contains(p) { return (p == .scale ? 0 : -20000)...20000 }
        return range
    }
}

struct EffectMenu: View {
    var model: EditorModel
    @State private var open = false
    var body: some View {
        Button { open = true } label: { Label("Add effect", systemImage: "plus") }.buttonStyle(Chip(on: true))
            .sheet(isPresented: $open) { EffectLibrary(model: model).preferredColorScheme(Desk.shared.scheme).tint(.accent) }
    }
}

struct EffectControls: View {
    var model: EditorModel
    var effect: Effect
    @State private var folded = false
    private var title: String { EffectSpec.title(effect.type) }
    var body: some View {
        VStack(spacing: Gap.half) {
            HStack {
                Button { Motion.run { folded.toggle() } } label: {
                    HStack(spacing: Gap.one) {
                        Image(systemName: "chevron.down").font(.icon(11)).foregroundStyle(Color.muted).rotationEffect(.degrees(folded ? -90 : 0))
                        Text(title).font(.section).foregroundStyle(effect.enabled ? Color.paper : .muted).lineLimit(1)
                        Spacer(minLength: 0)
                    }.frame(minHeight: 40).contentShape(Rectangle())
                }.buttonStyle(Press()).accessibilityLabel(title).accessibilityValue(folded ? "Folded" : "Open").accessibilityIdentifier("fold-\(effect.type)")
                if model.layer?.chain != nil {
                    IconButton(symbol: "arrow.up", label: "Move \(title) earlier") { model.editLayer { $0.moveEffect(effect.id, by: -1) } }
                    IconButton(symbol: "arrow.down", label: "Move \(title) later") { model.editLayer { $0.moveEffect(effect.id, by: 1) } }
                }
                IconButton(symbol: effect.enabled ? "eye" : "eye.slash", label: "Toggle \(title)") {
                    model.editLayer { l in if let i = l.effects.firstIndex(where: { $0.id == effect.id }) { l.effects[i].enabled.toggle() } }
                }
                IconButton(symbol: "trash", label: "Remove \(title)") { model.editLayer { $0.removeEffect(effect.id) }; model.node = nil }
            }
            if !folded, let spec = EffectSpec.named(effect.type) {
                EffectRows(model: model, effect: effect, spec: spec)
                if spec.inputs > 1 { Text("Uses two inputs. Wire the second one in the node view.").font(.micro).foregroundStyle(Color.muted) }
            }
        }
    }
}

/// The values of an effect. Three that make a color share one row, and a few fixed choices become buttons.
struct EffectRows: View {
    var model: EditorModel
    var effect: Effect
    var spec: EffectSpec
    var body: some View {
        ForEach(spec.params.filter { $0.color == nil || $0.key.hasSuffix(" R") }, id: \.key) { p in
            if let name = p.color { ColorRow(model: model, id: effect.id, name: name) }
            else if !p.choices.isEmpty { ChoiceRow(model: model, ref: .effect(effect.id, p.key), title: p.key, choices: p.choices) }
            else { ParamRow(model: model, ref: .effect(effect.id, p.key), title: p.key, range: p.min...p.max) }
        }
        if let (title, hint) = Self.studies[effect.type] {
            VStack(alignment: .leading, spacing: Gap.one) {
                Button { model.study(effect) } label: { Label(title, systemImage: "viewfinder").frame(maxWidth: .infinity) }.buttonStyle(Chip(on: true)).disabled(model.working != nil).accessibilityIdentifier("study")
                Text(hint).font(.micro).foregroundStyle(Color.muted).frame(maxWidth: .infinity, alignment: .leading)
            }.padding(.vertical, Gap.half)
        }
    }
    /// Effects that need to look through the clip first.
    private static let studies = [
        "Stabilizer": ("Study the clip", "Goes through the clip once on this phone. After that the picture stays steady."),
        "Object Tracking": ("Follow it", "Drag the blue box onto something in the picture. Milo follows it from the playhead on and makes a layer that other layers can have as their parent."),
        "Face Tracking": ("Follow the face", "Makes a layer that stays on the largest face. Other layers can have it as their parent."),
    ]
}

private struct ColorRow: View {
    var model: EditorModel
    var id: UUID
    var name: String
    private var refs: [ParamRef] { ["R", "G", "B"].map { .effect(id, "\(name) \($0)") } }

    var body: some View {
        let keys = model.layer?[refs[0]], onKey = keys?.keyIndex(at: model.local, tolerance: model.tolerance) != nil
        let now = refs.map { min(max(model.value($0) / 100, 0), 1) }
        HStack(spacing: Gap.one) {
            Button {
                let t = model.local, tol = model.tolerance
                model.param = refs[0]
                model.editLayer { l in for r in refs { l[r]?.toggleKey(at: t, tolerance: tol) } }
            } label: { Image(systemName: onKey ? "diamond.fill" : keys?.keys.isEmpty == false ? "diamond.lefthalf.filled" : "diamond").frame(width: 32, height: 36).contentShape(Rectangle()) }
                .foregroundStyle(keys?.keys.isEmpty == false ? Color.accent : .faint).accessibilityLabel("\(onKey ? "Remove" : "Add") key for \(name)")
            Text(name).font(.label).lineLimit(1).minimumScaleFactor(0.8).frame(width: 82, alignment: .leading)
            Swatches(now: RGBA(r: now[0], g: now[1], b: now[2], a: 1), label: name) { c in
                let t = model.local, tol = model.tolerance
                model.editLayer("color\(name)") { l in for (r, v) in zip(refs, [c.r, c.g, c.b]) { l[r]?.set(min(max(v, 0), 1) * 100, at: t, tolerance: tol) } }
            }
        }
    }
}

private struct ChoiceRow: View {
    var model: EditorModel
    var ref: ParamRef
    var title: String
    var choices: [String]
    var body: some View {
        HStack(spacing: Gap.one) {
            Text(title).font(.label).lineLimit(1).minimumScaleFactor(0.8).frame(width: 82, alignment: .leading).padding(.leading, 40)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack { ForEach(Array(choices.enumerated()), id: \.offset) { i, c in Button(c) { model.set(ref, Double(i)) }.buttonStyle(Chip(on: Int(model.value(ref).rounded()) == i)) } }
            }
        }.frame(height: 40)
    }
}

/// A few colors at hand, and the system's picker for every other one.
struct Swatches: View {
    var now: RGBA
    var label: String
    var choose: (RGBA) -> Void
    private static let all: [UInt32] = [0xFFFFFF, 0x000000, 0xFF3B30, 0xFF9500, 0xFFCC00, 0x34C759, 0x32D2E6, 0x2F7BFF, 0x5E5CE6, 0xFF4FA3, 0x8E8E93]
    var body: some View {
        HStack(spacing: Gap.one) {
            ColorPicker(label, selection: Binding(get: { Color(now) }, set: { choose($0.rgba) }), supportsOpacity: false).labelsHidden()
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Gap.one) {
                    ForEach(Self.all, id: \.self) { h in
                        let c = Color(hex: h)
                        Button { choose(RGBA(r: Double(h >> 16 & 255) / 255, g: Double(h >> 8 & 255) / 255, b: Double(h & 255) / 255, a: 1)) } label: {
                            Circle().fill(c).overlay { Circle().strokeBorder(Color.lineStrong, lineWidth: 1) }.frame(width: 26, height: 26).frame(width: 30, height: 36).contentShape(Rectangle())
                        }.buttonStyle(Press()).accessibilityLabel("\(label) \(String(h, radix: 16))")
                    }
                }
            }
        }
    }
}

struct PickedFile: Transferable {
    var url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try keep($0) }
        FileRepresentation(importedContentType: .image) { try keep($0) }
    }
    private static func keep(_ f: ReceivedTransferredFile) throws -> PickedFile {
        let to = URL.temporaryDirectory.appending(path: UUID().uuidString + "." + f.file.pathExtension)
        try FileManager.default.copyItem(at: f.file, to: to)
        return PickedFile(url: to)
    }
}

/// What can be added, by kind.
struct SourceTabs: View {
    var model: EditorModel
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) { Tabs(items: Source.allCases, selection: Binding(get: { model.source }, set: { model.source = $0 })) { $0.rawValue } }
    }
}

struct PanelView: View {
    @Bindable var model: EditorModel
    var tabs = true   // off where the bar above already shows them
    var bare = false  // inside something that scrolls already
    @State private var picks: [PhotosPickerItem] = []
    @State private var files = false
    @State private var naming = false
    @State private var importing = false
    @State private var swapping = false
    @State private var choosing = false
    @State private var swap: PhotosPickerItem?
    @State private var name = ""
    @State private var search = ""
    @FocusState private var writing: Bool

    var body: some View {
        Group { if bare { inside } else { ScrollView { inside }.accessibilityIdentifier("panel") } }
        .background(Color.panel)
        .onChange(of: picks) { _, new in
            guard !new.isEmpty else { return }
            picks = []
            Task { await model.importPicks(new) }
        }
        .pickFiles($files, [.audio, .movie, .image], several: true) { urls in
            Task { for u in urls { await model.importFile(u, title: u.deletingPathExtension().lastPathComponent) } }
        }
        .alert("Save look", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Save") { if let l = model.layer { Presets.shared.looks.append(Look(name: name.isEmpty ? "Look \(Presets.shared.looks.count + 1)" : name, props: l.props.filter { !$0.value.keys.isEmpty }, effects: l.effects, wires: l.wires)) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var inside: some View {
            VStack(alignment: .leading, spacing: Gap.one) {
                switch model.panel {
                case .tools: tools
                case .add: add
                case .edit: edit
                case .move: ForEach(Prop.transform, id: \.self) { row($0) }; blurToggle
                case .effects: effects
                case .looks: looks
                case .content: content
                case .speed: speed
                case .sound: sound
                case .blend: blend
                case .link: link
                case .color: paint
                case .shadow: switched("Outline", "Border"); switched("Drop Shadow", "Shadow")
                }
            }.padding(Gap.two).frame(maxWidth: .infinity, alignment: .leading).arrive().id(model.panel).buttonStyle(Press())
    }

    private func row(_ p: Prop) -> some View { ParamRow(model: model, ref: .prop(p), title: p.rawValue, range: p.range) }
    private func button(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: symbol) }.buttonStyle(Chip())
    }

    private var add: some View {
        Group {
            if tabs { SourceTabs(model: model) }
            switch model.source {
            case .media:
                LazyVGrid(columns: Self.tiles, spacing: Gap.one) {
                    PhotosPicker(selection: $picks, matching: .any(of: [.videos, .images])) { Tile(title: "Photos", symbol: "photo.on.rectangle") }
                    tile("Files", "folder") { files = true }
                    if !EditorModel.clipboard.layers.isEmpty { tile("Paste layer", "doc.on.clipboard") { model.paste() } }
                }
            case .audio:
                LazyVGrid(columns: Self.tiles, spacing: Gap.one) {
                    tile("Music files", "music.note") { files = true }
                    if model.layer?.kind == .video { tile("From this clip", "waveform") { model.extractAudio() } }
                }
            case .shape:
                ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: Gap.one) {
                    ForEach(ShapeKind.allCases, id: \.self) { s in
                        Button { model.addShape(s) } label: {
                            Path(s.path(in: CGRect(x: 0, y: 0, width: 30, height: 30)).cgPath).fill(LayerKind.shape.tint, style: FillStyle(eoFill: true)).frame(width: 30, height: 30)
                                .frame(width: 62, height: 56).surface()
                        }.accessibilityLabel(s.rawValue.capitalized)
                    }
                } }
            case .text:
                LazyVGrid(columns: Self.tiles, spacing: Gap.one) {
                    tile("Plain", "textformat") { model.addText() }
                    tile("Big title", "textformat.size.larger") { model.addText("TITLE", size: 280) }
                    tile("Caption", "captions.bubble") { model.addText("Caption", size: 84, y: model.project.canvas.height * 0.34) }
                    tile("Glow title", "sun.max") { model.addText("GLOW", size: 260, look: ["Gradient Fill", "Deep Glow"]) }
                }
            case .sticker: StickerShelf(model: model, flat: true)
            case .object:
                LazyVGrid(columns: Self.tiles, spacing: Gap.one) {
                    tile("Null", "scope") { model.addNull() }
                    tile("Adjustment", "circle.lefthalf.filled") { model.addAdjustment() }
                    tile("Camera rig", "video.badge.waveform") { model.rigAll() }
                }
            }
        }
    }

    private static let tiles = Array(repeating: GridItem(.flexible(), spacing: Gap.one), count: 5)
    private func tile(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View { Button(action: action) { Tile(title: title, symbol: symbol) } }

    private var tools: some View {
        LazyVGrid(columns: Self.tiles, spacing: Gap.one) {
            Button { model.panel = .add } label: { Tile(title: "Add", symbol: "plus", color: .accent) }.accessibilityIdentifier("Add layer")
            if model.canCut { tile("AI cutout", "person.crop.rectangle") { model.openCutout() } }
            ForEach(Panel.bar.filter { $0.fits(model.layer) }) { p in
                Button { model.panel = p } label: { Tile(title: p.rawValue, symbol: p.symbol) }.accessibilityIdentifier("tile-\(p.rawValue)")
            }
            tile("Split", "square.split.2x1") { model.split() }
            tile("Duplicate", "plus.square.on.square") { model.duplicate() }
            Button { model.delete() } label: { Tile(title: "Delete", symbol: "trash", color: .danger) }
        }
    }

    private func heading(_ title: String) -> some View { Text(title).font(.section).padding(.top, Gap.one) }

    private var edit: some View {
        Group {
            Flow {
                button("Split", "scissors") { model.split() }
                button("Duplicate", "plus.square.on.square") { model.duplicate() }
                button("Copy", "doc.on.doc") { model.copy() }
                if !EditorModel.clipboard.layers.isEmpty { button("Paste", "doc.on.clipboard") { model.paste() } }
                button("Delete", "trash") { model.delete() }
                button("Delete and close gap", "arrow.left.to.line") { model.delete(ripple: true) }
            }
            if let l = model.layer {
                if l.kind == .video || l.kind == .image { heading(l.kind == .video ? "Clip" : "Picture"); picture(l) }
                if l.hasSpeed { heading("Sound"); hearing(l) }
                heading("Layer")
                Flow {
                    button("Bring forward", "square.2.layers.3d.top.filled") { model.reorder(1) }
                    button("Send back", "square.2.layers.3d.bottom.filled") { model.reorder(-1) }
                    button(l.locked ? "Unlock" : "Lock", l.locked ? "lock.open" : "lock") { model.edit { $0[l.id]?.locked.toggle() } }
                    button(l.hidden ? "Show" : "Hide", l.hidden ? "eye" : "eye.slash") { model.edit { $0[l.id]?.hidden.toggle() } }
                    if !l.hasSpeed, !model.project.beats.isEmpty { button("Cut to beats", "scissors.badge.ellipsis") { model.cutToBeats() } }
                }
            }
        }
    }

    private func picture(_ l: Layer) -> some View {
        Flow {
            button("Cutout", "person.crop.rectangle") { model.openCutout() }
            if l.kind == .video { button("Freeze frame", "snowflake") { Task { await model.freeze() } } }
            replace(l)
            PhotosPicker(selection: $swap, matching: .any(of: [.videos, .images])) { Label("Replace from Photos", systemImage: "photo.on.rectangle") }.buttonStyle(Chip())
                .onChange(of: swap) { _, item in
                    guard let item else { return }
                    swap = nil
                    Task {
                        do {
                            guard let f = try await item.loadTransferable(type: PickedFile.self) else { model.message = "That item could not be read."; return }
                            await model.replaceClip(f.url)
                            try? FileManager.default.removeItem(at: f.url)
                        } catch { model.message = error.localizedDescription }
                    }
                }
        }
    }

    private func hearing(_ l: Layer) -> some View {
        Flow {
            if l.kind == .video { button("Extract audio", "waveform") { model.extractAudio() } } else { replace(l) }
            button("Captions", "captions.bubble") { Task { await model.caption() } }
            button("Find beats", "metronome") { Task { await model.findBeats() } }
            if !model.project.beats.isEmpty { button("Cut to beats", "scissors.badge.ellipsis") { model.cutToBeats() } }
        }
    }

    private func replace(_ l: Layer) -> some View {
        button("Replace from Files", "arrow.triangle.2.circlepath") { swapping = true }
            .pickFiles($swapping, l.kind == .audio ? [.audio, .movie] : [.movie, .image]) { urls in Task { await model.replaceClip(urls[0]) } }
    }

    /// Color and shadow are effects too, so their keys, order and wires work like those of any other.
    private func switched(_ type: String, _ title: String) -> some View {
        let e = model.layer?.effects.first { $0.type == type }
        return VStack(spacing: Gap.half) {
            Toggle(title, isOn: Binding(get: { e?.enabled == true }, set: { on in
                model.editLayer { l in
                    if let i = l.effects.firstIndex(where: { $0.type == type }) { l.effects[i].enabled = on } else if on, let spec = EffectSpec.named(type) { l.addEffect(spec.make()) }
                }
            })).font(.strong).tint(.accent).frame(minHeight: 40).accessibilityIdentifier("switch-\(type)")
            if let e, e.enabled, let spec = EffectSpec.named(type) { EffectRows(model: model, effect: e, spec: spec) }
        }
    }

    @ViewBuilder private var paint: some View {
        if let l = model.layer {
            if l.kind == .text || l.kind == .shape {
                Swatches(now: l.color, label: "Color") { c in model.editLayer("color") { $0.color = RGBA(r: c.r, g: c.g, b: c.b, a: $0.color.a) } }
            } else if l.kind != .adjustment { switched("Fill", "Solid color") }
            if l.kind != .adjustment { switched("Gradient Fill", "Gradient") }
            switched("Color Adjust", "Adjust colors")
        }
    }

    private var blurToggle: some View {
        Toggle("Motion blur", isOn: Binding(get: { model.layer?.motionBlur ?? false }, set: { v in model.editLayer { $0.motionBlur = v } })).font(.note).tint(.accent)
    }

    private var effects: some View {
        Group {
            if let l = model.layer {
                Flow {
                    EffectMenu(model: model)
                    if !l.effects.isEmpty { button("Copy effects", "doc.on.doc") { model.copyEffects() } }
                    if EditorModel.clipboard.look != nil {
                        if EditorModel.clipboard.source != l.id { button("Paste effects", "doc.on.clipboard") { model.pasteEffects() } }
                        button("Paste to every clip", "square.stack.3d.down.right") { model.pasteEffectsEverywhere() }
                    }
                }
                if l.chain == nil { Text("Wired in the node view").font(.micro).foregroundStyle(Color.muted) }
                let ordered = l.chain?.compactMap { id in l.effects.first { $0.id == id } } ?? l.effects
                ForEach(ordered) { e in EffectControls(model: model, effect: e).padding(Gap.one).surface(radius: Round.card) }
                if l.effects.isEmpty { Text("No effects yet.").font(.note).foregroundStyle(Color.muted) }
            }
        }
    }

    private var looks: some View {
        Group {
            HStack {
                SearchField(prompt: "Search looks", text: $search, height: 36)
                button("Save this look", "square.and.arrow.down") { name = ""; naming = true }
            }
            button("Import a preset", "tray.and.arrow.down") { importing = true }.accessibilityIdentifier("import preset")
                .importing($importing) { model.message = $0 }
            let match = { (n: String) in search.isEmpty || n.localizedCaseInsensitiveContains(search) }
            heading("Transitions")
            Flow { ForEach(Presets.builtIn.filter { match($0.name) }) { k in Button(k.name) { model.editLayer { $0.apply(k) } }.buttonStyle(Chip()) } }
            heading("Filters")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: Gap.one)], spacing: Gap.one) {
                ForEach(Presets.filters.filter { match($0.0) }, id: \.0) { f in
                    let on = plainFilter?.params == Self.filter(f.1).params
                    Button { filter(f.1) } label: {
                        VStack(spacing: Gap.half) {
                            Color.raised.aspectRatio(16 / 10, contentMode: .fit)
                                .overlay { if let image = EffectSamples.shared.images["filter-" + f.0] { Image(uiImage: image).resizable().scaledToFill().allowsHitTesting(false) } }
                                .clipShape(RoundedRectangle(cornerRadius: Round.control))
                                .overlay { RoundedRectangle(cornerRadius: Round.control).strokeBorder(on ? Color.accent : .line, lineWidth: on ? 2 : 1) }
                            Text(f.0).font(.tiny).foregroundStyle(on ? Color.accent : .paper).lineLimit(1)
                        }.contentShape(Rectangle())
                    }.buttonStyle(Press()).accessibilityLabel(f.0).accessibilityAddTraits(on ? .isSelected : []).accessibilityIdentifier("filter-\(f.0)")
                }
            }.task { EffectSamples.shared.prepareFilters() }
            if !Presets.shared.looks.isEmpty {
                heading("Saved")
                Flow { ForEach(Presets.shared.looks.filter { match($0.name) }) { k in
                    Button(k.name) { model.editLayer { $0.apply(k) } }.buttonStyle(Chip())
                        .contextMenu { Button("Delete", role: .destructive) { Presets.shared.looks.removeAll { $0.id == k.id } } }
                } }
            }
        }
    }
    private static func filter(_ values: [String: Double]) -> Effect {
        var e = EffectSpec.named("Color Adjust")!.make()
        values.forEach { e.params[$0] = Animated($1) }
        return e
    }
    /// The colour effect without keyframes, which is what a filter leaves behind.
    private var plainFilter: Effect? { model.layer?.effects.first { $0.type == "Color Adjust" && $0.params.values.allSatisfy(\.keys.isEmpty) } }
    /// One tap swaps the filter instead of stacking another on top, and a second tap takes it off.
    private func filter(_ values: [String: Double]) {
        let old = plainFilter, new = Self.filter(values)
        model.editLayer { l in
            if let old { l.removeEffect(old.id) }
            if old?.params != new.params { l.addEffect(new) }
        }
    }

    @ViewBuilder private var content: some View {
        if let l = model.layer {
            if l.kind == .text {
                TextField("Text", text: Binding(get: { model.layer?.text ?? "" }, set: { v in model.editLayer("text") { $0.text = v; $0.name = v.isEmpty ? "Text" : String(v.prefix(24)) } }), axis: .vertical)
                    .lineLimit(1...4).field().accessibilityIdentifier("text field").focused($writing)
                    .task(id: l.id) {   // a new title opens ready to type
                        guard model.fresh == l.id else { return }
                        #if DEBUG
                        Demo.stallIfAsked()
                        #endif
                        // A busy phone can miss the request, and SwiftUI does not repeat it. Then the box itself is asked. Once the writing starts, `fresh` is cleared.
                        for n in 0..<20 {
                            try? await Task.sleep(for: .milliseconds(350))
                            guard !Task.isCancelled, model.fresh == l.id else { return }
                            if n == 0 { writing = true } else { Self.write(in: model.layer?.text ?? "") }
                        }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: UITextView.textDidBeginEditingNotification)) { note in
                        guard let box = note.object as? UITextView, box.text == model.layer?.text else { return }
                        DispatchQueue.main.async { place(box, l.id) }
                    }
                HStack(spacing: Gap.one) {
                    Button { choosing = true } label: { Label("All fonts", systemImage: "textformat") }.buttonStyle(Chip()).accessibilityIdentifier("All fonts")
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack { ForEach(Typeface.own + Typeface.phone) { f in Button { model.use(font: f.font) } label: { Text(f.name).font(.custom(f.font, size: 15)) }.buttonStyle(Chip(on: l.font == f.font)) } }
                    }
                }.frame(height: 40).sheet(isPresented: $choosing) { FontLibrary(model: model).preferredColorScheme(Desk.shared.scheme) }
            } else {
                Flow { ForEach(ShapeKind.allCases, id: \.self) { s in Button(s.rawValue.capitalized) { model.editLayer { $0.shape = s; $0.box?.lines = nil } }.buttonStyle(Chip(on: l.shape == s && l.box?.lines == nil)) } }
            }
            HStack {
                Text("Size").font(.note).frame(width: 56, alignment: .leading)
                Fader(value: Binding(get: { model.layer?.size ?? 100 }, set: { v in model.editLayer("size") { $0.size = v } }), range: 10...600, label: "Size")
                ColorPicker("Color", selection: Binding(get: { Color(model.layer?.color ?? RGBA(r: 1, g: 1, b: 1, a: 1)) }, set: { v in model.editLayer("color") { $0.color = v.rgba } })).labelsHidden()
            }
            if l.kind == .text {
                HStack(spacing: Gap.one) {
                    Text("Lines").font(.note).frame(width: 56, alignment: .leading)
                    ForEach(Lettering.Align.allCases, id: \.self) { a in
                        Button { letter { $0.align = a } } label: { Image(systemName: "text.align\(a.rawValue)").frame(minWidth: 24) }.buttonStyle(Chip(on: (l.lettering ?? Lettering()).align == a, height: 36))
                            .accessibilityLabel("Align \(a.rawValue)").accessibilityIdentifier("align-\(a.rawValue)")
                    }
                    Spacer(minLength: 0)
                    if l.lettering != nil { Button("Reset") { model.editLayer { $0.lettering = nil } }.buttonStyle(Chip(height: 36)).accessibilityLabel("Reset spacing and alignment") }
                }
                spacing("Letters", "Letter spacing", \.spacing, -15...80)
                spacing("Height", "Line height", \.leading, 60...220)
            }
        }
    }
    /// Opens the keyboard on the box that shows these words.
    private static func write(in text: String) {
        func box(_ v: UIView) -> UITextView? { (v as? UITextView).flatMap { $0.text == text && $0.isEditable ? $0 : nil } ?? v.subviews.lazy.compactMap(box).first }
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first, found = window.flatMap(box), took = found?.becomeFirstResponder() ?? false
        #if DEBUG
        NSLog("DEMO keyboard asked again, box %@, took it %@", found == nil ? "missing" : "there", took ? "yes" : "no")
        #endif
    }
    /// The first words replace the ones a new title comes with. After that, writing goes on at the end unless a tap chose a spot.
    private func place(_ box: UITextView, _ id: UUID) {
        let end = box.endOfDocument
        if model.fresh == id { box.selectedTextRange = box.textRange(from: box.beginningOfDocument, to: end) }
        else if box.selectedRange == NSRange(location: 0, length: 0) { box.selectedTextRange = box.textRange(from: end, to: end) }
        model.fresh = nil
    }
    private func letter(_ tag: String? = nil, _ change: (inout Lettering) -> Void) {
        model.editLayer(tag) { l in
            var how = l.lettering ?? Lettering()
            change(&how)
            l.lettering = how == Lettering() ? nil : how
        }
    }
    private func spacing(_ title: String, _ label: String, _ value: WritableKeyPath<Lettering, Double>, _ range: ClosedRange<Double>) -> some View {
        let now = (model.layer?.lettering ?? Lettering())[keyPath: value]
        return HStack {
            Text(title).font(.note).frame(width: 56, alignment: .leading)
            Fader(value: Binding(get: { (model.layer?.lettering ?? Lettering())[keyPath: value] }, set: { v in letter(label) { $0[keyPath: value] = v.rounded() } }), range: range, label: label)
            Text("\(Int(now))%").font(.label).foregroundStyle(Color.soft).frame(width: 48, alignment: .trailing)
        }
    }
    private var speed: some View {
        Group {
            row(.speed)
            Flow { ForEach([0.25, 0.5, 1, 1.5, 2, 4], id: \.self) { s in Button("\(s.formatted())×") { model.set(.prop(.speed), s) }.buttonStyle(Chip()) } }
            if model.layer?.kind == .video {
                Text("Smooth slow motion").font(.micro).foregroundStyle(Color.muted)
                Flow { ForEach(SlowMotion.allCases, id: \.self) { s in Button(s.rawValue) { model.editLayer { $0.slowMotion = s } }.buttonStyle(Chip(on: model.layer?.slowMotion == s)) } }
                Text("Optical flow shows when paused and in exports. While playing, the preview blends frames to stay smooth.").font(.micro).foregroundStyle(Color.muted)
            }
            Text("Add keys with the diamond for a speed ramp, then shape it in the graph.").font(.micro).foregroundStyle(Color.muted)
        }
    }

    private var sound: some View {
        Group {
            row(.volume)
            Flow {
                button("Fade in", "arrow.up.right") { fade(true) }
                button("Fade out", "arrow.down.right") { fade(false) }
                button("Find beats", "metronome") { Task { await model.findBeats() } }
            }
        }
    }
    private func fade(_ start: Bool) {
        model.editLayer { l in
            let d = min(0.5, l.duration / 2), full = l[.volume].at(l.duration / 2)
            var v = l[.volume]
            v.keys.removeAll { start ? $0.time <= d : $0.time >= l.duration - d }
            v = Animated(full, keys: v.keys + (start ? [Key(time: 0, value: 0), Key(time: d, value: full)] : [Key(time: l.duration - d, value: full), Key(time: l.duration, value: 0)]))
            l[.volume] = v
        }
    }

    private var blend: some View {
        Group {
            row(.opacity)
            Flow { ForEach(Blend.allCases, id: \.self) { b in Button(b.rawValue) { model.editLayer { $0.blend = b } }.buttonStyle(Chip(on: model.layer?.blend == b)) } }
        }
    }

    /// Groups change more than the layer itself, but a locked layer still stays where it is.
    private func change(_ c: (inout Project) -> Void) { if model.unlocked { model.edit(nil, c) } }

    @ViewBuilder private var link: some View {
        if let l = model.layer {
            let p = model.project
            Text("Parent: moves, turns and scales this layer with it").font(.micro).foregroundStyle(Color.muted)
            Flow {
                Button("None") { model.editLayer { $0.parent = nil } }.buttonStyle(Chip(on: l.parent == nil))
                ForEach(p.layers.filter { $0.id != l.id && $0.kind != .audio && $0.kind != .adjustment && !p.isLinked($0.id, to: l.id, by: \.parent) }) { o in
                    Button(o.name) { model.editLayer { $0.parent = o.id } }.buttonStyle(Chip(on: l.parent == o.id))
                }
            }
            heading("Group")
            Flow {
                if l.kind == .group { button("Ungroup", "square.stack.3d.up.slash") { change { $0.ungroup(l.id) } } }
                button("New group", "square.stack.3d.up") { var g: UUID?; change { g = $0.group([l.id]) }; if let g { model.selection = g } }
                if l.group != nil { button("Take out of group", "arrow.up.left") { let outer = l.group.flatMap { p[$0]?.group }; change { $0[l.id]?.group = outer } } }
                ForEach(p.layers.filter { $0.kind == .group && $0.id != l.group && !p.isLinked($0.id, to: l.id, by: \.group) }) { g in button("Into \(g.name)", "arrow.down.right") { change { $0[l.id]?.group = g.id } } }
            }
        }
    }
}

struct Tile: View {
    var title: String
    var symbol: String
    var color = Color.paper
    var on = false
    var named = true
    var slide: Namespace.ID?   // set in the tool bar, where one highlight moves between bare tools
    var body: some View {
        VStack(spacing: Gap.half) {
            Image(systemName: symbol).font(.icon(18)).frame(height: 21)
            if named { Text(title).font(.tiny).lineLimit(1).minimumScaleFactor(0.75) }
        }
        .foregroundStyle(on ? Color.accent : color).padding(.horizontal, Gap.half)
        .frame(maxWidth: .infinity, minHeight: named ? 56 : 44)
        .background {
            if slide == nil { Color.clear.surface() }
            else if on, let slide { Color.clear.surface(.pressed).matchedGeometryEffect(id: "tool", in: slide) }
        }
        .contentShape(Rectangle())
    }
}

/// Wraps chips onto new lines.
struct Flow: Layout {
    var gap: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { arrange(proposal.width ?? 320, subviews).size }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (v, p) in zip(subviews, arrange(bounds.width, subviews).points) { v.place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: ProposedViewSize(width: bounds.width, height: nil)) }
    }
    private func arrange(_ width: CGFloat, _ views: Subviews) -> (size: CGSize, points: [CGPoint]) {
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, points: [CGPoint] = []
        for v in views {
            let s = v.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0, x + s.width > width { x = 0; y += row + gap; row = 0 }
            points.append(CGPoint(x: x, y: y))
            x += s.width + gap
            row = max(row, s.height)
        }
        return (CGSize(width: width, height: y + row), points)
    }
}

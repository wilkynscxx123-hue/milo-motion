import SwiftUI

/// Edits the curve between the two keys around the playhead for whichever value is in focus.
struct GraphPanel: View {
    var model: EditorModel
    @State private var naming = false
    @State private var name = ""

    private var animated: Animated? { model.layer?[model.param] }
    private var index: Int? { model.span }
    private var options: [(String, ParamRef)] { model.moving }

    var body: some View {
        VStack(spacing: Gap.one) {
            HStack {
                Menu {
                    ForEach(options, id: \.1) { o in Button(o.0) { model.param = o.1 } }
                } label: {
                    HStack(spacing: Gap.half) { Text(options.first { $0.1 == model.param }?.0 ?? "Choose a value").lineLimit(1); Image(systemName: "chevron.up.chevron.down").font(.icon(10)) }
                }.buttonStyle(Chip()).disabled(options.isEmpty)
                Spacer()
                IconButton(symbol: "chevron.left.to.line", label: "Previous key") { model.jumpKey(-1) }
                IconButton(symbol: "chevron.right.to.line", label: "Next key") { model.jumpKey(1) }
                IconButton(symbol: "square.and.arrow.down", label: "Save curve") { name = ""; naming = true }.disabled(index == nil)
            }
            if let index, let ease = animated?.keys[index].ease {
                HStack(spacing: Gap.one) {
                    CurveBox(model: model).frame(maxWidth: .infinity)
                    ScrollViewReader { list in ScrollView {
                        VStack(alignment: .leading, spacing: Gap.one) {
                            ForEach(Ease.presets, id: \.0) { p in Button(p.0) { set(p.1, index) }.buttonStyle(Chip(on: ease == p.1)).id(p.0) }
                            ForEach(Presets.shared.curves) { c in
                                Button(c.name) { set(c.ease, index) }.buttonStyle(Chip(on: ease == c.ease))
                                    .contextMenu { Button("Delete", role: .destructive) { Presets.shared.curves.removeAll { $0.id == c.id } } }
                            }
                            Button("Use on all keys") { model.editLayer { l in if let n = l[model.param]?.keys.count { for i in 0..<n { l[model.param]?.keys[i].ease = ease } } } }.buttonStyle(Chip())
                        }
                    }.task(id: "\(model.param) \(index)") { if let now = Ease.presets.first(where: { $0.1 == ease }) { list.scrollTo(now.0, anchor: .center) } } }.frame(width: 128)
                }
            } else {
                Text(model.layer == nil ? "Select a layer to shape its motion." : "Add two keys to a value with the diamond button, then shape the curve between them here.")
                    .font(.note).foregroundStyle(Color.muted).multilineTextAlignment(.center).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(Gap.one)
        .background(Color.panel)
        .accessibilityIdentifier("graph")
        .alert("Save curve", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Save") { if let index, let e = animated?.keys[index].ease { Presets.shared.curves.append(NamedEase(name: name.isEmpty ? "Curve \(Presets.shared.curves.count + 1)" : name, ease: e)) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func set(_ e: Ease, _ i: Int) { model.setEase(e, i) }
}

extension EditorModel {
    /// The last key before the playhead that has another one after it.
    var span: Int? {
        guard let k = layer?[param]?.keys, k.count > 1 else { return nil }
        return min(k.lastIndex { $0.time <= local + tolerance } ?? 0, k.count - 2)
    }
    /// Every value of the selected layer that has keys.
    var moving: [(String, ParamRef)] {
        guard let l = layer else { return [] }
        let props = Prop.allCases.filter { !l[$0].keys.isEmpty }.map { ($0.rawValue, ParamRef.prop($0)) }
        return props + l.effects.flatMap { e in e.params.keys.sorted().filter { !e.params[$0]!.keys.isEmpty }.map { ("\(EffectSpec.title(e.type)) · \($0)", .effect(e.id, $0)) } }
    }
    func setEase(_ e: Ease, _ i: Int) { let p = param; editLayer("ease\(i)") { l in if l[p]?.keys.indices.contains(i) == true { l[p]?.keys[i].ease = e } } }
}

/// The curve between two keys with its two handles.
struct CurveBox: View {
    var model: EditorModel
    var clear = false   // over the picture: no ground of its own, a dashed grid instead
    @GestureState private var bending = false

    private var animated: Animated? { model.layer?[model.param] }
    private func set(_ e: Ease, _ i: Int) { model.setEase(e, i) }
    var body: some View { if let i = model.span, let e = animated?.keys[i].ease { curve(e, i) } }

    private func curve(_ e: Ease, _ i: Int) -> some View {
        GeometryReader { geo in
            // Room above and below for overshoot.
            let w = geo.size.width, h = geo.size.height, low = clear ? 0.74 : 0.8, rise = clear ? 0.49 : 0.6   // over the picture a whole handle has to fit above
            let at = { (x: Double, y: Double) in CGPoint(x: x * w, y: h * (low - y * rise)) }
            let held = { (x: Double, y: Double) in at(x, min(max(y, -0.33), 1.33)) }   // a handle pulled further stays within reach
            let point = { (p: CGPoint) in (x: min(max(p.x / w, 0), 1), y: min(max((low - p.y / h) / rise, -0.33), 1.33)) }
            ZStack {
                if clear {
                    Path { p in for q in [0.25, 0.5, 0.75] { p.move(to: at(q, 0)); p.addLine(to: at(q, 1)); p.move(to: at(0, q)); p.addLine(to: at(1, q)) } }.stroke(Color.white.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    Path { p in p.addLines([at(0, 0), at(0, 1), at(1, 1), at(1, 0)]); p.closeSubpath() }.stroke(Color.white.opacity(0.9), lineWidth: 1)
                } else {
                    RoundedRectangle(cornerRadius: Round.control).fill(Color.ink).strokeBorder(Color.line, lineWidth: 1)
                    Path { p in for y in [0.0, 1.0] { p.move(to: at(0, y)); p.addLine(to: at(1, y)) } }.stroke(Color.lineStrong)
                }
                if e.hold {
                    Path { p in p.move(to: at(0, 0)); p.addLine(to: at(1, 0)); p.addLine(to: at(1, 1)) }.stroke(Color.accent, lineWidth: 3)
                    marker(e, i, at)
                } else {
                    Path { p in p.move(to: at(0, 0)); p.addLine(to: held(e.x1, e.y1)); p.move(to: at(1, 1)); p.addLine(to: held(e.x2, e.y2)) }.stroke(clear ? Color.white : .soft.opacity(0.6), lineWidth: clear ? 1.5 : 1)
                    Path { p in p.move(to: at(0, 0)); p.addCurve(to: at(1, 1), control1: at(e.x1, e.y1), control2: at(e.x2, e.y2)) }.stroke(Color.accent, lineWidth: 2.5).clipShape(RoundedRectangle(cornerRadius: Round.control))
                    marker(e, i, at)
                    knob("Start handle", held(e.x1, e.y1)) { let q = point($0); var n = e; n.x1 = q.x; n.y1 = q.y; set(n, i) }
                    knob("End handle", held(e.x2, e.y2)) { let q = point($0); var n = e; n.x2 = q.x; n.y2 = q.y; set(n, i) }
                }
            }.coordinateSpace(name: "curve").whenOver(bending) {}
        }
    }

    /// Where the playhead is between the two keys.
    @ViewBuilder private func marker(_ e: Ease, _ i: Int, _ at: (Double, Double) -> CGPoint) -> some View {
        if let k = animated?.keys, k.indices.contains(i + 1), k[i + 1].time > k[i].time {
            let x = (model.local - k[i].time) / (k[i + 1].time - k[i].time)
            if (0...1).contains(x) {
                Path { p in p.move(to: at(x, -0.33)); p.addLine(to: at(x, 1.33)) }.stroke(Color.accent.opacity(0.4), lineWidth: 1).allowsHitTesting(false)
                Circle().fill(Color.accent).frame(width: 9, height: 9).position(at(x, min(max(e(x), -0.33), 1.33))).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }

    private func knob(_ label: String, _ p: CGPoint, _ move: @escaping (CGPoint) -> Void) -> some View {
        Circle().fill(clear ? Color.white : .paper).frame(width: 14, height: 14).overlay { if !clear { Circle().strokeBorder(Color.accent, lineWidth: 2.5) } }.frame(width: 44, height: 44).contentShape(Circle()).position(p)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("curve")).marks($bending).onChanged { move($0.location) })
            .accessibilityLabel(label)
    }
}

/// The selected layer's effects as nodes. Same effects and wires as the list, seen from above.
struct NodePanel: View {
    var model: EditorModel
    @State private var pan = CGSize.zero
    @State private var panStart: CGSize?
    @State private var scale = 1.0
    @State private var scaleStart: Double?
    @State private var linking: UUID?
    @State private var grabbed: CGPoint?
    @GestureState private var panning = false
    @GestureState private var pinching = false
    @GestureState private var moving = false
    static let size = CGSize(width: 118, height: 50)

    var body: some View {
        VStack(spacing: 0) {
            if let layer = model.layer, layer.isVisual {
                HStack {
                    Text(linking == nil ? "Tap a right dot, then a left dot, to connect" : "Now tap the left dot to connect to").font(.micro).foregroundStyle(linking == nil ? Color.muted : .accent)
                    Spacer()
                    IconButton(symbol: "scope", label: "Center nodes") { pan = .zero; scale = 1 }
                    EffectMenu(model: model)
                }.padding(.horizontal, Gap.one)
                canvas(layer)
                if let id = model.node, let e = layer.effects.first(where: { $0.id == id }) {
                    ScrollView { EffectControls(model: model, effect: e).padding(Gap.one) }.frame(maxHeight: 130).background(Color.raised)
                }
            } else {
                Text("Select a visual layer to wire its effects.").font(.note).foregroundStyle(Color.muted).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color.panel)
        .accessibilityIdentifier("nodes")
        .onChange(of: model.selection) { linking = nil }
    }

    private func place(_ id: UUID, _ l: Layer) -> CGPoint {
        if id == Wire.source { return CGPoint(x: 70, y: 60) }
        if id == Wire.output { return CGPoint(x: (l.effects.map(\.nodeX).max() ?? 0) + 220, y: 60) }
        let e = l.effects.first { $0.id == id }
        return CGPoint(x: (e?.nodeX ?? 0) + 70, y: (e?.nodeY ?? 0) + 60)
    }

    private func canvas(_ l: Layer) -> some View {
        ZStack(alignment: .topLeading) {
            Color.ink.contentShape(Rectangle())
                .onTapGesture { linking = nil; model.node = nil }
                .gesture(DragGesture().marks($panning).onChanged { v in
                    if panStart == nil { panStart = pan }
                    pan = CGSize(width: panStart!.width + v.translation.width, height: panStart!.height + v.translation.height)
                }.onEnded { _ in panStart = nil })
            ZStack(alignment: .topLeading) {
                ForEach(l.wires, id: \.self) { w in
                    let a = place(w.from, l), b = place(w.to, l), x = Self.size.width / 2
                    Path { p in
                        let s = CGPoint(x: a.x + x, y: a.y), e = CGPoint(x: b.x - x, y: b.y + offset(w.to, w.port, l))
                        p.move(to: s)
                        p.addCurve(to: e, control1: CGPoint(x: s.x + 40, y: s.y), control2: CGPoint(x: e.x - 40, y: e.y))
                    }.stroke(Color.soft, lineWidth: 2).allowsHitTesting(false)
                }
                node(Wire.source, "Layer", l, inputs: 0)
                ForEach(l.effects) { e in node(e.id, EffectSpec.title(e.type), l, inputs: EffectSpec.named(e.type)?.inputs ?? 1, on: e.enabled) }
                node(Wire.output, "Output", l, inputs: 1)
            }
            .scaleEffect(scale, anchor: .topLeading)
            .offset(pan)
        }
        .clipped()
        .simultaneousGesture(MagnifyGesture().marks($pinching).onChanged { v in
            if scaleStart == nil { scaleStart = scale }
            scale = min(max(scaleStart! * v.magnification, 0.4), 2)
        }.onEnded { _ in scaleStart = nil })
        .whenOver(panning) { panStart = nil }
        .whenOver(pinching) { scaleStart = nil }
        .whenOver(moving) { grabbed = nil }
    }

    private func offset(_ id: UUID, _ port: Int, _ l: Layer) -> CGFloat {
        let n = l.effects.first { $0.id == id }.flatMap { EffectSpec.named($0.type)?.inputs } ?? 1
        return n == 1 ? 0 : port == 0 ? -12 : 12
    }

    private func node(_ id: UUID, _ title: String, _ l: Layer, inputs: Int, on: Bool = true) -> some View {
        let isEffect = id != Wire.source && id != Wire.output
        return ZStack {
            RoundedRectangle(cornerRadius: Round.control).fill(isEffect ? Color.raised : .pressed)
                .strokeBorder(model.node == id ? Color.accent : .lineStrong, lineWidth: model.node == id ? 2 : 1)
            Text(title).font(.section).opacity(on ? 1 : 0.4)
            if id != Wire.output { port(linking == id, "From \(title)") { linking = linking == id ? nil : id }.offset(x: Self.size.width / 2) }
            ForEach(0..<inputs, id: \.self) { n in
                port(false, "To \(title) \(n + 1)") {
                    guard let from = linking else { return }
                    linking = nil
                    var ok = false
                    model.editLayer { ok = $0.connect(from, to: id, port: n) }
                    if !ok, !l.locked { model.message = "That would make a loop." }
                }.offset(x: -Self.size.width / 2, y: offset(id, n, l))
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .onTapGesture { if isEffect { model.node = model.node == id ? nil : id } }
        .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .global).marks($moving).onChanged { v in
            guard isEffect, let e = l.effects.first(where: { $0.id == id }) else { return }
            if grabbed == nil { grabbed = CGPoint(x: e.nodeX, y: e.nodeY) }
            let g = grabbed!
            model.editLayer("node\(id)") { layer in
                guard let i = layer.effects.firstIndex(where: { $0.id == id }) else { return }
                layer.effects[i].nodeX = g.x + v.translation.width / scale
                layer.effects[i].nodeY = g.y + v.translation.height / scale
            }
        }.onEnded { _ in grabbed = nil })
        .position(place(id, l))
        .accessibilityLabel("\(title) node")
    }

    private func port(_ lit: Bool, _ label: String, _ tap: @escaping () -> Void) -> some View {
        Circle().fill(lit ? Color.accent : .soft).frame(width: 12, height: 12).overlay { Circle().strokeBorder(Color.ink, lineWidth: 2) }.frame(width: 34, height: 24).contentShape(Rectangle())
            .onTapGesture(perform: tap).accessibilityLabel(label).accessibilityAddTraits(.isButton)
    }
}

import SwiftUI

/// One timeline with three densities. All of them read and write the same layers.
struct EditorTimeline: View {
    var model: EditorModel
    var style: Workspace.Timeline
    var slim = false   // thin rows with an eye and a small picture, and the time on the playhead
    var fit = 0   // goes up when the transport bar asks to see everything
    var room: CGFloat = 0   // below the last row, for a button that floats there
    var reveal: () -> Void = {}  // shows the panel a clip's own menu asks for
    var leave: () -> Void = {}   // a tap where nothing is
    @State private var zoom = 70.0
    @State private var zoomStart: Double?
    @State private var scrubStart: Double?
    @State private var ignoring = false
    @State private var lanes: [[UUID]]?   // the rows as they were when a clip was picked up
    @GestureState private var scrubbing = false
    @GestureState private var pinching = false

    private var head: CGFloat { slim || style == .tracks ? 0 : 44 }   // what the rows keep free on the left. Slim rows let clips run under their pill.
    private var rowHeight: CGFloat { slim ? 28 : 48 }

    private var rows: [[Layer]] {
        let p = model.project
        // Rows change as soon as two clips overlap, and a clip that changes rows loses the finger that moves it.
        if style == .tracks { return (lanes ?? p.lanes()).reversed().map { $0.compactMap { p[$0] } } }
        func list(_ g: UUID?) -> [Layer] { p.layers.reversed().filter { $0.group == g }.flatMap { [$0] + ($0.kind == .group ? list($0.id) : []) } }
        return list(nil).map { [$0] }
    }

    var body: some View {
        GeometryReader { geo in
            let centre = head + (geo.size.width - head) / 2
            ZStack(alignment: .topLeading) {
                VStack(spacing: 0) {
                    if slim { fineRuler(centre).frame(height: 42) } else { ruler(centre).frame(height: 24) }
                    ScrollViewReader { list in
                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(spacing: slim ? 0 : Gap.half) {
                                ForEach(rows, id: \.first?.id) { row in if slim, let l = row.first { slimRow(l, centre, geo.size.width) } else { rowView(row, centre, geo.size.width) } }
                            }.padding(.vertical, Gap.half).padding(.bottom, room)
                        }
                        // The selected layer stays in view, also when the panel below grows over it.
                        .onChange(of: Seen(id: model.selection, height: geo.size.height)) { _, now in
                            if now.id != nil, let row = rows.first(where: { $0.contains { $0.id == now.id } }) { list.scrollTo(row.first?.id, anchor: slim ? .center : nil) }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                Rectangle().fill(Color.accent).frame(width: 1.5).offset(x: centre - 0.75).allowsHitTesting(false)
                if slim {
                    Path { p in p.move(to: CGPoint(x: centre - 2.5, y: 5)); p.addLine(to: CGPoint(x: centre + 2.5, y: 5)); p.addLine(to: CGPoint(x: centre, y: 0)); p.closeSubpath() }.fill(Color.accent).allowsHitTesting(false)
                    now.offset(x: centre - 35, y: 18).allowsHitTesting(false)
                } else {
                    Path { p in p.move(to: CGPoint(x: centre - 5, y: 0)); p.addLine(to: CGPoint(x: centre + 5, y: 0)); p.addLine(to: CGPoint(x: centre, y: 9)); p.closeSubpath() }.fill(Color.accent).allowsHitTesting(false)
                }
                if model.project.layers.isEmpty {
                    Text(room > 0 ? "Tap the plus to add a clip, text or shape" : "Add a clip, text or shape below to start").font(.note).foregroundStyle(Color.soft).padding(.horizontal, Gap.two).padding(.vertical, Gap.one).background(Color.ink)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).padding(.top, Gap.three).allowsHitTesting(false).arrive(4)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: leave)
            .simultaneousGesture(scrub)
            .simultaneousGesture(MagnifyGesture().marks($pinching).onChanged { v in
                if zoomStart == nil { zoomStart = zoom }
                zoom = min(max(zoomStart! * v.magnification, 8), 900)
            }.onEnded { _ in zoomStart = nil })
            .whenOver(pinching) { zoomStart = nil }
            .whenOver(scrubbing) { scrubStart = nil; ignoring = false }
            // The playhead stays in the middle, so half the width has to hold everything.
            .onChange(of: fit) { zoom = max(min((geo.size.width - head) * 0.47 / model.project.duration, 900), 8) }
        }
        .background(Color.ink)
        .clipped()
        .overlay(alignment: .top) { if !slim { Color.line.frame(height: 1).allowsHitTesting(false) } }
        .accessibilityIdentifier("timeline")
    }

    private struct Seen: Equatable { var id: UUID?; var height: CGFloat }

    private var scrub: some Gesture {
        DragGesture(minimumDistance: 6).marks($scrubbing).onChanged { v in
            if scrubStart == nil, !ignoring {
                // Vertical drags belong to the layer list.
                if abs(v.translation.height) > abs(v.translation.width) { ignoring = true; return }
                scrubStart = model.time
            }
            if let s = scrubStart, lanes == nil { model.scrub(s - v.translation.width / zoom) }
        }.onEnded { _ in scrubStart = nil; ignoring = false }
    }

    private func ruler(_ centre: CGFloat) -> some View {
        Canvas { ctx, size in
            let step = [0.1, 0.25, 0.5, 1, 2, 5, 10, 30, 60].first { $0 * zoom > 52 } ?? 120
            var t = max(0, ((model.time - centre / zoom) / step).rounded(.down) * step)
            if 0.25 * zoom >= 6 {
                var q = max(0, ((model.time - centre / zoom) * 4).rounded(.down) / 4)
                while centre + (q - model.time) * zoom <= size.width { ctx.fill(Path(CGRect(x: centre + (q - model.time) * zoom, y: 19, width: 1, height: 5)), with: .color(.lineStrong)); q += 0.25 }
            }
            while true {
                let x = centre + (t - model.time) * zoom
                if x > size.width { break }
                ctx.fill(Path(CGRect(x: x, y: 13, width: 1, height: 11)), with: .color(.faint))
                ctx.draw(Text(step < 1 ? String(format: "%gs", (t * 100).rounded() / 100) : t < 60 ? "\(Int(t))s" : String(format: "%d:%02d", Int(t) / 60, Int(t) % 60)).font(.micro).foregroundStyle(Color.muted), at: CGPoint(x: x + 4, y: 11), anchor: .leading)
                t += step
            }
            for b in model.project.beats {
                ctx.fill(Path(ellipseIn: CGRect(x: centre + (b - model.time) * zoom - 3, y: 17, width: 6, height: 6)), with: .color(.sand))
            }
        }.background(Color.panel).accessibilityHidden(true)
    }

    // MARK: Slim rows

    /// The time sits on the playhead, in a box with one corner cut off.
    private var now: some View {
        let t = max(model.time, 0), fps = model.project.fps, frames = Int((t * Double(fps)).rounded()), s = frames / fps
        let edge = Path { p in p.addLines([CGPoint(x: 5, y: 0), CGPoint(x: 70, y: 0), CGPoint(x: 70, y: 17), CGPoint(x: 0, y: 17), CGPoint(x: 0, y: 5)]); p.closeSubpath() }
        return Text(String(format: "%02d:%02d:%02d", s / 60, s % 60, frames % fps)).font(.clock).foregroundStyle(Color.paper).lineLimit(1).frame(width: 70, height: 17)
            .background { edge.fill(Color.raised); edge.stroke(Color.accent, lineWidth: 1) }.accessibilityIdentifier("time")
    }

    /// Ticks hang from the top, longer for half and whole steps. Beats run down to the rows.
    private func fineRuler(_ centre: CGFloat) -> some View {
        Canvas { ctx, size in
            let whole = [0.1, 0.2, 0.5, 1, 2, 5, 10, 30, 60].first { $0 * zoom > 64 } ?? 120, fine = whole / 20, first = max(Int((model.time - centre / zoom) / fine), 0)
            var n = first
            while true {
                let x = centre + (Double(n) * fine - model.time) * zoom
                if x > size.width { break }
                ctx.fill(Path(CGRect(x: x - 0.5, y: 0, width: 1, height: n % 20 == 0 ? 18 : n % 10 == 0 ? 12 : 5)), with: .color(n % 10 == 0 ? .faint : .lineStrong))
                n += 1
            }
            for b in model.project.beats { ctx.fill(Path(CGRect(x: centre + (b - model.time) * zoom - 0.5, y: 0, width: 1, height: size.height)), with: .color(.sand.opacity(0.8))) }
        }.accessibilityHidden(true)
    }

    private func slimRow(_ l: Layer, _ centre: CGFloat, _ width: CGFloat) -> some View {
        let on = model.selection == l.id, cap: CGFloat = on && !l.locked ? ClipView.cap : 0
        let x = centre + (l.start - model.time) * zoom, long = l.duration * zoom, lo = min(max(-x, 0), long)
        return ZStack(alignment: .leading) {
            Color.clear
            ClipView(model: model, layer: l, zoom: zoom, height: 23, window: lo...max(min(width - x, long), lo), slim: true, lanes: $lanes).offset(x: x - cap)
            pill(l, on)
            if !on { Grip(model: model, id: l.id, pitch: rowHeight).frame(maxWidth: .infinity, alignment: .trailing) }
        }
        .frame(width: width, height: rowHeight)
        .clipped()
    }

    /// The eye, a small picture of the layer, and a lock while it is selected or locked.
    private func pill(_ l: Layer, _ on: Bool) -> some View {
        var depth = 0, outer = l.group
        while let g = outer, depth < 4 { depth += 1; outer = model.project[g]?.group }
        return HStack(spacing: 0) {
            Button { model.edit { $0[l.id]?.hidden.toggle() } } label: { Image(systemName: l.hidden ? "eye.slash" : "eye").font(.system(size: 13, weight: .medium)).foregroundStyle(l.hidden ? Color.faint : .paper).frame(width: 34, height: rowHeight).contentShape(Rectangle()) }
                .accessibilityLabel("\(l.hidden ? "Show" : "Hide") \(l.name)").accessibilityIdentifier("eye-\(l.name)")
            if on || l.locked {
                Button { model.edit { $0[l.id]?.locked.toggle() } } label: { Image(systemName: l.locked ? "lock.fill" : "lock.open").font(.system(size: 12)).foregroundStyle(l.locked ? Color.sand : .muted).frame(width: 22, height: rowHeight).contentShape(Rectangle()) }
                    .accessibilityLabel("\(l.locked ? "Unlock" : "Lock") \(l.name)").accessibilityIdentifier("lock-\(l.name)")
            }
            Button { model.selection = on ? nil : l.id } label: { LayerPicture(layer: l).opacity(l.hidden ? 0.4 : 1).frame(width: 18, height: rowHeight).contentShape(Rectangle()) }.accessibilityHidden(true)
        }
        .buttonStyle(Press()).padding(.leading, CGFloat(depth) * 7).padding(.trailing, 10)
        .background { UnevenRoundedRectangle(bottomTrailingRadius: 13, topTrailingRadius: 13).fill(Color.raised).padding(.vertical, 0.65) }
        .contextMenu {
            if Panel.link.fits(l) { Button("Parent and group", systemImage: "link") { model.selection = l.id; model.panel = .link; reveal() } }
            Button("Duplicate", systemImage: "plus.square.on.square") { model.selection = l.id; model.duplicate() }
            Button("Delete", systemImage: "trash", role: .destructive) { model.selection = l.id; model.delete() }
        }
    }

    // MARK: Rows with a header

    private func rowView(_ row: [Layer], _ centre: CGFloat, _ width: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            Color.panel
            ForEach(model.project.beats, id: \.self) { b in
                Rectangle().fill(Color.sand.opacity(0.3)).frame(width: 1).offset(x: centre + (b - model.time) * zoom)
            }
            ForEach(row) { l in
                let x = centre + (l.start - model.time) * zoom, long = l.duration * zoom, lo = min(max(-x, 0), long)
                ClipView(model: model, layer: l, zoom: zoom, height: rowHeight - 4, window: lo...max(min(width - x, long), lo), lanes: $lanes)
                    .offset(x: x, y: 2)
            }
            if head > 0, let l = row.first { header(l).frame(width: head, height: rowHeight).background(Color.panel) }
        }
        .frame(width: width, height: rowHeight, alignment: .topLeading)
        .clipped()
    }

    /// The kind of layer, and its state only when there is something to know. Tapping opens the choices.
    private func header(_ l: Layer) -> some View {
        Menu {
            Button(l.hidden ? "Show" : "Hide", systemImage: l.hidden ? "eye" : "eye.slash") { model.edit { $0[l.id]?.hidden.toggle() } }
            Button(l.locked ? "Unlock" : "Lock", systemImage: l.locked ? "lock.open" : "lock") { model.edit { $0[l.id]?.locked.toggle() } }
            if Panel.link.fits(l) { Button("Parent and group", systemImage: "link") { model.selection = l.id; model.panel = .link; reveal() } }
        } label: {
            let state: String? = l.locked ? "lock.fill" : l.hidden ? "eye.slash" : l.parent != nil ? "link" : l.group != nil ? "arrow.turn.down.right" : nil
            HStack(spacing: Gap.hair) {
                Image(systemName: l.kind.symbol).font(.icon(13)).foregroundStyle(l.kind.tint).opacity(l.hidden ? 0.5 : 1)
                if let state { Image(systemName: state).font(.icon(10)).foregroundStyle(l.locked || l.hidden ? Color.sand : .soft) }
            }.frame(width: 44, height: rowHeight).contentShape(Rectangle())
        }
        .overlay(alignment: .trailing) { Color.line.frame(width: 1) }
        .accessibilityLabel("Options for \(l.name)").accessibilityValue([l.locked ? "locked" : nil, l.hidden ? "hidden" : nil].compactMap { $0 }.joined(separator: ", "))
    }
}

/// Three lines that carry their row up or down.
private struct Grip: View {
    var model: EditorModel
    var id: UUID
    var pitch: CGFloat
    @State private var done = 0
    @GestureState private var dragging = false
    var body: some View {
        VStack(spacing: 2.2) { ForEach(0..<3, id: \.self) { _ in Rectangle().frame(width: 8, height: 0.8) } }.foregroundStyle(dragging ? Color.accent : .faint)
            .padding(.trailing, 5).frame(width: 30, height: pitch, alignment: .trailing).contentShape(Rectangle())
            .highPriorityGesture(DragGesture(minimumDistance: 3, coordinateSpace: .global).marks($dragging).onChanged { v in
                let want = -Int((v.translation.height / pitch).rounded())   // the top row is drawn last
                if want != done { done += model.restack(id, by: want - done) }
            })
            .whenOver(dragging) { done = 0 }
            .accessibilityLabel("Move \(model.project[id]?.name ?? "layer")").accessibilityAdjustableAction { model.restack(id, by: $0 == .increment ? 1 : -1) }
    }
}

/// What a layer is, as a picture small enough for its row.
private struct LayerPicture: View {
    var layer: Layer
    var body: some View {
        Group {
            switch layer.kind {
            case .video, .image:
                if let name = layer.media, let i = Reel.shared.strips[name]?.frames.first { Image(decorative: i, scale: 1).resizable().scaledToFill().frame(width: 16, height: 10).clipped() } else { symbol }
            case .text: Text(layer.text).font(.system(size: 5, weight: .bold)).foregroundStyle(Color(layer.color)).lineLimit(1).frame(width: 17).clipped()
            case .shape: Path(layer.shape.path(in: CGRect(x: 0, y: 0, width: 11, height: 11), layer.box).cgPath).fill(Color(layer.color), style: FillStyle(eoFill: true)).frame(width: 11, height: 11)
            default: symbol
            }
        }.task(id: layer.media) { Reel.shared.load(layer) }
    }
    private var symbol: some View { Image(systemName: layer.kind.symbol).font(.system(size: 10, weight: .medium)).foregroundStyle(layer.kind.bright) }
}

private struct ClipView: View {
    static let cap: CGFloat = 28   // the trim handles of a slim clip stand beside it
    var model: EditorModel
    var layer: Layer
    var zoom: Double
    var height: CGFloat
    var window: ClosedRange<CGFloat>
    var slim = false
    @Binding var lanes: [[UUID]]?
    @State private var origin: Layer?
    @GestureState private var moving = false

    private var selected: Bool { model.selection == layer.id }

    var body: some View {
        if slim {
            HStack(spacing: 2) {
                if selected, !layer.locked { side(true) }
                slimClip
                if selected, !layer.locked { side(false) }
            }.fixedSize()
        } else { tall }
    }

    private var slimClip: some View {
        let width = max(layer.duration * zoom, 4), pictured = layer.isVisual && layer.media.map { Reel.shared.strips[$0] != nil } ?? false
        return touch(RoundedRectangle(cornerRadius: 3).fill(layer.kind.bright)
            .overlay(alignment: .leading) { if pictured || layer.kind == .audio { ClipArt(layer: layer, zoom: zoom, window: window) } else { stripes } }
            .overlay(alignment: .leading) {
                Text(width < 30 ? "" : layer.name).font(.label).lineLimit(1).foregroundStyle(pictured || layer.kind == .audio ? Color.paper : .ink).padding(.horizontal, 3)
                    .background(Color.ink.opacity(pictured ? 0.55 : 0), in: RoundedRectangle(cornerRadius: 2)).padding(.leading, window.lowerBound > 0 ? min(window.lowerBound + 66, max(width - 30, Gap.half)) : Gap.half).frame(maxWidth: width, alignment: .leading)
            }
            .overlay(alignment: .leading) { keys }
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .opacity(layer.hidden ? 0.4 : 1)
            .contentShape(Rectangle()))
    }
    /// Bands of light, so a plain clip still shows that it moves.
    private var stripes: some View {
        let from = window.lowerBound
        return Canvas { ctx, size in
            var x = (from / 20).rounded(.down) * 20 - from
            while x < size.width { ctx.fill(Path(CGRect(x: x, y: 0, width: 10, height: size.height)), with: .color(.white.opacity(0.09))); x += 20 }
        }.frame(width: max(window.upperBound - from, 0)).offset(x: from).allowsHitTesting(false)
    }
    private func side(_ leading: Bool) -> some View {
        Image(systemName: leading ? "chevron.left" : "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(Color.ink).frame(width: 26, height: height)
            .background(Color.muted, in: UnevenRoundedRectangle(topLeadingRadius: leading ? 12 : 2, bottomLeadingRadius: leading ? 12 : 2, bottomTrailingRadius: leading ? 2 : 12, topTrailingRadius: leading ? 2 : 12))
            .contentShape(Rectangle()).highPriorityGesture(trimming(leading)).accessibilityLabel(leading ? "Trim start" : "Trim end")
    }

    private var tall: some View {
        let width = max(layer.duration * zoom, 6), pictured = layer.isVisual && layer.media.map { Reel.shared.strips[$0] != nil } ?? false
        return touch(RoundedRectangle(cornerRadius: Round.clip).fill(Color.raised)
            .overlay { RoundedRectangle(cornerRadius: Round.clip).fill(layer.kind.tint.opacity(selected ? 0.55 : 0.34)) }
            .overlay(alignment: .leading) { ClipArt(layer: layer, zoom: zoom, window: window) }
            .overlay(alignment: .leading) { layer.kind.tint.frame(width: 4) }
            .overlay(alignment: .topLeading) {   // a thin line of text, so the picture under it stays in view
                Label { Text(width < 56 ? "" : layer.name) } icon: { Image(systemName: layer.kind.symbol).imageScale(.small) }.font(.micro).lineLimit(1)
                    .foregroundStyle(Color.paper).padding(.horizontal, Gap.half)
                    .background(Color.ink.opacity(pictured ? 0.7 : 0), in: RoundedRectangle(cornerRadius: 2)).padding(.top, Gap.hair).padding(.leading, selected ? Gap.two : Gap.half + Gap.hair)
            }
            .clipShape(RoundedRectangle(cornerRadius: Round.clip))
            .opacity(layer.hidden ? 0.45 : 1)
            .overlay { if selected { RoundedRectangle(cornerRadius: Round.clip).strokeBorder(Color.paper, lineWidth: 2) } }
            .overlay(alignment: .leading) { if selected, !layer.locked { handle(true) } }
            .overlay(alignment: .trailing) { if selected, !layer.locked { handle(false) } }
            .overlay(alignment: .bottomLeading) { keys }
            .frame(width: width, height: height)
            .contentShape(Rectangle()))
    }

    /// What a finger can do on a clip, whatever it looks like.
    private func touch(_ look: some View) -> some View {
        look.task(id: layer.media) { Reel.shared.load(layer) }
            .whenOver(moving) { drop() }
            .onDisappear { if origin != nil { drop() } }
            .onTapGesture { p in
                if let t = key(at: p) { model.selection = layer.id; model.scrub(layer.start + t) } else { model.selection = selected ? nil : layer.id }
            }
            .gesture(drag { p, from, d in
                let snapped = model.snapping ? snap(from, d) : from.start + d
                p.move(layer.id, to: snapped)
            }, including: selected && !layer.locked ? .all : .subviews)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(layer.name), \(layer.kind.rawValue)")
            .accessibilityIdentifier("clip-\(layer.name)")
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    /// Snaps whichever end of the clip is closer to something.
    private func snap(_ from: Layer, _ d: Double) -> Double {
        let near = 9 / zoom, a = from.start + d, b = a + from.duration
        let sa = model.project.snap(a, within: near, ignoring: layer.id, playhead: model.time)
        let sb = model.project.snap(b, within: near, ignoring: layer.id, playhead: model.time)
        return abs(sb - b) < abs(sa - a) ? sb - from.duration : sa
    }

    private var keyTimes: [Double] { layer.keyTimes.filter { $0 >= 0 && $0 <= layer.duration } }
    /// The keyframe under a finger. They sit in the lower half; the upper half always means the clip.
    private func key(at p: CGPoint) -> Double? {
        guard slim || p.y > height * 0.55, let t = keyTimes.min(by: { abs($0 * zoom - p.x) < abs($1 * zoom - p.x) }), abs(t * zoom - p.x) < (slim ? 9 : 16) else { return nil }
        return t
    }
    private var keys: some View {
        ZStack(alignment: slim ? .leading : .bottomLeading) {
            ForEach(keyTimes, id: \.self) { t in
                let here = abs(model.time - layer.start - t) < model.tolerance
                if slim {   // tall diamonds in the middle of the row
                    let d = Path { p in p.addLines([CGPoint(x: 6, y: 0), CGPoint(x: 12, y: 9), CGPoint(x: 6, y: 18), CGPoint(x: 0, y: 9)]); p.closeSubpath() }
                    d.fill(here ? Color.accent : .white).overlay { d.stroke(Color.black, lineWidth: 1) }.frame(width: 12, height: 18).offset(x: t * zoom - 6)
                } else { Rectangle().fill(here ? Color.accent : .paper).overlay { Rectangle().strokeBorder(Color.ink, lineWidth: 1.5) }
                    .frame(width: 13, height: 13).rotationEffect(.degrees(45)).offset(x: t * zoom - 6.5, y: -5) }
            }
        }.allowsHitTesting(false)
    }

    private func handle(_ leading: Bool) -> some View {
        Capsule().fill(Color.ink).frame(width: 2.5, height: height * 0.42).frame(width: 14, height: height).background(Color.paper, in: UnevenRoundedRectangle(topLeadingRadius: leading ? Round.clip : 1, bottomLeadingRadius: leading ? Round.clip : 1, bottomTrailingRadius: leading ? 1 : Round.clip, topTrailingRadius: leading ? 1 : Round.clip)).contentShape(Rectangle())
            .highPriorityGesture(trimming(leading))
            .accessibilityLabel(leading ? "Trim start" : "Trim end")
    }
    private func trimming(_ leading: Bool) -> some Gesture {
        drag { p, from, d in
            let t = (leading ? from.start : from.end) + d
            let s = model.snapping ? model.project.snap(t, within: 9 / zoom, ignoring: layer.id, playhead: model.time) : t
            p[layer.id] = from
            if leading { p.trimStart(layer.id, to: s) } else { p.trimEnd(layer.id, to: s) }
        }
    }

    private func drag(_ change: @escaping (inout Project, Layer, Double) -> Void) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global).marks($moving).onChanged { v in
            if origin == nil { origin = layer; lanes = model.project.lanes() }
            guard let from = origin else { return }
            model.edit("drag\(layer.id)") { change(&$0, from, v.translation.width / zoom) }
        }.onEnded { _ in drop() }
    }
    private func drop() { origin = nil; lanes = nil }
}

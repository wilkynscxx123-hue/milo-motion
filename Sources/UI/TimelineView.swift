import SwiftUI

/// One timeline with three densities. All of them read and write the same layers.
struct EditorTimeline: View {
    var model: EditorModel
    var style: Workspace.Timeline
    @State private var zoom = 70.0
    @State private var zoomStart: Double?
    @State private var scrubStart: Double?
    @State private var ignoring = false

    private var head: CGFloat { style == .layers ? 112 : 0 }
    private var rowHeight: CGFloat { switch style { case .tracks: 46; case .layers: 38; case .compact: 28 } }

    private var rows: [[Layer]] {
        let p = model.project
        if style == .tracks { return p.lanes().reversed().map { $0.compactMap { p[$0] } } }
        func list(_ g: UUID?) -> [Layer] { p.layers.reversed().filter { $0.group == g }.flatMap { [$0] + ($0.kind == .group ? list($0.id) : []) } }
        return list(nil).map { [$0] }
    }

    var body: some View {
        GeometryReader { geo in
            let centre = head + (geo.size.width - head) / 2
            ZStack(alignment: .topLeading) {
                VStack(spacing: 0) {
                    ruler(centre).frame(height: 24)
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 3) {
                            ForEach(rows, id: \.first?.id) { row in rowView(row, centre, geo.size.width) }
                        }.padding(.vertical, 4)
                    }
                    .overlay { if model.project.layers.isEmpty { Text("Tap Add to bring in a clip, text or shape").font(.footnote).foregroundStyle(.secondary) } }
                }
                Rectangle().fill(Color.coral).frame(width: 2).offset(x: centre - 1).allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .simultaneousGesture(scrub)
            .simultaneousGesture(MagnifyGesture().onChanged { v in
                if zoomStart == nil { zoomStart = zoom }
                zoom = min(max(zoomStart! * v.magnification, 8), 900)
            }.onEnded { _ in zoomStart = nil })
            .overlay(alignment: .topTrailing) {
                Button { zoom = max(min((geo.size.width - head) * 0.9 / model.project.duration, 900), 8) } label: {
                    Image(systemName: "arrow.left.and.right.square").padding(4).background(Color.panel)
                }.foregroundStyle(.secondary).accessibilityLabel("Fit timeline")
            }
        }
        .background(Color.ink)
        .clipped()
        .accessibilityIdentifier("timeline")
    }

    private var scrub: some Gesture {
        DragGesture(minimumDistance: 6).onChanged { v in
            if scrubStart == nil, !ignoring {
                // Vertical drags belong to the layer list.
                if abs(v.translation.height) > abs(v.translation.width) { ignoring = true; return }
                scrubStart = model.time
            }
            if let s = scrubStart, !dragging { model.scrub(s - v.translation.width / zoom) }
        }.onEnded { _ in scrubStart = nil; ignoring = false }
    }
    @State private var dragging = false

    private func ruler(_ centre: CGFloat) -> some View {
        Canvas { ctx, size in
            let step = [0.1, 0.25, 0.5, 1, 2, 5, 10, 30, 60].first { $0 * zoom > 52 } ?? 120
            var t = max(0, ((model.time - centre / zoom) / step).rounded(.down) * step)
            while true {
                let x = centre + (t - model.time) * zoom
                if x > size.width { break }
                ctx.fill(Path(CGRect(x: x, y: 15, width: 1, height: 9)), with: .color(.white.opacity(0.35)))
                ctx.draw(Text(step < 1 ? String(format: "%.2g", t) : "\(Int(t))s").font(.system(size: 9)).foregroundStyle(.white.opacity(0.6)), at: CGPoint(x: x, y: 7))
                t += step
            }
            for b in model.project.beats {
                ctx.fill(Path(ellipseIn: CGRect(x: centre + (b - model.time) * zoom - 3, y: 17, width: 6, height: 6)), with: .color(.sand))
            }
        }.background(Color.panel).accessibilityHidden(true)
    }

    private func rowView(_ row: [Layer], _ centre: CGFloat, _ width: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            Color.panel.opacity(0.4)
            ForEach(model.project.beats, id: \.self) { b in
                Rectangle().fill(Color.sand.opacity(0.3)).frame(width: 1).offset(x: centre + (b - model.time) * zoom)
            }
            ForEach(row) { l in
                ClipView(model: model, layer: l, zoom: zoom, height: rowHeight, dragging: $dragging)
                    .offset(x: centre + (l.start - model.time) * zoom)
            }
            if head > 0, let l = row.first { header(l).frame(width: head, height: rowHeight).background(Color.panel) }
        }
        .frame(width: width, height: rowHeight, alignment: .topLeading)
        .clipped()
    }

    private func header(_ l: Layer) -> some View {
        HStack(spacing: 0) {
            Button { model.edit { $0[l.id]?.hidden.toggle() } } label: { Image(systemName: l.hidden ? "eye.slash" : "eye").frame(width: 30, height: rowHeight).contentShape(Rectangle()) }
                .accessibilityLabel(l.hidden ? "Show \(l.name)" : "Hide \(l.name)")
            Button { model.edit { $0[l.id]?.locked.toggle() } } label: { Image(systemName: l.locked ? "lock.fill" : "lock.open").frame(width: 28, height: rowHeight).contentShape(Rectangle()) }
                .accessibilityLabel(l.locked ? "Unlock \(l.name)" : "Lock \(l.name)")
            Button { model.selection = l.id; model.panel = .link } label: {
                Image(systemName: l.parent != nil ? "link" : l.group != nil ? "arrow.turn.down.right" : l.kind.symbol).frame(width: 34, height: rowHeight).contentShape(Rectangle())
            }.disabled(!Panel.link.fits(l)).accessibilityLabel("Parent of \(l.name)")
            Spacer(minLength: 0)
        }
        .font(.system(size: 12))
        .foregroundStyle(l.hidden ? Color.secondary : l.parent != nil ? .coral : .white)
    }
}

private struct ClipView: View {
    var model: EditorModel
    var layer: Layer
    var zoom: Double
    var height: CGFloat
    @Binding var dragging: Bool
    @State private var origin: Layer?

    private var selected: Bool { model.selection == layer.id }

    var body: some View {
        let width = max(layer.duration * zoom, 6)
        RoundedRectangle(cornerRadius: 7)
            .fill(layer.kind.tint.opacity(layer.hidden ? 0.25 : selected ? 1 : 0.72))
            .overlay(alignment: .leading) {
                Label(layer.name, systemImage: layer.kind.symbol).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                    .foregroundStyle(Color.ink).padding(.leading, selected ? 20 : 7)
            }
            .overlay(alignment: .bottomLeading) { keys }
            .overlay { if selected { RoundedRectangle(cornerRadius: 7).strokeBorder(.white, lineWidth: 2) } }
            .overlay(alignment: .leading) { if selected, !layer.locked { handle(true) } }
            .overlay(alignment: .trailing) { if selected, !layer.locked { handle(false) } }
            .frame(width: width, height: height)
            .contentShape(Rectangle())
            .onTapGesture { model.selection = selected ? nil : layer.id }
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

    private var keys: some View {
        ZStack(alignment: .bottomLeading) {
            ForEach(layer.keyTimes.filter { $0 >= 0 && $0 <= layer.duration }, id: \.self) { t in
                Rectangle().fill(Color.ink).frame(width: 6, height: 6).rotationEffect(.degrees(45)).offset(x: t * zoom - 3, y: -3)
            }
        }.allowsHitTesting(false)
    }

    private func handle(_ leading: Bool) -> some View {
        Capsule().fill(Color.ink).frame(width: 4, height: height * 0.5).frame(width: 18, height: height).background(.white.opacity(0.85)).contentShape(Rectangle())
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .highPriorityGesture(drag { p, from, d in
                let t = (leading ? from.start : from.end) + d
                let s = model.snapping ? model.project.snap(t, within: 9 / zoom, ignoring: layer.id, playhead: model.time) : t
                p[layer.id] = from
                if leading { p.trimStart(layer.id, to: s) } else { p.trimEnd(layer.id, to: s) }
            })
            .accessibilityLabel(leading ? "Trim start" : "Trim end")
    }

    private func drag(_ change: @escaping (inout Project, Layer, Double) -> Void) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global).onChanged { v in
            if origin == nil { origin = layer; dragging = true }
            guard let from = origin else { return }
            model.edit("drag\(layer.id)") { change(&$0, from, v.translation.width / zoom) }
        }.onEnded { _ in origin = nil; dragging = false }
    }
}

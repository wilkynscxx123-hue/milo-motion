import PhotosUI
import SwiftUI

// Quick Cut, arranged the way CapCut is: the film in the middle with its plus, everything else in low rows under it,
// and one bar of bare tools at the bottom that changes with what is selected.

struct CutTop: View {
    var model: EditorModel
    var sheet: (EditorView.Sheet) -> Void
    var leave: () -> Void
    var body: some View {
        HStack(spacing: 0) {
            IconButton(symbol: "xmark", label: "Close project", width: 46, action: leave)
            Spacer(minLength: 8)
            IconButton(symbol: "rectangle.3.group", label: "Workspace", width: 42) { sheet(.layout) }
            Button { sheet(.project) } label: {
                HStack(spacing: 5) { Text(verbatim: "\(min(model.project.width, model.project.height))P").font(.section); Image(systemName: "arrowtriangle.down.fill").font(.system(size: 7)) }
                    .foregroundStyle(Color.paper).padding(.horizontal, 10).frame(height: 30).background(Color.raised, in: RoundedRectangle(cornerRadius: 7)).frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(Press()).accessibilityLabel("Project settings").accessibilityIdentifier("Project settings")
            Button { model.pause(); sheet(.export) } label: {
                Text("Export").font(.section).foregroundStyle(Color.ink).padding(.horizontal, 14).frame(height: 30).background(Color.accent, in: RoundedRectangle(cornerRadius: 7)).frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(Press()).padding(.leading, 10).accessibilityIdentifier("Export")
        }.padding(.trailing, 12).frame(height: 44)
    }
}

/// What a time can be asked to do. Lies behind the clock in Quick Cut and behind the dots in Beat Edit.
struct TimeChoices: View {
    var model: EditorModel
    var fit: () -> Void
    var body: some View {
        Button("Go to start", systemImage: "backward.end") { model.goToEdge(start: true) }
        Button("Go to end", systemImage: "forward.end") { model.goToEdge(start: false) }
        Button("Back one frame", systemImage: "backward.frame") { model.step(-1) }
        Button("Forward one frame", systemImage: "forward.frame") { model.step(1) }
        Button("Beat marker", systemImage: "metronome") { model.toggleBeat() }
        Button("Fit timeline", systemImage: "arrow.left.and.right.square", action: fit)
        if !EditorModel.clipboard.layers.isEmpty { Button("Paste layer", systemImage: "doc.on.clipboard") { model.paste() } }
    }
}

struct CutControls: View {
    var model: EditorModel
    @Binding var full: Bool
    var fit: () -> Void
    var body: some View {
        let l = model.layer, canKey = l.map { Panel.move.fits($0) || model.param != .prop(.x) } ?? false, onKey = l?[model.param]?.keyIndex(at: model.local, tolerance: model.tolerance) != nil
        ZStack {
            HStack(spacing: 0) {
                Menu { TimeChoices(model: model, fit: fit) } label: {
                    HStack(spacing: 3) { Text(short(model.time)).foregroundStyle(Color.paper).accessibilityIdentifier("time"); Text("/ " + short(model.project.duration)).foregroundStyle(Color.muted) }
                        .font(.micro).lineLimit(1).fixedSize().frame(minHeight: 44).contentShape(Rectangle())
                }.accessibilityLabel("Timeline options").accessibilityIdentifier("Timeline options")
                Spacer(minLength: 0)
                if canKey { IconButton(symbol: onKey ? "diamond.fill" : "diamond", label: "Keyframe", on: onKey, width: 38) { model.toggleKey(model.param) } }
                IconButton(symbol: "arrow.uturn.backward", label: "Undo", width: 38) { model.undo() }.disabled(model.undoStack.isEmpty)
                IconButton(symbol: "arrow.uturn.forward", label: "Redo", width: 38) { model.redo() }.disabled(model.redoStack.isEmpty)
                IconButton(symbol: full ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", label: full ? "Leave full view" : "Full view", width: 38) { full.toggle() }
            }.padding(.leading, 14).padding(.trailing, 4)
            Button { model.toggle() } label: { Image(systemName: model.playing ? "pause.fill" : "play.fill").font(.system(size: 22)).contentTransition(.symbolEffect(.replace)).foregroundStyle(Color.paper).frame(width: 52, height: 44).contentShape(Rectangle()) }
                .buttonStyle(Press()).accessibilityLabel(model.playing ? "Pause" : "Play").accessibilityIdentifier(model.playing ? "Pause" : "Play")
        }.frame(height: 44)
    }
    private func short(_ t: Double) -> String { let s = Int(max(t, 0) + 1e-6); return String(format: "%02d:%02d", s / 60, s % 60) }
}

/// Lie before the first frame and move with it.
struct CutTiles: View {
    var model: EditorModel
    var body: some View {
        let off = model.clipsMuted
        HStack(spacing: 6) {
            Button { model.muteClips() } label: { face(off ? "Unmute clips" : "Mute clips", off ? "speaker.slash" : "speaker.wave.2") }.accessibilityIdentifier("Mute clips")
            Button { Task { await model.saveFrame() } } label: { face("Save frame", "photo.badge.arrow.down") }.accessibilityIdentifier("Save frame")
        }.buttonStyle(Press()).frame(height: 56)
    }
    private func face(_ title: String, _ symbol: String) -> some View {
        VStack(spacing: 3) { Image(systemName: symbol).font(.system(size: 14, weight: .medium)).frame(height: 16); Text(title).font(.badge).lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.7) }
            .foregroundStyle(Color.soft).padding(2).frame(width: 48, height: 48).background(Color.raised, in: RoundedRectangle(cornerRadius: 6)).contentShape(Rectangle())
    }
}

/// Stays at the right edge, however far the film is moved.
struct CutPlus: View {
    var model: EditorModel
    @State private var picks: [PhotosPickerItem] = []
    var body: some View {
        PhotosPicker(selection: $picks, matching: .any(of: [.videos, .images])) {
            Image(systemName: "plus").font(.system(size: 17, weight: .semibold)).foregroundStyle(Color.coal).frame(width: 34, height: 34).background(Color.white, in: RoundedRectangle(cornerRadius: 7))
                .shadow(color: .black.opacity(0.35), radius: 4, x: -1).frame(width: 44, height: 44).contentShape(Rectangle())
        }.buttonStyle(Press()).accessibilityLabel("Add clips").accessibilityIdentifier("Add media")
            .onChange(of: picks) { _, new in guard !new.isEmpty else { return }; picks = []; Task { await model.importPicks(new) } }
    }
}

/// The bar at the bottom: what can be added, or what can be done to the selected layer.
struct CutBar: View {
    var model: EditorModel
    var sheet: (EditorView.Sheet) -> Void
    var show: (Panel) -> Void
    var add: (Source) -> Void

    static let names: [Panel: String] = [.content: "Style", .sound: "Volume", .looks: "Filters", .move: "Transform", .blend: "Opacity", .shadow: "Border", .edit: "More"]

    private struct Tool: Identifiable { var id: String; var title: String; var symbol: String; var run: () -> Void }

    private var tools: [Tool] {
        guard let l = model.layer else {
            return [Tool(id: "Edit", title: "Edit", symbol: "scissors", run: pick), Tool(id: "Audio", title: "Audio", symbol: "music.note") { add(.audio) }, Tool(id: "Text", title: "Text", symbol: "textformat") { add(.text) },
                    Tool(id: "Stickers", title: "Stickers", symbol: "face.smiling") { add(.sticker) }, Tool(id: "Media", title: "Overlay", symbol: "photo.on.rectangle") { add(.media) },
                    Tool(id: "All effects", title: "Effects", symbol: "camera.filters") { model.addAdjustment(); show(.effects) },
                    Tool(id: "Captions", title: "Captions", symbol: "captions.bubble") { model.withClip(sound: true) { await model.caption() } },
                    Tool(id: "All filters", title: "Filters", symbol: "circle.hexagongrid") { model.addAdjustment(); show(.looks) },
                    Tool(id: "Adjust", title: "Adjust", symbol: "slider.horizontal.3") { model.addAdjustment(); if let e = EffectSpec.named("Color Adjust")?.make() { model.editLayer { $0.addEffect(e) } }; show(.effects) },
                    Tool(id: "Shapes", title: "Shapes", symbol: "square.on.circle") { add(.shape) }, Tool(id: "Beats", title: "Beats", symbol: "metronome") { model.withClip(sound: true) { await model.findBeats() } },
                    Tool(id: "Ratio", title: "Ratio", symbol: "aspectratio") { sheet(.project) }, Tool(id: "Objects", title: "Objects", symbol: "scope") { add(.object) }]
        }
        var all: [Tool] = []
        func open(_ p: Panel, _ title: String, _ symbol: String) { if p.fits(l) { all.append(Tool(id: p.rawValue, title: title, symbol: symbol) { show(p) }) } }
        open(.content, l.kind == .text ? "Edit text" : "Shape", l.kind == .text ? "character.cursor.ibeam" : "square.on.circle")
        all.append(Tool(id: "Split", title: "Split", symbol: "square.split.2x1") { model.split() })
        open(.speed, "Speed", "gauge.with.needle"); open(.sound, "Volume", "speaker.wave.2"); open(.looks, "Filters", "circle.hexagongrid"); open(.effects, "Effects", "camera.filters")
        all.append(Tool(id: "Delete", title: "Delete", symbol: "trash") { model.delete() })
        if model.canCut { all.append(Tool(id: "AI cutout", title: "Remove BG", symbol: "person.crop.rectangle") { model.openCutout() }) }
        open(.move, "Transform", "arrow.up.and.down.and.arrow.left.and.right"); open(.blend, "Opacity", "circle.lefthalf.filled"); open(.color, "Color", "paintpalette"); open(.shadow, "Border", "square.on.square.squareshape.controlhandles")
        if l.kind == .video { all.append(Tool(id: "Freeze", title: "Freeze", symbol: "snowflake") { Task { await model.freeze() } }) }
        all.append(Tool(id: "Duplicate", title: "Duplicate", symbol: "plus.square.on.square") { model.duplicate() })
        open(.link, "Link", "link"); open(.edit, "More", "ellipsis.circle")
        return all
    }

    /// The clip under the playhead, or else the first one.
    private func pick() {
        let clips = model.project.layers.reversed().filter { $0.kind == .video || $0.kind == .image }
        if let l = clips.first(where: { model.time >= $0.start && model.time < $0.end }) ?? clips.last ?? model.project.layers.last { model.selection = l.id } else { model.message = "Add a clip first." }
    }

    var body: some View {
        HStack(spacing: 0) {
            if model.layer != nil {
                Button { model.selection = nil } label: {
                    Image(systemName: "chevron.left").font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.paper).frame(width: 28, height: 46).background(Color.pressed, in: RoundedRectangle(cornerRadius: 6)).frame(width: 46, height: 60).contentShape(Rectangle())
                }.buttonStyle(Press()).accessibilityLabel("Back to layers").accessibilityIdentifier("Back to layers")
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(tools) { t in
                        Button(action: t.run) {
                            VStack(spacing: 6) { Image(systemName: t.symbol).font(.system(size: 20, weight: .regular)).frame(height: 24); Text(t.title).font(.badge).lineLimit(1).fixedSize() }
                                .foregroundStyle(Color.paper).frame(minWidth: 62).frame(height: 60).contentShape(Rectangle())
                        }.buttonStyle(Press()).accessibilityLabel(t.title).accessibilityIdentifier("tool-\(t.id)")
                    }
                }.padding(.horizontal, Gap.half)
            }.id(model.selection).accessibilityIdentifier("tool bar")
        }.frame(height: 62).background(Color.ink.ignoresSafeArea(edges: .bottom)).hairline(.top)
    }
}

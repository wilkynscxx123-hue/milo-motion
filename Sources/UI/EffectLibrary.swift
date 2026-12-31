import SwiftUI

/// Every effect with a live sample, by category, plus search, recents and favorites.
struct EffectLibrary: View {
    var model: EditorModel
    @State private var search = ""
    @State private var shelf = "All"
    @Environment(\.dismiss) private var dismiss
    private var store: Presets { .shared }

    private var shown: [EffectSpec] {
        let pool: [EffectSpec]
        switch shelf {
        case "All": pool = EffectSpec.all
        case "Recent": pool = store.recent.compactMap(EffectSpec.named)
        case "Favorites": pool = EffectSpec.all.filter { store.favorites.contains($0.id) }
        default: pool = EffectSpec.all.filter { $0.category == shelf }
        }
        return pool.filter { search.isEmpty || $0.id.localizedCaseInsensitiveContains(search) || $0.category.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack { ForEach(["All", "Recent", "Favorites"] + EffectSpec.categories, id: \.self) { s in Button(s) { shelf = s }.buttonStyle(Chip(on: shelf == s)) } }.padding(.horizontal, 14).padding(.vertical, 8)
                }
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 10)], spacing: 12) { ForEach(shown) { tile($0) } }.padding(14)
                    if shown.isEmpty { Text(shelf == "Favorites" ? "Hold an effect to add it to your favorites." : "No effects here yet.").font(.footnote).foregroundStyle(.secondary).padding(30) }
                }
            }
            .background(Color.ink)
            .searchable(text: $search, prompt: "Search effects")
            .navigationTitle("Effects").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
    }

    private func tile(_ s: EffectSpec) -> some View {
        let liked = store.favorites.contains(s.id)
        return Button {
            let e = s.make()
            model.editLayer { $0.addEffect(e) }
            model.node = e.id
            store.recent = Array(([s.id] + store.recent.filter { $0 != s.id }).prefix(12))
            dismiss()
        } label: {
            VStack(spacing: 5) {
                EffectSample(spec: s).frame(height: 66).clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(alignment: .topTrailing) { if liked { Image(systemName: "heart.fill").font(.caption).foregroundStyle(Color.coral).padding(6) } }
                Text(s.id).font(.caption2.weight(.medium)).foregroundStyle(.white).lineLimit(1)
            }.contentShape(Rectangle())
        }
        .accessibilityLabel(s.id).accessibilityIdentifier("effect-\(s.id)")
        .contextMenu { Button(liked ? "Remove from favorites" : "Add to favorites", systemImage: liked ? "heart.slash" : "heart") { if liked { store.favorites.removeAll { $0 == s.id } } else { store.favorites.append(s.id) } } }
    }
}

/// Draws the effect on a simple shape with the real renderer.
private struct EffectSample: View {
    var spec: EffectSpec
    @State private var image: UIImage?
    @MainActor private static var made: [String: UIImage] = [:]

    var body: some View {
        Color.raised.overlay { if let image { Image(uiImage: image).resizable().scaledToFill().allowsHitTesting(false) } }
            .task {
                if let hit = Self.made[spec.id] { image = hit; return }
                let id = spec.id
                image = await Task.detached(priority: .utility) { Self.draw(id) }.value
                Self.made[id] = image
            }
    }

    nonisolated private static func draw(_ id: String) -> UIImage? {
        guard let spec = EffectSpec.named(id) else { return nil }
        var back = Layer(name: "", kind: .shape), front = Layer(name: "", kind: .shape), all = Layer(name: "", kind: .group), p = Project()
        back.shape = .rounded; back.size = 330; back.color = RGBA(r: 0.45, g: 0.38, b: 0.85, a: 1); back[.x] = Animated(-190)
        front.shape = .star; front.size = 300; front.color = RGBA(r: 1, g: 0.6, b: 0.4, a: 1); front[.x] = Animated(230)
        back.group = all.id
        front.group = all.id
        let e = spec.make()
        all.addEffect(e)
        if spec.inputs > 1 { all.connect(Wire.source, to: e.id, port: 1) }
        p.background = RGBA(r: 0.2, g: 0.18, b: 0.26, a: 1)
        p.layers = [back, front, all]
        let size = CGSize(width: 320, height: 180)
        let image = Renderer.shared.render(p, at: 0.6, size: size, frames: .init(current: { _ in nil }), final: false)
        return Renderer.shared.context.createCGImage(image, from: CGRect(origin: .zero, size: size)).map(UIImage.init)
    }
}

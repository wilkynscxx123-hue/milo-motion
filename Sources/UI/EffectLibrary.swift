import CoreImage
import SwiftUI

/// Every effect shown on the sample photo, by category, plus search, recents and favorites.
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
        VStack(spacing: 0) {
            ZStack {
                Text("Effects").font(.sheetTitle)
                HStack {
                    Button("Close") { dismiss() }.buttonStyle(Chip(height: 30))
                    Spacer()
                    IconButton(symbol: shelf == "Favorites" ? "heart.fill" : "heart", label: "Show favorites", on: shelf == "Favorites") { shelf = shelf == "Favorites" ? "All" : "Favorites" }
                }
            }.padding(.horizontal, 14).padding(.top, 18).padding(.bottom, 6)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) { ForEach(["All", "Recent", "Favorites"] + EffectSpec.categories, id: \.self) { s in Button(s) { shelf = s }.buttonStyle(Chip(on: shelf == s, height: 30)) } }.padding(.horizontal, 14).padding(.vertical, 8)
            }
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 14) { ForEach(shown) { tile($0) } }.padding(14)
                if shown.isEmpty { Text(shelf == "Favorites" ? "Hold an effect to add it to your favorites." : "No effects here yet.").font(.system(size: 12)).foregroundStyle(Color.muted).padding(30) }
            }
            .scrollDismissesKeyboard(.immediately)
            // The inset pushes the last row clear of the search bar on every screen size.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                SearchField(prompt: "Search effects", text: $search, height: 40, line: .lineStrong).padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Color.panel.ignoresSafeArea(edges: .bottom)).hairline(.top)
            }
        }
        .foregroundStyle(.white)
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(20)
        .presentationBackground { ZStack { Rectangle().fill(.ultraThinMaterial); Color.panel.opacity(0.96) } }
        .task { EffectSamples.shared.prepare() }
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
            VStack(spacing: 6) {
                Color.raised.aspectRatio(16 / 10, contentMode: .fit)
                    .overlay { if let image = EffectSamples.shared.images[s.id] { Image(uiImage: image).resizable().scaledToFill().allowsHitTesting(false) } }
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.08), lineWidth: 1) }
                    .overlay(alignment: .topTrailing) { if liked { Image(systemName: "heart.fill").font(.system(size: 11)).foregroundStyle(Color.coral).padding(6) } }
                Text(s.id).font(.tiny).foregroundStyle(Color(hex: 0xE5E7EB)).lineLimit(1)
            }.contentShape(Rectangle())
        }
        .buttonStyle(Press())
        .accessibilityLabel(s.id).accessibilityIdentifier("effect-\(s.id)")
        .contextMenu { Button(liked ? "Remove from favorites" : "Add to favorites", systemImage: liked ? "heart.slash" : "heart") { if liked { store.favorites.removeAll { $0 == s.id } } else { store.favorites.append(s.id) } } }
    }
}

/// Draws each effect once on the sample photo with the same code that renders projects, then keeps the picture.
@MainActor @Observable
final class EffectSamples {
    static let shared = EffectSamples()
    private(set) var images: [String: UIImage] = [:]
    @ObservationIgnored private var started = false

    func prepare() {
        guard !started else { return }
        started = true
        Task.detached(priority: .userInitiated) {
            guard let photo = Self.photo("EffectSample") else { return }
            let green = Self.photo("EffectSampleGreen") ?? photo   // the same picture in front of a green screen
            for spec in EffectSpec.all {
                guard let cg = Self.draw(spec, spec.id == "Green Screen" ? green : photo) else { continue }
                await MainActor.run { Self.shared.images[spec.id] = UIImage(cgImage: cg) }
            }
        }
    }

    nonisolated static let size = CGSize(width: 320, height: 200)

    /// Stronger than the defaults where a small picture would hide the effect. Only for these pictures.
    nonisolated private static let strength: [String: [String: Double]] = [
        "Shake": ["Strength": 90, "Rotate": 5], "Mirror Tile": ["Scale": 50, "Offset X": 50, "Offset Y": 50],
        "Deep Glow": ["Amount": 170, "Radius": 130, "Threshold": 45], "Edge Glow": ["Intensity": 8, "Glow": 14, "Keep image": 25],
        "Vignette": ["Amount": 100, "Size": 75], "Color Adjust": ["Exposure": 0.45, "Contrast": 125, "Saturation": 160],
        "Hue Shift": ["Degrees": 120], "Duotone": ["Dark hue": 250, "Light hue": 14], "Gradient Fill": ["Angle": 45, "Amount": 55],
        "Gaussian Blur": ["Radius": 45], "Directional Blur": ["Length": 110, "Angle": 10], "Zoom Blur": ["Amount": 70],
        "Lens": ["Curve": 70], "RGB Split": ["Distance": 40], "Glitch": ["Amount": 140, "Block": 60, "Split": 40],
        "Wave": ["Height": 60, "Length": 420], "Twirl": ["Angle": 200, "Radius": 480], "Pixelate": ["Size": 70], "Particles": ["Size": 26, "Spacing": 170],
    ]

    nonisolated static func draw(_ spec: EffectSpec, _ photo: CIImage) -> CGImage? {
        let frame = photo.extent, u = min(frame.width, frame.height) / 1080
        let values = Dictionary(uniqueKeysWithValues: spec.params.map { ($0.key, $0.normal) }).merging(strength[spec.id] ?? [:]) { $1 }
        // Blurs and shakes read past the edge, so they get endless edge pixels instead of a dark rim.
        let input = spec.category == "Blur" || spec.id == "Shake" ? photo.clampedToExtent() : photo
        let ghost = photo.clampedToExtent().transformed(by: CGAffineTransform(translationX: 34, y: -8).scaledBy(x: 1.25, y: 1.25)).cropped(to: frame)
        let inputs = spec.inputs > 1 ? [input, ghost] : [input]
        func at(_ t: Double) -> CIImage { spec.apply(inputs, { values[$0] ?? 0 }, .init(time: t, u: u, frame: frame)) }
        var out = spec.id == "Shake" ? EffectSpec.mix(at(0.6), at(0.72), 0.45) : at(0.6)
        // These pull in space from beyond the picture, so step closer until it is out of view.
        if let k = ["Lens": 1.4, "Wave": 1.14][spec.id] { out = out.transformed(by: CGAffineTransform(scaleX: k, y: k)) }
        let checks = CIFilter(name: "CICheckerboardGenerator", parameters: ["inputCenter": CIVector(x: 0, y: 0), "inputColor0": CIColor(red: 0.2, green: 0.21, blue: 0.25), "inputColor1": CIColor(red: 0.32, green: 0.33, blue: 0.38), "inputWidth": 10, "inputSharpness": 1])!.outputImage!
        return Renderer.shared.context.createCGImage(out.composited(over: checks).cropped(to: frame), from: frame)
    }

    /// A picture from the asset catalog, filling the frame and centred on the origin like every layer.
    nonisolated static func photo(_ name: String) -> CIImage? {
        guard let cg = UIImage(named: name)?.cgImage else { return nil }
        let i = CIImage(cgImage: cg), k = max(size.width / i.extent.width, size.height / i.extent.height)
        let fit = i.transformed(by: CGAffineTransform(scaleX: k, y: k))
        return fit.transformed(by: CGAffineTransform(translationX: -fit.extent.midX, y: -fit.extent.midY)).cropped(to: CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height))
    }
}

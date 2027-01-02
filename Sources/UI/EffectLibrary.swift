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
        return pool.filter { search.isEmpty || $0.found(by: search) }
    }

    var body: some View {
        LibrarySheet(title: "Effects", prompt: "Search effects", shelves: ["All", "Recent", "Favorites"] + EffectSpec.categories, shelf: $shelf, search: $search,
                     empty: shown.isEmpty, hint: shelf == "Favorites" ? "Hold an effect to add it to your favorites." : "Try another category or search.", symbol: "camera.filters") {
            ForEach(Array(shown.enumerated()), id: \.element.id) { i, s in tile(s).arrive(i) }
        }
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
            VStack(spacing: Gap.one) {
                Color.raised.aspectRatio(16 / 10, contentMode: .fit)
                    .overlay { if let image = EffectSamples.shared.images[s.id] { Image(uiImage: image).resizable().scaledToFill().allowsHitTesting(false) } }
                    .clipShape(RoundedRectangle(cornerRadius: Round.control))
                    .overlay { RoundedRectangle(cornerRadius: Round.control).strokeBorder(Color.line, lineWidth: 1) }
                    .overlay(alignment: .topTrailing) { if liked { Image(systemName: "heart.fill").font(.icon(11)).foregroundStyle(Color.accent).padding(Gap.one) } }
                Text(s.title).font(.tiny).foregroundStyle(Color.paper).lineLimit(1)
            }.contentShape(Rectangle())
        }
        .buttonStyle(Press())
        .accessibilityLabel(s.title).accessibilityIdentifier("effect-\(s.id)")
        .contextMenu { Button(liked ? "Remove from favorites" : "Add to favorites", systemImage: liked ? "heart.slash" : "heart") { if liked { store.favorites.removeAll { $0 == s.id } } else { store.favorites.append(s.id) } } }
    }
}

/// The sheet effects and fonts are chosen from: shelves on top, pictures in threes, search at the bottom.
struct LibrarySheet<Extra: View, Tiles: View>: View {
    var title: String, prompt: String, shelves: [String]
    @Binding var shelf: String
    @Binding var search: String
    var empty: Bool, hint: String, symbol: String
    @ViewBuilder var extra: Extra
    @ViewBuilder var tiles: Tiles
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Gap.one) {
                Text(title).font(.screen).tracking(-0.4).accessibilityAddTraits(.isHeader)
                Spacer()
                extra
                IconButton(symbol: shelf == "Favorites" ? "heart.fill" : "heart", label: "Show favorites", on: shelf == "Favorites") { shelf = shelf == "Favorites" ? "All" : "Favorites" }
                Button("Close") { dismiss() }.buttonStyle(Chip(height: 36))
            }.padding(.horizontal, Gap.two).padding(.top, Gap.three)
            ScrollView(.horizontal, showsIndicators: false) { Tabs(shelves, $shelf).padding(.horizontal, Gap.two) }.hairline(.bottom)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Gap.one), count: 3), spacing: Gap.two) { tiles }.padding(Gap.two).id(shelf)
                if empty { Blank("Nothing here", symbol: symbol, hint: hint) }
            }
            .scrollDismissesKeyboard(.immediately)
            // The inset pushes the last row clear of the search bar on every screen size.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                SearchField(prompt: prompt, text: $search).padding(.horizontal, Gap.two).padding(.vertical, Gap.one)
                    .background(Color.panel.ignoresSafeArea(edges: .bottom)).hairline(.top)
            }
        }
        .foregroundStyle(Color.paper)
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(Round.sheet)
        .presentationBackground(Color.panel)
    }
}
extension LibrarySheet where Extra == EmptyView {
    init(title: String, prompt: String, shelves: [String], shelf: Binding<String>, search: Binding<String>, empty: Bool, hint: String, symbol: String, @ViewBuilder tiles: () -> Tiles) {
        self.init(title: title, prompt: prompt, shelves: shelves, shelf: shelf, search: search, empty: empty, hint: hint, symbol: symbol, extra: { EmptyView() }, tiles: tiles)
    }
}

/// Draws each effect once on the sample photo with the same code that renders projects, then keeps the picture.
@MainActor @Observable
final class EffectSamples {
    static let shared = EffectSamples()
    private(set) var images: [String: UIImage] = [:]
    @ObservationIgnored private var started = false
    @ObservationIgnored private var filtered = false

    func prepare() {
        guard !started else { return }
        started = true
        Task.detached(priority: .userInitiated) {
            // Kept on disk for this build of the app, because a few hundred of them take a while to draw.
            let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0", folder = URL.cachesDirectory.appending(path: "Effects \(build)")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var missing: [EffectSpec] = [], found: [String: UIImage] = [:]
            for spec in EffectSpec.all {
                if let image = UIImage(contentsOfFile: Self.file(spec, folder).path) { found[spec.id] = image } else { missing.append(spec) }
            }
            await MainActor.run { [found] in Self.shared.images.merge(found) { $1 } }
            guard !missing.isEmpty, let photo = Self.photo("EffectSample") else { return }
            let green = Self.photo("EffectSampleGreen") ?? photo
            for spec in missing {
                guard let cg = Self.draw(spec, Self.onGreen.contains(spec.id) ? green : photo) else { continue }
                let image = UIImage(cgImage: cg)
                try? image.jpegData(compressionQuality: 0.85)?.write(to: Self.file(spec, folder))
                await MainActor.run { Self.shared.images[spec.id] = image }
            }
        }
    }

    nonisolated private static func file(_ spec: EffectSpec, _ folder: URL) -> URL { folder.appending(path: spec.id.replacingOccurrences(of: "/", with: "-") + ".jpg") }
    nonisolated static let size = CGSize(width: 320, height: 200)
    /// These show what they do on the same picture in front of a green screen.
    nonisolated static let onGreen: Set = ["Green Screen", "Advanced Chroma Key", "Key Spill Cleaner", "Matte Fringe", "Smooth Bevel"]
    /// What happens at edges needs something with edges, so these show a word.
    nonisolated private static let lettered: Set = ["Long Shadow", "Radial Shadow", "Raster Extrude", "Matte Choker", "Roughen Edges", "Smooth Edges"]

    /// Stronger than the defaults where a small picture would hide the effect. Only for these pictures.
    nonisolated private static let strength: [String: [String: Double]] = [
        "Shake": ["Strength": 200, "Rotate": 9], "Audio React": ["Listen to": 0, "Size": -60, "Turn": 25], "Mirror Tile": ["Scale": 50, "Offset X": 50, "Offset Y": 50],
        "Deep Glow": ["Amount": 170, "Radius": 130, "Threshold": 45], "Edge Glow": ["Intensity": 8, "Glow": 14, "Keep image": 25],
        "Vignette": ["Amount": 100, "Size": 75], "Color Adjust": ["Exposure": 0.45, "Contrast": 125, "Saturation": 160],
        "Hue Shift": ["Degrees": 120], "Duotone": ["Dark hue": 250, "Light hue": 14], "Gradient Fill": ["Angle": 45, "Amount": 55],
        "Gaussian Blur": ["Radius": 45], "Directional Blur": ["Length": 110, "Angle": 10], "Zoom Blur": ["Amount": 70],
        "Lens": ["Curve": 70], "RGB Split": ["Distance": 40], "Glitch": ["Amount": 140, "Block": 60, "Split": 40],
        "Wave": ["Height": 60, "Length": 420], "Twirl": ["Angle": 200, "Radius": 480], "Pixelate": ["Size": 70], "Particles": ["Size": 26, "Spacing": 170],
        "Transform": ["Scale": 72, "Rotation": 12], "Oscillate": ["Distance": 260], "Swing": ["From": -14, "To": 14], "Pulse": ["Smallest": 60, "Largest": 75], "Spin": ["Turns a minute": 4],
        "Wipe": ["Softness": 12], "Drop Shadow": ["Distance": 70, "Softness": 24, "Opacity": 100], "Outline": ["Width": 30], "Fill": ["Red": 30, "Green": 58, "Blue": 100, "Amount": 65], "Quick Shake": ["Every": 0.55], "Unsharp Mask": ["Amount": 400, "Radius": 40], "Denoise": ["Strength": 8], "Film Grain": ["Size": 9, "Amount": 60], "Static": ["Size": 14], "Scanlines": ["Spacing": 34],
        "Halftone Dots": ["Size": 42], "Halftone Lines": ["Size": 40], "CMYK Halftone Dots": ["Size": 42], "Newsprint": ["Size": 30], "ASCII": ["Letter size": 62], "Code Disintegration": ["Letter size": 50], "Retro Dither": ["Pixel size": 14],
        "VHS": ["Shake": 300, "Color split": 30], "VHS Distortion": ["Shake": 900, "Color split": 60], "Contour Lines": ["Line width": 8], "Find Edges": ["Width": 7], "Cartoon": ["Line width": 8], "Cartoon Glow": ["Line width": 8],
        "Box Blur": ["Radius": 50], "Precise Box Blur": ["Width": 150], "Lens Blur": ["Radius": 45], "Inner Blur": ["Radius": 50], "Mask Blur": ["Radius": 60], "Light Sweep": ["Width": 320], "Simple Starfield": ["Star size": 9], "Starfield": ["Star size": 9],
        "Color Temperature": ["Temperature": 100], "Pulse Opacity": ["Phase": 0.5], "Matte Fringe": ["Width": 40], "Matte Choker": ["Choke": 9], "Long Shadow": ["Length": 700], "Roughen Edges": ["Width": 30, "Amount": 130], "Smooth Edges": ["Radius": 46], "Smooth Bevel": ["Width": 50],
        "Sharpen": ["Amount": 300, "Radius": 24], "Flicker": ["Speed": 5], "Mirror": ["Center X": 42],
        "Spot Color": ["Keep R": 14, "Keep G": 30, "Keep B": 26, "Tolerance": 20], "Replace Color": ["From R": 14, "From G": 30, "From B": 26, "To R": 95, "To G": 22, "To B": 40, "Tolerance": 24], "HSL": ["Colors": 4, "Hue": 150, "Saturation": 80],
        "Difference Matte": ["Background R": 4, "Background G": 5, "Background B": 7, "Tolerance": 16],
    ]

    /// The colour filters under Looks, on the same photo.
    func prepareFilters() {
        guard !filtered else { return }
        filtered = true
        let filters = Presets.filters
        Task.detached(priority: .userInitiated) {
            guard let photo = Self.photo("EffectSample"), let spec = EffectSpec.named("Color Adjust") else { return }
            for (name, values) in filters {
                guard let cg = Self.draw(spec, photo, values) else { continue }
                await MainActor.run { Self.shared.images["filter-" + name] = UIImage(cgImage: cg) }
            }
        }
    }

    nonisolated static func draw(_ spec: EffectSpec, _ photo: CIImage, _ exact: [String: Double]? = nil) -> CGImage? {
        let frame = photo.extent, u = min(frame.width, frame.height) / 1080
        // These are carried out by the renderer, so a small project shows them.
        let word = lettered.contains(spec.id)
        if word || spec.category == "Text" || ["Drawing Progress", "Stroke Taper"].contains(spec.id) {
            var p = Project(), l = Layer(name: "Sample", kind: word || spec.category == "Text" ? .text : .shape), e = spec.make()
            for (k, x) in exact ?? strength[spec.id] ?? [:] { e.params[k] = Animated(x) }
            p.width = 1728; p.height = 1080; p.background = RGBA(r: 0, g: 0, b: 0, a: 0)
            l.text = word ? "Milo" : spec.id.hasPrefix("Count") ? "0" : "Milo text"; l.shape = .star; l.size = word ? 560 : l.kind == .text ? 300 : 620; l.color = RGBA(r: 1, g: 1, b: 1, a: 1); l.addEffect(e); p.layers = [l]
            let drawn = Renderer.shared.render(p, at: 0.6, size: frame.size, frames: .init(current: { _ in nil }), final: true).transformed(by: CGAffineTransform(translationX: frame.minX, y: frame.minY))
            return Renderer.shared.context.createCGImage(drawn.composited(over: word ? CIImage(color: CIColor(red: 0.17, green: 0.42, blue: 0.88)).cropped(to: frame) : EffectSpec.tint(photo, 0.35)).cropped(to: frame), from: frame)
        }
        if let like = ["Time Quantization": "Repeat", "Echo Keyframes": "Directional Echo", "Motion Blur": "Directional Blur", "Copy Background": "Magnify", "2D Collider": "Transform", "2D Sprite Controller": "Grid Repeat", "Parenting Helper": "3D Copies"][spec.id], let other = EffectSpec.named(like) { return draw(other, photo, exact) }
        let values = Dictionary(uniqueKeysWithValues: spec.params.map { ($0.key, $0.normal) }).merging(exact ?? strength[spec.id] ?? [:]) { $1 }
        // Blurs and shakes read past the edge, so they get endless edge pixels instead of a dark rim.
        var input = spec.category == "Blur" || spec.id == "Shake" || spec.id == "Beat Blur" ? photo.clampedToExtent() : photo
        if spec.id == "Fill Behind" { input = photo.cropped(to: frame.insetBy(dx: frame.width * 0.3, dy: 0)) }   // an upright clip on a wide screen
        if ["Matte Fringe", "Smooth Bevel"].contains(spec.id), let key = EffectSpec.named("Green Screen") { input = key.apply([photo], { n in key.params.first { $0.key == n }?.normal ?? 0 }, .init(time: 0, u: u, frame: frame)) }
        let ghost = photo.clampedToExtent().transformed(by: CGAffineTransform(translationX: 34, y: -8).scaledBy(x: 1.25, y: 1.25)).cropped(to: frame)
        let inputs = spec.inputs > 1 ? [input, ghost] : [input]
        if ["Object Tracking", "Face Tracking"].contains(spec.id) {   // a frame around what is followed
            let r = CGRect(x: -38, y: -18, width: 76, height: 76), white = CIImage(color: .white)
            let parts = [CGRect(x: r.minX, y: r.minY, width: 20, height: 4), CGRect(x: r.minX, y: r.minY, width: 4, height: 20), CGRect(x: r.maxX - 20, y: r.minY, width: 20, height: 4), CGRect(x: r.maxX - 4, y: r.minY, width: 4, height: 20),
                         CGRect(x: r.minX, y: r.maxY - 4, width: 20, height: 4), CGRect(x: r.minX, y: r.maxY - 20, width: 4, height: 20), CGRect(x: r.maxX - 20, y: r.maxY - 4, width: 20, height: 4), CGRect(x: r.maxX - 4, y: r.maxY - 20, width: 4, height: 20)]
            return Renderer.shared.context.createCGImage(parts.reduce(EffectSpec.tint(photo, 0.55)) { white.cropped(to: $1).composited(over: $0) }.cropped(to: frame), from: frame)
        }
        if spec.id == "Stabilizer" {   // the shaky picture behind the steady one
            let shaky = photo.transformed(by: CGAffineTransform(translationX: 10, y: -7).rotated(by: 0.09)), steady = photo.transformed(by: CGAffineTransform(scaleX: 0.74, y: 0.74))
            let edge = CIImage(color: .white).cropped(to: steady.extent.insetBy(dx: -2, dy: -2))
            return Renderer.shared.context.createCGImage(steady.composited(over: edge).composited(over: EffectSpec.tint(shaky, 0.35)).composited(over: CIImage(color: .black).cropped(to: frame)).cropped(to: frame), from: frame)
        }
        if spec.id == "Time Slice" {   // strips that lag behind a picture on its way down
            return Renderer.shared.context.createCGImage((0..<5).reduce(photo) { out, k in
                let w = frame.width / 5, moved = photo.clampedToExtent().transformed(by: CGAffineTransform(translationX: 0, y: Double(k) * frame.height * 0.09))
                return moved.cropped(to: CGRect(x: frame.minX + Double(k) * w, y: frame.minY, width: w, height: frame.height)).composited(over: out)
            }, from: frame)
        }
        func at(_ t: Double) -> CIImage { spec.apply(inputs, { values[$0] ?? 0 }, .init(time: t, u: u, frame: frame, full: true, heard: { _ in Hearing.sample })) }
        var out = spec.id == "Shake" ? EffectSpec.mix(at(0.6), at(0.72), 0.45) : at(0.6)
        // These pull in space from beyond the picture, so step closer until it is out of view. A shadow needs a step back.
        if let k = ["Lens": 1.4, "Wave": 1.14, "Drop Shadow": 0.75, "Outline": 0.82, "Glow": 0.75, "Solid Matte": 0.8, "Repeat": 0.6, "Linear Repeat": 0.5, "3D Copies": 0.7, "Directional Echo": 0.6][spec.id] { out = out.transformed(by: CGAffineTransform(scaleX: k, y: k)) }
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

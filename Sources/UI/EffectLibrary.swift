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
            let photo = Self.photo()
            for spec in EffectSpec.all {
                guard let cg = Self.draw(spec, photo) else { continue }
                await MainActor.run { Self.shared.images[spec.id] = UIImage(cgImage: cg) }
            }
        }
    }

    nonisolated static let size = CGSize(width: 320, height: 200)

    /// Stronger than the defaults where a small picture would hide the effect. Only for these pictures.
    nonisolated private static let strength: [String: [String: Double]] = [
        "Shake": ["Strength": 90, "Rotate": 5], "Mirror Tile": ["Scale": 50, "Offset X": 50, "Offset Y": 50],
        "Deep Glow": ["Amount": 170, "Radius": 130, "Threshold": 45], "Edge Glow": ["Intensity": 8, "Glow": 14, "Keep image": 25],
        "Vignette": ["Amount": 95, "Size": 95], "Color Adjust": ["Exposure": 0.15, "Contrast": 122, "Saturation": 165],
        "Hue Shift": ["Degrees": 120], "Duotone": ["Dark hue": 250, "Light hue": 14], "Gradient Fill": ["Angle": 45, "Amount": 55],
        "Gaussian Blur": ["Radius": 45], "Directional Blur": ["Length": 110, "Angle": 10], "Zoom Blur": ["Amount": 70],
        "Lens": ["Curve": 70], "RGB Split": ["Distance": 40], "Glitch": ["Amount": 140, "Block": 60, "Split": 40],
        "Wave": ["Height": 60, "Length": 420], "Twirl": ["Angle": 200, "Radius": 480], "Pixelate": ["Size": 70], "Particles": ["Size": 26, "Spacing": 170],
    ]

    nonisolated static func draw(_ spec: EffectSpec, _ photo: CIImage) -> CGImage? {
        let frame = photo.extent, u = min(frame.width, frame.height) / 1080
        var values = Dictionary(uniqueKeysWithValues: spec.params.map { ($0.key, $0.normal) }).merging(strength[spec.id] ?? [:]) { $1 }
        if spec.id == "Green Screen" { values["Key hue"] = backdropHue(photo) }
        // Blurs and shakes read past the edge, so they get endless edge pixels instead of a dark rim.
        let input = spec.category == "Blur" || spec.id == "Shake" ? photo.clampedToExtent() : photo
        let ghost = photo.clampedToExtent().transformed(by: CGAffineTransform(translationX: 34, y: -8).scaledBy(x: 1.25, y: 1.25)).cropped(to: frame)
        let inputs = spec.inputs > 1 ? [input, ghost] : [input]
        func at(_ t: Double) -> CIImage { spec.apply(inputs, { values[$0] ?? 0 }, .init(time: t, u: u, frame: frame)) }
        let out = spec.id == "Shake" ? EffectSpec.mix(at(0.6), at(0.72), 0.45) : at(0.6)
        let checks = CIFilter(name: "CICheckerboardGenerator", parameters: ["inputCenter": CIVector(x: 0, y: 0), "inputColor0": CIColor(red: 0.2, green: 0.21, blue: 0.25), "inputColor1": CIColor(red: 0.32, green: 0.33, blue: 0.38), "inputWidth": 10, "inputSharpness": 1])!.outputImage!
        return Renderer.shared.context.createCGImage(out.composited(over: checks).cropped(to: frame), from: frame)
    }

    /// The hue along the top of the photo, which is what a screen behind the subject would be.
    nonisolated private static func backdropHue(_ photo: CIImage) -> Double {
        let e = photo.extent, strip = CGRect(x: e.minX, y: e.maxY - e.height * 0.2, width: e.width, height: e.height * 0.2)
        var c = [UInt8](repeating: 0, count: 4), h: CGFloat = 0
        let average = photo.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: strip)])
        Renderer.shared.context.render(average, toBitmap: &c, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        UIColor(red: CGFloat(c[0]) / 255, green: CGFloat(c[1]) / 255, blue: CGFloat(c[2]) / 255, alpha: 1).getHue(&h, saturation: nil, brightness: nil, alpha: nil)
        return h * 360
    }

    /// "EffectSample" in the asset catalog, filling the frame and centred on the origin like every layer.
    nonisolated static func photo() -> CIImage {
        let cg = UIImage(named: "EffectSample")?.cgImage ?? stand()
        let i = CIImage(cgImage: cg), k = max(size.width / i.extent.width, size.height / i.extent.height)
        let fit = i.transformed(by: CGAffineTransform(scaleX: k, y: k))
        return fit.transformed(by: CGAffineTransform(translationX: -fit.extent.midX, y: -fit.extent.midY)).cropped(to: CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height))
    }

    /// Our own drawn dusk scene, used until the catalog has an "EffectSample" photo.
    nonisolated private static func stand() -> CGImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        return UIGraphicsImageRenderer(size: size, format: format).image { c in
            let g = c.cgContext, space = CGColorSpaceCreateDeviceRGB()
            func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor { UIColor(red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: a).cgColor }
            func hill(_ hex: UInt32, _ y: CGFloat, _ high: CGFloat, _ phase: CGFloat) {
                g.move(to: CGPoint(x: 0, y: 200))
                for x in stride(from: CGFloat(0), through: 320, by: 4) { g.addLine(to: CGPoint(x: x, y: y - high * (sin(x / 38 + phase) * 0.6 + sin(x / 17 + phase * 2) * 0.25))) }
                g.addLine(to: CGPoint(x: 320, y: 200)); g.setFillColor(color(hex)); g.fillPath()
            }
            g.drawLinearGradient(CGGradient(colorsSpace: space, colors: [color(0x2B3A8F), color(0xB0528F), color(0xFFB067)] as CFArray, locations: [0, 0.55, 1])!, start: .zero, end: CGPoint(x: 0, y: 140), options: .drawsAfterEndLocation)
            g.drawRadialGradient(CGGradient(colorsSpace: space, colors: [color(0xFFF3C9), color(0xFFD27A, 0.6), color(0xFFB067, 0)] as CFArray, locations: [0, 0.3, 1])!, startCenter: CGPoint(x: 228, y: 92), startRadius: 0, endCenter: CGPoint(x: 228, y: 92), endRadius: 62, options: [])
            hill(0x7A4B8C, 128, 20, 0.4); hill(0x3F3468, 150, 16, 2.1); hill(0x1B2145, 176, 9, 4)
            // A person on the ridge, lit from the sun's side
            g.setFillColor(color(0xF2643D)); g.addPath(UIBezierPath(roundedRect: CGRect(x: 104, y: 92, width: 44, height: 62), byRoundingCorners: [.topLeft, .topRight], cornerRadii: CGSize(width: 18, height: 18)).cgPath); g.fillPath()
            g.setFillColor(color(0x22305E)); g.fill(CGRect(x: 108, y: 150, width: 16, height: 34)); g.fill(CGRect(x: 129, y: 150, width: 16, height: 34))
            g.setFillColor(color(0xF6C79B)); g.fillEllipse(in: CGRect(x: 112, y: 62, width: 28, height: 32))
            g.setFillColor(color(0x2A1D33)); g.addArc(center: CGPoint(x: 125, y: 76), radius: 16, startAngle: .pi * 0.95, endAngle: .pi * 1.95, clockwise: false); g.fillPath()
            g.setFillColor(color(0xFFE2A8)); g.fill(CGRect(x: 144, y: 108, width: 4, height: 40))
        }.cgImage!
    }
}

import SwiftUI

/// Every color, size and surface in the app comes from here.
extension Color {
    init(hex: UInt32, _ opacity: Double = 1) { self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, opacity: opacity) }

    // Surfaces, darkest first
    static let ink = Color(hex: 0x090A0D), panel = Color(hex: 0x12141A), raised = Color(hex: 0x1A1D26), pressed = Color(hex: 0x232734)
    static let line = Color.white.opacity(0.07), lineStrong = Color.white.opacity(0.16)
    // Text
    static let soft = Color(hex: 0xA0A8B8), muted = Color(hex: 0x8E95A5), faint = Color(hex: 0x6E7585)
    // Accents. Labels on coral are always white.
    static let coral = Color(hex: 0xFF5A36), glow = Color(hex: 0xFF5A36, 0.25), danger = Color(hex: 0xF87171)
    static let lilac = Color(hex: 0xA855F7), sand = Color(hex: 0xF59E0B)

    init(_ c: RGBA) { self.init(red: c.r, green: c.g, blue: c.b, opacity: c.a) }
    var rgba: RGBA {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
        return RGBA(r: r, g: g, b: b, a: a)
    }
}

extension LayerKind {
    var symbol: String {
        switch self {
        case .video: "film"; case .image: "photo"; case .audio: "waveform"; case .text: "textformat"
        case .shape: "square.on.circle"; case .null: "scope"; case .adjustment: "circle.lefthalf.filled"; case .group: "square.stack.3d.up"
        }
    }
    var tint: Color {
        switch self {
        case .video, .image: Color(hex: 0x3B82F6)
        case .text: Color(hex: 0xF59E0B)
        case .shape: Color(hex: 0xA855F7)
        case .audio: Color(hex: 0x10B981)
        case .adjustment: Color(hex: 0xEC4899)
        case .null: Color(hex: 0x94A3B8)
        case .group: Color(hex: 0x06B6D4)
        }
    }
}

extension Font {
    static let screen = Font.system(size: 24, weight: .bold), sheetTitle = Font.system(size: 16, weight: .semibold)
    static let section = Font.system(size: 13, weight: .semibold), label = Font.system(size: 12, weight: .medium)
    static let micro = Font.system(size: 11), tiny = Font.system(size: 11, weight: .medium)
}

extension View {
    func surface(_ color: Color = .raised, radius: CGFloat = 10, line: Color = .line) -> some View {
        background(color, in: RoundedRectangle(cornerRadius: radius)).overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(line, lineWidth: 1).allowsHitTesting(false) }
    }
    /// Text boxes outside of forms.
    func field(height: CGFloat = 40, line: Color = .lineStrong) -> some View { font(.system(size: 14)).padding(.horizontal, 12).padding(.vertical, 8).frame(minHeight: height).surface(radius: 10, line: line) }
    /// Forms and lists shown as sheets.
    func sheetStyle() -> some View { scrollContentBackground(.hidden).background(Color.panel).presentationCornerRadius(20).presentationDragIndicator(.visible).presentationBackground(Color.panel) }
    func hairline(_ edge: VerticalEdge) -> some View { overlay(alignment: edge == .top ? .top : .bottom) { Color.line.frame(height: 1).allowsHitTesting(false) } }
}

struct SearchField: View {
    var prompt: String
    @Binding var text: String
    var height: CGFloat = 42
    var line = Color.line
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 14, weight: .medium)).foregroundStyle(Color.faint)
            TextField("", text: $text, prompt: Text(prompt).foregroundStyle(Color.faint)).font(.system(size: 14)).autocorrectionDisabled().submitLabel(.search).accessibilityLabel(prompt)
            if !text.isEmpty { Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Color.faint).frame(width: 32, height: height) }.accessibilityLabel("Clear search") }
        }.padding(.leading, 14).padding(.trailing, text.isEmpty ? 14 : 4).frame(height: height).surface(radius: height / 2, line: line)
    }
}

/// Cards that dip a little under the finger.
struct Press: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label.scaleEffect(configuration.isPressed ? 0.98 : 1).animation(.easeOut(duration: 0.12), value: configuration.isPressed) }
}

/// The one main action on a screen.
struct BigButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 15, weight: .semibold)).foregroundStyle(.white).frame(maxWidth: .infinity).frame(height: 48).background(Color.coral, in: RoundedRectangle(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(LinearGradient(colors: [.white.opacity(0.18), .clear], startPoint: .top, endPoint: .center), lineWidth: 1) }
            .opacity(enabled ? 1 : 0.4)
            .scaleEffect(configuration.isPressed ? 0.98 : 1).animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct Chip: ButtonStyle {
    var on = false
    var height: CGFloat = 32
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: on ? .semibold : .medium)).lineLimit(1)
            .padding(.horizontal, 13).frame(minHeight: height)
            .background(on ? Color.coral : configuration.isPressed ? .pressed : .raised, in: Capsule())
            .overlay { Capsule().strokeBorder(on ? Color.clear : .line, lineWidth: 1) }
            .foregroundStyle(on ? Color.white : .soft)
            .opacity(on && configuration.isPressed ? 0.75 : 1)
            .contentShape(Capsule())
    }
}

struct IconButton: View {
    var symbol: String
    var label: String
    var on = false
    var width: CGFloat = 40
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 17)).frame(width: width, height: 40).contentShape(Rectangle())
        }
        .foregroundStyle(on ? Color.coral : .white)
        .accessibilityLabel(label)
        .accessibilityIdentifier(label)
    }
}

func clock(_ t: Double, _ fps: Int) -> String {
    let frames = Int((max(t, 0) * Double(fps)).rounded()), s = frames / fps
    return String(format: "%d:%02d.%02d", s / 60, s % 60, frames % fps)
}

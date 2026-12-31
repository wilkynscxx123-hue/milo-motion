import SwiftUI

extension Color {
    static let ink = Color(red: 0.075, green: 0.067, blue: 0.106)
    static let panel = Color(red: 0.125, green: 0.114, blue: 0.169)
    static let raised = Color(red: 0.192, green: 0.176, blue: 0.251)
    static let coral = Color(red: 1.0, green: 0.51, blue: 0.40)
    static let lilac = Color(red: 0.71, green: 0.65, blue: 1.0)
    static let sand = Color(red: 0.96, green: 0.85, blue: 0.68)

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
        case .video, .image: .lilac
        case .audio: Color(red: 0.45, green: 0.78, blue: 0.85)
        case .text: .sand
        case .shape: Color(red: 0.95, green: 0.62, blue: 0.78)
        case .null: .coral
        case .adjustment: Color(red: 0.62, green: 0.82, blue: 0.62)
        case .group: Color(red: 0.62, green: 0.70, blue: 0.95)
        }
    }
}

struct Chip: ButtonStyle {
    var on = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.footnote.weight(.semibold)).lineLimit(1)
            .padding(.horizontal, 13).frame(minHeight: 36)
            .background(on ? Color.coral : .raised, in: Capsule())
            .foregroundStyle(on ? Color.ink : .white)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Capsule())
    }
}

struct IconButton: View {
    var symbol: String
    var label: String
    var on = false
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 17, weight: .medium)).frame(minWidth: 40, minHeight: 40).contentShape(Rectangle())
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

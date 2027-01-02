import CoreText
import SwiftUI

// Every color, size, font and shared control comes from here. Movement lives in Motion.swift.

/// Spacing in steps of 8. `hair` only separates two lines of text that belong together.
enum Gap { static let hair: CGFloat = 2, half: CGFloat = 4, one: CGFloat = 8, two: CGFloat = 16, three: CGFloat = 24, four: CGFloat = 32 }

/// Corners by role, so nested shapes always agree.
enum Round { static let clip: CGFloat = 4, control: CGFloat = 8, card: CGFloat = 12, sheet: CGFloat = 20 }

extension Color {
    init(hex: UInt32, _ opacity: Double = 1) { self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, opacity: opacity) }

    /// Buttons that lie on a raised sheet.
    static let tile = Color(hex: 0x24314B)
    // Surfaces, darkest first. Deep blue, darkest around the picture so it hardly tints how the picture looks.
    static let ink = Color(hex: 0x0A0F1A), panel = Color(hex: 0x101827), raised = Color(hex: 0x182236), pressed = Color(hex: 0x25324C)
    static let line = Color(hex: 0xDCE7FA, 0.1), lineStrong = Color(hex: 0xDCE7FA, 0.22)
    // Text: cool white, then quieter
    static let paper = Color(hex: 0xEEF3FB), soft = Color(hex: 0xB2BED2), muted = Color(hex: 0x8C9AB3), /* never for reading */ faint = Color(hex: 0x6E7C96)
    /// The one accent: the main action, the active choice, the playhead. Text on it is ink.
    static let accent = Color(hex: 0x4C95FF)
    /// The plus that opens the menu in Layer Stack, and nothing else.
    static let plus = Color(hex: 0x2FD67B)
    // Meaning, never decoration
    static let danger = Color(hex: 0xF0837A), sand = Color(hex: 0xD9A441), good = Color(hex: 0x8DB28C)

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
    /// Mineral pigments of equal weight: easy to tell apart, quiet beside the accent.
    var tint: Color {
        switch self {
        case .video, .image: Color(hex: 0x6E93AD)
        case .text: Color(hex: 0xC79B4B)
        case .shape: Color(hex: 0x8DA06A)
        case .audio: Color(hex: 0x5F9F93)
        case .adjustment: Color(hex: 0xBD7F7F)
        case .null: Color(hex: 0x949A9B)
        case .group: Color(hex: 0xA98A6B)
        }
    }
}

extension LayerKind {
    /// Clips in Layer Stack are so low that only a full colour tells them apart.
    var bright: Color {
        switch self {
        case .text: Color(hex: 0xE6AE4C)
        case .shape, .group: Color(hex: 0x42B48C)
        case .video, .image: Color(hex: 0x6F9FD8)
        case .audio: Color(hex: 0x3F7FE0)
        case .adjustment: Color(hex: 0xD98484)
        case .null: Color(hex: 0x9AA8C0)
        }
    }
}

extension UIFont {
    /// Archivo at an exact weight (100 to 900) and width (62 to 125), with digits that never jump.
    static func archivo(_ size: CGFloat, _ weight: CGFloat, width: CGFloat) -> UIFont {
        let axes: [Int: CGFloat] = [0x77676874: weight, 0x77647468: width]   // "wght", "wdth"
        return UIFont(descriptor: UIFontDescriptor(fontAttributes: [
            .name: "Archivo-SemiBold", UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): axes,
            .featureSettings: [[UIFontDescriptor.FeatureKey.type: kNumberSpacingType, UIFontDescriptor.FeatureKey.selector: kMonospacedNumbersSelector]],
        ]), size: size)
    }
}

extension Font {
    private static func archivo(_ size: CGFloat, _ weight: CGFloat, _ width: CGFloat = 100) -> Font { Font(UIFont.archivo(size, weight, width: width)) }
    // Headings run wide, reading text is normal, dense labels are narrow. That is the whole hierarchy.
    static let screen = archivo(30, 740, 122), title = archivo(20, 700, 116), sheetTitle = archivo(16, 680, 114), section = archivo(13, 660, 110)
    static let text = archivo(15, 420), lead = archivo(18, 430), strong = archivo(15, 640), note = archivo(13, 430), label = archivo(13, 560)
    static let micro = archivo(11, 480), tiny = archivo(11, 580, 94), clip = archivo(11, 640, 84), time = archivo(14, 620, 106)
    static let clock = archivo(12, 600, 108)   // the time on the playhead
    static let badge = archivo(10, 600, 96)   // under icons, never for reading
    /// SF Symbols, always at one weight.
    static func icon(_ size: CGFloat) -> Font { .system(size: size, weight: .medium) }
}

extension Text {
    /// Placeholder text. The system's own is too dim to read on dark surfaces.
    static func hint(_ s: String) -> Text { Text(s).foregroundStyle(Color.muted) }
}

extension View {
    func surface(_ color: Color = .raised, radius: CGFloat = Round.control, line: Color = .line) -> some View {
        background(color, in: RoundedRectangle(cornerRadius: radius)).overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(line, lineWidth: 1).allowsHitTesting(false) }
    }
    /// Text boxes outside of forms.
    func field(height: CGFloat = 40) -> some View { modifier(FieldLook(height: height)) }
    /// Forms and lists shown as sheets.
    func sheetStyle() -> some View { contentMargins(.top, Gap.one, for: .scrollContent).font(.text).foregroundStyle(Color.paper).scrollContentBackground(.hidden).background(Color.panel).presentationCornerRadius(Round.sheet).presentationDragIndicator(.visible).presentationBackground(Color.panel) }
    func hairline(_ edge: VerticalEdge) -> some View { overlay(alignment: edge == .top ? .top : .bottom) { Color.line.frame(height: 1).allowsHitTesting(false) } }
}

/// The border turns to the accent while typing.
private struct FieldLook: ViewModifier {
    var height: CGFloat
    @FocusState private var typing: Bool
    func body(content: Content) -> some View {
        content.font(.text).foregroundStyle(Color.paper).focused($typing).padding(.horizontal, Gap.two).padding(.vertical, Gap.one).frame(minHeight: height)
            .surface(line: typing ? .accent : .lineStrong).motion(Motion.press, value: typing)
    }
}

struct SearchField: View {
    var prompt: String
    @Binding var text: String
    var height: CGFloat = 44
    @FocusState private var typing: Bool
    var body: some View {
        HStack(spacing: Gap.one) {
            Image(systemName: "magnifyingglass").font(.icon(14)).foregroundStyle(typing ? Color.accent : .muted)
            TextField("", text: $text, prompt: .hint(prompt)).font(.text).focused($typing).autocorrectionDisabled().submitLabel(.search).accessibilityLabel(prompt)
            if !text.isEmpty { Button { text = "" } label: { Image(systemName: "xmark").font(.icon(12)).foregroundStyle(Color.soft).frame(width: height, height: height).contentShape(Rectangle()) }.buttonStyle(Press()).accessibilityLabel("Clear search") }
        }.padding(.leading, Gap.two).padding(.trailing, text.isEmpty ? Gap.two : 0).frame(height: height).surface(line: typing ? .accent : .line).motion(Motion.press, value: typing)
    }
}

// MARK: Buttons

/// The one main action on a screen. While it works, the words give way to a spinner and the size stays put.
struct BigButton: ButtonStyle {
    var busy = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.strong).foregroundStyle(enabled || busy ? Color.ink : .muted).opacity(busy ? 0 : 1)
            .overlay { if busy { ProgressView().tint(.ink) } }
            .frame(maxWidth: .infinity).frame(height: 48).background(enabled || busy ? Color.accent : .pressed, in: RoundedRectangle(cornerRadius: Round.control))
            .pressable(configuration.isPressed).motion(Motion.press, value: enabled).motion(Motion.press, value: busy)
    }
}

/// A small action, or one of several choices when `on` is used.
struct Chip: ButtonStyle {
    var on = false
    var height: CGFloat = 32
    var tint = Color.accent
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.label).lineLimit(1).padding(.horizontal, Gap.two).frame(minHeight: height)
            .foregroundStyle(on ? Color.ink : enabled ? .paper : .faint)
            .surface(on ? tint : configuration.isPressed ? .pressed : .raised, line: on ? .clear : .line)
            .contentShape(Rectangle()).pressable(configuration.isPressed).motion(Motion.press, value: on)
    }
}

struct IconButton: View {
    var symbol: String
    var label: String
    var on = false
    var width: CGFloat = 40
    var action: () -> Void
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.icon(17)).contentTransition(.symbolEffect(.replace)).frame(width: width, height: 40).contentShape(Rectangle())
        }
        .buttonStyle(Press())
        .foregroundStyle(!enabled ? Color.faint.opacity(0.6) : on ? Color.accent : .paper)
        .accessibilityLabel(label)
        .accessibilityIdentifier(label)
    }
}

/// Switches between views. One line slides under the chosen word.
struct Tabs<T: Hashable>: View {
    var items: [T]
    @Binding var selection: T
    var title: (T) -> String
    @Namespace private var line
    var body: some View {
        HStack(spacing: Gap.three) {
            ForEach(items, id: \.self) { i in
                let on = i == selection
                Button { selection = i } label: {
                    Text(title(i)).font(.section).foregroundStyle(on ? Color.paper : .muted).lineLimit(1).fixedSize().frame(minHeight: 44)
                        .overlay(alignment: .bottom) { if on { Color.accent.frame(height: 2).matchedGeometryEffect(id: "line", in: line) } }.contentShape(Rectangle())
                }.buttonStyle(Press()).accessibilityAddTraits(on ? .isSelected : [])
            }
        }.motion(Motion.slide, value: selection).sensoryFeedback(.selection, trigger: selection)
    }
}
extension Tabs where T == String {
    init(_ items: [String], _ selection: Binding<String>) { self.init(items: items, selection: selection) { $0 } }
}

// MARK: Values

/// A slider that fills from zero, so plus and minus read at a glance. Drags are relative: the value never jumps to the finger.
struct Fader: View {
    @Binding var value: Double
    var range: ClosedRange<Double>
    var label: String
    var step: Double?
    @GestureState private var grab: Grab? = nil
    @Environment(\.isEnabled) private var enabled
    private struct Grab { var from: Double; var sideways: Bool }

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1), x = place(value) * w, zero = range.contains(0) ? place(0) * w : 0
            ZStack(alignment: .leading) {
                Color.pressed.frame(height: 4).clipShape(Capsule())
                Color.accent.opacity(enabled ? 1 : 0.35).frame(width: abs(x - zero), height: 4).offset(x: min(x, zero))
                if zero > 0, zero < w { Color.muted.frame(width: 1, height: 12).offset(x: zero - 0.5) }
                RoundedRectangle(cornerRadius: 2).fill(enabled ? Color.paper : .faint).frame(width: 5, height: 20).scaleEffect(y: grab == nil ? 1 : 1.3).offset(x: x - 2.5).motion(Motion.press, value: grab == nil)
            }
            .frame(width: w, height: geo.size.height).contentShape(Rectangle())
            .simultaneousGesture(DragGesture(minimumDistance: 4).updating($grab) { v, g, _ in
                if g == nil { g = Grab(from: value, sideways: abs(v.translation.width) >= abs(v.translation.height)) }   // up and down stays with the list it sits in
            }.onChanged { v in
                guard let grab, grab.sideways else { return }
                value = Self.moved(grab.from, by: v.translation.width / w, in: range, step: step)
            })
        }
        .frame(height: 40)
        .whenOver(grab != nil) {}
        .accessibilityRepresentation { Slider(value: $value, in: range).accessibilityLabel(label) }
    }
    private func place(_ v: Double) -> Double { (min(max(v, range.lowerBound), range.upperBound) - range.lowerBound) / max(range.upperBound - range.lowerBound, 1e-9) }
    /// `part` is the drag as a share of the slider's length.
    nonisolated static func moved(_ from: Double, by part: Double, in range: ClosedRange<Double>, step: Double? = nil) -> Double {
        let start = min(max(from, range.lowerBound), range.upperBound), raw = start + part * (range.upperBound - range.lowerBound)
        return min(max(step.map { (raw / $0).rounded() * $0 } ?? raw, range.lowerBound), range.upperBound)
    }
}

// MARK: Pictures and gaps

/// A project's real layers in miniature: the same colors and timing as its timeline.
struct Strip: View {
    var project: Project
    var body: some View {
        Canvas { ctx, size in
            let rows = project.lanes().reversed().prefix(4), k = size.width / max(project.duration, 0.01)
            for (n, row) in rows.enumerated() {
                for l in row.compactMap({ project[$0] }) {
                    ctx.fill(Path(roundedRect: CGRect(x: l.start * k, y: Double(n) * 5, width: max(l.duration * k - 1, 2), height: 3), cornerRadius: 1), with: .color(l.kind.tint))
                }
            }
        }.frame(height: 18).accessibilityHidden(true)
    }
}

/// What a screen says when it has nothing to show.
struct Blank<Action: View>: View {
    var title: String
    var symbol: String
    var hint: String
    var inset = Gap.three   // zero where the page already has a margin
    @ViewBuilder var action: Action
    var body: some View {
        VStack(alignment: .leading, spacing: Gap.one) {
            Image(systemName: symbol).font(.icon(22)).foregroundStyle(Color.muted).padding(.bottom, Gap.one)
            Text(title).font(.title).foregroundStyle(Color.paper)
            Text(hint).font(.text).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
            action.padding(.top, Gap.one)
        }.padding(.vertical, Gap.three).padding(.horizontal, inset).frame(maxWidth: .infinity, alignment: .leading).arrive()
    }
}
extension Blank where Action == EmptyView {
    init(_ title: String, symbol: String, hint: String, inset: CGFloat = Gap.three) { self.init(title: title, symbol: symbol, hint: hint, inset: inset) { EmptyView() } }
}

func clock(_ t: Double, _ fps: Int) -> String {
    let frames = Int((max(t, 0) * Double(fps)).rounded()), s = frames / fps
    return String(format: "%d:%02d.%02d", s / 60, s % 60, frames % fps)
}

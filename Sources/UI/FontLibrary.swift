import CoreText
import SwiftUI
import UniformTypeIdentifiers

/// A font to choose from. Every phone font is listed once, in the weight that suits titles.
struct FontChoice: Identifiable, Equatable {
    var name: String, font: String, kind = ""
    var id: String { font }
}

extension Typeface {
    static let kinds = ["Sans", "Serif", "Handwritten", "Mono"]
    private static let kind: [String: String] = {
        let lists = [
            "Sans": ["Archivo", "Arial", "Arial Rounded MT Bold", "Avenir", "Avenir Next", "Avenir Next Condensed", "DIN Alternate", "DIN Condensed", "Futura", "Galvji", "Gill Sans", "Helvetica", "Helvetica Neue", "Impact", "Optima", "Trebuchet MS", "Verdana"],
            "Serif": ["Academy Engraved LET", "American Typewriter", "Baskerville", "Bodoni 72", "Bodoni 72 Oldstyle", "Bodoni 72 Smallcaps", "Charter", "Cochin", "Copperplate", "Didot", "Georgia", "Hoefler Text", "Iowan Old Style", "Palatino", "Rockwell", "Times New Roman"],
            "Handwritten": ["Bradley Hand", "Chalkboard SE", "Chalkduster", "Marker Felt", "Noteworthy", "Party LET", "Savoye LET", "Snell Roundhand", "Zapfino"],
            "Mono": ["Courier", "Courier New", "Menlo"],
        ]
        return Dictionary(uniqueKeysWithValues: lists.flatMap { k, names in names.map { ($0, k) } })
    }()

    /// Title fonts that suit edits come first, then everything else on the phone.
    static let phone: [FontChoice] = {
        let first = ["Avenir Next", "Archivo", "Futura", "Avenir Next Condensed", "Helvetica Neue", "Impact", "DIN Condensed", "Didot", "Bodoni 72", "Georgia", "American Typewriter", "Marker Felt", "Courier New"]
        let order = first.filter(families.contains) + families.filter { !first.contains($0) }.sorted()
        return order.compactMap { f in let n = UIFont.fontNames(forFamilyName: f); return (n.first { $0.hasSuffix("-Bold") } ?? n.first).map { FontChoice(name: f, font: $0, kind: kind[f] ?? "") } }
    }()

    /// Fonts kept on this device: brought in by hand, or along with a project.
    static var own: [FontChoice] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).compactMap { f in
            let font = f.deletingPathExtension().lastPathComponent
            guard UIFont(name: font, size: 12) != nil else { return nil }
            return FontChoice(name: CTFontCopyFullName(CTFontCreateWithName(font as CFString, 12, nil)) as String, font: font)
        }.sorted { $0.name < $1.name }
    }
}

/// Every font, shown with the title's own words.
struct FontLibrary: View {
    var model: EditorModel
    @State private var search = ""
    @State private var shelf = "All"
    @State private var picking = false
    @State private var own = Typeface.own
    @Environment(\.dismiss) private var dismiss
    private var store: Presets { .shared }

    private var shown: [FontChoice] {
        let all = own + Typeface.phone, pool: [FontChoice]
        switch shelf {
        case "All": pool = all
        case "Recent": pool = store.recentFonts.compactMap { f in all.first { $0.font == f } }
        case "Favorites": pool = all.filter { store.favoriteFonts.contains($0.font) }
        case "My fonts": pool = own
        default: pool = all.filter { $0.kind == shelf }
        }
        return pool.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
    }
    private var hint: String {
        switch shelf {
        case "Favorites": "Hold a font to add it to your favorites."
        case "My fonts": "Tap Import to add a .ttf or .otf file, or a zip with fonts in it."
        default: "Try another category or search."
        }
    }
    private var words: String {
        let line = (model.layer?.text ?? "").split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return line.isEmpty ? "Aa" : String(line.prefix(12))
    }

    var body: some View {
        let words = self.words
        LibrarySheet(title: "Fonts", prompt: "Search fonts", shelves: ["All", "My fonts", "Recent", "Favorites"] + Typeface.kinds, shelf: $shelf, search: $search, empty: shown.isEmpty, hint: hint, symbol: "textformat") {
            Button { picking = true } label: { Label("Import", systemImage: "plus") }.buttonStyle(Chip(height: 36)).accessibilityLabel("Import font").accessibilityIdentifier("Import font")
        } tiles: {
            ForEach(Array(shown.enumerated()), id: \.element.id) { i, f in tile(f, words).arrive(i) }
        }
        .overlay(alignment: .top) { Notice(model: model) }
        .pickFiles($picking, [.font, .zip], several: true) { urls in
            let before = own
            model.importFonts(urls)
            own = Typeface.own
            if own != before { search = ""; shelf = "My fonts" }
        }
    }

    private func tile(_ f: FontChoice, _ words: String) -> some View {
        let liked = store.favoriteFonts.contains(f.font), on = model.layer?.font == f.font
        return Button { model.use(font: f.font); dismiss() } label: {
            VStack(spacing: Gap.one) {
                Color.raised.aspectRatio(16 / 10, contentMode: .fit)
                    .overlay { Text(words).font(.custom(f.font, fixedSize: 26)).foregroundStyle(Color.paper).lineLimit(1).minimumScaleFactor(0.4).padding(.horizontal, Gap.one) }
                    .clipShape(RoundedRectangle(cornerRadius: Round.control))
                    .overlay { RoundedRectangle(cornerRadius: Round.control).strokeBorder(on ? Color.accent : .line, lineWidth: on ? 2 : 1) }
                    .overlay(alignment: .topTrailing) { if liked { Image(systemName: "heart.fill").font(.icon(11)).foregroundStyle(Color.accent).padding(Gap.one) } }
                Text(f.name).font(.tiny).foregroundStyle(on ? Color.accent : .paper).lineLimit(1)
            }.contentShape(Rectangle())
        }
        .buttonStyle(Press())
        .accessibilityLabel(f.name).accessibilityAddTraits(on ? .isSelected : []).accessibilityIdentifier("font-\(f.name)")
        .contextMenu {
            Button(liked ? "Remove from favorites" : "Add to favorites", systemImage: liked ? "heart.slash" : "heart") {
                if liked { store.favoriteFonts.removeAll { $0 == f.font } } else { store.favoriteFonts.append(f.font) }
            }
            if own.contains(f) { Button("Delete font", systemImage: "trash", role: .destructive) { model.removeFont(f.font); own = Typeface.own } }
        }
    }
}

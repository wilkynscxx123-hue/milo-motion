import SwiftUI
import UniformTypeIdentifiers

extension View {
    /// Files, handed over as copies. SwiftUI's own fileImporter opens them in place, which can leave them unselectable in a sideloaded app.
    func pickFiles(_ shown: Binding<Bool>, _ types: [UTType], several: Bool = false, done: @escaping ([URL]) -> Void) -> some View {
        modifier(PickFiles(shown: shown, types: types, several: several, done: done))
    }
}

private struct PickFiles: ViewModifier {
    @Binding var shown: Bool
    var types: [UTType]
    var several: Bool
    var done: ([URL]) -> Void
    @State private var picked: [URL] = []

    func body(content: Content) -> some View {
        // Handed on only once the chooser is gone, so that what comes next can open a sheet of its own.
        content.sheet(isPresented: $shown, onDismiss: { let urls = picked; picked = []; if !urls.isEmpty { done(urls) } }) {
            FilePicker(types: types, several: several) { picked = $0; shown = false }.ignoresSafeArea()
        }
    }
}

private struct FilePicker: UIViewControllerRepresentable {
    var types: [UTType]
    var several: Bool
    var done: ([URL]) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.allowsMultipleSelection = several
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(done: done) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let done: ([URL]) -> Void
        init(done: @escaping ([URL]) -> Void) { self.done = done }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { done(urls) }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { done([]) }
    }
}

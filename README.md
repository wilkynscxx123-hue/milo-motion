# Milo Motion

A native iPhone and iPad motion editor. Swift, SwiftUI, AVFoundation and Core Image on Metal. iOS 17 or later.

- `Sources/Model`: the project document and every edit. All workspaces share it.
- `Sources/Engine`: one renderer for preview and export, effects, cutout, slow motion, sound.
- `Sources/Cloud`: Google Drive.
- `Sources/UI`: screens. A `Workspace` only says which panels show.

Every push to `main` builds an unsigned IPA and runs the tests on a Mac runner. Download `ipa` from the run and sign it with your own Apple ID.

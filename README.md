# Milo Motion

A native iPhone and iPad motion editor. Swift, SwiftUI, AVFoundation and Core Image on Metal. iOS 17 or later.

- `Sources/Model`: the project document and every edit. All workspaces share it.
- `Sources/Engine`: one renderer for preview and export, effects, cutout, slow motion, sound.
- `Sources/Import`: opens Maki Motion (`.makiproj`), Alight Motion (`.amproj`, XML) and After Effects (`.aep`, `.aepx`, `.ffx`) files and lists what it could not bring over.
- `Sources/Cloud`: signing in with Google, saving to Drive, and the community. `Google.clientID` names the app to Google.
- `Sources/UI`: screens. A `Workspace` only says which panels show.

Every push to `main` builds an unsigned IPA and runs the tests on a Mac runner. Download `ipa` from the run and sign it with your own Apple ID.

What is known about the After Effects and Alight Motion formats comes from the public notes of the py-aep and bevy_alight_motion projects. Milo Motion is not connected to either app.

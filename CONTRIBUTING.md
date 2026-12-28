# Contributing

ResetRelay is a small, lightweight community utility. Contributions are welcome!

## Workflow
1. Create a short-lived feature branch from `main`.
2. Keep changes focused and preserve the native Swift/SwiftUI architecture (no Electron, background servers, or unnecessary dependencies).
3. Run the unit tests and verify the app builds before opening a pull request:
   ```bash
   swift test
   xcodebuild -project ResetRadar.xcodeproj -scheme ResetRadar -configuration Release -derivedDataPath build/DerivedData build
   ```
4. Add regression tests for behavior changes in `Tests/ResetRadarCoreTests/`.
5. Do not commit credentials, tokens, local account data, build artifacts, or machine-specific paths.

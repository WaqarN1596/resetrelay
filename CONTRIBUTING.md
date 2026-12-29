# Contributing

ResetRelay is a lightweight, open-source community utility. Contributions, bug reports, and documentation fixes are welcome.

## Workflow
1. Fork the repository and create a short-lived branch from `main`.
2. Keep changes focused and preserve the native Swift/SwiftUI Mac architecture and zero-runtime-dependency Cloudflare Worker + PWA (no Electron, local servers, or centralized backends).
3. Run tests before opening a pull request:
   ```bash
   # Mac core & Release build
   swift test
   xcodebuild -project ResetRadar.xcodeproj -scheme ResetRadar -configuration Release -derivedDataPath build/DerivedData CODE_SIGN_IDENTITY="-" CODE_SIGNING_ALLOWED=YES build

   # Relay & Mobile PWA
   cd relay && npm ci && npm run typecheck && npm test && npm run build
   ```
4. Add regression tests for behavior changes in `Tests/ResetRadarCoreTests/` or `relay/tests/`.
5. Never commit credentials, tokens, VAPID keys, personal `database_id` values, local account data, build artifacts, or machine-specific paths.

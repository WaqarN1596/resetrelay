# Development, Signing & Distribution

This document covers building, testing, signing, and notarizing ResetRelay for contributors and maintainers.

## Requirements
- **macOS App**: macOS 13.0+ (`arm64` + `x86_64`), Xcode 15+ (Swift 5.9+).
- **Relay & Mobile PWA** (`relay/`): Node.js 22+ and npm (only required for relay development; not required to run the Mac app).

## Local Build & Test

### macOS Core & App
```bash
# Run unit tests (ResetRadarCore)
swift test

# Build ad-hoc signed universal Release app
xcodebuild \
  -project ResetRadar.xcodeproj \
  -scheme ResetRadar \
  -configuration Release \
  -derivedDataPath build/DerivedData \
  CODE_SIGN_IDENTITY="-" \
  CODE_SIGNING_ALLOWED=YES \
  build
```

The built application bundle appears at `build/DerivedData/Build/Products/Release/ResetRadar.app` (displays as **ResetRelay**).

### Cloudflare Worker Relay & Mobile PWA
```bash
cd relay
npm install
npm run typecheck
npm test
npm run build   # Wrangler dry-run bundle check
npm run dev     # Local Wrangler dev server + PWA
```

Validate D1 migrations locally against SQLite/Miniflare:
```bash
cd relay
npx wrangler d1 migrations apply DB --local
```

## Signing, Notarization & Release Distribution
Local builds are ad-hoc signed (`Sign to Run Locally`, `CODE_SIGN_IDENTITY="-"`), which allows `UNUserNotificationCenter` registration on the local Mac.

Before publishing downloadable binaries via GitHub Releases:
1. Select an **Apple Developer Team** in `ResetRadar.xcodeproj`.
2. Enable **Hardened Runtime** and sign with a **Developer ID Application** certificate.
3. Archive and distribute via `xcrun notarytool` and staple via `xcrun stapler`.
4. Note that `SMAppService` launch-at-login requires a valid signature and running from `/Applications`.

## Provider Research & Shared Rules
- Provider evaluation, rate limits, and API schemas: [RESEARCH.md](../RESEARCH.md)
- Canonical status precedence, announcement timing, and notification rules shared across Mac, Relay, and Mobile PWA: [RULES.md](../RULES.md)
- Relay deployment, updates, credential rotation, and removal: [relay/README.md](../relay/README.md)

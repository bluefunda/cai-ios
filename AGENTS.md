# AGENTS.md

Guidance for AI coding agents working in this repo. See `README.md` for setup and `docs/ARCHITECTURE.md` for design.

## Project

- Native SwiftUI app (iPhone, iPad, Mac Catalyst), iOS 17+ deployment target, bundle ID `com.bluefunda.ai`.
- Backend: `cai-bff` behind KrakenD at `https://api.bluefunda.com/ai`; BlueRequests at `https://api.bluefunda.com/requests`. All hosts are in `CAI/Services/Environment.swift`.
- Auth: Keycloak (`cai-ios` client, `cai://auth/callback`), realm `individual` by default. Tokens live in the Keychain.
- Only SPM dependency: `firebase-ios-sdk` (FirebaseCore, FirebaseMessaging). Don't add others without asking.

## Layout

- `CAI/Services`, `CAI/ViewModels`, `CAI/Views`: chat, auth, settings, storage, code browser.
- `CAI/Requests/{Models,Services,ViewModels,Views}`: the BlueRequests space.
- `CAI/DesignSystem`: `BF*` design tokens; use them instead of hard-coded colors, spacing or fonts.
- `CAI/Utilities/BFFeatureFlags.swift`: feature flags (UserDefaults / launch arguments).
- `CAITests/`: unit tests; `CAIUITests/`: UI and screenshot tests; `fastlane/`: release and metadata lanes.

## Build and test

- Open `CAI.xcodeproj`, scheme `CAI`. CLI: `xcodebuild -project CAI.xcodeproj -scheme CAI -destination 'platform=iOS Simulator,name=<iPhone>' test`.
- Lint: `swiftlint lint` (config in `.swiftlint.yml`; error-severity rules fail CI).
- Code must also compile for Mac Catalyst. Guard iOS-only APIs with `#if os(iOS)` / `#if targetEnvironment(macCatalyst)`.

## Conventions

- Don't change backend API contracts or endpoint paths without a matching change in `docs/ENDPOINT_INVENTORY.md`.
- Use conventional commit / PR titles (`feat:`, `fix:`, `chore:`); release-please builds the changelog and version from them. Don't edit `CHANGELOG.md` or `MARKETING_VERSION` by hand.
- Add or update tests in `CAITests/` for logic changes.

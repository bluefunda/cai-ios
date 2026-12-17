# CAI iOS

Native SwiftUI app for the BlueFunda Cognitive AI Interface.  
Connects to the existing `cai-bff` backend via KrakenD gateway at `api.bluefunda.com`, and to the BlueRequests backend (`/requests`) on the same host.  
Runs on iPhone, iPad and Mac (Mac Catalyst).

---

## Requirements

| Tool | Version |
|------|---------|
| Xcode | 27 (what CI selects, see `.github/workflows/ci.yml`) |
| iOS target | 17.0+ |
| Mac | Mac Catalyst |
| Swift | 5 language mode |

One Swift package dependency: `firebase-ios-sdk` (FirebaseCore, FirebaseMessaging) for push notifications. Xcode resolves it on first open.  
Fastlane (`Gemfile`) is used for release builds and metadata only.

---

## Setup

1. **Clone**
   ```
   git clone <repo-url>
   cd cai-ios
   ```

2. **Open in Xcode**
   ```
   open CAI.xcodeproj
   ```

3. **Configure signing**  
   In Xcode → Project → Signing & Capabilities:
   - Set your **Development Team**
   - Bundle ID is `com.bluefunda.ai` (change if needed)

4. **Register the URL scheme**  
   The app uses the `cai://` custom URL scheme for Keycloak OAuth callbacks.  
   Verify it exists in Info.plist → URL Types → `cai`.  
   (Should already be present — check `CAI/Info.plist`.)

5. **Run**  
   Select an iPhone simulator (iOS 17+) and press ▶.

---

## Authentication

The app authenticates with **Keycloak** (OIDC/OAuth2).

- Default Keycloak URL: `https://auth.bluefunda.com`
- Client ID: `cai-ios`
- Redirect URI: `cai://auth/callback`
- Realms: `individual` (default), `trm`
- Backend hosts are set in `CAI/Services/Environment.swift` (`AppConfig`)

On first launch, tap **Continue with Google**, **Microsoft** or **Apple**. The realm defaults to `individual`; a realm picker appears after tapping the logo five times.  
Tokens are stored in the iOS Keychain and auto-refreshed silently.

---

## Architecture

```
CAI/
├── CAIApp.swift              # Entry point, DI wiring, SwiftData container
├── DesignSystem/             # BF* tokens: colors, typography, spacing, buttons
├── Models/                   # Codable DTOs, SwiftData models, personas, SAP systems
├── Utilities/                # APIClient, feature flags (BFFeatureFlags), Keychain, helpers
├── Services/
│   ├── ChatServiceProtocol.swift  # Streaming chat abstraction
│   ├── BFFChatService.swift       # SSE streaming via POST /chats/{id} (default)
│   ├── BFFAPIService.swift        # REST calls (models, chats, MCP, etc.)
│   ├── NATSChatService.swift      # Legacy NATS alternative (only referenced by a SettingsView preview)
│   ├── AuthManager.swift          # Keycloak OAuth + Keychain
│   ├── Storage/                   # Local file store for attachments
│   ├── TipEngine/                 # Tip selection and ranking
│   └── …                          # IAP, push, app-update check, workspace store
├── ViewModels/               # ChatManager (+ extensions), CodeManager, StorageViewModel
├── Views/                    # ContentView (auth gate + shell), chat, settings, storage
│   ├── Shell/                # Sidebar, feature rail, navigation
│   └── Code/                 # ABAP object browser and source view
└── Requests/                 # BlueRequests space: Models, Services, ViewModels, Views
```

See [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) for a full walkthrough.

---

## API Endpoints

All endpoints are documented in [`docs/ENDPOINT_INVENTORY.md`](docs/ENDPOINT_INVENTORY.md).

Base URL: `https://api.bluefunda.com/ai`

| Feature | Endpoint |
|---------|----------|
| Chat streaming | `POST /chats/{id}` (SSE) |
| List chats | `GET /chats` |
| Available models | `GET /models` |
| MCP servers | `GET /mcp`, `GET /mcp/user` |
| Rate limits | `GET /rate-limit` |
| User info | `GET /userinfo` |
| Storage | `GET /storage/list`, `POST /storage/upload`, etc. |
| App version | `GET /app-version` |
| BlueRequests | Base `https://api.bluefunda.com/requests` (see `docs/BLUEREQUESTS_INTEGRATION.md`) |

---

## Features

### Implemented
- ✅ Keycloak login (Google, Microsoft, Apple) with silent token refresh + Keychain persistence
- ✅ Chat send with SSE streaming, stop generation
- ✅ Conversation list (`/chats`), lazy message load, auto title via `/chats/{id}/title`
- ✅ LLM model selection (`/models`) and MCP server selection (`/mcp`)
- ✅ Rate limit view (`/rate-limit`)
- ✅ File attachments in chat and a cloud storage browser (`StorageView`)
- ✅ Push notifications (Firebase Messaging / APNs)
- ✅ Subscriptions (StoreKit, `Products.storekit`)
- ✅ ABAP code browser and SAP system connections
- ✅ BlueRequests space (change requests, projects, releases, inbox)
- ✅ In-app update notice (`/app-version`)
- ✅ Mac Catalyst build

Some features sit behind flags in `CAI/Utilities/BFFeatureFlags.swift` (e.g. `bf_feature_requests`, `bf_feature_file_upload`). Override them with a launch argument such as `-bf_feature_requests NO`.

See [`docs/FEATURE_MAPPING.md`](docs/FEATURE_MAPPING.md) for the full web→iOS mapping.

---

## Tests

Unit tests are in `CAITests/`, UI tests in `CAIUITests/`. Run via:
- Xcode: `⌘U`
- CLI: `xcodebuild test -scheme CAI -destination 'platform=iOS Simulator,name=<an installed iPhone>'`
- Fastlane: `bundle exec fastlane test`

Test coverage includes chat (`ChatManager*`, SSE parsing, markdown), auth token refresh, the BlueRequests client, models and view models, the tip engine, and sidebar/workspace state.

CI (`.github/workflows/ci.yml`) runs SwiftLint, the iOS tests and a Mac Catalyst build. See [`docs/CI.md`](docs/CI.md).

---

## Backend Compatibility

| Component | Version |
|-----------|---------|
| cai-gw | KrakenD v2.8+ |
| cai-bff | whatever ships behind the gateway |
| Keycloak | 22+ |

The iOS app calls only the modern BFF endpoints (no `/rest/trm/v1` legacy paths).  
Do not update the backend API contracts without a corresponding iOS update.

---

## Troubleshooting

**"Sign in" button does nothing:**  
Check that the `cai://` URL scheme is registered in `Info.plist`.

**401 errors after login:**  
Token may have expired. Sign out and back in. If recurring, check Keycloak session limits.

**Models or MCP list is empty:**  
Verify the BFF backend is reachable at `https://api.bluefunda.com/ai/models`.

**Chat stops mid-stream:**  
Check network connectivity. The SSE connection has a 120 s timeout on the iOS side.

---

## License

Internal — BlueFunda proprietary.

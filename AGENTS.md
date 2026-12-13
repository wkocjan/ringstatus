# Ring Status

macOS menu bar app for the Oura ring, plus its site at https://ringstatus.app. Build, install and deploy: `README.md`.

## Rules

- Code, UI strings, docs and commit messages in English.
- Never print, log or commit the Oura client secret or tokens. The secret lives in `oauth-client.env` (gitignored) and the Worker secret `OURA_CLIENT_SECRET`; the app ships only what is in `oura.env`.
- Deploy the site with `npx wrangler deploy` from the repo root.

## App

- Swift package target `RingStatus`, macOS 14+. SwiftUI `MenuBarExtra` (`.window` style); state in `@Observable OuraStore.shared`.
- `OuraAPI.swift` models and fetching, `OuraAuth.swift` OAuth PKCE and Keychain, `OuraStore.swift` refresh, breaks and snooze, `Nudges.swift` move/breathe nudges and notifications, `Breaks.swift` breathing and exercise screens, `TestHooks.swift` every `RINGSTATUS_*` env hook, `InstallPing.swift` the daily ping (install ID and macOS version only), `Updates.swift` Sparkle.
- Screens without the network: `RINGSTATUS_FIXTURE=… RINGSTATUS_APPEARANCE=dark RINGSTATUS_SNAPSHOT=out.png build/RingStatus.app/Contents/MacOS/RingStatus`.
- `swift test` covers the nudge rules and formatting (`Tests/RingStatusTests`). For UI changes, build and snapshot fixtures before and after.

## Site

- Plain HTML and `site/style.css`, no build step. `worker/index.js` serves `site/` and `/download` (redirect to the latest GitHub release DMG), plus `POST /oauth/token` (adds the client secret for the app; tokens are not stored or logged) and `POST /analytics/event` (Plausible relay), `POST /ping` (install ID, macOS version and day into D1; no IP) and `/appcast.xml` (redirect to the latest release's Sparkle feed).

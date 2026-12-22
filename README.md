# Ring Status

A macOS menu bar app for the Oura ring. Your Oura scores stay one click away, and the app reminds you to move or breathe during the workday.

<img src="site/panel.png" width="300" alt="Ring Status panel with Readiness 82, Sleep 84 and Activity 71, last night's sleep, resting heart rate and temperature, and today's steps, move goal and stress.">

Site: https://ringstatus.app

## What it does

- **Scores:** readiness, sleep and activity, each with a 7-day trend.
- **Last night:** sleep time, resting heart rate, and how far your temperature was from your usual.
- **Today:** steps, move goal progress and how stressful the day has been.
- **Charts:** point at any of these rows to see its last 14 days; click it to keep the chart and point at single days.
- **Ring battery:** shown in the panel, and the menu bar icon and a notification warn you when it runs low.
- **Move nudge:** after 50 minutes of sitting, it suggests 10 squats, 10 push-ups or a 30-second plank.
- **Breathe nudge:** when Oura records 30 minutes of new stress within an hour, it offers a guided one-minute breathing break.
- The menu bar ring turns orange when a nudge is waiting. Notifications appear only while you are at the Mac.
- It turns on Open at Login after the first sign-in; switch it off in the gear menu.

Your health data goes from Oura straight to your Mac. If you connect Claude or ChatGPT (gear menu, Connect to AI), the app also saves up to 90 days of it in `~/Library/Application Support/RingStatus`, and what the assistant reads from there becomes part of your chat with it. Only sign-in tokens pass through the relay at ringstatus.app, which adds the app's client secret and stores nothing. Once a day the app sends ringstatus.app a random install ID and the macOS version, to count active copies; no IP is stored. Details: https://ringstatus.app/privacy/

## Install

Download the DMG from https://ringstatus.app/download (the latest [release](https://github.com/wkocjan/ringstatus/releases/latest)), open it and drag Ring Status to Applications. It is signed and notarized, and runs on Apple silicon and Intel Macs with macOS 14 or later. Then click the ring in the menu bar and sign in with Oura.

To build it from source instead:

```sh
./build.sh
ditto build/RingStatus.app /Applications/RingStatus.app
open /Applications/RingStatus.app
```

You need Swift 6 (Xcode 16 or later, or its Command Line Tools). Without a code signing identity the build is signed ad hoc, so macOS asks again for Keychain access after each rebuild.

## App

- SwiftUI `MenuBarExtra`, Swift package target `RingStatus` in `Sources/RingStatus/`.
- Sign-in is OAuth with PKCE. `oura.env` holds the Oura client ID and the token relay URL; `build.sh` bakes them into Info.plist. The client secret lives only in the site Worker (`worker/index.js`), which serves `https://ringstatus.app/oauth/token`.
- Reinstall after a build: `pkill -x RingStatus; rm -rf /Applications/RingStatus.app && ditto build/RingStatus.app /Applications/RingStatus.app && open /Applications/RingStatus.app`
- Tests: `swift test`.
- Release: `./release.sh` builds a universal app, signs it with the team's cloud-managed Developer ID certificate through `xcodebuild -exportArchive`, notarizes it and packs `build/RingStatus-<version>.dmg` (art from `scripts/make-dmg-art.swift`). It needs Xcode signed in to an Apple ID with that certificate access and `brew install create-dmg`. Bump `version` in `build.sh` and add the version to `site/changelog/index.html` first, then publish it: `cp build/RingStatus-<version>.dmg build/RingStatus.dmg && gh release create v<version> build/RingStatus.dmg build/appcast.xml` (the site's /download points at the latest release's `RingStatus.dmg`).
- Updates: Sparkle (`Updates.swift`) reads the feed at `https://ringstatus.app/appcast.xml`, which redirects to the latest release's `appcast.xml`, and installs updates on its own. `release.sh` signs the DMG with the EdDSA key from the login keychain (made once with `.build/artifacts/sparkle/Sparkle/bin/generate_keys`; back it up with `generate_keys -x`) and writes `build/appcast.xml`. The public key goes in `oura.env`.
- Active installs: the app pings `/ping` once a day (`InstallPing.swift`); the Worker stores the ID, macOS version and day in D1 (`worker/schema.sql`). Chart of installs, active installs per day and macOS versions: `node scripts/stats.mjs` (opens `build/stats.html`; `STATS_SAMPLE=1` shows made-up data to check the layout).
- Screenshots and states without the network: `Sources/RingStatus/TestHooks.swift` (`RINGSTATUS_FIXTURE`, `RINGSTATUS_SNAPSHOT`, …).

## Use your own Oura app

1. Create an app at https://developer.ouraring.com/applications with the redirect URI `app.ringstatus://oauth/callback` and the scopes Daily, Ring Configuration, Workout, Heartrate, Tag, Session, SpO2 and Stress.
2. Deploy your own copy of the Worker: set `name`, `account_id` and `routes` in `wrangler.jsonc`, and either remove `d1_databases` (no install counting) or create your own database (`npx wrangler d1 create <name>`, put its ID there, apply `worker/schema.sql`). Run `npx wrangler deploy`, then add the secrets `OURA_CLIENT_ID` and `OURA_CLIENT_SECRET` (see Site).
3. Put your client ID and your Worker's `/oauth/token` URL in `oura.env`. Empty `PING_URL`, `UPDATE_FEED_URL` and `SPARKLE_PUBLIC_KEY` there too, or official updates will replace your build with the official one. Then run `./build.sh`.

## Site

- Plain HTML and one CSS file in `site/`, no build step. `worker/index.js` serves it, plus `/download` (a redirect to the latest release's DMG), the token relay and the Plausible event relay. On ringstatus.app a Cloudflare WAF rule keeps bots off the event relay; it is set in the dashboard, not in this repo.
- Deploy from this folder: `npx wrangler deploy` (config in `wrangler.jsonc`).
- Worker secrets `OURA_CLIENT_ID` and `OURA_CLIENT_SECRET`: `set -a; . ./oauth-client.env; set +a; printf %s "$OURA_CLIENT_SECRET" | npx wrangler secret put OURA_CLIENT_SECRET` (same for the ID). `oauth-client.env` is gitignored and only used for this.

## License

MIT, see `LICENSE`.

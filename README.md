# Claude Usage Notch

A tiny macOS menu-bar/notch app that shows your **Claude plan usage** right in the
MacBook notch — so you don't have to open Settings → Usage every time.

- **Compact**: a small pill to the left of the notch shows your current **5-hour session** usage.
- **Hover**: it expands into a card showing **5-hour** + **weekly** usage, reset times, a
  **refresh** button, and a **✕ quit** button.
- **Move away**: it collapses back to the pill.

Data is live (auto-refresh every 60s) and comes from the same endpoint the Claude
desktop app uses.

## Requirements

- A notched MacBook (uses the notch geometry; on notchless Macs the pill just sits top-left).
- The **Claude desktop app** installed and **logged in** (the tool reuses its session).
- **Swift toolchain** — the Xcode *Command Line Tools* are enough (`xcode-select --install`).
  Full Xcode is **not** required.

## How it works

There's no public usage API, so the app reads the value the Claude desktop app already
fetches:

1. It decrypts the `claude.ai` **session cookie** stored locally by the Claude app
   (`~/Library/Application Support/Claude/Cookies`, Chromium AES-128-CBC, key from the
   `Claude Safe Storage` Keychain item — this triggers **one** macOS Keychain prompt).
2. It calls `GET https://claude.ai/api/organizations/{id}/usage` and reads
   `five_hour.utilization` / `seven_day.utilization`.

The session key and org id are cached in memory, so the Keychain is read at most once
per launch.

> **Privacy**: everything stays on your machine. Your cookie/token is never written to
> disk or sent anywhere except claude.ai (your own session). Nothing sensitive is stored
> in this repo.

## Build & run

The build is plain Swift Package Manager plus a script that assembles the `.app` bundle.

### 1. (Recommended) Create a stable self-signed signing cert

Signing with a stable identity means the Keychain "Always Allow" sticks across rebuilds,
so you're prompted only **once, ever**. Skip this and it still works, but ad-hoc rebuilds
re-prompt.

In **Keychain Access → Certificate Assistant → Create a Certificate…**:

- **Name**: `ClaudeUsageNotch`
- **Identity Type**: Self-Signed Root
- **Certificate Type**: Code Signing

### 2. Build the app

```bash
# with the stable cert:
CODESIGN_IDENTITY=ClaudeUsageNotch ./scripts/build_app.sh release

# or ad-hoc (no cert):
./scripts/build_app.sh release
```

This produces `build/ClaudeUsageNotch.app`. Copy it wherever you like (Desktop /
Applications) and double-click to run:

```bash
cp -R build/ClaudeUsageNotch.app ~/Desktop/     # cp -R preserves the signature
open ~/Desktop/ClaudeUsageNotch.app
```

On first launch, click **Always Allow** on the *Claude Safe Storage* Keychain prompt.

### Regenerating the icon (optional)

```bash
swift scripts/generate_icon.swift Resources/AppIcon.iconset
iconutil -c icns Resources/AppIcon.iconset -o Resources/AppIcon.icns
```

## Usage

- **Open**: double-click `ClaudeUsageNotch.app`.
- **See details**: hover the pill.
- **Refresh**: the 🔄 button in the card (or wait for the 60s auto-refresh).
- **Quit**: the ✕ button in the card.

## Project layout

```
Package.swift                         SwiftPM manifest (no external deps)
Sources/ClaudeUsageNotch/
  main.swift / AppDelegate.swift      app entry (LSUIElement background agent)
  NotchController.swift               the notch NSPanel + hover handling
  Views.swift                         SwiftUI compact pill + expanded card
  NotchGeometry.swift                 notch size / position helpers
  UsageStore.swift                    state + 60s auto-refresh
  UsageProvider.swift                 org discovery + usage fetch + session cache
  CookieStore.swift                   reads & decrypts the Claude session cookie
  Log.swift                           ~/Library/Logs/ClaudeUsageNotch.log
Resources/Info.plist, AppIcon.icns
scripts/build_app.sh                  assembles the .app bundle
scripts/generate_icon.swift           generates the app icon
```

## Notes / limitations

- Unofficial: it depends on the Claude desktop app's local cookie store and an internal
  endpoint, both of which could change.
- Logs (no secrets) go to `~/Library/Logs/ClaudeUsageNotch.log` for debugging.

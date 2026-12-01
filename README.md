# Bloxstrap for macOS (unofficial)

Based on [AppleBlox](https://github.com/AppleBlox/appleblox), and made to look like
[Bloxstrap](https://github.com/bloxstraplabs/bloxstrap) for familiarity.

This app uses the Bloxstrap name and logo but is **not** made or supported by the Bloxstrap
project, whose only official downloads are its GitHub repository and bloxstraplabs.com and
which supports Windows only. Treat it as a personal build: rename it before sharing it.
The source package is still called Macblox.

A native macOS launcher for Roblox, written in Swift and SwiftUI. It is a rewrite of
AppleBlox 0.9.0 (Svelte and NeutralinoJS), with a Bloxstrap-style layout and Liquid Glass
controls on macOS 26 and later.

It is not affiliated with AppleBlox, Bloxstrap or Roblox Corporation.

## Requirements

- macOS 14 or later
- Xcode (the Command Line Tools alone can't build SwiftUI)

## Build

```sh
./scripts/build-app.sh               # dist/Bloxstrap.app for this Mac
UNIVERSAL=1 ./scripts/build-app.sh   # Apple silicon and Intel
```

The app is signed ad hoc. Set `SIGN_IDENTITY` to sign with your own certificate.

## Test

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
```

Tests run against temporary folders and a stand-in Roblox bundle. They don't touch your real
Roblox installation, keychain or settings.

To try the app with separate data, run it with `--data-dir=/some/folder` or set
`MACBLOX_DATA_DIR`.

## Layout

| Folder | Contents |
| --- | --- |
| `Sources/MacbloxCore` | Everything without an interface: launching, mods, fast flags, accounts, Discord, themes |
| `Sources/Macblox/App` | App lifecycle, shared state, notifications, virtual display |
| `Sources/Macblox/Views`, `Settings` | SwiftUI views |
| `Sources/Macblox/Windows` | AppKit windows that host them, sign-in, custom theme renderer |
| `Sources/CVirtualDisplay` | Declarations for the private `CGVirtualDisplay` API |

## What replaced the AppleBlox helpers

| AppleBlox | Here |
| --- | --- |
| NeutralinoJS and Svelte | AppKit lifecycle, SwiftUI views |
| `bootstrap`, `urlscheme` helpers | `NSApplicationDelegate`, `NSWorkspace` |
| `keychain` helper | Security framework |
| `roblox_login` helper | `WKWebView` window |
| `transparent_viewer` | Native bootstrapper panel |
| `discordrpc` binary | Discord IPC client in Swift |
| `alerter` binary | Notification Center, with an AppleScript fallback |
| `virtualdisplay` binary | The app run with `--virtual-display` |
| Roblox updater shell scripts | LaunchAgent running the app with `--update-roblox` |

## Differences from AppleBlox

Removed:

- Quickplay (the recent games page), the rejoin button and game history.
- The CSS theme editor. A light, dark or system appearance setting replaces it.
- The in-app AppleBlox updater, the developer page and the empty Workshop page.
- Blur effects inside custom bootstrapper themes aren't drawn.

Added:

- "Debug entitlements" (off by default, on the Bootstrapper page) checks Roblox at every
  launch and, if they differ, re-signs it ad hoc with `disable-executable-page-protection`,
  `audio-input`, `camera` and `get-task-allow`. `get-task-allow` lets other programs attach
  to Roblox. Reinstall Roblox to get its original signature back.

Changed:

- Roblox links from the website open here by default. Turn off "Delegate launching" to give
  them back to Roblox.
- The launcher closes as soon as Roblox's window opens. It stays in the background without a
  Dock icon to track activity and restore Roblox's files, then quits when Roblox does. Open it
  again to get its windows back. The "quit when Roblox closes" and "fixed loading times"
  settings are gone.
- Settings live in `~/Library/Application Support/Macblox`. Import from AppleBlox on the
  Bloxstrap settings page. Accounts have to be added again.
- Mesh files in mods are skipped when applying. AppleBlox deleted them from your mod folder.
- A backup of Roblox's files made before a Roblox update is discarded, not written over the
  new version. Interrupted sessions are cleaned up at the next start.
- Roblox downloads are checked before the old installation is replaced.
- Debug bundles leave out `accounts.json`.

## Things worth knowing

- **Switching accounts** works as in AppleBlox: Roblox's saved session file is deleted and
  Roblox is opened with a one-time ticket into place `109510215435892`, a place AppleBlox
  uses to sign in.
- **Discord presence** uses AppleBlox's Discord application, so it shows under that name.
  Change `AppInfo.discordClientID` to use your own.
- **Server location** sends the server's IP address to ipinfo.io. **Region selection** is off
  until you agree to share server IDs and datacenters with RoValra.
- **Remove frame rate limit** uses a private macOS API and may stop working in a future macOS.

## Licence

GPL-3.0, as AppleBlox is; see `LICENSE`. The app icons come from Bloxstrap (MIT, pizzaboxer;
see `Resources/Licenses/Bloxstrap-MIT.txt`). The virtual display code is adapted from
[AppleBlox/virtualdisplay](https://github.com/AppleBlox/virtualdisplay), using declarations by
Khaos Tian. Log markers are adapted from Bloxstrap.

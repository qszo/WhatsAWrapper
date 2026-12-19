# WhatsApp Web Wrapper (iOS / UIKit)

A complete, production-ready iOS app (Swift + UIKit) that wraps [https://web.whatsapp.com](https://web.whatsapp.com) in a `WKWebView` configured for desktop-mode WhatsApp Web, including voice/video calling support via WebRTC on iOS 14.0+ (target-tested scenario: iPhone XS on iOS 14.5.1).

This project is designed to build an **unsigned `.ipa`** in GitHub Actions (no paid Apple Developer account required). The resulting IPA is suitable for sideloading with tools like **TrollStore** or **AppSync Unified** (device/jailbreak setup dependent).

## What this includes

- Full Swift UIKit source (`AppDelegate`, `SceneDelegate`, `ViewController`)
- `Info.plist` with camera/microphone/photo permissions and background audio/voip modes
- `WKWebView` configured for:
  - Desktop user-agent spoofing (modern macOS Safari UA)
  - `preferredContentMode = .desktop` (iOS 13+)
  - Inline media playback and no user-gesture requirement for media playback (WebRTC-friendly)
  - Persistent session via `WKWebsiteDataStore.default()` (cookies / IndexedDB / LocalStorage survive restarts)
- JS injected at document start:
  - Polyfills/shims for APIs that may be missing on iOS 14.5.1 WebKit (`Array.prototype.at`, `Object.hasOwn`, `structuredClone`, `Promise.any`, `Promise.allSettled`, `String.prototype.replaceAll`, `queueMicrotask`, `AbortSignal.timeout` fallback, `navigator.mediaDevices` fallback)
- JS/CSS injected at document end:
  - Viewport tuning for iPhone screens
  - Mobile layout adaptation so WhatsApp Web's desktop UI is usable on iPhone XS (375x812pt), with full-width panes and horizontal snap paging between chat list and conversation
- GitHub Actions workflow that builds an unsigned IPA artifact

## Project structure

```text
.
├── .github/workflows/build.yml
├── WhatsAppWebWrapper.xcodeproj/
├── WhatsAppWebWrapper/
│   ├── AppDelegate.swift
│   ├── SceneDelegate.swift
│   ├── ViewController.swift
│   ├── Info.plist
│   ├── ExportOptions.plist
│   ├── Assets.xcassets/
│   └── Base.lproj/LaunchScreen.storyboard
└── README.md
```

## Key implementation details (requirements mapping)

### 1) Desktop spoofing (WhatsApp Web desktop UI + calls)
- `WKWebView.customUserAgent` is set to a modern macOS Safari UA:
  - `Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.2 Safari/605.1.15`
- `WKWebpagePreferences.preferredContentMode = .desktop` is applied (and the config default is set too on iOS 13+).

This combination makes WhatsApp Web serve the desktop experience, which unlocks desktop calling UI.

### 2) Permissions & WebRTC
`Info.plist` includes:
- `NSCameraUsageDescription`
- `NSMicrophoneUsageDescription`
- `NSPhotoLibraryUsageDescription` (and `NSPhotoLibraryAddUsageDescription`)

`WKWebViewConfiguration` is configured for WebRTC/media:
- `allowsInlineMediaPlayback = true`
- `mediaTypesRequiringUserActionForPlayback = []`
- `javaScriptCanOpenWindowsAutomatically = true`

The app also proactively requests camera/mic/photo permissions on launch to reduce friction before a call.

The code intentionally avoids iOS 15+ WebKit delegate APIs to keep a strict iOS 14.0 deployment target (including iOS 14.5.1). Camera/mic access is requested at the OS level on launch.

### 3) Mobile viewport & CSS injection (iPhone XS friendly)
A `WKUserScript` injected at `.atDocumentEnd`:
- Ensures a mobile-friendly viewport meta tag
- Injects CSS to make the WhatsApp Web layout fill the screen
- Makes the chat list and conversation panes full-width (`100vw`) and enables horizontal snap paging
- Improves touch target sizing and safe-area padding
- Keeps QR/call dialogs constrained to the viewport

This keeps the UI usable on 375x812pt without constant tiny horizontal scrolling.

### 4) Session persistence
The web view uses:
- `WKWebsiteDataStore.default()`

This preserves cookies/local storage/IndexedDB so the linked WhatsApp Web session remains logged in across app restarts (unless WhatsApp invalidates the session or storage is cleared by iOS).

### 5) iOS 14.5.1 WebKit polyfills
A `WKUserScript` injected at `.atDocumentStart` (for all frames) adds lightweight shims for missing/uneven APIs that can break modern web apps on older WebKit builds, including:
- `Array.prototype.at` / `String.prototype.at` / typed-array `.at`
- `Object.hasOwn`
- `structuredClone` (basic fallback)
- `Promise.any` / `AggregateError`
- `Promise.allSettled`
- `String.prototype.replaceAll`
- `globalThis`, `queueMicrotask`
- `AbortSignal.timeout` (best-effort)
- `navigator.mediaDevices.getUserMedia` legacy fallback

## Build locally (Xcode)

1. Open `WhatsAppWebWrapper.xcodeproj` in Xcode.
2. Select the `WhatsAppWebWrapper` scheme.
3. Set a simulator or a connected device.
4. Build & Run.

Notes:
- For real camera/mic/WebRTC testing, use a physical device.
- The project is configured with manual/disabled signing settings for unsigned builds.

## Build an unsigned IPA with GitHub Actions (no paid Apple account)

The workflow at `.github/workflows/build.yml`:
- Runs on `macos-15`
- Builds the app with `xcodebuild` for `generic/platform=iOS`
- Disables signing (`CODE_SIGNING_ALLOWED=NO`, `CODE_SIGNING_REQUIRED=NO`, empty identity/team)
- Packages `WhatsAppWebWrapper.app` into `Payload/` and zips it as an unsigned `.ipa`
- Uploads the IPA as a workflow artifact

### How to get the IPA
1. Push this repo to GitHub (or run the workflow manually via **Actions > Build Unsigned IPA > Run workflow**).
2. Open the workflow run.
3. Download the artifact named **`WhatsAppWebWrapper-unsigned-ipa`**.
4. Inside it you'll find `WhatsAppWebWrapper-unsigned.ipa`.

## Sideloading (TrollStore / AppSync Unified)

This repo produces an **unsigned** IPA. Installation method depends on your device/iOS:
- **TrollStore**: can install unsigned IPAs on supported iOS versions/devices.
- **AppSync Unified** (jailbroken devices): allows installation of unsigned/fake-signed apps.

Because iOS 14.5.1 / iPhone XS is outside some TrollStore CoreTrust ranges, AppSync (or another jailbreak-compatible signing/install method) may be required depending on your setup.

> This project does not include signing, entitlements provisioning, or jailbreak tooling. It only produces the unsigned app package.

## Usage

1. Launch the app.
2. WhatsApp Web will load.
3. Scan the QR code with WhatsApp on your phone (Linked Devices).
4. Use chats normally; voice/video call buttons should appear in chats when WhatsApp enables them for the session/device.
5. Grant camera/microphone permissions when prompted.

## Troubleshooting

- **"Sorry, something went wrong" on WhatsApp Web:** This is usually a WhatsApp Web bootstrap/runtime issue (common on older iOS WebKit builds or stale site data). Try:
  1. Tap **Reload** (top-right).
  2. Long-press **Reload** for options: *Reload Home*, *Clear Site Data & Reload*, or switch desktop UA (Safari macOS / Chrome macOS) then reload.
  3. If it still fails, WhatsApp Web's current bundle may require newer WebKit APIs than iOS 14.5.1 provides (a hard compatibility limit).
- **Calls not showing:** WhatsApp rolls out calling features gradually and may gate availability by account/platform/version. The wrapper spoofs desktop Safari/macOS and enables media permissions, but availability is ultimately controlled by WhatsApp.
- **Stuck on loading / blank page:** Check network connectivity and try pull-to-refresh.
- **Session logs out:** WhatsApp may expire linked-device sessions; relink via QR code.
- **Audio route issues:** iOS handles call audio routing; test with speaker/headphones/Bluetooth.

## Security / privacy notes

- The app loads the official `https://web.whatsapp.com` site in a `WKWebView`.
- No credentials are collected by the app itself; authentication is handled by WhatsApp Web.
- External non-WhatsApp links are opened outside the embedded web view.

## Disclaimer

This is an unofficial wrapper around WhatsApp Web. WhatsApp is a trademark of WhatsApp LLC / Meta Platforms, Inc. This project is not affiliated with or endorsed by WhatsApp or Meta.
Use at your own risk and comply with WhatsApp's terms and applicable laws.

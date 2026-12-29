# AutoTether for iOS (Wireless CarPlay Companion)

A native SwiftUI iOS port of the [carkit-apps/AutoTether](https://github.com/carkit-apps/AutoTether) phone app, wire-compatible with the Android `autotether-car` head-unit app (Protocol v2).

## How It Works with Wireless CarPlay

When your iPhone connects to Wireless CarPlay, it joins the car head unit's local Wi-Fi network (which has no internet). Because iOS uses Wi-Fi for CarPlay, you cannot enable Personal Hotspot at the same time.

AutoTether for iOS bridges this gap:
1. Listens on your iPhone's Wi-Fi interface on TCP port `29080` (SOCKS5 + HTTP proxy + `/autotether/*` control endpoints).
2. Forces all outbound connections and DNS over **cellular** using `NWParameters.requiredInterfaceType = .cellular`.
3. Implements the exact **Protocol v2** SPAKE2 6-digit pairing (`RFC 3526 Group 14`), HMAC challenge-response login, and UDP announce (`port 29081`) expected by `autotether-car`.

## Install with iloader (No Xcode Required)

You can sideload the unsigned `AutoTether.ipa` onto your iPhone using [iloader](https://iloader.app) ([GitHub](https://github.com/nab138/iloader)) on Windows, macOS, or Linux with a regular free Apple ID.

### Prerequisites
- **Windows**: Install **iTunes** (required for `usbmuxd` device drivers).
- **macOS**: Nothing extra needed (`usbmuxd` is built in).
- **Linux**: Make sure `usbmuxd` is installed and running.
- A USB cable and a free Apple ID (does not need to be a paid Apple Developer account).

### Step-by-Step
1. **Download the IPA**: Grab the latest `AutoTether-*.ipa` from the **Releases** section of this repository.
2. **Install iloader**: Download the latest release for your OS from [iloader.app](https://iloader.app) or [github.com/nab138/iloader](https://github.com/nab138/iloader) and open it.
3. **Connect your iPhone**: Unlock your iPhone, plug it into your computer via USB, and tap **Trust** on your iPhone if prompted.
4. **Sign in**: In **iloader**, select your iPhone and sign in with your Apple ID (note: Apple ID email is case-sensitive; complete the 2FA prompt if asked).
5. **Sideload the IPA**: Click **Import IPA**, choose the downloaded `AutoTether-*.ipa`, and wait for iloader to sign and install it.
6. **Trust the app on your iPhone**:
   - Go to **Settings → General → VPN & Device Management**, tap your Apple ID under *Developer App*, and tap **Trust**.
   - If you haven't enabled Developer Mode before, go to **Settings → Privacy & Security → Developer Mode**, toggle it **ON**, and restart your iPhone when prompted.
7. **Launch AutoTether**: Open **AutoTether** and allow **Local Network** and **Location → Always** when prompted.

> **7-day refresh note (free Apple ID):** Apps signed with a free Apple ID expire after 7 days. Reconnect to **iloader** to re-sign, or use **iloader** to install **SideStore** (paired with **LocalDevVPN**) and import `AutoTether-*.ipa` inside SideStore so you can refresh it wirelessly on your iPhone without a computer.

## Build & Install (Xcode)

1. Open `AutoTether.xcodeproj` in Xcode on your Mac.
2. Select the **AutoTether** target → **Signing & Capabilities**:
   - Select your **Apple Developer Team**.
   - Change the **Bundle Identifier** (e.g., `com.yourname.autotether`).
3. Connect your iPhone and press **Run** (or Archive to TestFlight).

## First-Time Pairing

1. Put your iPhone and car head unit on the same Wi-Fi (home Wi-Fi or the car's Wi-Fi).
2. In **AutoTether** on iPhone, tap **Pair** (allow Local Network permission when prompted).
3. In **AutoTether** on the car head unit, enter the 6-digit code shown on your iPhone and enable VPN mode.

## Hands-Free Auto-Start (iOS Shortcuts)

Apple does not grant CarPlay screen entitlements to networking/proxy utilities, and iOS suspends normal background apps after ~30 seconds. To start AutoTether automatically **before** Wireless CarPlay links up (so it doesn't disconnect and reconnect):

1. In the iPhone app, leave **Auto-Start When Opened** and **Background Keep-Alive (Location)** enabled, and set Location for AutoTether to **Always** in iOS Settings.
2. Open the Apple **Shortcuts** app → **Automation** → **+**:
   - Trigger: **Bluetooth** → select your car's Bluetooth → **Is Connected** → **Run Immediately**.
   - Action: **Start AutoTether** (runs silently in the background even while your iPhone is locked).
3. Optionally add a second automation: **CarPlay** → **Disconnects** → **Run Immediately** → **Stop AutoTether**.

## Important Caveats

- **Head-unit Wi-Fi topology**: Works on Android head units where Wireless CarPlay runs over the head unit's own Wi-Fi AP (same IPv4 subnet as the Android OS). If your car uses a separate isolated CarPlay Wi-Fi module or a standalone USB CarPlay dongle, the head unit's Android OS will not be on the same subnet as the iPhone.
- **TCP only**: Like the Android AutoTether app, only TCP traffic (web, music, video, maps, downloads) is proxied; UDP is not forwarded.
- **GPL-3.0**: Derived from `carkit-apps/AutoTether` (GPL-3.0).

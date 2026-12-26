# AutoTether for iOS (Wireless CarPlay Companion)

A native SwiftUI iOS port of the [carkit-apps/AutoTether](https://github.com/carkit-apps/AutoTether) phone app, wire-compatible with the Android `autotether-car` head-unit app (Protocol v2).

## How It Works with Wireless CarPlay

When your iPhone connects to Wireless CarPlay, it joins the car head unit's local Wi-Fi network (which has no internet). Because iOS uses Wi-Fi for CarPlay, you cannot enable Personal Hotspot at the same time.

AutoTether for iOS bridges this gap:
1. Listens on your iPhone's Wi-Fi interface on TCP port `29080` (SOCKS5 + HTTP proxy + `/autotether/*` control endpoints).
2. Forces all outbound connections and DNS over **cellular** using `NWParameters.requiredInterfaceType = .cellular`.
3. Implements the exact **Protocol v2** SPAKE2 6-digit pairing (`RFC 3526 Group 14`), HMAC challenge-response login, and UDP announce (`port 29081`) expected by `autotether-car`.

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

## Auto-Starting When CarPlay Connects (iOS Shortcuts)

Apple does not grant CarPlay screen entitlements to networking/proxy utilities, and iOS suspends normal background apps after ~30 seconds. To make it hands-free:

1. In the iPhone app, enable **Background Keep-Alive (Location)** and choose **Always Allow** in iOS Settings (uses 3 km low-power updates so it won't drain battery or interrupt CarPlay audio).
2. Open the Apple **Shortcuts** app → **Automation** → **+**:
   - Trigger: **CarPlay** → **Connects** → **Run Immediately**.
   - Action: **Start AutoTether**.
3. Optionally add a second automation: **CarPlay Disconnects** → **Stop AutoTether**.

## Important Caveats

- **Head-unit Wi-Fi topology**: Works on Android head units where Wireless CarPlay runs over the head unit's own Wi-Fi AP (same IPv4 subnet as the Android OS). If your car uses a separate isolated CarPlay Wi-Fi module or a standalone USB CarPlay dongle, the head unit's Android OS will not be on the same subnet as the iPhone.
- **TCP only**: Like the Android AutoTether app, only TCP traffic (web, music, video, maps, downloads) is proxied; UDP is not forwarded.
- **GPL-3.0**: Derived from `carkit-apps/AutoTether` (GPL-3.0).

import AppIntents

/// Allows setting up an iOS Shortcuts Automation:
/// "When Bluetooth Connects to Car (or When CarPlay Connects) -> Start AutoTether"
/// Uses openAppWhenRun = false so iOS can launch and start the proxy silently while the phone is locked.
@available(iOS 17.0, *)
struct StartAutoTetherIntent: AppIntent {
    static var title: LocalizedStringResource = "Start AutoTether"
    static var description = IntentDescription("Starts the AutoTether proxy in the background to share cellular internet with your car over CarPlay Wi-Fi.")
    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult {
        TetherManager.shared.startSharing(enableKeepAlive: true)
        return .result()
    }
}

@available(iOS 17.0, *)
struct StopAutoTetherIntent: AppIntent {
    static var title: LocalizedStringResource = "Stop AutoTether"
    static var description = IntentDescription("Stops the AutoTether proxy and background keep-alive.")
    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult {
        TetherManager.shared.stopSharing()
        return .result()
    }
}

@available(iOS 17.0, *)
struct AutoTetherShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartAutoTetherIntent(),
            phrases: ["Start \(.applicationName)", "Start car tether in \(.applicationName)"],
            shortTitle: "Start AutoTether",
            systemImageName: "car.fill"
        )
        AppShortcut(
            intent: StopAutoTetherIntent(),
            phrases: ["Stop \(.applicationName)"],
            shortTitle: "Stop AutoTether",
            systemImageName: "stop.circle.fill"
        )
    }
}

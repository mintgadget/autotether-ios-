import SwiftUI

@main
struct AutoTetherApp: App {
    init() {
        TetherManager.shared.autoStartIfNeeded()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .onAppear {
                    TetherManager.shared.autoStartIfNeeded()
                }
        }
    }
}

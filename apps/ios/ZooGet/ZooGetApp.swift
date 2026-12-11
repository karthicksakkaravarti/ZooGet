import SwiftUI

enum AppPreferences {
    static let defaults: UserDefaults = {
        #if DEBUG
        if let suite = ProcessInfo.processInfo.environment["ZOOGET_TEST_DEFAULTS"],
           let defaults = UserDefaults(suiteName: suite) {
            return defaults
        }
        #endif
        return .standard
    }()
}

@main
struct ZooGetApp: App {
    var body: some Scene {
        WindowGroup {
            StorefrontEntryView()
                .defaultAppStorage(AppPreferences.defaults)
                .preferredColorScheme(.light)
        }
    }
}

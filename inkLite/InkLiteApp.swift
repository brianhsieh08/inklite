import SwiftUI

@main
struct InkLiteApp: App {
    @StateObject private var store = NotebookStore()
    @Environment(\.scenePhase) private var scenePhase

    /// Persisted appearance choice; System lets iPadOS decide.
    @AppStorage(AppearancePreference.storageKey)
    private var appearanceRawValue =
        AppearancePreference.system.rawValue

    private var appearance: AppearancePreference {
        AppearancePreference(rawValue: appearanceRawValue) ?? .system
    }

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environmentObject(store)
                .preferredColorScheme(appearance.colorScheme)
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active {
                store.saveNow()
            }
        }
    }
}

import SwiftUI

@main
struct InkLiteApp: App {
    @StateObject private var store = NotebookStore()

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environmentObject(store)
        }
    }
}

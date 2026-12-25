import SwiftUI

@main
struct LibriReadApp: App {
    @StateObject private var store = BookStore()
    @StateObject private var tts = TtsManager()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .environmentObject(tts)
                .preferredColorScheme(store.settings.theme.isDark ? .dark : .light)
        }
    }
}

import SwiftUI
import FirebaseCore

@main
struct LibriReadApp: App {
    @StateObject private var store: BookStore
    @StateObject private var tts = TtsManager()
    @StateObject private var sync: CloudSync

    init() {
        // Chỉ khởi tạo Firebase khi đã có GoogleService-Info.plist trong app bundle
        if Bundle.main.path(forResource: "GoogleService-Info", ofType: "plist") != nil {
            FirebaseApp.configure()
        }
        let storeInstance = BookStore()
        _store = StateObject(wrappedValue: storeInstance)
        _sync = StateObject(wrappedValue: CloudSync(store: storeInstance))
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .environmentObject(tts)
                .environmentObject(sync)
                .preferredColorScheme(store.settings.theme.isDark ? .dark : .light)
                .onOpenURL { url in
                    sync.importOpenedFile(url)
                }
        }
    }
}

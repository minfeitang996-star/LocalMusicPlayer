import SwiftUI

@main
struct LocalMusicPlayerApp: App {
    @StateObject private var library = MusicLibrary()
    @StateObject private var engine = AudioEngine()

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environmentObject(library)
                .environmentObject(engine)
                .preferredColorScheme(.dark)
        }
    }
}

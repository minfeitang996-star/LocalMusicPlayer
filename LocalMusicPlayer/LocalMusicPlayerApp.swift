import SwiftUI

@main
struct LocalMusicPlayerApp: App {
    @StateObject private var library = MusicLibrary()
    @StateObject private var engine = AudioEngine()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environmentObject(library)
                .environmentObject(engine)
                .preferredColorScheme(.dark)
                .onOpenURL { url in
                    // 从「文件」App 分享/用“本地音乐”打开进来的文件
                    library.importFiles([url])
                }
                .onChange(of: scenePhase) { newPhase in
                    // 每次回到前台都重新扫一遍 Documents
                    if newPhase == .active {
                    library.refresh()
                    engine.resumeIfInterrupted()
                }
                }
        }
    }
}

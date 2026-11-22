import SwiftUI
import CarPlay

/// 给 CarPlay 场景拿主 App 的数据用（CarPlay 是独立 scene，读不到 SwiftUI 环境对象）
enum AppContext {
    static weak var library: MusicLibrary?
    static weak var engine: AudioEngine?
}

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
                .onAppear {
                    AppContext.library = library
                    AppContext.engine = engine
                }
                .onOpenURL { url in
                    if url.isFileURL {
                        // 从「文件」App 分享/用“本地音乐”打开进来的音频文件才导入；
                        // tangminfei:// 是桌面小组件的链接，别当成文件去读
                        library.importFiles([url])
                    } else if url.scheme == "tangminfei" {
                        // 桌面小组件点进来：直接接着播
                        engine.resume()
                    }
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

/// CarPlay 车机场景：文件夹选集 + 续听 + 正在播放
@MainActor
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var interfaceController: CPInterfaceController?

    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                  didConnect interfaceController: CPInterfaceController,
                                  to window: CPWindow) {
        self.interfaceController = interfaceController
        let root = CPListTemplate(title: "糖敏飞", sections: buildRootSections())
        root.willAppear = { [weak self, weak root] in
            Task { @MainActor in
                guard let self, let root else { return }
                root.updateSections(self.buildRootSections())
            }
        }
        interfaceController.setRootTemplate(root, animated: false, completion: nil)
    }

    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                  didDisconnectInterfaceController interfaceController: CPInterfaceController,
                                  from window: CPWindow) {
        self.interfaceController = nil
    }

    // MARK: 根页：续听 + 文件夹

    private func buildRootSections() -> [CPListSection] {
        var sections: [CPListSection] = []

        if let engine = AppContext.engine {
            let memories = engine.allScopeMemories().prefix(5)
            if !memories.isEmpty {
                let items = memories.map { memory in
                    let name = memory.scope == "__root__" ? "全部歌曲" : memory.scope
                    let item = CPListItem(
                        text: name,
                        detailText: "续听 \(memory.title) · \(AudioEngine.timeText(memory.position))"
                    )
                    item.accessoryType = .disclosureIndicator
                    item.handler = { [weak self] _, completion in
                        Task { @MainActor in
                            guard let self else { completion(); return }
                            self.resumeFromMemory(memory)
                            completion()
                        }
                    }
                    return item
                }
                sections.append(CPListSection(items: items, header: "续听"))
            }
        }

        var folderItems = [folderListItem(folder: "", displayName: "全部歌曲")]
        if let library = AppContext.library {
            for folder in library.folders {
                folderItems.append(folderListItem(folder: folder, displayName: folder))
            }
        }
        sections.append(CPListSection(items: folderItems, header: "文件夹"))
        return sections
    }

    private func folderListItem(folder: String, displayName: String) -> CPListItem {
        let count = folder.isEmpty ? (AppContext.library?.tracks.count ?? 0)
                                   : (AppContext.library?.songCount(in: folder) ?? 0)
        var detail = "\(count) 首"
        if let memory = AppContext.engine?.folderMemory(folder: folder) {
            detail += " · 听到 \(AudioEngine.timeText(memory.position))"
        }
        let item = CPListItem(text: displayName, detailText: detail)
        item.accessoryType = .disclosureIndicator
        item.handler = { [weak self] _, completion in
            Task { @MainActor in
                guard let self else { completion(); return }
                self.openFolder(folder, displayName: displayName)
                completion()
            }
        }
        return item
    }

    // MARK: 文件夹曲目页

    private func openFolder(_ folder: String, displayName: String) {
        guard let library = AppContext.library else { return }
        let tracks = folder.isEmpty
            ? library.tracks
            : library.tracks.filter { library.folderName(of: $0) == folder }

        let template = CPListTemplate(title: displayName, sections: buildTrackSections(tracks: tracks))
        template.willAppear = { [weak self, weak template] in
            Task { @MainActor in
                guard let self, let template else { return }
                template.updateSections(self.buildTrackSections(tracks: tracks))
            }
        }
        interfaceController?.pushTemplate(template, animated: true, completion: nil)
    }

    private func buildTrackSections(tracks: [Track]) -> [CPListSection] {
        let items = tracks.map { track in
            var detail = track.duration > 0 ? AudioEngine.timeText(track.duration) : ""
            if let position = AppContext.engine?.position(of: track) {
                if track.duration > 0, position >= track.duration - 1 {
                    detail = detail.isEmpty ? "已听完" : detail + " · 已听完"
                } else if position > 2 {
                    let heard = "听到 \(AudioEngine.timeText(position))"
                    detail = detail.isEmpty ? heard : detail + " · " + heard
                }
            }
            let item = CPListItem(text: track.title, detailText: detail.isEmpty ? nil : detail)
            if AppContext.engine?.current?.id == track.id {
                item.isPlaying = AppContext.engine?.isPlaying ?? false
            }
            item.handler = { [weak self] _, completion in
                Task { @MainActor in
                    guard let self else { completion(); return }
                    AppContext.engine?.play(track, in: tracks)
                    self.interfaceController?.pushTemplate(CPNowPlayingTemplate.shared, animated: true, completion: nil)
                    completion()
                }
            }
            return item
        }
        return [CPListSection(items: items)]
    }

    // MARK: 续听

    private func resumeFromMemory(_ memory: AudioEngine.ScopeMemory) {
        guard let library = AppContext.library, let engine = AppContext.engine else { return }
        let folder = memory.scope == "__root__" ? "" : memory.scope
        engine.jumpToMemory(folder: folder, from: library.tracks)
        interfaceController?.pushTemplate(CPNowPlayingTemplate.shared, animated: true, completion: nil)
    }
}

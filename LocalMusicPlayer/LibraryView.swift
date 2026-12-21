import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var engine: AudioEngine
    @EnvironmentObject private var radio: RadioEngine
    @Environment(\.scenePhase) private var scenePhase

    @State private var showImporter = false
    @State private var showPlayer = false
    @State private var showRadio = false
    @State private var showFavoriteOnly = false
    @State private var showRecentOnly = false
    @State private var searchText = ""
    @State private var showDeleteAllConfirm = false
    @State private var selectedFolder: String? = nil
    @State private var theme: PlayerTheme = ThemeStore.current
    @State private var selectMode = false
    @State private var selectedIDs: Set<String> = []
    @State private var showFolderSheet = false
    @State private var showResumeCenter = false
    @State private var moveNotice: String? = nil
    /// v3.26 多选删除确认
    @State private var showDeleteSelectedConfirm = false

    var filteredTracks: [Track] {
        var list = library.tracks
        if showRecentOnly {
            let recent = engine.recentIDs
            list = recent.compactMap { id in library.tracks.first(where: { $0.id == id }) }
        }
        if let folder = selectedFolder {
            list = list.filter { library.folderName(of: $0) == folder }
        }
        if showFavoriteOnly {
            list = list.filter { library.isFavorite($0) }
        }
        let keyword = searchText.trimmingCharacters(in: .whitespaces)
        if !keyword.isEmpty {
            list = list.filter {
                $0.title.localizedCaseInsensitiveContains(keyword)
                || ($0.artist ?? "").localizedCaseInsensitiveContains(keyword)
            }
        }
        return list
    }

    var body: some View {
        NavigationStack {
            ZStack {
                theme.background.ignoresSafeArea()
                VStack(spacing: 0) {
                    searchBar
                    toolRow
                    resumeEntry
                    radioEntry
                    if !library.folders.isEmpty {
                        folderBar
                    }
                    memoryBar
                    mainContent
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if selectMode {
                    selectionBar
                } else if radio.isActive {
                    RadioMiniBar(openList: { showRadio = true })
                } else if engine.current != nil {
                    MiniPlayerBar(openPlayer: { showPlayer = true })
                }
            }
            .navigationTitle("我的音乐")
            .navigationBarTitleDisplayMode(.large)
            .confirmationDialog("确定删除全部本地音乐吗？此操作不可撤销。",
                                isPresented: $showDeleteAllConfirm,
                                titleVisibility: .visible) {
                Button("全部删除", role: .destructive) {
                    engine.stop()
                    library.deleteAll()
                }
                Button("取消", role: .cancel) {}
            }
            .confirmationDialog("删除选中的 \(selectedIDs.count) 首？文件会从手机里删掉，删了找不回来。",
                                isPresented: $showDeleteSelectedConfirm,
                                titleVisibility: .visible) {
                Button("删除这 \(selectedIDs.count) 首", role: .destructive) {
                    deleteSelectedTracks()
                }
                Button("取消", role: .cancel) {}
            }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [.item],
                allowsMultipleSelection: true
            ) { result in
                switch result {
                case .success(let urls):
                    library.importFiles(urls, into: selectedFolder ?? "")
                case .failure(let error):
                    print("选择文件失败: \(error.localizedDescription)")
                }
            }
            .sheet(isPresented: $showPlayer) {
                PlayerView()
                    .environmentObject(engine)
                    .environmentObject(engine.progress)
            }
            .sheet(isPresented: $showFolderSheet) {
                FolderSheet(
                    library: library,
                    currentFolder: selectedFolder ?? "",
                    selectedIDs: $selectedIDs,
                    onChoose: { folder in
                        selectedFolder = folder.isEmpty ? nil : folder
                        showFolderSheet = false
                    },
                    onDone: { showFolderSheet = false },
                    onMove: { folder in
                        let chosen = library.tracks.filter { selectedIDs.contains($0.id) }
                        if let current = engine.current, chosen.contains(where: { $0.id == current.id }) {
                            engine.stop()
                        }
                        let count = library.moveTracks(chosen, to: folder)
                        selectedIDs.removeAll()
                        selectMode = false
                        selectedFolder = folder.isEmpty ? nil : folder
                        moveNotice = count > 0
                            ? "已把 \(count) 首歌放进「\(folder.isEmpty ? "未分组" : folder)」"
                            : "没有可移动的歌"
                        return count
                    },
                    onDeleteAll: {
                        engine.stop()
                        library.deleteAll()
                        showFolderSheet = false
                    }
                )
            }
            .sheet(isPresented: $showResumeCenter) {
                ResumeCenterView()
                    .environmentObject(engine)
                    .environmentObject(library)
            }
            .sheet(isPresented: $showRadio) {
                RadioSheetView()
                    .environmentObject(radio)
            }
            .alert("导入结果", isPresented: Binding(
                get: { library.importMessage != nil },
                set: { newValue in if !newValue { library.importMessage = nil } }
            )) {
                Button("好", role: .cancel) { library.importMessage = nil }
            } message: {
                Text((library.importMessage ?? "") + (library.importDetail.map { "\n" + $0 } ?? ""))
            }
            .overlay(alignment: .top) {
                if let notice = moveNotice {
                    Text(notice)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(AppTheme.accent.opacity(0.9)))
                        .padding(.top, 6)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .onTapGesture { moveNotice = nil }
                        .task(id: notice) {
                            try? await Task.sleep(nanoseconds: 2_600_000_000)
                            withAnimation(.easeOut(duration: 0.2)) { moveNotice = nil }
                        }
                }
            }
            .onOpenURL { url in
                // 从桌面小组件点进来：收音机在播就切播放/暂停，否则接着上次的位置听
                guard url.scheme == "tangminfei" else { return }
                // 只有桌面小组件的「继续收听」才自动出声；灵动岛卡片点开只进 App
                guard url.host == "resume" else { return }
                if radio.isActive {
                    radio.resume()
                } else if engine.current == nil {
                    engine.restore(from: library.tracks)
                } else if !engine.isPlaying {
                    engine.togglePlayPause()
                }
            }
            .onAppear {
                // 打开 App 就接着上次那首继续播（恢复原来的习惯）
                engine.restore(from: library.tracks)
                radio.restoreLastStation()
            }
            .onReceive(NotificationCenter.default.publisher(for: .playerThemeChanged)) { _ in
                theme = ThemeStore.current
            }
            .onChange(of: scenePhase) { newPhase in
                if newPhase == .background || newPhase == .inactive {
                    engine.savePlaybackState()
                }
            }
            .onChange(of: library.tracks.count) { _ in
                // 扫描出新数据后接着上次那首继续播
                engine.restore(from: library.tracks)
            }
            .onChange(of: selectedFolder) { newValue in
                // 换文件夹：把这个文件夹上次停下的那首歌、那秒数装回来（暂停态，不自动出声）
                if let folder = newValue {
                    engine.restoreScope(folder: folder, from: library.tracks)
                }
            }
        }
    }

    @ViewBuilder
    private var mainContent: some View {
        if library.tracks.isEmpty {
            emptyState
        } else if filteredTracks.isEmpty {
            VStack(spacing: 14) {
                Image(systemName: showRecentOnly ? "clock" : (showFavoriteOnly ? "heart.slash" : "magnifyingglass"))
                    .font(.system(size: 36, weight: .light))
                    .foregroundStyle(.white.opacity(0.5))
                Text(emptyListText)
                    .foregroundStyle(.white.opacity(0.65))

                if let folder = selectedFolder, !showRecentOnly, !showFavoriteOnly {
                    let onDisk = library.diskFileCount(in: folder)
                    if onDisk > 0 {
                        Text("磁盘上这个文件夹里有 \(onDisk) 个文件，但没能识别成音乐")
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.5))
                            .multilineTextAlignment(.center)
                    }
                    Button {
                        showImporter = true
                    } label: {
                        Label("往「\(folderName(folder))」里添加歌曲", systemImage: "plus")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 10)
                            .background(Capsule().fill(AppTheme.accent.opacity(0.85)))
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(filteredTracks) { track in
                    TrackRow(
                        track: track,
                        isPlaying: engine.current == track && engine.isPlaying,
                        isFavorite: library.isFavorite(track),
                        savedPosition: engine.position(of: track),
                        selecting: selectMode,
                        selected: selectedIDs.contains(track.id)
                    ) {
                        if selectMode {
                            toggleSelection(track)
                        } else {
                            engine.play(track, in: filteredTracks)
                        }
                    }
                    .listRowBackground(Color(red: 0.10, green: 0.10, blue: 0.13))
                    .listRowSeparatorTint(Color.white.opacity(0.12))
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            if engine.current == track { engine.stop() }
                            library.delete(track)
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                        Button {
                            library.toggleFavorite(track)
                        } label: {
                            Label(
                                library.isFavorite(track) ? "取消收藏" : "收藏",
                                systemImage: library.isFavorite(track) ? "heart.slash.fill" : "heart.fill"
                            )
                        }
                        .tint(.pink)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    // MARK: 顶部搜索与工具条

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.45))

            TextField("搜索歌名或歌手", text: $searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .foregroundStyle(.white)
                .autocorrectionDisabled()

            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.white.opacity(0.35))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.top, 6)
    }

    private var toolRow: some View {
        HStack(spacing: 8) {
            toolButton(icon: showFavoriteOnly ? "heart.fill" : "heart",
                       title: "收藏",
                       active: showFavoriteOnly,
                       tint: .pink) {
                showFavoriteOnly.toggle()
                if showFavoriteOnly { showRecentOnly = false }
            }

            toolButton(icon: showRecentOnly ? "clock.fill" : "clock",
                       title: "最近",
                       active: showRecentOnly,
                       tint: AppTheme.accent) {
                showRecentOnly.toggle()
                if showRecentOnly { showFavoriteOnly = false }
            }

            toolButton(icon: "plus", title: selectedFolder == nil ? "导入" : "加到此处") {
                showImporter = true
            }

            toolButton(icon: "folder", title: "文件夹") {
                showFolderSheet = true
            }

            toolButton(icon: selectMode ? "checkmark.circle.fill" : "checklist",
                       title: selectMode ? "选择中" : "选择",
                       active: selectMode) {
                if selectMode { exitSelectMode() } else { selectMode = true }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }

    private func toolButton(icon: String,
                            title: String,
                            active: Bool = false,
                            tint: Color = AppTheme.accent,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .foregroundStyle(active ? Color.white : Color.white.opacity(0.6))
            .background(
                Capsule().fill(
                    active
                        ? AnyShapeStyle(tint.opacity(0.75))
                        : AnyShapeStyle(Color.white.opacity(0.08))
                )
            )
        }
        .buttonStyle(.plain)
    }

    private var emptyListText: String {
        if showRecentOnly { return "还没有播放记录" }
        if showFavoriteOnly { return "还没有收藏的歌曲" }
        if selectedFolder != nil, searchText.trimmingCharacters(in: .whitespaces).isEmpty {
            return "这个文件夹还没有歌"
        }
        return "没有找到匹配的歌曲"
    }

    // MARK: 多选与移入文件夹

    private var selectionBar: some View {
        HStack(spacing: 12) {
            Text(selectedIDs.isEmpty ? "点歌曲来勾选" : "已选 \(selectedIDs.count) 首")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.7))

            Spacer(minLength: 0)

            Button {
                selectedIDs = Set(filteredTracks.map { $0.id })
            } label: {
                Text("全选")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.8))
            }
            .buttonStyle(.plain)

            // v3.26：勾选后直接删掉，不用一首一首长按
            Button {
                if !selectedIDs.isEmpty { showDeleteSelectedConfirm = true }
            } label: {
                Text("删除")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(selectedIDs.isEmpty ? Color.red.opacity(0.35) : Color.red)
            }
            .buttonStyle(.plain)
            .disabled(selectedIDs.isEmpty)

            Button {
                if !selectedIDs.isEmpty { showFolderSheet = true }
            } label: {
                Text("移入文件夹")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(
                        Capsule().fill(AppTheme.accent.opacity(selectedIDs.isEmpty ? 0.3 : 0.9))
                    )
            }
            .buttonStyle(.plain)
            .disabled(selectedIDs.isEmpty)

            Button {
                exitSelectMode()
            } label: {
                Text("取消")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.7))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(red: 0.07, green: 0.07, blue: 0.10))
        .overlay(alignment: .top) {
            Divider().opacity(0.4)
        }
    }

    private func toggleSelection(_ track: Track) {
        if selectedIDs.contains(track.id) {
            selectedIDs.remove(track.id)
        } else {
            selectedIDs.insert(track.id)
        }
    }

    private func exitSelectMode() {
        selectMode = false
        selectedIDs.removeAll()
    }

    /// v3.26 删除勾选的歌：正在播的那首被删就先停，再批量删文件
    private func deleteSelectedTracks() {
        let choosing = library.tracks.filter { selectedIDs.contains($0.id) }
        if let current = engine.current, choosing.contains(where: { $0.id == current.id }) {
            engine.stop()
        }
        let count = library.deleteMany(choosing)
        selectedIDs.removeAll()
        selectMode = false
        withAnimation(.easeOut(duration: 0.2)) {
            moveNotice = count > 0 ? "已删除 \(count) 首" : "没有可删除的歌"
        }
    }

    // MARK: 文件夹分类

    private var folderBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                folderChip(title: "全部", isSelected: selectedFolder == nil) {
                    selectedFolder = nil
                }
                ForEach(library.folders, id: \.self) { folder in
                    folderChip(title: folderName(folder), isSelected: selectedFolder == folder) {
                        selectedFolder = folder
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    private func folderChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .foregroundStyle(isSelected ? Color.white : Color.white.opacity(0.6))
                .background(
                    Capsule().fill(
                        isSelected
                            ? AnyShapeStyle(AppTheme.accent.opacity(0.85))
                            : AnyShapeStyle(Color.white.opacity(0.08))
                    )
                )
        }
        .buttonStyle(.plain)
    }

    private var resumeEntry: some View {
        Button {
            showResumeCenter = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "clock.arrow.circlepath")
                Text("续听中心")
                Spacer(minLength: 8)
                if let first = engine.allScopeMemories().first {
                    Text("「\(scopeDisplayName(first.scope))」听到 \(AudioEngine.timeText(first.position))")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.5))
                        .lineLimit(1)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.4))
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(.horizontal, 16)
            .padding(.bottom, 6)
        }
        .buttonStyle(.plain)
    }

    private func scopeDisplayName(_ scope: String) -> String {
        if scope == "__root__" { return "根目录" }
        return (scope as NSString).lastPathComponent
    }

    // MARK: 网络收音机入口

    private var radioEntry: some View {
        Button {
            showRadio = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: radio.isActive ? "dot.radiowaves.left.and.right" : "radio")
                    .foregroundStyle(radio.isActive ? AppTheme.accent : Color.white)
                Text("网络收音机")
                Spacer(minLength: 8)
                Text(radioEntrySubtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.4))
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(.horizontal, 16)
            .padding(.bottom, 6)
        }
        .buttonStyle(.plain)
    }

    private var radioEntrySubtitle: String {
        guard let station = radio.station else {
            return "全国 \(RadioCatalog.builtin.count) 个台"
        }
        let timer = radio.sleepRemaining > 0 ? " · 定时 \(radio.sleepRemainingText)" : ""
        if radio.isBuffering { return "\(station.name) 缓冲中" + timer }
        if radio.isPlaying { return "正在播 \(station.name)" + timer }
        return "上次听 \(station.name)" + timer
    }

    @ViewBuilder
    private var memoryBar: some View {
        if let folder = selectedFolder, let memory = engine.folderMemory(folder: folder) {
            HStack(spacing: 7) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AppTheme.accent)
                Text("上次听到 \(memory.title) · \(AudioEngine.timeText(memory.position))")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 6)
                Button {
                    engine.jumpToMemory(folder: folder, from: library.tracks)
                } label: {
                    Text("继续收听")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(AppTheme.accent)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 6)
        }
    }

    private func folderName(_ folder: String) -> String {
        if folder.isEmpty { return "根目录" }
        return (folder as NSString).lastPathComponent
    }

    private var emptyState: some View {
        VStack(spacing: 20) {
            ZStack {
                Circle()
                    .fill(Color.white.opacity(0.06))
                    .frame(width: 120, height: 120)
                Image(systemName: "music.note.list")
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(.white.opacity(0.55))
            }
            VStack(spacing: 8) {
                Text("音乐库还是空的")
                    .font(.title3.bold())
                Text("从「文件」App、iCloud 云盘\n或电脑拖入的 MP3、M4A、WAV、FLAC 都可以播放")
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white.opacity(0.6))
                Text(library.diagnostics.isEmpty ? "正在扫描…" : "诊断：" + library.diagnostics)
                    .font(.caption2)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white.opacity(0.5))
                    .padding(.top, 6)
                Text("糖敏飞 v3.26（多选删除+加台）")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.3))
            }
            Button {
                library.refresh()
            } label: {
                Label("重新扫描", systemImage: "arrow.clockwise")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(Color.white.opacity(0.10), in: Capsule())
            }
            .tint(.white)
            Button {
                showImporter = true
            } label: {
                Label("导入本地音乐", systemImage: "square.and.arrow.down")
                    .font(.headline)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 13)
                    .background(Color.white.opacity(0.14), in: Capsule())
            }
            .tint(.white)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 列表行

struct TrackRow: View {
    let track: Track
    let isPlaying: Bool
    let isFavorite: Bool
    var savedPosition: Double? = nil
    var selecting: Bool = false
    var selected: Bool = false
    let action: () -> Void

    /// 0 – 1 的进度比例
    private var progressValue: Double {
        guard let position = savedPosition, track.duration > 0 else { return 0 }
        return min(max(0, position / track.duration), 1)
    }

    /// 已经听到最后 3 秒内，算听完
    private var isFinished: Bool {
        guard let position = savedPosition, track.duration > 0 else { return false }
        return position >= track.duration - 3
    }

    /// 听到一半、还没听完
    private var hasProgress: Bool {
        guard let position = savedPosition else { return false }
        return position > 2 && !isFinished
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                if selecting {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(selected ? AppTheme.accent : Color.white.opacity(0.3))
                }

                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(AppTheme.coverGradient)
                        .frame(width: 48, height: 48)
                    Image(systemName: isFinished ? "checkmark" : (isPlaying ? "waveform" : "music.note"))
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(isFinished ? Color.white.opacity(0.5) : Color.white.opacity(0.9))
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(track.title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(
                            isFinished ? Color.white.opacity(0.4)
                            : (isPlaying ? AppTheme.accent : .white)
                        )
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        if let artist = track.artist {
                            Text(artist)
                                .lineLimit(1)
                        }
                        Text(track.durationText)
                        Text(track.sizeText)
                        if isFinished {
                            Text("已听完")
                                .foregroundStyle(Color.white.opacity(0.45))
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.55))

                    if isFinished || hasProgress {
                        ProgressView(value: progressValue)
                            .progressViewStyle(.linear)
                            .tint(isFinished ? Color.white.opacity(0.35) : AppTheme.accent)
                            .scaleEffect(x: 1, y: 0.7, anchor: .center)
                    }
                }

                Spacer(minLength: 8)

                if isFavorite {
                    Image(systemName: "heart.fill")
                        .font(.caption)
                        .foregroundStyle(.pink)
                }
                if !isFinished {
                    Image(systemName: "play.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.35))
                }
            }
            .contentShape(Rectangle())
            .padding(.vertical, 6)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 底部迷你播放条

struct MiniPlayerBar: View {
    @EnvironmentObject private var engine: AudioEngine
    let openPlayer: () -> Void
    @State private var tick: Double = 0

    var body: some View {
        VStack(spacing: 0) {
            ProgressView(value: progress)
                .progressViewStyle(.linear)
                .tint(AppTheme.accent)
                .scaleEffect(x: 1, y: 0.6, anchor: .center)

            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(AppTheme.coverGradient)
                        .frame(width: 42, height: 42)
                    Image(systemName: "music.note")
                        .foregroundStyle(.white)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(engine.current?.title ?? "")
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                    Text(engine.current?.artist ?? "本地音乐")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture(perform: openPlayer)

                Button {
                    engine.togglePlayPause()
                } label: {
                    Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 20))
                        .frame(width: 40, height: 40)
                }
                .tint(.white)

                Button {
                    engine.next()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 18))
                        .frame(width: 38, height: 40)
                }
                .tint(.white.opacity(0.85))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(Color(red: 0.07, green: 0.07, blue: 0.10))
        .overlay(alignment: .top) {
            Divider().opacity(0.4)
        }
        .onTapGesture(perform: openPlayer)
        .onReceive(engine.progress.$elapsed) { value in
            tick = value
        }
    }

    private var progress: Double {
        guard engine.duration > 0 else { return 0 }
        return min(max(engine.progress.elapsed / engine.duration, 0), 1)
    }
}


// MARK: - 文件夹管理

struct FolderSheet: View {
    @ObservedObject var library: MusicLibrary
    let currentFolder: String
    @Binding var selectedIDs: Set<String>
    let onChoose: (String) -> Void
    let onDone: () -> Void
    let onMove: (String) -> Int
    let onDeleteAll: () -> Void

    @State private var newName = ""
    @State private var hint = ""
    @State private var addTarget: String? = nil
    @State private var showImporter = false
    @State private var showBackupImporter = false
    @State private var editMode: EditMode = .inactive
    @FocusState private var nameFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                createBar
                Divider().opacity(0.3)
                folderList
            }
            .navigationTitle("文件夹")
            .navigationBarTitleDisplayMode(.inline)
            .environment(\.editMode, $editMode)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !library.folders.isEmpty {
                        Button(editMode == .active ? "完成排序" : "排序") {
                            withAnimation { editMode = editMode == .active ? .inactive : .active }
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { onDone() }
                }
            }
        }
        .presentationDetents([.large])
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            guard case .success(let urls) = result else { return }
            let folder = addTarget ?? ""
            let added = library.importFiles(urls, into: folder, notify: false)
            if added > 0, !folder.isEmpty {
                // 加成功就直接切到这个文件夹，马上能看到
                onChoose(folder)
            } else if added > 0 {
                hint = "已添加 \(added) 个文件到全部歌曲"
            } else {
                hint = "没加进去，原因看下面的提示"
            }
        }
        .alert("加不进去的原因", isPresented: Binding(
            get: { library.importDetail != nil },
            set: { if !$0 { library.importDetail = nil } }
        )) {
            Button("好", role: .cancel) { library.importDetail = nil }
        } message: {
            Text(library.importDetail ?? "")
        }
        .fileImporter(
            isPresented: $showBackupImporter,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            guard case .success(let urls) = result, let backupURL = urls.first else { return }
            do {
                let count = try library.importBackup(from: backupURL)
                hint = "已恢复 \(count) 项设置，分组、进度、收藏都回来了"
            } catch {
                hint = "导入失败：\(error.localizedDescription)"
            }
        }
    }

    // 新建区放在列表外面，点「新建」绝不会被列表吞掉
    private var createBar: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                TextField("输入新文件夹名，比如 刘德华", text: $newName)
                    .focused($nameFocused)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.done)
                    .onSubmit { createAction() }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Color(uiColor: .secondarySystemBackground),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                Button(action: createAction) {
                    Text("新建")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(Color.blue, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            Text(hintText)
                .font(.system(size: 12))
                .foregroundStyle(hint.isEmpty ? Color.secondary : Color.blue)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    private var hintText: String {
        if !hint.isEmpty { return hint }
        if !selectedIDs.isEmpty {
            return "已勾选 \(selectedIDs.count) 首，点文件夹右边的按钮就能放进去"
        }
        return "建好后点文件夹名字切换过去，再用顶部的「选择」勾歌，回来这里放进去"
    }

    private func createAction() {
        let clean = library.createFolder(named: newName)
        if clean.isEmpty {
            hint = "名字不能为空，换个名字再试"
        } else {
            newName = ""
            nameFocused = false
            hint = "已创建「\(clean)」，下面列表中就有，点名字即可切换"
        }
    }

    private var folderList: some View {
        List {
            Section {
                Button("立即结束灵动岛（把岛上卡片收掉）") {
                    if #available(iOS 16.2, *) {
                        LiveActivityBridge.shared.endAllNow()
                    }
                }
                Button("检测灵动岛（推测试卡，40 秒自动消失）") {
                    if #available(iOS 16.2, *) {
                        LiveActivityBridge.shared.showTestCard()
                    }
                }
            } header: {
                Text("灵动岛（岛上一直挂着就点第一项）")
            }

            Section {
                folderRow(title: "全部歌曲",
                          subtitle: allSubtitle,
                          folder: "",
                          showsMove: false)
            }
            Section {
                if library.folders.isEmpty {
                    Text("还没有文件夹，在上面输入名字后点「新建」")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(library.folders, id: \.self) { folder in
                        folderRow(title: (folder as NSString).lastPathComponent,
                                  subtitle: folderSubtitle(folder),
                                  folder: folder,
                                  showsMove: true)
                    }
                    .onMove { from, to in
                        library.moveFolders(fromOffsets: from, toOffset: to)
                    }
                    .onDelete { indexSet in
                        let targets = indexSet.compactMap { idx -> String? in
                            guard idx < library.folders.count else { return nil }
                            return library.folders[idx]
                        }
                        for name in targets { library.removeFolder(named: name) }
                    }
                }
            } header: {
                Text("文件夹（点名字切换，点「排序」可拖动，左滑删除）")
            }

            Section {
                Button("重新扫描本地文件（放进新歌后点这里）") {
                    library.refresh()
                    hint = "已重新扫描，共 \(library.tracks.count) 首"
                }
                if !library.folders.isEmpty {
                    Button("文件夹恢复默认排序（按名字）") { library.resetFolderOrder() }
                }
                Button("导出备份（分组/进度/收藏存成文件）") {
                    do {
                        let backup = try library.exportBackup()
                        hint = "备份已存到「文件」App：\(backup.lastPathComponent)"
                    } catch {
                        hint = "导出失败：\(error.localizedDescription)"
                    }
                }
                Button("导入备份（选之前导出的 json）") {
                    showBackupImporter = true
                }
                Button("清空整个音乐库", role: .destructive) { onDeleteAll() }
                Text("当前版本 v3.26")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
.listStyle(.insetGrouped)
    }

    private var allSubtitle: String {
        let recognised = library.tracks.count
        let onDisk = library.diskFileCount(in: "")
        if onDisk > recognised {
            return "共 \(recognised) 首（磁盘 \(onDisk) 个文件，\(onDisk - recognised) 个没识别成音乐）"
        }
        return "共 \(recognised) 首"
    }

    private func folderSubtitle(_ folder: String) -> String {
        let recognised = library.songCount(in: folder)
        let onDisk = library.diskFileCount(in: folder)
        if onDisk > recognised {
            return "\(recognised) 首歌（磁盘 \(onDisk) 个文件，\(onDisk - recognised) 个没识别）"
        }
        return "\(recognised) 首歌"
    }

    private func folderRow(title: String, subtitle: String, folder: String, showsMove: Bool) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                // 排序模式下别误切文件夹
                if editMode != .active { onChoose(folder) }
            }

            if currentFolder == folder {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.tint)
            }

            if editMode == .active {
                EmptyView()
            } else if showsMove && !selectedIDs.isEmpty {
                Button {
                    let n = onMove(folder)
                    hint = n > 0 ? "已把 \(n) 首放进「\(title)」" : "没有可移动的歌"
                } label: {
                    Text("放 \(selectedIDs.count) 首进这里")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            } else {
                // 每个文件夹都能独立添加自己的歌
                Button {
                    addTarget = folder
                    showImporter = true
                } label: {
                    Label("添加", systemImage: "plus")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color.white.opacity(0.14)))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.primary)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - 续听中心

struct ResumeCenterView: View {
    @EnvironmentObject private var engine: AudioEngine
    @EnvironmentObject private var library: MusicLibrary
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                let memories = engine.allScopeMemories()
                if memories.isEmpty {
                    Text("还没有播放记录，先去听一集吧")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                ForEach(memories) { memory in
                    Button {
                        let folder = memory.scope == "__root__" ? "" : memory.scope
                        engine.jumpToMemory(folder: folder, from: library.tracks)
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "folder.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(AppTheme.accent)
                                .frame(width: 26)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(memory.scope == "__root__" ? "根目录" : (memory.scope as NSString).lastPathComponent)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.white)
                                Text("听到 \(memory.title) · \(AudioEngine.timeText(memory.position))")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.white.opacity(0.55))
                                    .lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: "play.circle.fill")
                                .font(.system(size: 22))
                                .foregroundStyle(AppTheme.accent)
                        }
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(Color(red: 0.10, green: 0.10, blue: 0.13))
                    .listRowSeparatorTint(Color.white.opacity(0.12))
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .navigationTitle("续听中心")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}


// MARK: - 收音机迷你条

struct RadioMiniBar: View {
    @EnvironmentObject private var radio: RadioEngine
    let openList: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(LinearGradient(colors: [Color(red: 0.18, green: 0.42, blue: 0.62),
                                                     Color(red: 0.08, green: 0.16, blue: 0.34)],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing))
                        .frame(width: 42, height: 42)
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(radio.station?.name ?? "网络收音机")
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture(perform: openList)

                Button {
                    radio.toggle()
                } label: {
                    Image(systemName: radio.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 20))
                        .frame(width: 40, height: 40)
                }
                .tint(.white)

                Button {
                    openList()
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 18))
                        .frame(width: 38, height: 40)
                }
                .tint(.white.opacity(0.85))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(Color(red: 0.07, green: 0.07, blue: 0.10))
        .overlay(alignment: .top) {
            Divider().opacity(0.4)
        }
    }

    private var subtitle: String {
        if radio.isBuffering { return "正在缓冲…" }
        if let error = radio.errorText, !error.isEmpty { return error }
        let region = radio.station?.region ?? ""
        let base = radio.isPlaying ? "直播中 · \(region)" : "已暂停 · \(region)"
        if radio.sleepRemaining > 0 { return base + " · 定时 \(radio.sleepRemainingText)" }
        return base
    }
}

// MARK: - 电台列表

struct RadioSheetView: View {
    @EnvironmentObject private var radio: RadioEngine
    @Environment(\.dismiss) private var dismiss

    @State private var search = ""
    @State private var newName = ""
    @State private var newURL = ""
    @State private var hint = ""
    @State private var customStations: [RadioStation] = []
    @State private var favoriteStations: [RadioStation] = []
    @State private var hiddenStationCount = 0
    @State private var radioEditing = false
    @State private var selectedStations: Set<String> = []

    private let regionOrder = ["央广", "江苏", "上海", "浙江", "安徽", "山东", "河南",
                               "北京", "广东", "福建", "江西", "河北", "山西", "内蒙古",
                               "辽宁", "吉林", "黑龙江", "湖北", "湖南", "广西", "海南",
                               "重庆", "四川", "贵州", "云南", "西藏", "陕西", "甘肃",
                               "青海", "宁夏", "新疆", "其他"]

    private struct StationGroup: Identifiable {
        let title: String
        let items: [RadioStation]
        var id: String { title }
    }

    var body: some View {
        NavigationStack {
            List {
                nowPlayingSection
                sleepSection
                favoriteSection
                addSection
                if !hint.isEmpty {
                    Section {
                        Text(hint)
                            .font(.system(size: 12))
                            .foregroundStyle(Color.orange)
                    }
                }
                ForEach(groups) { group in
                    Section {
                        ForEach(group.items) { station in
                            stationRow(station)
                        }
                    } header: {
                        Text(group.title)
                    }
                }
                if radioEditing {
                    Section {
                        Button(role: .destructive) {
                            deleteSelectedStations()
                        } label: {
                            Label(selectedStations.isEmpty
                                  ? "先勾上台再删"
                                  : "删掉勾选的 \(selectedStations.count) 个台",
                                  systemImage: "trash")
                        }
                        .disabled(selectedStations.isEmpty)

                        Button("取消多选") { exitStationEditing() }
                    } footer: {
                        Text("自己加的台会真删掉；内置台只是从列表里移走，随时能恢复。")
                    }
                }
                if hiddenStationCount > 0 {
                    Section {
                        Button {
                            let count = RadioCatalog.restoreHidden()
                            hiddenStationCount = 0
                            hint = "已恢复 \(count) 个内置台"
                        } label: {
                            Label("恢复删掉的 \(hiddenStationCount) 个内置台", systemImage: "arrow.uturn.backward")
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Color(red: 0.06, green: 0.06, blue: 0.09))
            .searchable(text: $search,
                        placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "搜台名或省份")
            .navigationTitle("网络收音机")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(radioEditing ? "取消" : "多选删除") {
                        if radioEditing {
                            exitStationEditing()
                        } else {
                            radioEditing = true
                            selectedStations.removeAll()
                            search = ""
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                customStations = RadioCatalog.customStations()
                favoriteStations = RadioCatalog.favoriteStations()
                hiddenStationCount = RadioCatalog.hiddenURLs().count
            }
        }
    }

    // MARK: 分区数据

    private var allStations: [RadioStation] {
        (RadioCatalog.builtin + customStations).filter { !RadioCatalog.isHidden($0) }
    }

    /// 收藏的台（跟着搜索一起过滤）
    private var visibleFavorites: [RadioStation] {
        let keyword = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return favoriteStations.filter { station in
            guard !RadioCatalog.isHidden(station) else { return false }
            if keyword.isEmpty { return true }
            return station.name.contains(keyword) || station.region.contains(keyword)
        }
    }

    private var visibleStations: [RadioStation] {
        let keyword = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return allStations }
        return allStations.filter {
            $0.name.contains(keyword) || $0.region.contains(keyword)
        }
    }

    private var pinnedStations: [RadioStation] {
        RadioCatalog.pinnedNames.compactMap { name in
            visibleStations.first { $0.name == name }
        }
    }

    private var groups: [StationGroup] {
        var result: [StationGroup] = []
        if !pinnedStations.isEmpty {
            result.append(StationGroup(title: "常用", items: pinnedStations))
        }
        let pinnedIDs = Set(pinnedStations.map { $0.id })

        let mine = visibleStations.filter { $0.custom }
        if !mine.isEmpty {
            result.append(StationGroup(title: "我加的台", items: mine))
        }

        for region in regionOrder {
            let items = visibleStations.filter {
                !$0.custom && $0.region == region && !pinnedIDs.contains($0.id)
            }
            if !items.isEmpty {
                result.append(StationGroup(title: region, items: items))
            }
        }
        return result
    }

    // MARK: 正在播

    @ViewBuilder
    private var nowPlayingSection: some View {
        if let station = radio.station {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(AppTheme.accent)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(station.name)
                            .font(.system(size: 16, weight: .bold))
                        Text(stateText)
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    Spacer(minLength: 8)
                    Button {
                        radio.toggle()
                    } label: {
                        Image(systemName: radio.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 27))
                            .foregroundStyle(AppTheme.accent)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.vertical, 4)

                if let error = radio.errorText, !error.isEmpty {
                    Text(error)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.orange)
                }
            } header: {
                Text("正在播")
            }
        }
    }

    private var stateText: String {
        let region = radio.station?.region ?? ""
        if radio.isBuffering { return "正在缓冲…" }
        if radio.isPlaying { return "直播中 · \(region)" }
        return "已暂停 · \(region)"
    }

    // MARK: 定时关闭收音机

    @ViewBuilder
    private var sleepSection: some View {
        Section {
            if radio.sleepRemaining > 0 {
                HStack(spacing: 10) {
                    Image(systemName: "moon.zzz.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(AppTheme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("还剩 \(radio.sleepRemainingText) 自动关掉")
                            .font(.system(size: 15, weight: .semibold))
                        Text("到点会停掉电台，不会一直响着")
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    Spacer(minLength: 8)
                    Button {
                        radio.cancelSleepTimer()
                        hint = "定时关闭已取消"
                    } label: {
                        Text("取消")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.orange)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.vertical, 4)
            } else {
                HStack(spacing: 8) {
                    ForEach([15, 30, 60, 90], id: \.self) { minutes in
                        Button {
                            radio.setSleepTimer(minutes: minutes)
                            hint = "已设好 \(minutes) 分钟后自动关掉收音机"
                        } label: {
                            Text("\(minutes) 分")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(Capsule().fill(Color.white.opacity(0.12)))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)

                if let notice = radio.sleepNotice, !notice.isEmpty {
                    Text(notice)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.orange)
                }
            }
        } header: {
            Text("定时关闭收音机")
        } footer: {
            Text("挂着电台睡觉用：选一个时长，到点自动停。中途想取消点「取消」，剩余时间也会显示在下面的播放条上。")
        }
    }

    // MARK: 我的收藏

    @ViewBuilder
    private var favoriteSection: some View {
        Section {
            if visibleFavorites.isEmpty {
                Text("还没收藏台。点每个台右边的星，常听的台就收在这里。")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.5))
            } else {
                ForEach(visibleFavorites) { station in
                    stationRow(station)
                }
            }
        } header: {
            Text("我的收藏")
        } footer: {
            if !visibleFavorites.isEmpty {
                Text("\(visibleFavorites.count) 个常听的台，点一下就播。")
            }
        }
    }

    // MARK: 自己加台
    private var addSection: some View {
        Section {
            TextField("台名，比如 苏州交通广播", text: $newName)
                .autocorrectionDisabled()
            TextField("流地址，m3u8 或 mp3 直链", text: $newURL)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
            Button {
                let error = RadioCatalog.addCustom(name: newName, url: newURL)
                if error.isEmpty {
                    hint = "已添加，往下滚到「我加的台」就能点播"
                    newName = ""
                    newURL = ""
                    customStations = RadioCatalog.customStations()
                } else {
                    hint = error
                }
            } label: {
                Label("添加这个电台", systemImage: "plus.circle.fill")
            }
        } header: {
            Text("自己加台")
        } footer: {
            Text("贴的是音频流地址（m3u8 / mp3 / aac 都行）。加完出现在「我加的台」，点右边的红桶可删。")
        }
    }

    // MARK: 单个电台

    private func stationRow(_ station: RadioStation) -> some View {
        HStack(spacing: 10) {
            if radioEditing {
                Image(systemName: selectedStations.contains(station.id) ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(selectedStations.contains(station.id) ? AppTheme.accent : Color.white.opacity(0.3))
                    .onTapGesture { toggleStationSelection(station) }
            }

            HStack(spacing: 10) {
                Image(systemName: isCurrent(station) ? "waveform" : "radio")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(isCurrent(station) ? AppTheme.accent : Color.white.opacity(0.6))
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 2) {
                    Text(station.name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isCurrent(station) ? AppTheme.accent : Color.white)
                        .lineLimit(1)
                    Text(station.region)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.45))
                }

                Spacer(minLength: 4)

                if isCurrent(station) && !radioEditing {
                    if radio.isBuffering {
                        ProgressView()
                            .scaleEffect(0.7)
                    } else {
                        Image(systemName: radio.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(AppTheme.accent)
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if radioEditing {
                    toggleStationSelection(station)
                } else {
                    tapStation(station)
                }
            }

            if !radioEditing {
                Button {
                    RadioCatalog.toggleFavorite(station)
                    favoriteStations = RadioCatalog.favoriteStations()
                    hint = RadioCatalog.isFavorite(station)
                        ? "已把「\(station.name)」放进我的收藏"
                        : "已取消收藏「\(station.name)」"
                } label: {
                    Image(systemName: RadioCatalog.isFavorite(station) ? "star.fill" : "star")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(RadioCatalog.isFavorite(station) ? Color.yellow : Color.white.opacity(0.4))
                        .frame(width: 32, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if station.custom && !radioEditing {
                Button {
                    RadioCatalog.deleteCustom(url: station.url)
                    customStations = RadioCatalog.customStations()
                    favoriteStations = RadioCatalog.favoriteStations()
                    hint = "已删掉「\(station.name)」"
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.red.opacity(0.85))
                        .padding(.leading, 4)
                        .frame(width: 32, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 3)
        .listRowBackground(Color(red: 0.10, green: 0.10, blue: 0.13))
        .listRowSeparatorTint(Color.white.opacity(0.12))
    }

    private func isCurrent(_ station: RadioStation) -> Bool {
        radio.isActive && radio.station?.id == station.id
    }

    private func tapStation(_ station: RadioStation) {
        if radio.isActive, radio.station?.id == station.id {
            radio.toggle()
        } else {
            radio.stationList = visibleStations
            radio.play(station)
        }
    }

    // MARK: 多选删除

    private func toggleStationSelection(_ station: RadioStation) {
        if selectedStations.contains(station.id) {
            selectedStations.remove(station.id)
        } else {
            selectedStations.insert(station.id)
        }
    }

    private func exitStationEditing() {
        radioEditing = false
        selectedStations.removeAll()
    }

    private func deleteSelectedStations() {
        var pool = allStations
        for station in favoriteStations where !pool.contains(where: { $0.id == station.id }) {
            pool.append(station)
        }
        let targets = pool.filter { selectedStations.contains($0.id) }
        guard !targets.isEmpty else { return }

        var removedCustom = 0
        var hiddenBuiltin = 0
        for station in targets {
            if station.custom {
                RadioCatalog.deleteCustom(url: station.url)
                removedCustom += 1
            } else {
                RadioCatalog.hide(urls: [station.url])
                hiddenBuiltin += 1
            }
            RadioCatalog.removeFavorite(url: station.url)
        }

        customStations = RadioCatalog.customStations()
        favoriteStations = RadioCatalog.favoriteStations()
        hiddenStationCount = RadioCatalog.hiddenURLs().count

        if targets.contains(where: { $0.id == radio.station?.id }) {
            radio.shutdown()
        }

        var parts: [String] = []
        if removedCustom > 0 { parts.append("删掉 \(removedCustom) 个自己加的台") }
        if hiddenBuiltin > 0 { parts.append("移走 \(hiddenBuiltin) 个内置台（可恢复）") }
        hint = parts.isEmpty ? "没删东西" : parts.joined(separator: "，")

        selectedStations.removeAll()
        radioEditing = false
    }
}
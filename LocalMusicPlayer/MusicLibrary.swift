import Foundation
import AVFoundation
import Combine

/// 管理本地音乐：扫描 App 沙盒 Documents 目录、导入文件、收藏、删除、文件夹分组
@MainActor
final class MusicLibrary: ObservableObject {

    @Published private(set) var tracks: [Track] = []
    @Published private(set) var favorites: Set<String> = []
    /// 所有文件夹（用户自建 + 磁盘上真实的子目录，空字符串不包含在内）
    @Published private(set) var folders: [String] = []
    /// 导入结果提示（LibraryView 用它弹窗）
    @Published var importMessage: String?
    /// 诊断信息：Documents 里的实际文件情况（排查“文件放进去了却看不到”用）
    @Published var diagnostics: String = ""

    /// 常见音频扩展名（仅用于减少误扫，不作为硬性过滤条件）
    static let supportedExtensions: Set<String> = [
        "mp3", "m4a", "m4b", "aac", "wav", "aif", "aiff", "caf", "flac", "mp4", "ogg", "opus", "amr", "m3u8", "ts"
    ]

    private let fileManager = FileManager.default
    private let favoritesKey = "favoriteTrackIDs"
    private let customFoldersKey = "customFolderNames"
    private let assignmentsKey = "trackFolderAssignments"
    private let durationCacheKey = "trackDurationCache"
    private let folderOrderKey = "customFolderOrder"

    /// 用户拖出来的文件夹顺序（首页那一排按钮和文件夹列表都按它排）
    private var folderOrder: [String] = []

    /// 用户新建的文件夹（只存名字，和文件系统解耦，所以一定建得成功、一定看得见）
    private var customFolders: [String] = []
    /// 歌曲归属：key 是 Track.id（相对路径），value 是文件夹名
    private var assignments: [String: String] = [:]
    /// 时长缓存，key 是 “相对路径|文件大小”，避免每次刷新都重新解析音频
    private var durationCache: [String: Double] = [:]

    var documentsURL: URL {
        fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    init() {
        if let saved = UserDefaults.standard.array(forKey: favoritesKey) as? [String] {
            favorites = Set(saved)
        }
        if let saved = UserDefaults.standard.array(forKey: customFoldersKey) as? [String] {
            customFolders = saved
        }
        if let saved = UserDefaults.standard.dictionary(forKey: assignmentsKey) as? [String: String] {
            assignments = saved
        }
        if let saved = UserDefaults.standard.dictionary(forKey: durationCacheKey) as? [String: Double] {
            durationCache = saved
        }
        if let saved = UserDefaults.standard.array(forKey: folderOrderKey) as? [String] {
            folderOrder = saved
        }
        refresh()
    }

    // MARK: - 扫描

    func refresh() {
        var found: [Track] = []
        var rawDiskCounts: [String: Int] = [:]
        var newDurationCache = durationCache

        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .nameKey]
        guard let enumerator = fileManager.enumerator(
            at: documentsURL,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            tracks = []
            diskCounts = [:]
            rebuildFolders()
            return
        }

        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else { continue }

            let dirRel = relativeDir(url.deletingLastPathComponent())
            rawDiskCounts[dirRel, default: 0] += 1

            var fileURL = url
            var fileName = url.lastPathComponent
            var ext = url.pathExtension.lowercased()

            // 一律先读文件头：抖音/西瓜的 .m3u8 其实是 m4a，很多下载文件后缀也写错
            let needsProbe = ext.isEmpty || ext == "m3u8" || ext == "ts" || !Self.supportedExtensions.contains(ext)
            let realFormat = needsProbe ? detectAudioExtension(fileURL) : ext

            // 后缀是 m3u8/ts 但文件头不是音频，说明是真正的播放列表文本，跳过
            if (ext == "m3u8" || ext == "ts"), realFormat == nil { continue }

            let targetExt = realFormat ?? (ext.isEmpty ? "mp3" : nil)
            if let real = targetExt, real != ext, ext != "mp4",
               ext.isEmpty || !Self.supportedExtensions.contains(ext) || ext == "m3u8" || ext == "ts" {
                if let fixed = normalizeExtension(fileURL, real: real) {
                    fileURL = fixed
                    fileName = fixed.lastPathComponent
                    ext = real
                }
            }

            // 跳过系统/隐藏辅助文件
            if fileName.hasPrefix("_") || fileName.hasPrefix(".") { continue }

            // 后缀不认识、文件头也认不出的，不当成音乐（图片、视频、文本都会走到这里）
            if !ext.isEmpty, !Self.supportedExtensions.contains(ext), realFormat == nil { continue }

            let base = fileURL.deletingPathExtension().lastPathComponent
            var title = base.trimmingCharacters(in: .whitespaces)
            var artist: String? = nil

            // 常见命名：“歌手 - 歌名”
            if let range = base.range(of: " - ") {
                let left = String(base[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                let right = String(base[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                if !left.isEmpty, !right.isEmpty {
                    artist = left
                    title = right
                }
            }

            let rel = relativePath(of: fileURL)
            let diskFolder = relativeFolder(of: fileURL)
            let assigned = assignments[rel] ?? ""
            let groupName = assigned.isEmpty ? diskFolder : assigned
            let size = Int64(values.fileSize ?? 0)
            let cacheKey = "\(rel)|\(size)"

            // 时长只查缓存，不再在这里解析（几千个文件同步解析会把界面卡死）
            let duration = newDurationCache[cacheKey] ?? 0

            found.append(Track(
                url: fileURL,
                fileName: fileName,
                relPath: rel,
                title: title,
                artist: artist,
                duration: duration,
                fileSize: size,
                folder: diskFolder,
                group: groupName
            ))
        }

        found.sort { lhs, rhs in
            // 文件名里带序号的（第0001节、01、Track 3…）按数字大小排，其余按名称
            let l = Self.leadingNumber(lhs.title)
            let r = Self.leadingNumber(rhs.title)
            if let l = l, let r = r, l != r { return l < r }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
        tracks = found

        if newDurationCache.count > durationCache.count {
            durationCache = newDurationCache
            saveDurations()
        }

        // 每个目录里有多少个文件（含子目录），直接给界面查，避免每次都去遍历磁盘
        var totals: [String: Int] = [:]
        for (dir, n) in rawDiskCounts {
            var d = dir
            while true {
                totals[d, default: 0] += n
                if d.isEmpty { break }
                d = (d as NSString).deletingLastPathComponent
            }
        }
        diskCounts = totals

        // 诊断：Documents 里到底有哪些文件（不超过 6 个名字）
        let allNames = (try? fileManager.contentsOfDirectory(atPath: documentsURL.path)) ?? []
        let visibleNames = allNames.filter { !$0.hasPrefix(".") }
        var diag = "目录文件 \(visibleNames.count) 个｜已识别 \(found.count) 首"
        if !visibleNames.isEmpty {
            diag += "\n" + visibleNames.prefix(6).joined(separator: "、")
        }
        diagnostics = diag

        rebuildFolders()
        fillDurationsAsync()
    }

    /// 后台补齐时长，补完再刷新界面，不阻塞滚动和点击
    private func fillDurationsAsync() {
        guard !durationFilling else { return }
        let pending = tracks.filter { $0.duration <= 0 }.map { ($0.id, $0.url, $0.fileSize) }
        guard !pending.isEmpty else { return }
        durationFilling = true

        DispatchQueue.global(qos: .utility).async {
            var resolved: [(id: String, duration: Double, key: String)] = []
            for item in pending {
                let d = (try? AVAudioPlayer(contentsOf: item.1))?.duration ?? 0
                if d > 0 {
                    resolved.append((item.0, d, "\(item.0)|\(item.2)"))
                }
            }
            Task { @MainActor [self] in
                self.durationFilling = false
                for record in resolved {
                    self.durationCache[record.key] = record.duration
                    if let index = self.tracks.firstIndex(where: { $0.id == record.id }) {
                        self.tracks[index].duration = record.duration
                    }
                }
                if !resolved.isEmpty {
                    self.saveDurations()
                    self.rebuildFolders()
                }
            }
        }
    }

    /// 重新计算文件夹列表：用户自建的 + 磁盘上真实存在的子目录
    private func rebuildFolders() {
        var set = Set<String>(customFolders)

        for track in tracks where !track.folder.isEmpty {
            set.insert(track.folder)
        }

        if let dirEnum = fileManager.enumerator(
            at: documentsURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) {
            for case let dirURL as URL in dirEnum {
                let isDir = (try? dirURL.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                if isDir {
                    let rel = relativeDir(dirURL)
                    if !rel.isEmpty { set.insert(rel) }
                }
            }
        }

        var ordered: [String] = []
        var seen = Set<String>()
        for name in folderOrder where set.contains(name) && !seen.contains(name) {
            ordered.append(name)
            seen.insert(name)
        }
        let rest = set.subtracting(seen).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        ordered.append(contentsOf: rest)

        folders = ordered
        if folderOrder != ordered {
            folderOrder = ordered
            UserDefaults.standard.set(ordered, forKey: folderOrderKey)
        }
    }

    /// 拖动排序：把文件夹挪到新位置，首页那排按钮跟着一起变
    func moveFolders(fromOffsets source: IndexSet, toOffset destination: Int) {
        var list = folders
        let moving = source.sorted().compactMap { $0 < list.count ? list[$0] : nil }
        guard !moving.isEmpty else { return }

        for index in source.sorted(by: >) where index < list.count {
            list.remove(at: index)
        }

        var insertAt = destination
        for index in source.sorted() where index < destination { insertAt -= 1 }
        insertAt = min(max(0, insertAt), list.count)
        list.insert(contentsOf: moving, at: insertAt)

        folderOrder = list
        folders = list
        UserDefaults.standard.set(list, forKey: folderOrderKey)
    }

    /// 恢复默认排序（按名字）
    func resetFolderOrder() {
        folderOrder = []
        UserDefaults.standard.removeObject(forKey: folderOrderKey)
        rebuildFolders()
    }

    /// 磁盘上每个目录里有多少个文件（refresh 时一次算好，界面直接查）
    private var diskCounts: [String: Int] = [:]
    private var durationFilling = false

    /// 磁盘上这个文件夹里实际有多少个文件（用来排查“文件放进去了却没识别成歌”）
    func diskFileCount(in folder: String) -> Int {
        let name = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        return diskCounts[name] ?? 0
    }

    /// 这首歌现在归属哪个文件夹（用户手动分组的优先，其次看文件实际所在目录）
    func folderName(of track: Track) -> String {
        if let assigned = assignments[track.id], !assigned.isEmpty {
            return assigned
        }
        return track.folder
    }

    /// 某个文件夹里有几首歌（folder 为空表示“全部歌曲”之外的未分组歌）
    func songCount(in folder: String) -> Int {
        let name = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        return tracks.filter { folderName(of: $0) == name }.count
    }

    /// 把后缀写错的文件改成真实音频后缀；改不动就复制一份带正确后缀的副本。返回可播放的 URL
    private func normalizeExtension(_ url: URL, real: String) -> URL? {
        let fixed = url.deletingPathExtension().appendingPathExtension(real)
        if !fileManager.fileExists(atPath: fixed.path) {
            if (try? fileManager.moveItem(at: url, to: fixed)) != nil { return fixed }
        }

        let dir = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        var alt = fixed
        var index = 2
        while fileManager.fileExists(atPath: alt.path), index < 60 {
            alt = dir.appendingPathComponent("\(base) (\(index)).\(real)")
            index += 1
        }
        if (try? fileManager.copyItem(at: url, to: alt)) != nil { return alt }
        return nil
    }

    /// 取文件所在子目录（相对 App 文档目录，根目录返回空字符串）
    private func relativeFolder(of url: URL) -> String {
        relativeDir(url.deletingLastPathComponent())
    }

    /// 取文件相对 App 文档目录的完整路径
    private func relativePath(of url: URL) -> String {
        let rel = relativeDir(url)
        return rel.isEmpty ? url.lastPathComponent : rel
    }

    /// 取某个目录相对 App 文档目录的路径（根目录返回空字符串）
    /// 这里同时兼容 /var 与 /private/var 两种写法，否则子目录里的歌会被当成根目录的歌
    private func relativeDir(_ url: URL) -> String {
        let base = documentsURL.standardizedFileURL.pathComponents
        let target = url.standardizedFileURL.pathComponents

        if target.count >= base.count, Array(target.prefix(base.count)) == base {
            return target.dropFirst(base.count).joined(separator: "/")
        }

        var b = documentsURL.standardizedFileURL.path
        var t = url.standardizedFileURL.path
        if t.hasPrefix("/private/") { t = String(t.dropFirst("/private".count)) }
        if b.hasPrefix("/private/") { b = String(b.dropFirst("/private".count)) }

        guard t.hasPrefix(b) else { return "" }
        var rel = String(t.dropFirst(b.count))
        while rel.hasPrefix("/") { rel.removeFirst() }
        return rel
    }

    /// 取标题里第一段连续数字，用于「第0001节」这类按序号排序
    static func leadingNumber(_ text: String) -> Int? {
        var started = false
        var digits = ""
        for scalar in text.unicodeScalars {
            if CharacterSet.decimalDigits.contains(scalar) {
                digits.append(Character(scalar))
                started = true
            } else if started {
                break
            }
        }
        return digits.isEmpty ? nil : Int(digits)
    }

    // MARK: - 导入

    /// 导入失败的具体原因（给界面弹窗用）
    @Published var importDetail: String?

    /// 把外部选择的文件复制进 App 文档目录；folder 非空时直接复制进那个文件夹里
    /// 返回成功导入的数量
    @discardableResult
    func importFiles(_ urls: [URL], into folder: String = "", notify: Bool = true) -> Int {
        var ok = 0
        var failed = 0
        var skippedFolders = 0
        var firstFailedName: String? = nil
        var detailErrors: [String] = []

        let folderName = sanitizeFolderName(folder)
        let targetDir = folderName.isEmpty
            ? documentsURL
            : documentsURL.appendingPathComponent(folderName, isDirectory: true)

        if !folderName.isEmpty {
            try? fileManager.createDirectory(at: targetDir, withIntermediateDirectories: true)
            if !customFolders.contains(folderName) {
                customFolders.append(folderName)
                customFolders.sort { $0.localizedStandardCompare($1) == .orderedAscending }
                saveCustomFolders()
            }
        }

        for rawURL in urls {
            // 选中的是文件夹：不复制（里面可能几千项），交给扫描自动分类
            if (try? rawURL.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                skippedFolders += 1
                continue
            }

            let didAccess = rawURL.startAccessingSecurityScopedResource()
            defer { if didAccess { rawURL.stopAccessingSecurityScopedResource() } }

            let baseName = rawURL.deletingPathExtension().lastPathComponent
            let ext = rawURL.pathExtension.lowercased()

            var target = targetDir.appendingPathComponent(rawURL.lastPathComponent)
            var counter = 2
            while fileManager.fileExists(atPath: target.path) {
                let newName = ext.isEmpty
                    ? "\(baseName) \(counter)"
                    : "\(baseName) \(counter).\(ext)"
                target = targetDir.appendingPathComponent(newName)
                counter += 1
            }

            var copied = false
            var lastError = ""

            // 情况一：选中的就是 App 自己容器里的文件（文件选择器里进的就是这个目录）
            // 这种直接移动最稳，不经过任何跨容器权限
            if rawURL.isFileURL,
               rawURL.standardizedFileURL.path.hasPrefix(documentsURL.standardizedFileURL.path) {
                do {
                    try fileManager.moveItem(at: rawURL, to: target)
                    copied = true
                } catch {
                    lastError = error.localizedDescription
                }
            }

            // 情况二：系统文件协调器复制
            if !copied {
                copied = copyCoordinated(from: rawURL, to: target)
            }

            // 情况三：整段读出再写入
            if !copied {
                if let data = try? Data(contentsOf: rawURL), (try? data.write(to: target)) != nil {
                    copied = true
                }
            }

            // 情况四：分批流式读写（大文件也能走通）
            if !copied, let src = try? FileHandle(forReadingFrom: rawURL) {
                fileManager.createFile(atPath: target.path, contents: nil)
                if let dst = try? FileHandle(forWritingTo: target) {
                    var wrote = false
                    while let chunk = try? src.read(upToCount: 1 << 20), !chunk.isEmpty {
                        try? dst.write(contentsOf: chunk)
                        wrote = true
                    }
                    try? dst.close()
                    try? src.close()
                    if wrote { copied = true }
                }
            }

            guard copied else {
                failed += 1
                if firstFailedName == nil { firstFailedName = rawURL.lastPathComponent }
                detailErrors.append("\(rawURL.lastPathComponent)：\(lastError.isEmpty ? "系统拒绝读取这个文件" : lastError)")
                continue
            }

            // 没有扩展名、或者后缀是 .m3u8/.ts 的：读文件头判断真实格式，补正后缀
            let extNow = target.pathExtension.lowercased()
            if extNow.isEmpty || extNow == "m3u8" || extNow == "ts" {
                if let detected = detectAudioExtension(target), detected != extNow {
                    let newURL = target.deletingPathExtension().appendingPathExtension(detected)
                    try? fileManager.moveItem(at: target, to: newURL)
                }
            }

            ok += 1
        }

        refresh()

        importDetail = detailErrors.isEmpty ? nil : detailErrors.prefix(3).joined(separator: "\n")

        guard notify else { return ok }

        let whereText = folderName.isEmpty ? "" : "到「\(folderName)」"
        if ok > 0 {
            importMessage = failed > 0
                ? "已添加 \(ok) 首\(whereText)，\(failed) 首读取不了"
                : "已添加 \(ok) 首\(whereText)"
        } else if skippedFolders > 0 && failed == 0 {
            importMessage = "选中的是文件夹：不用导入，「文件」App 里放进去的歌 App 会自动分类，点「重新扫描本地文件」即可"
        } else if failed > 0 {
            importMessage = "导入失败：\(firstFailedName ?? "文件") 读取不了。可先把它复制到「文件」App 的「我的 iPhone／本地音乐」里，再点「重新扫描本地文件」"
        } else {
            importMessage = "没有选中文件"
        }
        return ok
    }

    /// 这个 URL 是不是就在 App 自己的文档目录里
    private func isInsideDocuments(_ url: URL) -> Bool {
        let base = documentsURL.standardizedFileURL.pathComponents
        let target = url.standardizedFileURL.pathComponents
        return target.count >= base.count && Array(target.prefix(base.count)) == base
    }

    /// 用系统文件协调器复制（文档选择器返回的文件必须这样读，否则经常被拒）
    private func copyCoordinated(from source: URL, to target: URL) -> Bool {
        var success = false
        let coordinator = NSFileCoordinator()
        var coordinationError: NSError?
        coordinator.coordinate(readingItemAt: source, options: [], error: &coordinationError) { readURL in
            do {
                if fileManager.fileExists(atPath: target.path) { try fileManager.removeItem(at: target) }
                try fileManager.copyItem(at: readURL, to: target)
                success = true
            } catch {
                print("coordinated copy 失败: \(error.localizedDescription)")
            }
        }
        if let coordinationError = coordinationError {
            print("文件协调失败: \(coordinationError.localizedDescription)")
        }
        return success
    }

    /// 读文件头判断音频类型（应对“第0001节”这类没有后缀的文件）
    private func detectAudioExtension(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 12), data.count >= 4 else { return nil }

        let bytes = [UInt8](data)
        // MP3: ID3 标签头 或 帧同步字 0xFFFx
        if bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 { return "mp3" }
        if bytes[0] == 0xFF, (bytes[1] & 0xE0) == 0xE0 { return "mp3" }

        let head = String(bytes: bytes[0..<4], encoding: .ascii) ?? ""
        if head == "RIFF" { return "wav" }
        if head == "FORM" { return "aiff" }
        if head == "fLaC" { return "flac" }
        if head == "caff" { return "caf" }
        if head == "OggS" { return "ogg" }

        if bytes.count >= 8 {
            let ftyp = String(bytes: bytes[4..<8], encoding: .ascii) ?? ""
            if ftyp == "ftyp" { return "m4a" }
        }
        return nil
    }

    // MARK: - 删除

    func delete(_ track: Track) {
        try? fileManager.removeItem(at: track.url)
        favorites.remove(track.id)
        assignments.removeValue(forKey: track.id)
        saveFavorites()
        saveAssignments()
        refresh()
    }

    /// v3.26 批量删除：多选后一次性删掉，返回实际删除的首数（纯新增，不影响单首删除）
    @discardableResult
    func deleteMany(_ tracks: [Track]) -> Int {
        guard !tracks.isEmpty else { return 0 }
        var count = 0
        for track in tracks {
            try? fileManager.removeItem(at: track.url)
            favorites.remove(track.id)
            assignments.removeValue(forKey: track.id)
            count += 1
        }
        saveFavorites()
        saveAssignments()
        refresh()
        return count
    }

    // MARK: - 文件夹（元数据分组，不依赖移动文件，绝不会失败）

    /// 新建文件夹，返回实际使用的名字（空字符串表示名字不合法）
    @discardableResult
    func createFolder(named name: String) -> String {
        let clean = sanitizeFolderName(name)
        guard !clean.isEmpty, clean != ".", clean != ".." else { return "" }

        if !customFolders.contains(clean) {
            customFolders.append(clean)
            customFolders.sort { $0.localizedStandardCompare($1) == .orderedAscending }
            saveCustomFolders()
        }

        // 顺手在磁盘上建一个同名空目录，这样「文件」App 里也能看到这层目录
        let dir = documentsURL.appendingPathComponent(clean, isDirectory: true)
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)

        // 立即更新界面，不重新扫描（快，马上就能看到）
        rebuildFolders()
        return clean
    }

    /// 把选中的歌归到一个文件夹，返回处理的数量。folder 为空表示移回未分组
    @discardableResult
    func moveTracks(_ tracks: [Track], to folder: String) -> Int {
        guard !tracks.isEmpty else { return 0 }
        let name = sanitizeFolderName(folder)

        for track in tracks {
            if name.isEmpty {
                assignments.removeValue(forKey: track.id)
            } else {
                assignments[track.id] = name
            }
        }

        if !name.isEmpty, !customFolders.contains(name) {
            customFolders.append(name)
            customFolders.sort { $0.localizedStandardCompare($1) == .orderedAscending }
            saveCustomFolders()
        }

        saveAssignments()
        rebuildFolders()

        // 归属变了，内存里的歌也要立刻跟着变（否则列表和播放记忆还按旧文件夹算）
        for index in self.tracks.indices {
            let assigned = assignments[self.tracks[index].id] ?? ""
            self.tracks[index].group = assigned.isEmpty ? self.tracks[index].folder : assigned
        }
        return tracks.count
    }

    /// 删除一个文件夹（只是去掉分组，歌本身还留在库里）
    func removeFolder(named name: String) {
        customFolders.removeAll { $0 == name }
        for (key, value) in assignments where value == name {
            assignments.removeValue(forKey: key)
        }
        saveCustomFolders()
        saveAssignments()
        rebuildFolders()

        for index in self.tracks.indices {
            let assigned = assignments[self.tracks[index].id] ?? ""
            self.tracks[index].group = assigned.isEmpty ? self.tracks[index].folder : assigned
        }
    }

    private func sanitizeFolderName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
            .replacingOccurrences(of: ":", with: "-")
    }

    func deleteAll() {
        for track in tracks {
            try? fileManager.removeItem(at: track.url)
        }
        favorites.removeAll()
        assignments.removeAll()
        saveFavorites()
        saveAssignments()
        refresh()
    }

    // MARK: - 持久化

    private func saveCustomFolders() {
        UserDefaults.standard.set(customFolders, forKey: customFoldersKey)
    }

    private func saveAssignments() {
        UserDefaults.standard.set(assignments, forKey: assignmentsKey)
    }

    private func saveDurations() {
        UserDefaults.standard.set(durationCache, forKey: durationCacheKey)
    }

    // MARK: - 收藏

    func isFavorite(_ track: Track) -> Bool {
        favorites.contains(track.id)
    }

    func toggleFavorite(_ track: Track) {
        if favorites.contains(track.id) {
            favorites.remove(track.id)
        } else {
            favorites.insert(track.id)
        }
        saveFavorites()
    }

    private func saveFavorites() {
        UserDefaults.standard.set(Array(favorites), forKey: favoritesKey)
    }

    // MARK: - 备份与恢复

    /// 备份时要带走的全部设置项（分组、进度、收藏、时长缓存都在里面）
    private static let backupKeys = [
        "favoriteTrackIDs", "customFolderNames", "trackFolderAssignments",
        "trackDurationCache", "customFolderOrder", "trackPositions",
        "folderPlaybackStates", "recentTracks",
        "lastTrackPath", "lastTrackTitle", "lastTrackPosition"
    ]

    /// 导出备份：在 Documents 里生成一个 json 文件，「文件」App 里能看到、能拷走
    @discardableResult
    func exportBackup() throws -> URL {
        var data: [String: Any] = [:]
        for key in Self.backupKeys {
            if let value = UserDefaults.standard.object(forKey: key) {
                data[key] = value
            }
        }
        let wrapper: [String: Any] = [
            "app": "糖敏飞音乐播放器",
            "backupVersion": 1,
            "createdAt": Date().timeIntervalSince1970,
            "data": data
        ]
        let json = try JSONSerialization.data(withJSONObject: wrapper, options: [.prettyPrinted, .sortedKeys])

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmm"
        let fileName = "糖敏飞备份-\(formatter.string(from: Date())).json"
        let url = documentsURL.appendingPathComponent(fileName)
        try json.write(to: url, options: .atomic)
        return url
    }

    /// 导入备份：校验后写回设置，再重新扫描，返回恢复了多少项
    @discardableResult
    func importBackup(from url: URL) throws -> Int {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }

        let json = try Data(contentsOf: url)
        let wrapper = try JSONSerialization.jsonObject(with: json) as? [String: Any]
        guard let data = wrapper?["data"] as? [String: Any] else {
            throw NSError(
                domain: "backup", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "这个文件不是糖敏飞播放器的备份"]
            )
        }

        var count = 0
        for (key, value) in data where Self.backupKeys.contains(key) {
            UserDefaults.standard.set(value, forKey: key)
            count += 1
        }

        // 内存里的字段也同步成备份里的内容
        if let saved = UserDefaults.standard.array(forKey: favoritesKey) as? [String] {
            favorites = Set(saved)
        }
        if let saved = UserDefaults.standard.array(forKey: customFoldersKey) as? [String] {
            customFolders = saved
        }
        if let saved = UserDefaults.standard.dictionary(forKey: assignmentsKey) as? [String: String] {
            assignments = saved
        }
        if let saved = UserDefaults.standard.dictionary(forKey: durationCacheKey) as? [String: Double] {
            durationCache = saved
        }
        if let saved = UserDefaults.standard.array(forKey: folderOrderKey) as? [String] {
            folderOrder = saved
        }

        refresh()
        return count
    }
}
import Foundation
import AVFoundation
import Combine

/// 管理本地音乐：扫描 App 沙盒 Documents 目录、导入文件、收藏、删除
@MainActor
final class MusicLibrary: ObservableObject {

    @Published private(set) var tracks: [Track] = []
    @Published private(set) var favorites: Set<String> = []
    /// 所有子文件夹（相对 App 文档目录，空字符串表示根目录）
    @Published private(set) var folders: [String] = []
    /// 导入结果提示（LibraryView 用它弹窗）
    @Published var importMessage: String?
    /// 诊断信息：Documents 里的实际文件情况（排查“文件放进去了却看不到”用）
    @Published var diagnostics: String = ""

    /// 常见音频扩展名（仅用于减少误扫，不作为硬性过滤条件）
    static let supportedExtensions: Set<String> = [
        "mp3", "m4a", "m4b", "aac", "wav", "aif", "aiff", "caf", "flac", "mp4", "ogg", "opus", "amr"
    ]

    private let fileManager = FileManager.default
    private let favoritesKey = "favoriteTrackIDs"

    var documentsURL: URL {
        fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    init() {
        if let saved = UserDefaults.standard.array(forKey: favoritesKey) as? [String] {
            favorites = Set(saved)
        }
        refresh()
    }

    // MARK: - 扫描

    func refresh() {
        var found: [Track] = []

        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .nameKey]
        guard let enumerator = fileManager.enumerator(
            at: documentsURL,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            tracks = []
            return
        }

        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else { continue }

            let fileName = url.lastPathComponent
            // 跳过明显的非音频文件：有扩展名但不在列表里
            let ext = url.pathExtension.lowercased()
            if !ext.isEmpty, !Self.supportedExtensions.contains(ext) { continue }
            // 跳过系统/隐藏辅助文件
            if fileName.hasPrefix("_") || fileName.hasPrefix(".") { continue }

            let base = url.deletingPathExtension().lastPathComponent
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

            // 时长拿不到就显示 0，不影响它出现在列表里
            let duration = (try? AVAudioPlayer(contentsOf: url))?.duration ?? 0

            found.append(Track(
                url: url,
                fileName: fileName,
                title: title,
                artist: artist,
                duration: duration,
                fileSize: Int64(values.fileSize ?? 0),
                folder: relativeFolder(of: url)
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

        // 诊断：Documents 里到底有哪些文件（不超过 6 个名字）
        let allNames = (try? fileManager.contentsOfDirectory(atPath: documentsURL.path)) ?? []
        let visibleNames = allNames.filter { !$0.hasPrefix(".") }
        var diag = "目录文件 \(visibleNames.count) 个｜已识别 \(found.count) 首"
        if !visibleNames.isEmpty {
            diag += "\n" + visibleNames.prefix(6).joined(separator: "、")
        }
        diagnostics = diag

        var folderSet = Set<String>()
        for track in found where !track.folder.isEmpty { folderSet.insert(track.folder) }

        // 空文件夹也要出现在分类条里（先建文件夹、之后再往里移歌的场景）
        if let dirEnum = fileManager.enumerator(
            at: documentsURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) {
            for case let dirURL as URL in dirEnum {
                let isDir = (try? dirURL.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                if isDir {
                    let rel = relativeDir(dirURL)
                    if !rel.isEmpty { folderSet.insert(rel) }
                }
            }
        }

        folders = folderSet.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// 某个文件夹里有几首歌（folder 为空表示根目录）
    func songCount(in folder: String) -> Int {
        let name = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        return tracks.filter { $0.folder == name }.count
    }

    /// 取文件所在子目录（相对 App 文档目录，根目录返回空字符串）
    private func relativeFolder(of url: URL) -> String {
        relativeDir(url.deletingLastPathComponent())
    }

    /// 取某个目录相对 App 文档目录的路径（根目录返回空字符串）
    private func relativeDir(_ url: URL) -> String {
        let dir = url.path
        let base = documentsURL.path
        guard dir.hasPrefix(base) else { return "" }
        var rel = String(dir.dropFirst(base.count))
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

    /// 把外部选择的文件复制进 App 的 Documents 目录（不看扩展名，一律接收）
    func importFiles(_ urls: [URL]) {
        var ok = 0
        var failed = 0

        for url in urls {
            let didAccess = url.startAccessingSecurityScopedResource()
            defer { if didAccess { url.stopAccessingSecurityScopedResource() } }

            do {
                let baseName = url.deletingPathExtension().lastPathComponent
                let ext = url.pathExtension.lowercased()

                var target = documentsURL.appendingPathComponent(url.lastPathComponent)
                var counter = 2
                while fileManager.fileExists(atPath: target.path) {
                    let newName = ext.isEmpty
                        ? "\(baseName) \(counter)"
                        : "\(baseName) \(counter).\(ext)"
                    target = documentsURL.appendingPathComponent(newName)
                    counter += 1
                }

                try fileManager.copyItem(at: url, to: target)

                // 没有扩展名的文件：读文件头判断真实格式，补上后缀，方便系统识别
                if target.pathExtension.isEmpty, let detected = detectAudioExtension(target) {
                    let newURL = target.deletingPathExtension().appendingPathExtension(detected)
                    try? fileManager.moveItem(at: target, to: newURL)
                }

                ok += 1
            } catch {
                failed += 1
                print("导入失败 \(url.lastPathComponent): \(error.localizedDescription)")
            }
        }

        refresh()

        if ok > 0 && failed == 0 {
            importMessage = "已导入 \(ok) 首音乐"
        } else if ok > 0 && failed > 0 {
            importMessage = "成功 \(ok) 首，失败 \(failed) 首（文件可能被系统加密或读取受限）"
        } else if failed > 0 {
            importMessage = "导入失败：\(failed) 个文件读取不了，试着先把它们存到「文件」App 再导入"
        } else {
            importMessage = "没有选中文件"
        }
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
        saveFavorites()
        refresh()
    }

    /// 把选中的歌移动到一个（新的或已有的）文件夹里，返回成功处理的数目
    @discardableResult
    func moveTracks(_ tracks: [Track], to folder: String) -> Int {
        let name = sanitizeFolderName(folder)
        let targetDir = name.isEmpty ? documentsURL : documentsURL.appendingPathComponent(name, isDirectory: true)
        try? fileManager.createDirectory(at: targetDir, withIntermediateDirectories: true)

        var moved = 0
        for track in tracks {
            if track.url.deletingLastPathComponent().standardizedFileURL == targetDir.standardizedFileURL {
                moved += 1
                continue
            }

            var dest = targetDir.appendingPathComponent(track.url.lastPathComponent)
            var index = 2
            while fileManager.fileExists(atPath: dest.path) {
                let base = (track.url.lastPathComponent as NSString).deletingPathExtension
                let ext = track.url.pathExtension
                let extra = " (\(index))"
                dest = targetDir.appendingPathComponent(ext.isEmpty ? base + extra : "\(base)\(extra).\(ext)")
                index += 1
            }

            do {
                try fileManager.moveItem(at: track.url, to: dest)
                moved += 1
            } catch {
                // 个别文件直接 move 失败时，退回“复制 + 删原文件”
                if (try? fileManager.copyItem(at: track.url, to: dest)) != nil {
                    try? fileManager.removeItem(at: track.url)
                    moved += 1
                }
            }
        }

        refresh()
        return moved
    }

    /// 新建一个文件夹（可以是空的），返回实际使用的目录名
    @discardableResult
    func createFolder(named name: String) -> String {
        let clean = sanitizeFolderName(name)
        guard !clean.isEmpty, clean != "." , clean != ".." else { return "" }
        let dir = documentsURL.appendingPathComponent(clean, isDirectory: true)
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        refresh()
        return clean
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
        saveFavorites()
        refresh()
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
}

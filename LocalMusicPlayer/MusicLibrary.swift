import Foundation
import AVFoundation
import Combine

/// 管理本地音乐：扫描 App 沙盒 Documents 目录、导入文件、收藏、删除
@MainActor
final class MusicLibrary: ObservableObject {

    @Published private(set) var tracks: [Track] = []
    @Published private(set) var favorites: Set<String> = []

    /// 支持导入的扩展名（AVAudioPlayer / AVFoundation 可解码的常见格式）
    static let supportedExtensions: Set<String> = [
        "mp3", "m4a", "m4b", "aac", "wav", "aif", "aiff", "caf", "flac", "mp4"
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
            let ext = url.pathExtension.lowercased()
            guard Self.supportedExtensions.contains(ext) else { continue }
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else { continue }

            let fileName = url.lastPathComponent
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

            var duration: Double = 0
            if let player = try? AVAudioPlayer(contentsOf: url) {
                duration = player.duration
            }

            found.append(Track(
                url: url,
                fileName: fileName,
                title: title,
                artist: artist,
                duration: duration,
                fileSize: Int64(values.fileSize ?? 0)
            ))
        }

        found.sort { lhs, rhs in
            lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
        tracks = found
    }

    // MARK: - 导入

    /// 把外部选择的文件复制进 App 的 Documents 目录
    func importFiles(_ urls: [URL]) {
        for url in urls {
            let ext = url.pathExtension.lowercased()
            guard Self.supportedExtensions.contains(ext) else { continue }

            let didAccess = url.startAccessingSecurityScopedResource()
            defer { if didAccess { url.stopAccessingSecurityScopedResource() } }

            do {
                var target = documentsURL.appendingPathComponent(url.lastPathComponent)
                var counter = 2
                let baseName = url.deletingPathExtension().lastPathComponent
                while fileManager.fileExists(atPath: target.path) {
                    target = documentsURL
                        .appendingPathComponent("\(baseName) \(counter)")
                        .appendingPathExtension(ext)
                    counter += 1
                }
                try fileManager.copyItem(at: url, to: target)
            } catch {
                print("导入失败 \(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        refresh()
    }

    // MARK: - 删除

    func delete(_ track: Track) {
        try? fileManager.removeItem(at: track.url)
        favorites.remove(track.id)
        saveFavorites()
        refresh()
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

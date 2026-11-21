import Foundation
/// 一首本地歌曲
struct Track: Identifiable, Hashable {
    let url: URL
    let fileName: String
    /// 相对 App 文档目录的路径（根目录下的歌就是文件名，子目录是 “文件夹/文件名”）
    var relPath: String = ""
    var title: String
    var artist: String?
    var duration: Double
    var fileSize: Int64
    /// 文件实际所在子文件夹（相对 App 文档目录，根目录为空字符串）
    var folder: String = ""
    /// 归属的文件夹（用户手动分组优先，其次看文件实际目录；根目录为空字符串）
    var group: String = ""

    /// 唯一标识：用相对路径，避免不同文件夹里同名文件互相顶掉
    var id: String { relPath.isEmpty ? fileName : relPath }

    /// 同名 .lrc 歌词文件
    var lyricsURL: URL? {
        let lrc = url.deletingPathExtension().appendingPathExtension("lrc")
        if FileManager.default.fileExists(atPath: lrc.path) { return lrc }
        let lrcAlt = url.deletingPathExtension().appendingPathExtension("LRC")
        if FileManager.default.fileExists(atPath: lrcAlt.path) { return lrcAlt }
        return nil
    }

    /// “3:42” 这种格式
    var durationText: String {
        guard duration.isFinite, duration > 0 else { return "--:--" }
        let total = Int(duration.rounded())
        let minutes = total / 60
        let seconds = total % 60
        if minutes >= 60 {
            let hours = minutes / 60
            return String(format: "%d:%02d:%02d", hours, minutes % 60, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }

    var sizeText: String {
        let mb = Double(fileSize) / 1_048_576
        if mb >= 1 {
            return String(format: "%.1f MB", mb)
        }
        return String(format: "%.0f KB", Double(fileSize) / 1024)
    }

    static func == (lhs: Track, rhs: Track) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}
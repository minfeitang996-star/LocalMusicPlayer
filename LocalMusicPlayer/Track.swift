import Foundation

/// 一首本地歌曲
struct Track: Identifiable, Hashable {
    /// 用文件名作为唯一标识
    var id: String { fileName }

    let url: URL
    let fileName: String
    var title: String
    var artist: String?
    var duration: Double
    var fileSize: Int64
    /// 所在子文件夹（相对 App 文档目录，根目录为空字符串）
    var folder: String = ""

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
        lhs.fileName == rhs.fileName
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(fileName)
    }
}

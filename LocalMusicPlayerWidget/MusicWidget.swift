import WidgetKit
import SwiftUI

/// 主 App 与小组件约定的共享域（App Group 权限由 ldid 伪签名注入）
private let widgetGroupID = "group.com.localmusicplayer.app"

struct MusicEntry: TimelineEntry {
    let date: Date
    let title: String
    let subtitle: String
    let position: Double
    let duration: Double
    let playing: Bool
    let hasData: Bool
}

struct MusicProvider: TimelineProvider {
    func placeholder(in context: Context) -> MusicEntry {
        MusicEntry(date: Date(), title: "当前正在听的集名", subtitle: "听到 12:34",
                   position: 754, duration: 2700, playing: true, hasData: true)
    }

    func getSnapshot(in context: Context, completion: @escaping (MusicEntry) -> Void) {
        completion(currentEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<MusicEntry>) -> Void) {
        // 每 2 分钟要一条新记录，系统按预算调度，实际刷新频率可能更低
        let entry = currentEntry()
        completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(120))))
    }

    private func currentEntry() -> MusicEntry {
        let defaults = UserDefaults(suiteName: widgetGroupID)
        let title = defaults?.string(forKey: "widgetTitle") ?? ""

        guard !title.isEmpty else {
            return MusicEntry(date: Date(), title: "糖敏飞音乐播放器", subtitle: "点一下继续听",
                              position: 0, duration: 0, playing: false, hasData: false)
        }

        let subtitle = defaults?.string(forKey: "widgetSubtitle") ?? ""
        let position = defaults?.double(forKey: "widgetPosition") ?? 0
        let duration = defaults?.double(forKey: "widgetDuration") ?? 0
        let playing = defaults?.bool(forKey: "widgetPlaying") ?? false
        return MusicEntry(date: Date(), title: title, subtitle: subtitle,
                          position: position, duration: duration, playing: playing, hasData: true)
    }

    static func timeText(_ seconds: Double) -> String {
        let total = Int(max(0, seconds).rounded())
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
        }
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

struct MusicWidgetEntryView: View {
    var entry: MusicEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                ZStack {
                    Circle()
                        .fill(Color.white.opacity(0.18))
                        .frame(width: 30, height: 30)
                    Image(systemName: entry.playing ? "waveform" : "music.note")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                }
                Text("糖敏飞")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.8))
                Spacer(minLength: 0)
                if entry.hasData {
                    Text(entry.playing ? "播放中" : "已暂停")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(0.7))
                }
            }

            Spacer(minLength: 0)

            Text(entry.title)
                .font(.system(size: family == .systemSmall ? 14 : 17, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .minimumScaleFactor(0.65)

            if entry.hasData && entry.duration > 0 {
                ProgressView(value: min(entry.position, entry.duration),
                             total: max(1, entry.duration))
                    .tint(.pink)
                    .scaleEffect(y: 1.4)

                HStack {
                    Text(MusicProvider.timeText(entry.position))
                    Spacer()
                    Text(MusicProvider.timeText(entry.duration))
                }
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.72))
            } else {
                Text(entry.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
            }

            if family != .systemSmall {
                HStack(spacing: 5) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 10, weight: .bold))
                    Text("继续收听")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.white.opacity(0.20)))
            }
        }
        .padding(14)
        .widgetURL(URL(string: "tangminfei://resume"))
        .containerBackground(for: .widget) {
            LinearGradient(
                colors: [
                    Color(red: 0.22, green: 0.12, blue: 0.46),
                    Color(red: 0.42, green: 0.14, blue: 0.46)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }
}

@main
struct MusicWidgetBundle: WidgetBundle {
    var body: some Widget {
        MusicWidget()
    }
}

struct MusicWidget: Widget {
    let kind = "MusicWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: MusicProvider()) { entry in
            MusicWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("糖敏飞音乐")
        .description("显示当前集和收听进度，点一下直接续听。")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

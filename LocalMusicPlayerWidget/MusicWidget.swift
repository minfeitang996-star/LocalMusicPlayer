import WidgetKit
import SwiftUI

/// 主 App 与小组件约定的共享域（TrollStore 伪签名下可能读不到，读不到就显示默认文案）
private let widgetGroupID = "group.com.localmusicplayer.app"

struct MusicEntry: TimelineEntry {
    let date: Date
    let title: String
    let subtitle: String
}

struct MusicProvider: TimelineProvider {
    func placeholder(in context: Context) -> MusicEntry {
        MusicEntry(date: Date(), title: "糖敏飞音乐播放器", subtitle: "点一下继续听")
    }

    func getSnapshot(in context: Context, completion: @escaping (MusicEntry) -> Void) {
        completion(currentEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<MusicEntry>) -> Void) {
        let entry = currentEntry()
        completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(900))))
    }

    private func currentEntry() -> MusicEntry {
        let defaults = UserDefaults(suiteName: widgetGroupID)
        let title = defaults?.string(forKey: "widgetTitle") ?? "糖敏飞音乐播放器"
        let subtitle = defaults?.string(forKey: "widgetSubtitle") ?? "点一下继续听"
        return MusicEntry(date: Date(), title: title, subtitle: subtitle)
    }
}

struct MusicWidgetEntryView: View {
    var entry: MusicEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        ZStack {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    ZStack {
                        Circle()
                            .fill(Color.white.opacity(0.18))
                            .frame(width: 32, height: 32)
                        Image(systemName: "music.note")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    Text("糖敏飞")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.8))
                    Spacer(minLength: 0)
                }

                Spacer(minLength: 0)

                Text(entry.title)
                    .font(.system(size: family == .systemSmall ? 15 : 19, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)

                Text(entry.subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)

                if family != .systemSmall {
                    HStack(spacing: 5) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 10, weight: .bold))
                        Text("打开播放器")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.white.opacity(0.20)))
                }
            }
            .padding(14)
        }
        .widgetURL(URL(string: "tangminfei://open"))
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
        .description("点一下回到播放器，接着上次听到的地方继续。")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

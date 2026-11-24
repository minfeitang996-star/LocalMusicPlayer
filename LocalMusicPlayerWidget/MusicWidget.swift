import WidgetKit
import SwiftUI
import ActivityKit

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
        NowPlayingLiveActivity()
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

// MARK: - 灵动岛 / 锁屏实时活动

struct NowPlayingAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var title: String
        var subtitle: String
        var isPlaying: Bool
        var isRadio: Bool
        var position: Double
        var duration: Double
        var anchor: Date
    }
    var kind: String
}

struct NowPlayingProgressView: View {
    let state: NowPlayingAttributes.ContentState

    private var start: Date { state.anchor.addingTimeInterval(-state.position) }
    private var end: Date { start.addingTimeInterval(max(1, state.duration)) }

    var body: some View {
        if state.isPlaying {
            ProgressView(timerInterval: start...end, countsDown: false)
                .tint(.pink)
                .labelsHidden()
        } else {
            ProgressView(value: min(max(0, state.position), max(1, state.duration)),
                         total: max(1, state.duration))
                .tint(.pink)
                .labelsHidden()
        }
    }
}

struct NowPlayingLockScreenView: View {
    let state: NowPlayingAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(LinearGradient(colors: [Color(red: 0.24, green: 0.13, blue: 0.50),
                                                      Color(red: 0.48, green: 0.16, blue: 0.46)],
                                             startPoint: .topLeading,
                                             endPoint: .bottomTrailing))
                        .frame(width: 38, height: 38)
                    Image(systemName: state.isRadio ? "dot.radiowaves.left.and.right" : "music.note")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(state.title)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                    Text(state.subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.65))
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(.white.opacity(0.7))
            }

            if !state.isRadio, state.duration > 0 {
                NowPlayingProgressView(state: state)
            }
        }
        .padding(14)
        .widgetURL(URL(string: "tangminfei://play"))
    }
}

struct NowPlayingLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: NowPlayingAttributes.self) { context in
            NowPlayingLockScreenView(state: context.state)
                .activityBackgroundTint(Color(red: 0.09, green: 0.09, blue: 0.13))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: context.state.isRadio ? "dot.radiowaves.left.and.right" : "music.note")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(context.state.isPlaying ? Color.pink : Color.white.opacity(0.6))
                        .padding(.leading, 6)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.state.isRadio ? "直播" : MusicProvider.timeText(context.state.position))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.75))
                        .padding(.trailing, 6)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(context.state.title)
                            .font(.system(size: 15, weight: .semibold))
                            .lineLimit(1)
                        Text(context.state.subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.62))
                            .lineLimit(1)
                        if !context.state.isRadio, context.state.duration > 0 {
                            NowPlayingProgressView(state: context.state)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 6)
                }
            } compactLeading: {
                Image(systemName: context.state.isRadio ? "dot.radiowaves.left.and.right" : "music.note")
                    .foregroundStyle(context.state.isPlaying ? Color.pink : Color.white)
            } compactTrailing: {
                Image(systemName: context.state.isPlaying ? "waveform" : "pause.fill")
                    .foregroundStyle(.white.opacity(0.85))
            } minimal: {
                Image(systemName: context.state.isRadio ? "dot.radiowaves.left.and.right" : "music.note")
                    .foregroundStyle(.pink)
            }
            .keylineTint(.pink)
            .widgetURL(URL(string: "tangminfei://play"))
        }
    }
}

import SwiftUI
import UIKit

// MARK: - 配色

// MARK: - 主题

enum PlayerTheme: String, CaseIterable, Identifiable {
    case midnight, ocean, sunset, forest, graphite, sakura

    var id: String { rawValue }

    var name: String {
        switch self {
        case .midnight: return "午夜紫"
        case .ocean:    return "深海蓝"
        case .sunset:   return "落日橙"
        case .forest:   return "森野绿"
        case .graphite: return "石墨灰"
        case .sakura:   return "樱花粉"
        }
    }

    var accent: Color {
        switch self {
        case .midnight: return Color(red: 0.66, green: 0.46, blue: 1.00)
        case .ocean:    return Color(red: 0.36, green: 0.72, blue: 1.00)
        case .sunset:   return Color(red: 1.00, green: 0.58, blue: 0.32)
        case .forest:   return Color(red: 0.36, green: 0.88, blue: 0.64)
        case .graphite: return Color(red: 0.88, green: 0.90, blue: 0.94)
        case .sakura:   return Color(red: 1.00, green: 0.60, blue: 0.78)
        }
    }

    var glow: Color {
        switch self {
        case .midnight: return Color(red: 0.40, green: 0.22, blue: 0.82)
        case .ocean:    return Color(red: 0.08, green: 0.40, blue: 0.86)
        case .sunset:   return Color(red: 0.88, green: 0.34, blue: 0.16)
        case .forest:   return Color(red: 0.10, green: 0.55, blue: 0.36)
        case .graphite: return Color(red: 0.34, green: 0.35, blue: 0.40)
        case .sakura:   return Color(red: 0.86, green: 0.26, blue: 0.56)
        }
    }

    var bgColors: [Color] {
        switch self {
        case .midnight: return [Color(red: 0.10, green: 0.07, blue: 0.17), Color(red: 0.03, green: 0.02, blue: 0.06)]
        case .ocean:    return [Color(red: 0.05, green: 0.10, blue: 0.17), Color(red: 0.02, green: 0.03, blue: 0.07)]
        case .sunset:   return [Color(red: 0.15, green: 0.07, blue: 0.06), Color(red: 0.05, green: 0.02, blue: 0.03)]
        case .forest:   return [Color(red: 0.05, green: 0.13, blue: 0.11), Color(red: 0.02, green: 0.04, blue: 0.04)]
        case .graphite: return [Color(red: 0.11, green: 0.11, blue: 0.12), Color(red: 0.04, green: 0.04, blue: 0.05)]
        case .sakura:   return [Color(red: 0.15, green: 0.07, blue: 0.12), Color(red: 0.05, green: 0.02, blue: 0.05)]
        }
    }

    var background: LinearGradient {
        LinearGradient(colors: bgColors, startPoint: .top, endPoint: .bottom)
    }

    var coverGradient: LinearGradient {
        switch self {
        case .midnight:
            return LinearGradient(colors: [Color(red: 0.46, green: 0.30, blue: 0.96),
                                           Color(red: 0.74, green: 0.30, blue: 0.86),
                                           Color(red: 0.20, green: 0.08, blue: 0.36)],
                                  startPoint: .topLeading, endPoint: .bottomTrailing)
        case .ocean:
            return LinearGradient(colors: [Color(red: 0.22, green: 0.62, blue: 0.98),
                                           Color(red: 0.16, green: 0.82, blue: 0.86),
                                           Color(red: 0.05, green: 0.18, blue: 0.42)],
                                  startPoint: .topLeading, endPoint: .bottomTrailing)
        case .sunset:
            return LinearGradient(colors: [Color(red: 1.00, green: 0.62, blue: 0.26),
                                           Color(red: 0.94, green: 0.30, blue: 0.36),
                                           Color(red: 0.34, green: 0.08, blue: 0.18)],
                                  startPoint: .topLeading, endPoint: .bottomTrailing)
        case .forest:
            return LinearGradient(colors: [Color(red: 0.26, green: 0.78, blue: 0.52),
                                           Color(red: 0.16, green: 0.66, blue: 0.64),
                                           Color(red: 0.05, green: 0.22, blue: 0.18)],
                                  startPoint: .topLeading, endPoint: .bottomTrailing)
        case .graphite:
            return LinearGradient(colors: [Color(red: 0.55, green: 0.56, blue: 0.60),
                                           Color(red: 0.32, green: 0.33, blue: 0.37),
                                           Color(red: 0.12, green: 0.12, blue: 0.14)],
                                  startPoint: .topLeading, endPoint: .bottomTrailing)
        case .sakura:
            return LinearGradient(colors: [Color(red: 1.00, green: 0.62, blue: 0.78),
                                           Color(red: 0.80, green: 0.40, blue: 0.92),
                                           Color(red: 0.30, green: 0.10, blue: 0.28)],
                                  startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
}

enum ThemeStore {
    static let key = "playerThemeRaw"
    /// 内存缓存：列表每行都要取主题色，不能每次都读 UserDefaults
    private static var cached: PlayerTheme?

    static var current: PlayerTheme {
        if let cached { return cached }
        let theme = PlayerTheme(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .midnight
        cached = theme
        return theme
    }

    static func set(_ theme: PlayerTheme) {
        cached = theme
        UserDefaults.standard.set(theme.rawValue, forKey: key)
        NotificationCenter.default.post(name: .playerThemeChanged, object: nil)
    }
}

extension Notification.Name {
    static let playerThemeChanged = Notification.Name("playerThemeChanged")
}

enum AppTheme {
    static var accent: Color { ThemeStore.current.accent }
    static var background: LinearGradient { ThemeStore.current.background }
    static var coverGradient: LinearGradient { ThemeStore.current.coverGradient }
}

// MARK: - 播放页

struct PlayerView: View {
    @EnvironmentObject private var engine: AudioEngine
    @EnvironmentObject private var progress: PlaybackProgress
    @Environment(\.dismiss) private var dismiss

    @State private var dragValue: Double?
    @State private var lyrics: [LyricLine] = []
    @State private var activeIndex = 0
    @State private var showEQ = false
    @State private var showThemePicker = false
    @State private var theme: PlayerTheme = ThemeStore.current
    @State private var spinOffset: Double = 0
    @State private var spinStart: Date = Date()

    private enum PanelKind { case sleep, rate, ab }
    @State private var activePanel: PanelKind?

    private let spinSpeed: Double = 18   // 每秒转多少度，20 秒一圈

    var body: some View {
        ZStack {
            theme.background
                .ignoresSafeArea()

            RadialGradient(
                colors: [theme.glow.opacity(0.32), Color.clear],
                center: .top,
                startRadius: 40,
                endRadius: 760
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                header

                cover
                    .padding(.top, 24)

                VStack(spacing: 6) {
                    Text(engine.current?.title ?? "未在播放")
                        .font(.system(size: 23, weight: .bold))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                    Text(engine.current?.artist ?? "本地音乐")
                        .font(.system(size: 15))
                        .foregroundStyle(.white.opacity(0.6))
                }
                .padding(.top, 18)
                .padding(.horizontal, 24)

                lyricsSection
                    .padding(.top, 12)
                    .padding(.horizontal, 26)

                progressArea
                    .padding(.top, 16)
                    .padding(.horizontal, 28)

                controls
                    .padding(.top, 18)

                extraControls
                    .padding(.top, 26)

                Spacer(minLength: 12)
            }
            .padding(.horizontal, 12)

            if let panel = activePanel {
                panelView(kind: panel)
                    .zIndex(3)
            }
        }
        .onAppear {
            loadLyrics()
            updateActiveLine()
        }
        .onChange(of: engine.current) { _ in loadLyrics() }
        .onChange(of: progress.elapsed) { _ in updateActiveLine() }
        .onChange(of: engine.isPlaying) { playing in
            // 唱片旋转：播放时开始计时，暂停时把已经转过的角度存下来冻住
            if playing {
                spinStart = Date()
            } else {
                spinOffset = (spinOffset + Date().timeIntervalSince(spinStart) * spinSpeed)
                    .truncatingRemainder(dividingBy: 360)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .playerThemeChanged)) { _ in
            theme = ThemeStore.current
        }
        .sheet(isPresented: $showEQ) {
            EqualizerView()
                .environmentObject(engine)
        }
        .sheet(isPresented: $showThemePicker) {
            ThemePickerView()
        }
        .alert("提示", isPresented: Binding(
            get: { engine.sleepNotice != nil },
            set: { newValue in if !newValue { engine.sleepNotice = nil } }
        )) {
            Button("好", role: .cancel) { engine.sleepNotice = nil }
        } message: {
            Text(engine.sleepNotice ?? "")
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    // MARK: 子视图

    private var header: some View {
        HStack {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: 38, height: 38)
                    .background(Color.white.opacity(0.08), in: Circle())
            }
            .tint(.white.opacity(0.85))

            Spacer()

            Text("正在播放")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white.opacity(0.55))

            Spacer()

            HStack(spacing: 8) {
                themeButton
                sleepButton
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 12)
    }

    // MARK: 歌词

    private var lyricsSection: some View {
        Group {
            if lyrics.isEmpty {
                Text(emptyLyricsText)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.32))
                    .multilineTextAlignment(.center)
                    .frame(height: 84)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: 9) {
                            ForEach(Array(lyrics.enumerated()), id: \.offset) { index, line in
                                Text(line.text.isEmpty ? " " : line.text)
                                    .font(.system(size: index == activeIndex ? 17 : 14,
                                                  weight: index == activeIndex ? .semibold : .regular))
                                    .foregroundStyle(index == activeIndex ? Color.white : Color.white.opacity(0.42))
                                    .frame(maxWidth: .infinity, alignment: .center)
                                    .id(index)
                            }
                        }
                        .padding(.vertical, 10)
                    }
                    .onChange(of: activeIndex) { newValue in
                        withAnimation(.easeInOut(duration: 0.25)) {
                            proxy.scrollTo(max(0, newValue), anchor: .center)
                        }
                    }
                }
                .frame(height: 84)
                .mask(
                    LinearGradient(colors: [.clear, .black, .black, .clear],
                                   startPoint: .top, endPoint: .bottom)
                )
            }
        }
    }

    private var emptyLyricsText: String {
        if let track = engine.current, track.lyricsURL == nil {
            return "没有歌词 · 把同名 .lrc 文件放到歌曲同一文件夹即可显示"
        }
        return "没有歌词"
    }

    private func loadLyrics() {
        guard let track = engine.current,
              let url = track.lyricsURL,
              let content = try? String(contentsOf: url, encoding: .utf8) else {
            lyrics = []
            activeIndex = 0
            return
        }
        lyrics = Self.parseLRC(content)
        activeIndex = 0
    }

    private func updateActiveLine() {
        guard !lyrics.isEmpty else { return }
        let index = lyrics.lastIndex(where: { $0.time <= progress.elapsed + 0.05 }) ?? 0
        if index != activeIndex { activeIndex = index }
    }

    static func parseLRC(_ content: String) -> [LyricLine] {
        var result: [LyricLine] = []
        for rawLine in content.components(separatedBy: .newlines) {
            var times: [Double] = []
            var cursor = rawLine.startIndex
            while cursor < rawLine.endIndex, rawLine[cursor] == "[" {
                guard let close = rawLine[cursor...].firstIndex(of: "]") else { break }
                let tag = String(rawLine[rawLine.index(after: cursor)..<close])
                if let t = parseLRCTime(tag) { times.append(t) }
                cursor = rawLine.index(after: close)
            }
            let text = String(rawLine[cursor...]).trimmingCharacters(in: .whitespaces)
            for t in times {
                result.append(LyricLine(time: t, text: text))
            }
        }
        return result.sorted { $0.time < $1.time }
    }

    static func parseLRCTime(_ tag: String) -> Double? {
        let parts = tag.split(separator: ":")
        guard parts.count == 2, let minute = Double(parts[0]) else { return nil }
        let seconds = String(parts[1]).replacingOccurrences(of: ",", with: ".")
        guard let second = Double(seconds) else { return nil }
        return minute * 60 + second
    }

    /// 右上角主题按钮
    private var themeButton: some View {
        Button {
            showThemePicker = true
        } label: {
            Image(systemName: "paintpalette")
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 44, height: 38)
                .background(Color.white.opacity(0.08), in: Capsule())
        }
        .tint(theme.accent)
    }

    /// 右上角定时关闭按钮（点开页面内弹层，不用系统 Menu，避免布局抖动）
    private var sleepButton: some View {
        Button {
            activePanel = .sleep
        } label: {
            VStack(spacing: 1) {
                Image(systemName: engine.sleepRemaining > 0 ? "timer" : "moon.zzz")
                    .font(.system(size: 16, weight: .semibold))
                if engine.sleepRemaining > 0 {
                    Text(engine.sleepRemainingText)
                        .font(.system(size: 9, weight: .semibold))
                }
            }
            .frame(width: 44, height: 38)
            .background(
                Color.white.opacity(engine.sleepRemaining > 0 ? 0.18 : 0.08),
                in: Capsule()
            )
        }
        .buttonStyle(.plain)
        .tint(.white.opacity(0.85))
    }

    private var coverArt: some View {
        Group {
            if let artwork = engine.artwork {
                Image(uiImage: artwork)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    theme.coverGradient

                    RadialGradient(
                        colors: [Color.white.opacity(0.35), Color.clear],
                        center: .topLeading,
                        startRadius: 6,
                        endRadius: 230
                    )

                    Image(systemName: engine.isPlaying ? "waveform" : "music.note")
                        .font(.system(size: 66, weight: .light))
                        .foregroundStyle(.white.opacity(0.95))
                        .shadow(color: .black.opacity(0.25), radius: 10, y: 5)
                }
            }
        }
        .frame(width: 196, height: 196)
        .clipShape(Circle())
    }

    private var cover: some View {
        ZStack {
            // 背后光晕
            Circle()
                .fill(theme.coverGradient)
                .frame(width: 214, height: 214)
                .blur(radius: 38)
                .opacity(0.62)

            // 唱片：播放时旋转，暂停时冻在当前角度
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !engine.isPlaying)) { context in
                ZStack {
                    Circle()
                        .fill(Color(red: 0.05, green: 0.05, blue: 0.07))
                        .frame(width: 244, height: 244)

                    ForEach(0..<6, id: \.self) { i in
                        Circle()
                            .stroke(Color.white.opacity(0.055), lineWidth: 1)
                            .frame(width: 236 - CGFloat(i) * 8, height: 236 - CGFloat(i) * 8)
                    }

                    coverArt

                    Circle()
                        .fill(Color.black.opacity(0.55))
                        .frame(width: 36, height: 36)
                    Circle()
                        .fill(Color.white.opacity(0.15))
                        .frame(width: 11, height: 11)
                }
                .rotationEffect(.degrees(spinAngle(at: context.date)))
            }
            .frame(width: 244, height: 244)
            .overlay {
                Circle()
                    .stroke(
                        LinearGradient(
                            colors: [Color.white.opacity(0.30), Color.white.opacity(0.04)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
                    .frame(width: 244, height: 244)
            }
            .shadow(color: theme.glow.opacity(0.55), radius: 30, x: 0, y: 18)
            .shadow(color: Color.black.opacity(0.55), radius: 14, x: 0, y: 6)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 20)
                    .onEnded { value in
                        if value.translation.width < -50 {
                            engine.next()
                        } else if value.translation.width > 50 {
                            engine.previous()
                        }
                    }
            )
        }
    }

    private func spinAngle(at date: Date) -> Double {
        let base = engine.isPlaying
            ? spinOffset + date.timeIntervalSince(spinStart) * spinSpeed
            : spinOffset
        return base.truncatingRemainder(dividingBy: 360)
    }

    // MARK: 页面内弹层（替代系统 Menu，避免弹出时整页布局抖动）

    private func panelView(kind: PanelKind) -> some View {
        ZStack {
            Color.black.opacity(0.42)
                .ignoresSafeArea()
                .onTapGesture { dismissPanel() }

            VStack(spacing: 0) {
                Text(panelTitle(kind))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.5))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18)
                    .padding(.top, 14)
                    .padding(.bottom, 8)

                panelRows(kind)
                    .padding(.bottom, 8)
            }
            .frame(width: 300)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color(red: 0.11, green: 0.11, blue: 0.14))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(Color.white.opacity(0.10), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.55), radius: 26, x: 0, y: 14)
        }
    }

    private func panelTitle(_ kind: PanelKind) -> String {
        switch kind {
        case .sleep: return "定时关闭"
        case .rate: return "播放速度"
        case .ab: return "A-B 段落循环"
        }
    }

    @ViewBuilder
    private func panelRows(_ kind: PanelKind) -> some View {
        switch kind {
        case .sleep:
            VStack(spacing: 0) {
                ForEach([15, 30, 45, 60, 90], id: \.self) { minutes in
                    panelRow("\(minutes) 分钟后停") {
                        engine.setSleepTimer(minutes: minutes)
                        dismissPanel()
                    }
                }
                panelRow(engine.stopAfterCurrent ? "取消「播完这首就停」" : "播完这首就停",
                         selected: engine.stopAfterCurrent) {
                    engine.stopAfterCurrent.toggle()
                    dismissPanel()
                }
                if engine.sleepRemaining > 0 {
                    panelRow("取消定时（剩 \(engine.sleepRemainingText)）", destructive: true) {
                        engine.cancelSleepTimer()
                        dismissPanel()
                    }
                }
            }

        case .rate:
            VStack(spacing: 0) {
                ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0], id: \.self) { value in
                    panelRow(String(format: "%g 倍速", value),
                             selected: abs(engine.rate - Float(value)) < 0.01) {
                        engine.setRate(Float(value))
                        dismissPanel()
                    }
                }
            }

        case .ab:
            VStack(spacing: 0) {
                panelRow(engine.abStart == nil ? "设置 A 点（当前位置）" : "重设 A 点") {
                    engine.markA()
                    dismissPanel()
                }
                panelRow("设置 B 点（当前位置）") {
                    engine.markB()
                    dismissPanel()
                }
                if engine.abStart != nil || engine.abEnd != nil {
                    panelRow("清除 A-B", destructive: true) {
                        engine.clearAB()
                        dismissPanel()
                    }
                }
            }
        }
    }

    private func panelRow(_ title: String,
                          destructive: Bool = false,
                          selected: Bool = false,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 15, weight: .medium))
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 13, weight: .bold))
                }
            }
            .foregroundStyle(destructive ? Color(red: 1.0, green: 0.45, blue: 0.45)
                                         : (selected ? theme.accent : Color.white.opacity(0.88)))
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func dismissPanel() {
        activePanel = nil
    }

    private var progressArea: some View {
        VStack(spacing: 8) {
            Slider(
                value: Binding(
                    get: { dragValue ?? progress.elapsed },
                    set: { dragValue = $0 }
                ),
                in: 0...max(engine.duration, 0.1),
                onEditingChanged: { editing in
                    if !editing {
                        if let value = dragValue {
                            engine.seek(to: value)
                        }
                        dragValue = nil
                    }
                }
            )
            .tint(theme.accent)

            HStack {
                Text(timeText(dragValue ?? progress.elapsed))
                Spacer()
                if let a = engine.abStart {
                    Text(abLabel(a: a, b: engine.abEnd))
                        .foregroundStyle(AppTheme.accent.opacity(0.95))
                }
                Spacer()
                Text("-" + timeText(max(0, engine.duration - (dragValue ?? progress.elapsed))))
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white.opacity(0.6))
        }
    }

    private var controls: some View {
        HStack(spacing: 18) {
            Button {
                engine.skip(by: -15)
            } label: {
                Image(systemName: "gobackward.15")
                    .font(.system(size: 22))
            }
            .tint(.white)

            Button {
                engine.previous()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 24))
            }
            .tint(.white)

            Button {
                engine.togglePlayPause()
            } label: {
                Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 30))
                    .frame(width: 70, height: 70)
                    .background(Color.white.opacity(0.12), in: Circle())
            }
            .tint(.white)

            Button {
                engine.next()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 24))
            }
            .tint(.white)

            Button {
                engine.skip(by: 15)
            } label: {
                Image(systemName: "goforward.15")
                    .font(.system(size: 22))
            }
            .tint(.white)
        }
        .padding(.top, 6)
    }

    private var extraControls: some View {
        HStack(spacing: 20) {
            Button {
                engine.shuffle.toggle()
            } label: {
                VStack(spacing: 5) {
                    Image(systemName: "shuffle")
                        .font(.system(size: 18))
                    Text("随机")
                        .font(.system(size: 11))
                }
                .foregroundStyle(engine.shuffle ? AppTheme.accent : .white.opacity(0.5))
            }

            Button {
                engine.cycleRepeatMode()
            } label: {
                VStack(spacing: 5) {
                    Image(systemName: repeatIcon)
                        .font(.system(size: 18))
                    Text(repeatText)
                        .font(.system(size: 11))
                }
                .foregroundStyle(engine.repeatMode == .off ? .white.opacity(0.5) : AppTheme.accent)
            }

            // 倍速
            Button {
                activePanel = .rate
            } label: {
                VStack(spacing: 5) {
                    Text(rateText)
                        .font(.system(size: 17, weight: .semibold))
                    Text("倍速")
                        .font(.system(size: 11))
                }
                .foregroundStyle(abs(engine.rate - 1.0) < 0.01 ? .white.opacity(0.5) : AppTheme.accent)
                .frame(minWidth: 44)
            }

            // A-B 段落循环
            Button {
                activePanel = .ab
            } label: {
                VStack(spacing: 5) {
                    Image(systemName: engine.isABLoop ? "repeat.circle.fill" : "repeat.circle")
                        .font(.system(size: 18))
                    Text("A-B")
                        .font(.system(size: 11))
                }
                .foregroundStyle(engine.isABLoop ? AppTheme.accent : .white.opacity(0.5))
            }

            // 均衡器
            Button {
                showEQ = true
            } label: {
                VStack(spacing: 5) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 18))
                    Text("均衡器")
                        .font(.system(size: 11))
                }
                .foregroundStyle(engine.eqEnabled ? AppTheme.accent : .white.opacity(0.5))
            }
        }
        .buttonStyle(.plain)
    }

    private var rateText: String {
        String(format: "%g", engine.rate) + "x"
    }

    private var repeatIcon: String {
        switch engine.repeatMode {
        case .off, .all: return "repeat"
        case .one: return "repeat.1"
        }
    }

    private var repeatText: String {
        switch engine.repeatMode {
        case .off: return "不循环"
        case .all: return "列表循环"
        case .one: return "单曲循环"
        }
    }

    private func abLabel(a: Double, b: Double?) -> String {
        if let b = b { return "A-B \(timeText(a)) → \(timeText(b))" }
        return "A 点 \(timeText(a)) · 请设 B 点"
    }

    private func timeText(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - 歌词行

struct LyricLine: Identifiable {
    let id = UUID()
    let time: Double
    let text: String
}

// MARK: - 主题选择

struct ThemePickerView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selected: PlayerTheme = ThemeStore.current

    private let columns = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(PlayerTheme.allCases) { theme in
                        Button {
                            selected = theme
                            ThemeStore.set(theme)
                        } label: {
                            VStack(spacing: 10) {
                                ZStack {
                                    Circle()
                                        .fill(theme.coverGradient)
                                        .frame(width: 64, height: 64)
                                    Image(systemName: "music.note")
                                        .font(.system(size: 24, weight: .semibold))
                                        .foregroundStyle(.white)
                                }

                                Text(theme.name)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.white)

                                Text(selected == theme ? "使用中" : "点击切换")
                                    .font(.system(size: 11))
                                    .foregroundStyle(selected == theme ? theme.accent : Color.white.opacity(0.45))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 18)
                            .background(
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .fill(LinearGradient(colors: theme.bgColors,
                                                         startPoint: .topLeading,
                                                         endPoint: .bottomTrailing))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .stroke(selected == theme ? theme.accent : Color.white.opacity(0.08),
                                            lineWidth: selected == theme ? 1.6 : 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(16)
            }
            .background(Color(red: 0.03, green: 0.03, blue: 0.05).ignoresSafeArea())
            .navigationTitle("选择主题")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                        .tint(.white)
                }
            }
        }
    }
}


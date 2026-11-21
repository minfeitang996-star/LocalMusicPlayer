import SwiftUI
import UIKit

// MARK: - 配色

enum AppTheme {
    static let accent = Color(red: 0.36, green: 0.72, blue: 1.0)

    static let background = LinearGradient(
        colors: [
            Color(red: 0.07, green: 0.08, blue: 0.13),
            Color(red: 0.03, green: 0.03, blue: 0.06)
        ],
        startPoint: .top,
        endPoint: .bottom
    )

    static let coverGradient = LinearGradient(
        colors: [
            Color(red: 0.26, green: 0.42, blue: 0.86),
            Color(red: 0.55, green: 0.30, blue: 0.80)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

// MARK: - 播放页

struct PlayerView: View {
    @EnvironmentObject private var engine: AudioEngine
    @Environment(\.dismiss) private var dismiss

    @State private var dragValue: Double?
    @State private var lyrics: [LyricLine] = []
    @State private var activeIndex = 0
    @State private var showEQ = false

    var body: some View {
        ZStack {
            RadialGradient(
                colors: [
                    Color(red: 0.16, green: 0.20, blue: 0.38),
                    Color(red: 0.04, green: 0.04, blue: 0.08)
                ],
                center: .top,
                startRadius: 40,
                endRadius: 700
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
        }
        .onAppear {
            loadLyrics()
            updateActiveLine()
        }
        .onChange(of: engine.current) { _ in loadLyrics() }
        .onChange(of: engine.elapsed) { _ in updateActiveLine() }
        .sheet(isPresented: $showEQ) {
            EqualizerView()
                .environmentObject(engine)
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

            sleepButton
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
        let index = lyrics.lastIndex(where: { $0.time <= engine.elapsed + 0.05 }) ?? 0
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

    /// 右上角定时关闭按钮
    private var sleepButton: some View {
        Menu {
            Button("15 分钟后停") { engine.setSleepTimer(minutes: 15) }
            Button("30 分钟后停") { engine.setSleepTimer(minutes: 30) }
            Button("45 分钟后停") { engine.setSleepTimer(minutes: 45) }
            Button("60 分钟后停") { engine.setSleepTimer(minutes: 60) }
            Button("90 分钟后停") { engine.setSleepTimer(minutes: 90) }
            Divider()
            Button(engine.stopAfterCurrent ? "取消「播完这首就停」" : "播完这首就停") {
                engine.stopAfterCurrent.toggle()
            }
            if engine.sleepRemaining > 0 {
                Button("取消定时", role: .destructive) { engine.cancelSleepTimer() }
            }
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
        .tint(.white.opacity(0.85))
    }

    private var cover: some View {        ZStack {
            // 背后光晕
            RoundedRectangle(cornerRadius: 30, style: .continuous)
                .fill(AppTheme.coverGradient)
                .frame(width: 200, height: 200)
                .blur(radius: 34)
                .opacity(0.6)

            Group {
                if let artwork = engine.artwork {
                    Image(uiImage: artwork)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    ZStack {
                        LinearGradient(
                            colors: [
                                Color(red: 0.30, green: 0.48, blue: 0.96),
                                Color(red: 0.63, green: 0.33, blue: 0.88),
                                Color(red: 0.24, green: 0.09, blue: 0.40)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        RadialGradient(
                            colors: [Color.white.opacity(0.38), Color.clear],
                            center: .topLeading,
                            startRadius: 6,
                            endRadius: 230
                        )
                        Image(systemName: engine.isPlaying ? "waveform" : "music.note")
                            .font(.system(size: 70, weight: .light))
                            .foregroundStyle(.white.opacity(0.95))
                            .shadow(color: .black.opacity(0.25), radius: 10, y: 5)
                            .scaleEffect(engine.isPlaying ? 1.05 : 0.95)
                            .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true),
                                       value: engine.isPlaying)
                    }
                }
            }
            .frame(width: 200, height: 200)
            .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 30, style: .continuous)
                    .stroke(
                        LinearGradient(
                            colors: [Color.white.opacity(0.40), Color.white.opacity(0.06)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
            }
            .overlay {
                // 玻璃高光
                RoundedRectangle(cornerRadius: 30, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.20), Color.clear],
                            startPoint: .topLeading,
                            endPoint: .center
                        )
                    )
                    .allowsHitTesting(false)
            }
            .shadow(color: Color(red: 0.32, green: 0.26, blue: 0.88).opacity(0.55),
                    radius: 30, x: 0, y: 18)
            .shadow(color: Color.black.opacity(0.55), radius: 14, x: 0, y: 6)
            .contentShape(Rectangle())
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

    private var progressArea: some View {
        VStack(spacing: 8) {
            Slider(
                value: Binding(
                    get: { dragValue ?? engine.elapsed },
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
            .tint(.white)

            HStack {
                Text(timeText(dragValue ?? engine.elapsed))
                Spacer()
                if let a = engine.abStart {
                    Text(abLabel(a: a, b: engine.abEnd))
                        .foregroundStyle(AppTheme.accent.opacity(0.95))
                }
                Spacer()
                Text("-" + timeText(max(0, engine.duration - (dragValue ?? engine.elapsed))))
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
            Menu {
                ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0], id: \.self) { value in
                    Button(String(format: "%g 倍速", value)) {
                        engine.setRate(Float(value))
                    }
                }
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
            Menu {
                Button(engine.abStart == nil ? "设置 A 点（当前位置）" : "重设 A 点") {
                    engine.markA()
                }
                Button("设置 B 点（当前位置）") {
                    engine.markB()
                }
                .disabled(engine.abStart == nil)
                if engine.abStart != nil || engine.abEnd != nil {
                    Button("清除 A-B", role: .destructive) {
                        engine.clearAB()
                    }
                }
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

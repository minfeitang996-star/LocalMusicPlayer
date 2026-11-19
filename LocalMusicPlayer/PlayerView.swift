import SwiftUI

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
                .padding(.top, 30)
                .padding(.horizontal, 24)

                progressArea
                    .padding(.top, 28)
                    .padding(.horizontal, 28)

                controls
                    .padding(.top, 18)

                extraControls
                    .padding(.top, 26)

                Spacer(minLength: 12)
            }
            .padding(.horizontal, 12)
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

            Color.clear.frame(width: 38, height: 38)
        }
        .padding(.horizontal, 8)
        .padding(.top, 12)
    }

    private var cover: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(AppTheme.coverGradient)
                .frame(width: 230, height: 230)
                .shadow(color: Color(red: 0.35, green: 0.35, blue: 0.9).opacity(0.45),
                        radius: 30, x: 0, y: 16)
                .overlay {
                    RoundedRectangle(cornerRadius: 26, style: .continuous)
                        .stroke(Color.white.opacity(0.15), lineWidth: 1)
                }

            Image(systemName: engine.isPlaying ? "waveform" : "music.note")
                .font(.system(size: 76, weight: .light))
                .foregroundStyle(.white.opacity(engine.isPlaying ? 0.95 : 0.8))
                .scaleEffect(engine.isPlaying ? 1.06 : 0.96)
                .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true),
                           value: engine.isPlaying)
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
                Text("-" + timeText(max(0, engine.duration - (dragValue ?? engine.elapsed))))
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white.opacity(0.6))
        }
    }

    private var controls: some View {
        HStack(spacing: 42) {
            Button {
                engine.previous()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 26))
            }
            .tint(.white)

            Button {
                engine.togglePlayPause()
            } label: {
                Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 32))
                    .frame(width: 74, height: 74)
                    .background(Color.white.opacity(0.12), in: Circle())
            }
            .tint(.white)

            Button {
                engine.next()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 26))
            }
            .tint(.white)
        }
        .padding(.top, 6)
    }

    private var extraControls: some View {
        HStack(spacing: 56) {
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
        }
        .buttonStyle(.plain)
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

    private func timeText(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

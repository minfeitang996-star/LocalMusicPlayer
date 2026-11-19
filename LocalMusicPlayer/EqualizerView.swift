import SwiftUI

/// 均衡器：5 段频带 + 常用预设
struct EqualizerView: View {
    @EnvironmentObject private var engine: AudioEngine
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                AppTheme.background.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 24) {
                        presetRow

                        VStack(spacing: 18) {
                            ForEach(0..<AudioEngine.eqFrequencies.count, id: \.self) { index in
                                bandRow(index)
                            }
                        }
                        .padding(18)
                        .background(
                            Color.white.opacity(0.05),
                            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                        )

                        Text("拖动滑块会实时改变声音；顶部开关打开后才生效。")
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.4))
                            .multilineTextAlignment(.center)
                    }
                    .padding(20)
                }
            }
            .navigationTitle("均衡器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Toggle("", isOn: Binding(
                        get: { engine.eqEnabled },
                        set: { engine.setEQEnabled($0) }
                    ))
                    .labelsHidden()
                    .tint(AppTheme.accent)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                        .tint(.white)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var presetRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(Array(AudioEngine.presets.enumerated()), id: \.offset) { index, preset in
                    Button {
                        engine.applyPreset(index: index)
                    } label: {
                        Text(preset.name)
                            .font(.system(size: 13, weight: .medium))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .foregroundStyle(engine.eqPresetName == preset.name ? Color.white : Color.white.opacity(0.6))
                            .background(
                                Capsule().fill(
                                    engine.eqPresetName == preset.name
                                        ? AnyShapeStyle(AppTheme.accent.opacity(0.85))
                                        : AnyShapeStyle(Color.white.opacity(0.08))
                                )
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func bandRow(_ index: Int) -> some View {
        VStack(spacing: 8) {
            HStack {
                Text(frequencyLabel(index))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.8))
                Spacer()
                Text(String(format: "%+.1f dB", Double(engine.eqGains[index])))
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.5))
            }
            Slider(
                value: Binding(
                    get: { Double(engine.eqGains[index]) },
                    set: { engine.setEQGain(band: index, gain: Float($0)) }
                ),
                in: -12...12
            )
            .tint(AppTheme.accent)
        }
    }

    private func frequencyLabel(_ index: Int) -> String {
        let hz = AudioEngine.eqFrequencies[index]
        if hz < 1000 { return String(format: "%.0f Hz", hz) }
        return String(format: "%.1f kHz", hz / 1000)
    }
}

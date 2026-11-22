import Foundation
import AVFoundation
import MediaPlayer
import Combine
import UIKit

enum RepeatMode: Int {
    case off      // 播完不循环
    case all      // 列表循环
    case one      // 单曲循环
}

/// 播放进度单独一个对象：列表页不订阅它，滚列表就不会被进度刷新打断
@MainActor
final class PlaybackProgress: ObservableObject {
    @Published var elapsed: Double = 0
}

/// 播放核心：AVAudioEngine（支持均衡器 + 变速）、进度、切歌、后台与锁屏、定时、记忆播放
@MainActor
final class AudioEngine: NSObject, ObservableObject {

    @Published private(set) var current: Track?
    @Published private(set) var isPlaying = false
    let progress = PlaybackProgress()

    /// 当前播放位置（由 progress 发布，避免整个列表跟着每秒重算）
    var elapsed: Double {
        get { progress.elapsed }
        set { progress.elapsed = newValue }
    }

    @Published private(set) var duration: Double = 0

    @Published var repeatMode: RepeatMode = .all
    @Published var shuffle = false
    @Published var artwork: UIImage?

    /// 播放速度 0.5 – 2.0
    @Published var rate: Float = 1.0

    /// 定时关闭
    @Published private(set) var sleepRemaining: TimeInterval = 0
    @Published var stopAfterCurrent = false
    @Published var sleepNotice: String?

    /// 均衡器
    @Published var eqEnabled = false
    @Published var eqGains: [Float] = [0, 0, 0, 0, 0]
    @Published var eqPresetName = "原声"

    /// A-B 段落循环
    @Published var abStart: Double?
    @Published var abEnd: Double?
    @Published var isABLoop = false

    /// 最近播放（fileName 列表）
    @Published private(set) var recentIDs: [String] = []

    static let eqFrequencies: [Float] = [60, 230, 910, 3500, 14000]

    // MARK: 音频引擎

    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let eqNode = AVAudioUnitEQ(numberOfBands: 5)
    private let pitchNode = AVAudioUnitTimePitch()

    private var audioFile: AVAudioFile?
    private var sampleRate: Double = 44100
    private var seekFrame: AVAudioFramePosition = 0
    private var totalFrames: AVAudioFramePosition = 0
    private var schedulingToken = 0

    private var queue: [Track] = []
    private var index = 0
    private var displayTimer: Timer?
    private var sleepTimer: Timer?
    private var sleepEndDate: Date?
    private var observers: [NSObjectProtocol] = []
    private var lastSaveSecond = -1
    private var graphAttached = false
    private var wasPlayingBeforeInterruption = false

    /// 淡入淡出渐变
    private var fadeTimer: Timer?
    private var fadeGeneration = 0
    private var isFadingOut = false

    /// 主 App 与小组件共享的设置域（配合 ldid 注入的 App Group 权限）
    private static let widgetSuiteName = "group.com.localmusicplayer.app"

    // MARK: 生命周期

    override init() {
        super.init()
        configureSession()
        configureEQ()
        restoreSettings()
        if let ids = UserDefaults.standard.array(forKey: "recentTracks") as? [String] {
            recentIDs = ids
        }
        registerRemoteCommands()
        observeInterruptions()
    }

    private func configureSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
        } catch {
            print("音频会话配置失败: \(error.localizedDescription)")
        }
    }

    private func attachGraphIfNeeded() {
        guard !graphAttached else { return }
        engine.attach(playerNode)
        engine.attach(eqNode)
        engine.attach(pitchNode)
        graphAttached = true
    }

    private func connectGraph(format: AVAudioFormat) throws {
        engine.stop()
        engine.disconnectNodeOutput(playerNode)
        engine.disconnectNodeOutput(eqNode)
        engine.disconnectNodeOutput(pitchNode)

        engine.connect(playerNode, to: eqNode, format: format)
        engine.connect(eqNode, to: pitchNode, format: format)
        engine.connect(pitchNode, to: engine.mainMixerNode, format: format)

        engine.prepare()
        try engine.start()
    }

    // MARK: 播放控制

    func play(_ track: Track, in list: [Track]) {
        queue = list.isEmpty ? [track] : list
        index = queue.firstIndex(of: track) ?? 0
        load(track)
    }

    func resume() {
        guard audioFile != nil else {
            if !queue.isEmpty { load(queue[min(index, queue.count - 1)]) }
            return
        }
        if !engine.isRunning {
            try? engine.start()
        }
        playerNode.play()
        fadeIn()
        isPlaying = true
        startDisplayTimer()
        updateNowPlaying()
        publishToWidget()
    }

    func pause() {
        guard isPlaying, !isFadingOut else { return }
        fadeOut { [weak self] in
            guard let self else { return }
            self.playerNode.pause()
            self.isPlaying = false
            self.playerNode.volume = 1
            self.stopDisplayTimer()
            self.updateNowPlaying()
            self.savePlaybackState()
            self.publishToWidget()
        }
    }

    func togglePlayPause() {
        if isPlaying { pause() } else { resume() }
    }

    func next() {
        guard !queue.isEmpty else { return }
        advance(automatic: false)
    }

    func previous() {
        guard !queue.isEmpty else { return }
        if elapsed > 3.0 {
            seek(to: 0)
            return
        }
        if shuffle {
            index = Int.random(in: 0..<queue.count)
        } else {
            index = (index - 1 + queue.count) % queue.count
        }
        load(queue[index])
    }

    func seek(to time: Double) {
        guard audioFile != nil, duration > 0 else { return }
        let frame = AVAudioFramePosition(min(max(0, time), duration) * sampleRate)
        let wasPlaying = isPlaying

        // 拖动进度时取消任何渐变，保证音量正常
        cancelFade()
        playerNode.volume = 1

        scheduleFrom(frame)
        elapsed = Double(frame) / sampleRate

        if wasPlaying {
            playerNode.play()
            startDisplayTimer()
        }
        updateNowPlaying()
        savePlaybackState()
        publishToWidget()
    }

    /// 快退 / 快进（秒）
    func skip(by seconds: Double) {
        guard current != nil else { return }
        seek(to: min(max(0, elapsed + seconds), max(0, duration - 0.2)))
    }

    // MARK: - A-B 段落循环

    func markA() {
        abStart = elapsed
        abEnd = nil
        isABLoop = false
    }

    func markB() {
        guard let a = abStart, elapsed > a + 1 else { return }
        abEnd = elapsed
        isABLoop = true
        seek(to: a)
    }

    func clearAB() {
        abStart = nil
        abEnd = nil
        isABLoop = false
    }

    // MARK: - 最近播放

    private func addRecent(_ track: Track) {
        var ids = recentIDs
        ids.removeAll { $0 == track.id }
        ids.insert(track.id, at: 0)
        if ids.count > 30 { ids = Array(ids.prefix(30)) }
        recentIDs = ids
        UserDefaults.standard.set(ids, forKey: "recentTracks")
    }

    func stop() {
        cancelFade()
        playerNode.volume = 1
        playerNode.stop()
        engine.stop()
        audioFile = nil
        isPlaying = false
        current = nil
        elapsed = 0
        duration = 0
        artwork = nil
        queue = []
        index = 0
        cancelSleepTimer()
        clearSavedState()
        stopDisplayTimer()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        publishToWidget()
    }

    func cycleRepeatMode() {
        switch repeatMode {
        case .off: repeatMode = .all
        case .all: repeatMode = .one
        case .one: repeatMode = .off
        }
    }

    // MARK: - 变速

    func setRate(_ value: Float) {
        rate = min(max(0.5, value), 2.0)
        pitchNode.rate = rate
        UserDefaults.standard.set(rate, forKey: "playbackRate")
        updateNowPlaying()
    }

    // MARK: - 均衡器

    static let presets: [(name: String, gains: [Float])] = [
        ("原声", [0, 0, 0, 0, 0]),
        ("流行", [2, 4, 2, 2, 0]),
        ("摇滚", [4, 2, -1, 2, 4]),
        ("人声", [-2, 1, 4, 4, 0]),
        ("低音", [8, 4, 0, 0, -2]),
        ("深夜", [-2, -1, 1, 0, -1])
    ]

    private func configureEQ() {
        eqNode.bypass = !eqEnabled
        for (i, band) in eqNode.bands.enumerated() {
            band.filterType = .parametric
            band.frequency = Self.eqFrequencies[min(i, Self.eqFrequencies.count - 1)]
            band.bandwidth = 1.0
            band.gain = eqGains[i]
            band.bypass = false
        }
    }

    func setEQEnabled(_ enabled: Bool) {
        eqEnabled = enabled
        eqNode.bypass = !enabled
        saveSettings()
    }

    func setEQGain(band index: Int, gain: Float) {
        guard index < eqNode.bands.count, index < eqGains.count else { return }
        let clamped = min(max(-12, gain), 12)
        eqGains[index] = clamped
        eqNode.bands[index].gain = clamped
        eqPresetName = "自定义"
        if !eqEnabled { eqEnabled = true; eqNode.bypass = false }
        saveSettings()
    }

    func applyPreset(index: Int) {
        guard index < Self.presets.count else { return }
        let preset = Self.presets[index]
        eqPresetName = preset.name

        if preset.name == "原声" {
            for i in 0..<eqGains.count {
                eqGains[i] = 0
                if i < eqNode.bands.count { eqNode.bands[i].gain = 0 }
            }
            setEQEnabled(false)
            return
        }

        for i in 0..<min(eqGains.count, preset.gains.count) {
            eqGains[i] = preset.gains[i]
            if i < eqNode.bands.count { eqNode.bands[i].gain = preset.gains[i] }
        }
        setEQEnabled(true)
    }

    private func saveSettings() {
        UserDefaults.standard.set(eqEnabled, forKey: "eqEnabled")
        UserDefaults.standard.set(eqGains, forKey: "eqGains")
        UserDefaults.standard.set(eqPresetName, forKey: "eqPresetName")
    }

    private func restoreSettings() {
        if UserDefaults.standard.object(forKey: "playbackRate") != nil {
            rate = min(max(0.5, UserDefaults.standard.float(forKey: "playbackRate")), 2.0)
        }
        pitchNode.rate = rate

        if let numbers = UserDefaults.standard.array(forKey: "eqGains") as? [NSNumber], numbers.count == 5 {
            eqGains = numbers.map { $0.floatValue }
        }
        eqEnabled = UserDefaults.standard.bool(forKey: "eqEnabled")
        if let name = UserDefaults.standard.string(forKey: "eqPresetName") {
            eqPresetName = name
        }
        configureEQ()
    }

    // MARK: - 定时关闭

    func setSleepTimer(minutes: Int) {
        cancelSleepTimer()
        guard minutes > 0 else { return }

        let end = Date().addingTimeInterval(Double(minutes) * 60)
        sleepEndDate = end
        sleepRemaining = Double(minutes) * 60

        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let endDate = self.sleepEndDate else { return }
                self.sleepRemaining = max(0, endDate.timeIntervalSinceNow)
                if self.sleepRemaining <= 0 {
                    self.cancelSleepTimer()
                    if self.isPlaying { self.pause() }
                    self.sleepNotice = "定时到了，已经帮你暂停播放"
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        sleepTimer = timer
    }

    func cancelSleepTimer() {
        sleepTimer?.invalidate()
        sleepTimer = nil
        sleepEndDate = nil
        sleepRemaining = 0
    }

    var sleepRemainingText: String {
        guard sleepRemaining > 0 else { return "" }
        let total = Int(sleepRemaining.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    // MARK: - 记忆播放位置

    private static let lastPathKey = "lastTrackPath"
    private static let lastTitleKey = "lastTrackTitle"
    private static let lastPositionKey = "lastTrackPosition"

    // MARK: - 每个文件夹独立记忆（停在哪首 + 听到第几秒）

    private static let scopeStatesKey = "folderPlaybackStates"

    /// 一首歌属于哪个文件夹的记忆键（根目录统一成 __root__）
    private func scopeKey(for track: Track) -> String {
        let group = track.group.trimmingCharacters(in: .whitespacesAndNewlines)
        return group.isEmpty ? "__root__" : group
    }

    private func scopeKey(forFolder folder: String) -> String {
        let name = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "__root__" : name
    }

    /// 记住：这个文件夹现在停在哪首歌、听到第几秒
    private func saveScopeState() {
        guard let current else { return }
        var dict = UserDefaults.standard.dictionary(forKey: Self.scopeStatesKey) ?? [:]
        let entry: [String: Any] = [
            "id": current.id,
            "title": current.title,
            "position": elapsed,
            "updated": Date().timeIntervalSince1970
        ]
        dict[scopeKey(for: current)] = entry
        UserDefaults.standard.set(dict, forKey: Self.scopeStatesKey)
    }

    /// 这个文件夹上次听到哪首、第几秒（没有就返回 nil）
    func folderMemory(folder: String) -> (title: String, position: Double)? {
        let key = scopeKey(forFolder: folder)
        guard let dict = UserDefaults.standard.dictionary(forKey: Self.scopeStatesKey),
              let entry = dict[key] as? [String: Any],
              let title = entry["title"] as? String, !title.isEmpty else { return nil }
        let position = (entry["position"] as? NSNumber)?.doubleValue ?? 0
        return (title, max(0, position))
    }

    /// 某首歌现在停在第几秒（没有记录返回 nil）
    func position(of track: Track) -> Double? {
        savedPosition(for: track)
    }

    /// 续听中心一行的数据
    struct ScopeMemory: Identifiable {
        let scope: String
        let title: String
        let position: Double
        let updated: Double
        var id: String { scope }
    }

    /// 续听中心用：所有文件夹的记忆，最近更新的排前面
    func allScopeMemories() -> [ScopeMemory] {
        guard let dict = UserDefaults.standard.dictionary(forKey: Self.scopeStatesKey) else { return [] }
        var result: [ScopeMemory] = []
        for (key, value) in dict {
            guard let entry = value as? [String: Any],
                  let title = entry["title"] as? String, !title.isEmpty else { continue }
            let position = (entry["position"] as? NSNumber)?.doubleValue ?? 0
            let updated = (entry["updated"] as? NSNumber)?.doubleValue ?? 0
            result.append(ScopeMemory(scope: key, title: title, position: position, updated: updated))
        }
        return result.sorted { $0.updated > $1.updated }
    }

    static func timeText(_ seconds: Double) -> String {
        let total = Int(max(0, seconds).rounded())
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
        }
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// 切到某个文件夹：把这个文件夹上次停下的那首歌装进播放器、停在记忆的秒数上（不自动出声）
    func restoreScope(folder: String, from tracks: [Track]) {
        let key = scopeKey(forFolder: folder)
        let candidates = tracks.filter { scopeKey(for: $0) == key }
        guard !candidates.isEmpty else { return }

        // 该文件夹必须有记忆，否则不打断现在正在听的
        guard let dict = UserDefaults.standard.dictionary(forKey: Self.scopeStatesKey),
              let entry = dict[key] as? [String: Any],
              let savedID = entry["id"] as? String,
              let position = (entry["position"] as? NSNumber)?.doubleValue else { return }

        // 本来就在听这个文件夹的歌，别动
        if let playing = current, scopeKey(for: playing) == key, isPlaying { return }

        let saved = candidates.first(where: { $0.id == savedID })
        if isPlaying { pause() }
        prepare(saved ?? candidates[0], in: candidates, position: saved == nil ? 0 : position)
    }

    /// 点「继续收听」：直接从这个文件夹记忆的那首歌、那一秒开始播
    func jumpToMemory(folder: String, from tracks: [Track]) {
        let key = scopeKey(forFolder: folder)
        let candidates = tracks.filter { scopeKey(for: $0) == key }
        guard !candidates.isEmpty else { return }
        guard let dict = UserDefaults.standard.dictionary(forKey: Self.scopeStatesKey),
              let entry = dict[key] as? [String: Any],
              let savedID = entry["id"] as? String,
              let position = (entry["position"] as? NSNumber)?.doubleValue,
              let track = candidates.first(where: { $0.id == savedID }) else { return }

        if isPlaying { pause() }
        prepare(track, in: candidates, position: position)
        resume()
    }

    /// 装载一首歌但不播放（停在指定秒数），用于切换文件夹时恢复记忆
    private func prepare(_ track: Track, in list: [Track], position: Double?) {
        queue = list.isEmpty ? [track] : list
        index = queue.firstIndex(of: track) ?? 0

        do {
            attachGraphIfNeeded()
            let file = try AVAudioFile(forReading: track.url)
            audioFile = file
            sampleRate = file.processingFormat.sampleRate
            totalFrames = file.length
            duration = Double(totalFrames) / sampleRate

            current = track
            elapsed = 0

            try connectGraph(format: file.processingFormat)
            pitchNode.rate = rate
            scheduleFrom(0)
            isPlaying = false
            stopDisplayTimer()

            loadArtwork(track.url)
            updateNowPlaying()

            let target = position ?? savedPosition(for: track) ?? 0
            if target > 1, target < duration - 1 {
                seek(to: target)
            }
            saveScopeState()
        } catch {
            print("装载失败 \(track.fileName): \(error.localizedDescription)")
        }
    }


    private var documentsPath: String {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].path
    }

    /// 每首歌独立的播放位置（听书续听）
    private func savedPosition(for track: Track) -> Double? {
        let dict = UserDefaults.standard.dictionary(forKey: "trackPositions") ?? [:]
        return (dict[track.id] as? NSNumber)?.doubleValue
    }

    private func rememberPosition() {
        guard let current else { return }
        var dict = UserDefaults.standard.dictionary(forKey: "trackPositions") ?? [:]
        dict[current.id] = elapsed
        UserDefaults.standard.set(dict, forKey: "trackPositions")
    }

    func savePlaybackState() {
        guard let current else { return }
        var rel = current.url.path
        if rel.hasPrefix(documentsPath) {
            rel = String(rel.dropFirst(documentsPath.count))
            if rel.hasPrefix("/") { rel.removeFirst() }
        }
        UserDefaults.standard.set(rel, forKey: Self.lastPathKey)
        UserDefaults.standard.set(current.title, forKey: Self.lastTitleKey)
        UserDefaults.standard.set(elapsed, forKey: Self.lastPositionKey)
        saveScopeState()
    }

    func restore(from tracks: [Track]) {
        guard current == nil, !tracks.isEmpty else { return }
        let savedPath = UserDefaults.standard.string(forKey: Self.lastPathKey)
        let savedTitle = UserDefaults.standard.string(forKey: Self.lastTitleKey)
        guard savedPath != nil || savedTitle != nil else { return }

        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = savedPath.map { docs.appendingPathComponent($0) }

        let track = tracks.first(where: { track in
            if let url = url, track.url.path == url.path { return true }
            if let savedTitle = savedTitle, track.title == savedTitle { return true }
            return false
        })
        guard let track = track else { return }

        let position = UserDefaults.standard.double(forKey: Self.lastPositionKey)
        play(track, in: tracks)
        if position > 1, position < duration - 1 {
            seek(to: position)
        }
    }

    private func clearSavedState() {
        UserDefaults.standard.removeObject(forKey: Self.lastPathKey)
        UserDefaults.standard.removeObject(forKey: Self.lastTitleKey)
        UserDefaults.standard.removeObject(forKey: Self.lastPositionKey)
        lastSaveSecond = -1
    }

    // MARK: - 内部加载与调度

    private func load(_ track: Track) {
        do {
            attachGraphIfNeeded()
            let file = try AVAudioFile(forReading: track.url)
            audioFile = file
            sampleRate = file.processingFormat.sampleRate
            totalFrames = file.length
            duration = Double(totalFrames) / sampleRate

            current = track
            elapsed = 0

            try connectGraph(format: file.processingFormat)
            pitchNode.rate = rate
            scheduleFrom(0)
            playerNode.play()
            fadeIn()
            isPlaying = true

            startDisplayTimer()
            loadArtwork(track.url)
            updateNowPlaying()

            // 这首歌上次听到哪，就接着从哪播
            if let saved = savedPosition(for: track), saved > 2, saved < duration - 2 {
                seek(to: saved)
            }
            addRecent(track)
            saveScopeState()
            publishToWidget()
        } catch {
            print("播放失败 \(track.fileName): \(error.localizedDescription)")
            current = track
            isPlaying = false
            sleepNotice = "这首播放不了：\(error.localizedDescription)"
        }
    }

    private func scheduleFrom(_ frame: AVAudioFramePosition) {
        guard let file = audioFile else { return }
        let remaining = totalFrames - frame
        guard remaining > 0 else { return }

        playerNode.stop()
        schedulingToken += 1
        let token = schedulingToken
        seekFrame = frame

        playerNode.scheduleSegment(
            file,
            startingFrame: frame,
            frameCount: AVAudioFrameCount(remaining),
            at: nil,
            completionCallbackType: .dataPlayedBack
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.schedulingToken == token else { return }
                self.handlePlaybackFinished()
            }
        }
    }

    private func handlePlaybackFinished() {
        if repeatMode == .one {
            seek(to: 0)
            playerNode.play()
            isPlaying = true
            startDisplayTimer()
            return
        }

        if stopAfterCurrent {
            stopAfterCurrent = false
            isPlaying = false
            stopDisplayTimer()
            elapsed = duration
            sleepNotice = "这首播完了，已停止播放"
            updateNowPlaying()
            savePlaybackState()
            return
        }

        advance(automatic: true)
    }

    private func advance(automatic: Bool) {
        guard !queue.isEmpty else { return }

        if shuffle {
            if queue.count == 1 {
                load(queue[0])
                return
            }
            var newIndex = index
            while newIndex == index {
                newIndex = Int.random(in: 0..<queue.count)
            }
            index = newIndex
        } else {
            index += 1
            if index >= queue.count {
                if automatic, repeatMode == .off {
                    index = queue.count - 1
                    isPlaying = false
                    elapsed = duration
                    stopDisplayTimer()
                    updateNowPlaying()
                    return
                }
                index = 0
            }
        }
        load(queue[index])
    }

    private func startDisplayTimer() {
        stopDisplayTimer()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        displayTimer = timer
    }

    private func stopDisplayTimer() {
        displayTimer?.invalidate()
        displayTimer = nil
    }

    private func tick() {
        guard isPlaying,
              let nodeTime = playerNode.lastRenderTime,
              let playerTime = playerNode.playerTime(forNodeTime: nodeTime) else { return }

        let played = AVAudioFramePosition(max(0, playerTime.sampleTime))
        elapsed = min(duration, Double(seekFrame + played) / sampleRate)

        let second = Int(elapsed)
        if second != lastSaveSecond {
            lastSaveSecond = second
            savePlaybackState()
            rememberPosition()
            publishToWidget()
        }

        // A-B 循环：播到 B 点就跳回 A 点
        if isABLoop, let a = abStart, let b = abEnd, elapsed >= b - 0.03 {
            seek(to: a)
        }
    }

    /// 从音频文件里提取专辑封面
    private func loadArtwork(_ url: URL) {
        artwork = nil
        Task { @MainActor in
            let asset = AVURLAsset(url: url)
            guard let items = try? await asset.load(.commonMetadata) else { return }
            for item in items where item.commonKey == .commonKeyArtwork {
                if let data = try? await item.load(.dataValue),
                   let image = UIImage(data: data) {
                    self.artwork = image
                    self.updateNowPlaying()
                    return
                }
            }
        }
    }

    // MARK: - 锁屏 / 控制中心

    private func updateNowPlaying() {
        guard let current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [:]
        info[MPMediaItemPropertyTitle] = current.title
        info[MPMediaItemPropertyArtist] = current.artist ?? "糖敏飞音乐播放器"
        info[MPMediaItemPropertyPlaybackDuration] = duration
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? Double(rate) : 0.0
        if let artwork {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: artwork.size) { _ in artwork }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func registerRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previous() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let position = event.positionTime
            Task { @MainActor in self?.seek(to: position) }
            return .success
        }

        // 听书常用：车机和锁屏上的 15 秒快进 / 快退
        center.skipForwardCommand.preferredIntervals = [NSNumber(value: 15)]
        center.skipForwardCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.skip(by: 15) }
            return .success
        }
        center.skipBackwardCommand.preferredIntervals = [NSNumber(value: 15)]
        center.skipBackwardCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.skip(by: -15) }
            return .success
        }
    }

    /// 回到前台时补一次恢复（防止系统没送到中断结束通知）
    func resumeIfInterrupted() {
        guard wasPlayingBeforeInterruption, !isPlaying, current != nil else { return }
        wasPlayingBeforeInterruption = false
        Task { await resumeAfterInterruption(attempt: 0) }
    }

    /// 中断结束后自动恢复播放；系统还没释放音频时会重试，必要时重建整条播放链路
    private func resumeAfterInterruption(attempt: Int) async {
        guard current != nil, !isPlaying else { return }

        do {
            try AVAudioSession.sharedInstance().setActive(true)
            if !engine.isRunning {
                try engine.start()
            }
            playerNode.play()
            fadeIn()
            isPlaying = true
            startDisplayTimer()
            updateNowPlaying()
            publishToWidget()
        } catch {
            print("恢复播放失败第 \(attempt) 次: \(error.localizedDescription)")

            if attempt < 5 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                await resumeAfterInterruption(attempt: attempt + 1)
            } else if let track = current {
                // 兜底：彻底重建播放链路，从原进度继续
                let position = elapsed
                load(track)
                if position > 0.5 {
                    seek(to: position)
                }
            }
        }
    }

    private func observeInterruptions() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let info = note.userInfo,
                  let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }

            Task { @MainActor in
                guard let self else { return }
                switch type {
                case .began:
                    // 来电、微信语音、其他 App 抢占音频：先停，并记住本来在播
                    self.wasPlayingBeforeInterruption = self.isPlaying
                    if self.isPlaying { self.pause() }
                case .ended:
                    // 电话挂断 / 语音说完：自动接着播
                    guard self.wasPlayingBeforeInterruption else { return }
                    self.wasPlayingBeforeInterruption = false
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    await self.resumeAfterInterruption(attempt: 0)
                @unknown default:
                    break
                }
            }
        })

        observers.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let info = note.userInfo,
                  let raw = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return }
            if reason == .oldDeviceUnavailable {
                Task { @MainActor in self?.pause() }
            }
        })
    }

    // MARK: - 淡入淡出

    private func cancelFade() {
        fadeTimer?.invalidate()
        fadeTimer = nil
        isFadingOut = false
    }

    /// 声音平滑降到 0 再执行动作（暂停用），全程约 0.36 秒
    private func fadeOut(then completion: @escaping () -> Void) {
        cancelFade()
        fadeGeneration += 1
        let generation = fadeGeneration
        isFadingOut = true
        let startVolume = max(0.0001, playerNode.volume)
        let steps = 12
        var step = 0

        let timer = Timer(timeInterval: 0.03, repeats: true) { [weak self] t in
            Task { @MainActor in
                guard let self else { t.invalidate(); return }
                guard self.fadeGeneration == generation else { t.invalidate(); return }
                step += 1
                self.playerNode.volume = startVolume * Float(1.0 - Double(step) / Double(steps))
                if step >= steps {
                    t.invalidate()
                    self.fadeTimer = nil
                    self.isFadingOut = false
                    completion()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        fadeTimer = timer
    }

    /// 声音从 0 平滑拉回正常（新歌开头/恢复播放用）
    private func fadeIn() {
        cancelFade()
        fadeGeneration += 1
        let generation = fadeGeneration
        let steps = 12
        var step = 0
        playerNode.volume = 0

        let timer = Timer(timeInterval: 0.03, repeats: true) { [weak self] t in
            Task { @MainActor in
                guard let self else { t.invalidate(); return }
                guard self.fadeGeneration == generation else { t.invalidate(); return }
                step += 1
                self.playerNode.volume = min(1, Float(step) / Float(steps))
                if step >= steps {
                    t.invalidate()
                    self.fadeTimer = nil
                    self.playerNode.volume = 1
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        fadeTimer = timer
    }

    // MARK: - 小组件共享数据

    /// 把当前集、进度、播放状态写进 App Group 共享域，桌面小组件直接读
    func publishToWidget() {
        guard let suite = UserDefaults(suiteName: Self.widgetSuiteName) else { return }
        guard let current else {
            suite.removeObject(forKey: "widgetTitle")
            suite.removeObject(forKey: "widgetSubtitle")
            suite.removeObject(forKey: "widgetPosition")
            suite.removeObject(forKey: "widgetDuration")
            suite.removeObject(forKey: "widgetPlaying")
            suite.removeObject(forKey: "widgetUpdated")
            return
        }

        suite.set(current.title, forKey: "widgetTitle")
        suite.set(elapsed, forKey: "widgetPosition")
        suite.set(duration, forKey: "widgetDuration")
        suite.set(isPlaying, forKey: "widgetPlaying")
        suite.set(Date().timeIntervalSince1970, forKey: "widgetUpdated")

        let subtitle: String
        if duration > 0 && elapsed >= duration - 1 {
            subtitle = "已听完"
        } else {
            subtitle = "听到 \(Self.timeText(elapsed))"
        }
        suite.set(subtitle, forKey: "widgetSubtitle")
    }
}

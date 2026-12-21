import Foundation
import AVFoundation
import MediaPlayer
import Combine
import UIKit
import ActivityKit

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

    // MARK: v3.27 被打断后自动续播（微信语音 / 来电 / 看视频之后不用手动点）
    /// 打断结束后的看门狗：反复确认真的出声了，没出声就重建链路
    private var autoResumeTimer: Timer?
    private var autoResumeTicks = 0
    /// 打断恢复期间向系统申请的后台时间，避免刚恢复就被挂起
    private var recoveryBackgroundTask: UIBackgroundTaskIdentifier = .invalid

    /// 淡入淡出渐变
    private var fadeTimer: Timer?
    private var fadeGeneration = 0
    private var isFadingOut = false

    /// 主 App 与小组件共享的设置域（配合 ldid 注入的 App Group 权限）
    private static let widgetSuiteName = "group.com.localmusicplayer.app"

    /// 网络收音机：锁屏 / 车机远程命令共用一套，靠它的 isActive 判断现在谁在出声
    weak var radio: RadioEngine?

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

        // 灵动岛跟 App 走：启动先清残留卡片；退后台没在播就收；App 退出一律收
        if #available(iOS 16.2, *) {
            LiveActivityBridge.shared.clearResidualActivities()
            LiveActivityBridge.shared.playingCheck = { [weak self] in
                guard let self else { return false }
                return self.isPlaying || (self.radio?.isActive ?? false)
            }
            LiveActivityBridge.shared.startLifecycleObserving { [weak self] in
                guard let self else { return false }
                return self.isPlaying || (self.radio?.isActive ?? false)
            }
        }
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
        // 本地音频要出声，先把收音机让出来
        radio?.stopForLocalPlayback()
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

    /// 收音机要出声时，把本地播放让出来：立即静音（不做淡出，免得和电台叠在一起）
    func silenceForRadio() {
        cancelFade()
        playerNode.volume = 1
        if playerNode.isPlaying { playerNode.pause() }
        isPlaying = false
        wasPlayingBeforeInterruption = false
        stopDisplayTimer()
        savePlaybackState()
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
        radio?.stopForLocalPlayback()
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

    func restore(from tracks: [Track], autoPlay: Bool = true) {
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
        if autoPlay {
            play(track, in: tracks)
            if position > 1, position < duration - 1 {
                seek(to: position)
            }
        } else {
            // 只把上次那首装回来、停在原来那秒，不自己出声
            prepare(track, in: tracks, position: position)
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
        radio?.stopForLocalPlayback()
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
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = 1.0
        info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
        // 告诉系统「这是列表里的第几首、一共几首」，锁屏才会画出上一首 / 下一首
        if queue.count > 1 {
            info[MPNowPlayingInfoPropertyPlaybackQueueCount] = queue.count
            info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = max(0, min(index, queue.count - 1))
        }
        if let artwork {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: artwork.size) { _ in artwork }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
    }

    private func registerRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.radio?.isActive == true {
                    self.radio?.resume()
                } else {
                    self.resume()
                }
            }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.radio?.isActive == true {
                    self.radio?.pause()
                } else {
                    self.pause()
                }
            }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.radio?.isActive == true {
                    self.radio?.toggle()
                } else {
                    self.togglePlayPause()
                }
            }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.radio?.isActive == true {
                    self.radio?.nextStation()
                } else {
                    self.next()
                }
            }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.radio?.isActive == true {
                    self.radio?.previousStation()
                } else {
                    self.previous()
                }
            }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let position = event.positionTime
            Task { @MainActor in
                guard let self else { return }
                // 直播流没有进度可拖
                if self.radio?.isActive == true { return }
                self.seek(to: position)
            }
            return .success
        }

        // 听书常用：车机和锁屏上的 15 秒快进 / 快退
        center.skipForwardCommand.preferredIntervals = [NSNumber(value: 15)]
        center.skipForwardCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.radio?.isActive == true { return }
                self.skip(by: 15)
            }
            return .success
        }
        center.skipBackwardCommand.preferredIntervals = [NSNumber(value: 15)]
        center.skipBackwardCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.radio?.isActive == true { return }
                self.skip(by: -15)
            }
            return .success
        }

        // 锁屏上必须明确打开这些按钮，否则部分系统版本不显示上一首 / 下一首
        setRemoteRadioMode(false)
    }

    /// 锁屏按钮模式：本地歌能拖进度；电台是直播，进度条关闭。
    /// 前后 15 秒的按钮一律关掉——系统会用它顶掉锁屏上的上一首 / 下一首
    func setRemoteRadioMode(_ isRadio: Bool) {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.nextTrackCommand.isEnabled = true
        center.previousTrackCommand.isEnabled = true
        center.changePlaybackPositionCommand.isEnabled = !isRadio
        center.skipForwardCommand.isEnabled = false
        center.skipBackwardCommand.isEnabled = false
    }

    /// 回到前台时补一次恢复（防止系统没送到中断结束通知）
    func resumeIfInterrupted() {
        guard wasPlayingBeforeInterruption, !isPlaying, current != nil else { return }
        wasPlayingBeforeInterruption = false
        Task { await resumeAfterInterruption(attempt: 0) }
    }

    // MARK: v3.27 打断后自动续播（不依赖用户回到 App）

    /// 打断恢复期间向系统要一段后台时间；拿不到也不影响主流程
    private func beginRecoveryWindow() {
        guard recoveryBackgroundTask == .invalid else { return }
        recoveryBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "resumeAfterInterruption") { [weak self] in
            Task { @MainActor in self?.endRecoveryWindow() }
        }
    }

    private func endRecoveryWindow() {
        guard recoveryBackgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(recoveryBackgroundTask)
        recoveryBackgroundTask = .invalid
    }

    /// 打断结束后 60 秒内反复核对：该播却没播（或被系统静音成假播放）就接回来
    private func startAutoResumeWatchdog() {
        autoResumeTimer?.invalidate()
        autoResumeTicks = 0
        beginRecoveryWindow()
        autoResumeTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.tickAutoResume()
            }
        }
    }

    private func tickAutoResume() {
        autoResumeTicks += 1
        if autoResumeTicks > 40 {
            stopAutoResumeWatchdog()
            return
        }
        guard wasPlayingBeforeInterruption, current != nil else {
            stopAutoResumeWatchdog()
            return
        }
        if !isPlaying {
            // 该播但没播：先把会话抢回来再续
            Task { await resumeAfterInterruption(attempt: 0) }
        } else if !playerNode.isPlaying {
            // 界面显示在播、其实已经被系统静音成假播放：整条链路重建
            rebuildAndResume()
        } else {
            // 真的出声了，收工
            wasPlayingBeforeInterruption = false
            stopAutoResumeWatchdog()
        }
    }

    private func stopAutoResumeWatchdog() {
        autoResumeTimer?.invalidate()
        autoResumeTimer = nil
        autoResumeTicks = 0
        endRecoveryWindow()
    }

    /// 彻底重建播放链路：把会话重新激活，重新加载当前这首，再回到原进度
    private func rebuildAndResume() {
        guard let track = current else { return }
        let position = elapsed
        try? AVAudioSession.sharedInstance().setActive(true)
        load(track)
        if position > 0.5 {
            seek(to: position)
        }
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
                    // v3.27：原来这里先 sleep 0.5 秒再恢复，App 在后台时这点时间足够被系统挂起，
                    // 于是只能等用户切回 App 才出声；改成不等待 + 争取后台时间 + 看门狗反复确认
                    guard self.wasPlayingBeforeInterruption else { return }
                    self.beginRecoveryWindow()
                    await self.resumeAfterInterruption(attempt: 0)
                    self.startAutoResumeWatchdog()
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

        // v3.27 别的 App 的音频（微信语音、视频）放完了：系统会通知我们把声音接回来。
        // 微信发语音这条路径经常只走到这里、不送 interruption ended，所以必须有这一条。
        observers.append(center.addObserver(
            forName: AVAudioSession.silenceSecondaryAudioHintNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let info = note.userInfo,
                  let raw = info[AVAudioSessionSilenceSecondaryAudioHintTypeKey] as? UInt,
                  let type = AVAudioSession.SilenceSecondaryAudioHintType(rawValue: raw),
                  type == .end else { return }
            Task { @MainActor in
                guard let self else { return }
                guard self.current != nil else { return }
                // 真在做声就什么都不用做
                if self.isPlaying && self.playerNode.isPlaying { return }
                if self.wasPlayingBeforeInterruption && !self.isPlaying {
                    // 被打断后一直没接回来
                    self.beginRecoveryWindow()
                    await self.resumeAfterInterruption(attempt: 0)
                    self.startAutoResumeWatchdog()
                } else if self.isPlaying && !self.playerNode.isPlaying {
                    // 界面显示在播、其实被别的 App 静音成了假播放
                    self.rebuildAndResume()
                    self.wasPlayingBeforeInterruption = true
                    self.startAutoResumeWatchdog()
                }
                // 其余情况（用户自己按了暂停）一律不动，绝不自己出声
            }
        })

        // v3.27 系统回收过音频资源（接完电话、长时间被打断后常见）：会话要重配，链路要重建
        observers.append(center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.configureSession()
                if self.wasPlayingBeforeInterruption, self.current != nil {
                    self.rebuildAndResume()
                    self.startAutoResumeWatchdog()
                }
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
            // 收音机在播时别把它的信息擦掉
            if radio?.isActive == true { return }
            suite.removeObject(forKey: "widgetTitle")
            suite.removeObject(forKey: "widgetSubtitle")
            suite.removeObject(forKey: "widgetPosition")
            suite.removeObject(forKey: "widgetDuration")
            suite.removeObject(forKey: "widgetPlaying")
            suite.removeObject(forKey: "widgetUpdated")
            if #available(iOS 16.2, *) { LiveActivityBridge.shared.endAllNow() }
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

        // 灵动岛 / 锁屏活动卡片跟着当前歌走
        if #available(iOS 16.2, *) {
            LiveActivityBridge.shared.sync(kind: "music",
                                           title: current.title,
                                           subtitle: subtitle,
                                           isPlaying: isPlaying,
                                           isRadio: false,
                                           position: elapsed,
                                           duration: duration)
        }
    }
}


// MARK: - 网络收音机

/// 一个网络电台
struct RadioStation: Identifiable, Hashable {
    let name: String
    let url: String
    let region: String
    var custom: Bool = false
    var id: String { url }
}

/// 电台清单：内置全国电台 + 用户自己加的台
enum RadioCatalog {

    /// 列表置顶的常用台
    static let pinnedNames: [String] = [
        "中国之声", "经济之声", "音乐之声", "江苏交通广播",
        "江苏新闻广播", "江苏故事广播", "上海新闻广播", "浙江交通之声"
    ]

    private static let customKey = "radioCustomStations"

    /// 内置电台（地址都已逐个验证能打开）
    static let builtin: [RadioStation] = [
        RadioStation(name: "中国之声", url: "https://ngcdn001.cnr.cn/live/zgzs/index.m3u8", region: "央广"),
        RadioStation(name: "经济之声", url: "https://ngcdn001.cnr.cn/live/jjzs/index.m3u8", region: "央广"),
        RadioStation(name: "音乐之声", url: "https://ngcdn001.cnr.cn/live/yyzs/index.m3u8", region: "央广"),
        RadioStation(name: "文艺之声", url: "https://ngcdn001.cnr.cn/live/wyzs/index.m3u8", region: "央广"),
        RadioStation(name: "都市之声", url: "https://ngcdn001.cnr.cn/live/dszs/index.m3u8", region: "央广"),
        RadioStation(name: "乡村之声", url: "https://ngcdn001.cnr.cn/live/xczs/index.m3u8", region: "央广"),
        // v3.26 央广补齐（地址逐个验证过首行 #EXTM3U）
        RadioStation(name: "中国交通广播", url: "https://ngcdn001.cnr.cn/live/gsgljtgb/index.m3u8", region: "央广"),
        RadioStation(name: "老年之声", url: "https://ngcdn001.cnr.cn/live/lnzs/index.m3u8", region: "央广"),
        RadioStation(name: "中华之声", url: "https://ngcdn001.cnr.cn/live/zhzs/index.m3u8", region: "央广"),
        RadioStation(name: "神州之声", url: "https://ngcdn001.cnr.cn/live/szzs/index.m3u8", region: "央广"),
        RadioStation(name: "华夏之声", url: "https://ngcdn001.cnr.cn/live/hxzs/index.m3u8", region: "央广"),
        RadioStation(name: "香港之声", url: "https://ngcdn001.cnr.cn/live/xgzs/index.m3u8", region: "央广"),
        RadioStation(name: "民族之声", url: "https://ngcdn001.cnr.cn/live/mzzs/index.m3u8", region: "央广"),
        RadioStation(name: "藏语广播", url: "https://ngcdn001.cnr.cn/live/zygb/index.m3u8", region: "央广"),
        RadioStation(name: "维语广播", url: "https://ngcdn001.cnr.cn/live/wygb/index.m3u8", region: "央广"),
        RadioStation(name: "环球资讯广播", url: "https://sk.cri.cn/905.m3u8", region: "央广"),
        RadioStation(name: "北京京津冀之声", url: "https://satellitepull.cnr.cn/live/wxbjcsfwgl/playlist.m3u8", region: "北京"),
        RadioStation(name: "河北综合广播", url: "https://satellitepull.cnr.cn/live/wxhebzhgb/playlist.m3u8", region: "河北"),
        RadioStation(name: "河北经济广播", url: "https://satellitepull.cnr.cn/live/wxhebjjgb/playlist.m3u8", region: "河北"),
        RadioStation(name: "河北交通广播", url: "https://satellitepull.cnr.cn/live/wxhebjtgb/playlist.m3u8", region: "河北"),
        RadioStation(name: "河北音乐广播", url: "https://satellitepull.cnr.cn/live/wxhebyygb/playlist.m3u8", region: "河北"),
        RadioStation(name: "河北生活广播", url: "https://satellitepull.cnr.cn/live/wxhebshgb/playlist.m3u8", region: "河北"),
        RadioStation(name: "河北文艺广播", url: "https://satellitepull.cnr.cn/live/wxhebwygb/playlist.m3u8", region: "河北"),
        RadioStation(name: "山西综合广播", url: "https://satellitepull.cnr.cn/live/wxssxxwgb/playlist.m3u8", region: "山西"),
        RadioStation(name: "内蒙古音乐之声", url: "https://satellitepull.cnr.cn/live/wx32nmgyygb/playlist.m3u8", region: "内蒙古"),
        RadioStation(name: "内蒙古蒙古语广播", url: "https://satellitepull.cnr.cn/live/wx32nmgmygb/playlist.m3u8", region: "内蒙古"),
        RadioStation(name: "内蒙古绿野之声广播", url: "https://satellitepull.cnr.cn/live/wx32nmglyzs/playlist.m3u8", region: "内蒙古"),
        RadioStation(name: "内蒙古新闻综合广播", url: "https://satellitepull.cnr.cn/live/wx32nmghyzhxwgb/playlist.m3u8", region: "内蒙古"),
        RadioStation(name: "内蒙古交通之声广播", url: "https://satellitepull.cnr.cn/live/wx32nmgjtgb/playlist.m3u8", region: "内蒙古"),
        RadioStation(name: "内蒙古对外广播", url: "https://satellitepull.cnr.cn/live/wx32nmgdwgb/playlist.m3u8", region: "内蒙古"),
        RadioStation(name: "呼伦贝尔蒙语广播", url: "https://satellitepull.cnr.cn/live/wx32nmghlbemygb/playlist.m3u8", region: "内蒙古"),
        RadioStation(name: "呼伦贝尔汉语广播", url: "https://satellitepull.cnr.cn/live/wx32nmghlbehygb/playlist.m3u8", region: "内蒙古"),
        RadioStation(name: "蒙古语综合广播", url: "https://satellitepull.cnr.cn/live/wx32nmgmyxwgb/playlist.m3u8", region: "内蒙古"),
        RadioStation(name: "辽宁综合广播", url: "https://satellitepull.cnr.cn/live/wxlnzhgb/playlist.m3u8", region: "辽宁"),
        RadioStation(name: "辽宁交通广播", url: "https://satellitepull.cnr.cn/live/wxlnjtgb/playlist.m3u8", region: "辽宁"),
        RadioStation(name: "辽宁经济广播", url: "https://satellitepull.cnr.cn/live/wxlnjjtb/playlist.m3u8", region: "辽宁"),
        RadioStation(name: "辽宁乡村广播", url: "https://satellitepull.cnr.cn/live/wxlnxcgb/playlist.m3u8", region: "辽宁"),
        RadioStation(name: "辽宁文艺广播", url: "https://satellitepull.cnr.cn/live/wxlnwygb/playlist.m3u8", region: "辽宁"),
        RadioStation(name: "吉林新闻综合广播", url: "https://satellitepull.cnr.cn/live/wxjlxwzhgb/playlist.m3u8", region: "吉林"),
        RadioStation(name: "吉林乡村广播", url: "https://satellitepull.cnr.cn/live/wxjlxcgb/playlist.m3u8", region: "吉林"),
        RadioStation(name: "吉林交通广播", url: "https://satellitepull.cnr.cn/live/wxjljtgb/playlist.m3u8", region: "吉林"),
        RadioStation(name: "吉林经济广播", url: "https://satellitepull.cnr.cn/live/wxjljjgb/playlist.m3u8", region: "吉林"),
        RadioStation(name: "延边新闻广播", url: "https://satellitepull.cnr.cn/live/wxybxwgb/playlist.m3u8", region: "吉林"),
        RadioStation(name: "延边文艺生活广播", url: "https://satellitepull.cnr.cn/live/wxybwyshgb/playlist.m3u8", region: "吉林"),
        RadioStation(name: "黑龙江新闻广播", url: "https://satellitepull.cnr.cn/live/wx32hljxwgb/playlist.m3u8", region: "黑龙江"),
        RadioStation(name: "黑龙江女性广播", url: "https://satellitepull.cnr.cn/live/wx32hljnxgb/playlist.m3u8", region: "黑龙江"),
        RadioStation(name: "黑龙江音乐广播", url: "https://satellitepull.cnr.cn/live/wx32hljyygb/playlist.m3u8", region: "黑龙江"),
        RadioStation(name: "黑龙江高校广播", url: "https://satellitepull.cnr.cn/live/wx32hljgxgb/playlist.m3u8", region: "黑龙江"),
        RadioStation(name: "黑龙江朝语广播", url: "https://satellitepull.cnr.cn/live/wx32hljcygb/playlist.m3u8", region: "黑龙江"),
        RadioStation(name: "黑龙江爱家频道广播", url: "https://satellitepull.cnr.cn/live/wx32hljajgb/playlist.m3u8", region: "黑龙江"),
        RadioStation(name: "黑龙江私家车频道广播", url: "https://satellitepull.cnr.cn/live/wx32hljsjcgb/playlist.m3u8", region: "黑龙江"),
        RadioStation(name: "黑龙江乡村广播", url: "https://satellitepull.cnr.cn/live/wx32hljxcgb/playlist.m3u8", region: "黑龙江"),
        RadioStation(name: "黑龙江交通广播", url: "https://satellitepull.cnr.cn/live/wx32hljjtgb/playlist.m3u8", region: "黑龙江"),
        RadioStation(name: "上海东方广播电台", url: "https://satellitepull.cnr.cn/live/wx32dfgbdt/playlist.m3u8", region: "上海"),
        RadioStation(name: "上海新闻广播", url: "https://satellitepull.cnr.cn/live/wx32shrmgb/playlist.m3u8", region: "上海"),
        // v3.26 上海台补齐（上海广播电视台 / 阿基米德 / 蜻蜓 三个源，逐个验证过是实时直播）
        RadioStation(name: "上海交通广播 FM105.7", url: "https://live.xmcdn.com/live/59/64.m3u8", region: "上海"),
        RadioStation(name: "上海动感101 FM101.7", url: "https://live.xmcdn.com/live/53/64.m3u8", region: "上海"),
        RadioStation(name: "上海经典947 FM94.7", url: "https://live.xmcdn.com/live/54/64.m3u8", region: "上海"),
        RadioStation(name: "上海Love Radio FM103.7", url: "https://live.xmcdn.com/live/55/64.m3u8", region: "上海"),
        RadioStation(name: "上海戏剧曲艺广播 AM1197", url: "https://live.xmcdn.com/live/60/64.m3u8", region: "上海"),
        RadioStation(name: "上海城市沸点 FM100.1", url: "https://live.xmcdn.com/live/1236/64.m3u8", region: "上海"),
        RadioStation(name: "上海浦东东上海之声 FM106.5", url: "https://live.xmcdn.com/live/1239/64.m3u8", region: "上海"),
        RadioStation(name: "上海东广新闻台", url: "https://ls.qingting.fm/live/275.m3u8", region: "上海"),
        RadioStation(name: "江苏新闻综合广播", url: "https://satellitepull.cnr.cn/live/wx32jsxwzhgb/playlist.m3u8", region: "江苏"),
        RadioStation(name: "江苏新闻广播", url: "https://satellitepull.cnr.cn/live/wx32jsxwgb/playlist.m3u8", region: "江苏"),
        RadioStation(name: "江苏经典流行音乐", url: "https://satellitepull.cnr.cn/live/wx32jsjdlxyy/playlist.m3u8", region: "江苏"),
        RadioStation(name: "江苏音乐广播", url: "https://satellitepull.cnr.cn/live/wx32jsyygb/playlist.m3u8", region: "江苏"),
        RadioStation(name: "江苏文艺广播", url: "https://satellitepull.cnr.cn/live/wx32jswygb/playlist.m3u8", region: "江苏"),
        RadioStation(name: "江苏金陵之声", url: "https://satellitepull.cnr.cn/live/wx32jsqctp/playlist.m3u8", region: "江苏"),
        RadioStation(name: "江苏交通广播", url: "https://satellitepull.cnr.cn/live/wx32jsjtgb/playlist.m3u8", region: "江苏"),
        RadioStation(name: "江苏财经广播", url: "https://satellitepull.cnr.cn/live/wx32jscjgb/playlist.m3u8", region: "江苏"),
        RadioStation(name: "江苏健康广播", url: "https://satellitepull.cnr.cn/live/wx32jsjkgb/playlist.m3u8", region: "江苏"),
        RadioStation(name: "江苏故事广播", url: "https://satellitepull.cnr.cn/live/wx32jsgsgb/playlist.m3u8", region: "江苏"),
        RadioStation(name: "浙江交通之声", url: "https://satellitepull.cnr.cn/live/wxzjjtgb/playlist.m3u8", region: "浙江"),
        RadioStation(name: "浙江女主播电台", url: "https://satellitepull.cnr.cn/live/wxzj1045/playlist.m3u8", region: "浙江"),
        RadioStation(name: "浙江之声", url: "https://satellitepull.cnr.cn/live/wxzjzs/playlist.m3u8", region: "浙江"),
        RadioStation(name: "浙江民生996", url: "https://satellitepull.cnr.cn/live/wxzjmsgb/playlist.m3u8", region: "浙江"),
        RadioStation(name: "浙江经济广播", url: "https://satellitepull.cnr.cn/live/wxzjjjgb/playlist.m3u8", region: "浙江"),
        RadioStation(name: "浙江城市之声", url: "https://satellitepull.cnr.cn/live/wxzjcszs/playlist.m3u8", region: "浙江"),
        RadioStation(name: "浙江悦动之音", url: "https://satellitepull.cnr.cn/live/wxzj968/playlist.m3u8", region: "浙江"),
        RadioStation(name: "安徽新闻广播", url: "https://satellitepull.cnr.cn/live/wxahxxgb/playlist.m3u8", region: "安徽"),
        RadioStation(name: "安徽经济广播", url: "https://satellitepull.cnr.cn/live/wxahjjgb/playlist.m3u8", region: "安徽"),
        RadioStation(name: "安徽音乐广播", url: "https://satellitepull.cnr.cn/live/wxahyygb/playlist.m3u8", region: "安徽"),
        RadioStation(name: "安徽生活广播", url: "https://satellitepull.cnr.cn/live/wxahshgb/playlist.m3u8", region: "安徽"),
        RadioStation(name: "安徽交通广播", url: "https://satellitepull.cnr.cn/live/wxahjtgb/playlist.m3u8", region: "安徽"),
        RadioStation(name: "安徽农村广播", url: "https://satellitepull.cnr.cn/live/wxahncgb/playlist.m3u8", region: "安徽"),
        RadioStation(name: "安徽小说评书广播", url: "https://satellitepull.cnr.cn/live/wxahxspsgb/playlist.m3u8", region: "安徽"),
        RadioStation(name: "安徽戏曲广播", url: "https://satellitepull.cnr.cn/live/wxahxqgb/playlist.m3u8", region: "安徽"),
        RadioStation(name: "安徽旅游广播", url: "https://satellitepull.cnr.cn/live/wxahlygb/playlist.m3u8", region: "安徽"),
        RadioStation(name: "福建交通广播", url: "https://satellitepull.cnr.cn/live/wx32fjdnjtgb/playlist.m3u8", region: "福建"),
        RadioStation(name: "福建经济电台961", url: "https://satellitepull.cnr.cn/live/wx32fjdnjjgb/playlist.m3u8", region: "福建"),
        RadioStation(name: "福建新闻广播", url: "https://satellitepull.cnr.cn/live/wx32fjxwgb/playlist.m3u8", region: "福建"),
        RadioStation(name: "福建都市广播", url: "https://satellitepull.cnr.cn/live/wx32fjdndsgb/playlist.m3u8", region: "福建"),
        RadioStation(name: "福建东南广播", url: "https://satellitepull.cnr.cn/live/wx32fjdngb/playlist.m3u8", region: "福建"),
        RadioStation(name: "江西新闻广播", url: "https://satellitepull.cnr.cn/live/wx32jiangxxwgb/playlist.m3u8", region: "江西"),
        RadioStation(name: "江西交通广播", url: "https://satellitepull.cnr.cn/live/wx32jiangxjtgb/playlist.m3u8", region: "江西"),
        RadioStation(name: "江西音乐广播", url: "https://satellitepull.cnr.cn/live/wx32jiangxyygb/playlist.m3u8", region: "江西"),
        RadioStation(name: "山东交通广播", url: "https://satellitepull.cnr.cn/live/wxsdjtgb/playlist.m3u8", region: "山东"),
        RadioStation(name: "山东体育休闲广播", url: "https://satellitepull.cnr.cn/live/wxsdtyxxgb/playlist.m3u8", region: "山东"),
        RadioStation(name: "山东乡村广播", url: "https://satellitepull.cnr.cn/live/wxsdxcgb/playlist.m3u8", region: "山东"),
        RadioStation(name: "山东经济广播", url: "https://satellitepull.cnr.cn/live/wxsdjjgb/playlist.m3u8", region: "山东"),
        RadioStation(name: "山东文艺广播", url: "https://satellitepull.cnr.cn/live/wxsdwyssgb/playlist.m3u8", region: "山东"),
        RadioStation(name: "山东音乐广播", url: "https://satellitepull.cnr.cn/live/wxsdyygb/playlist.m3u8", region: "山东"),
        RadioStation(name: "河南新闻广播", url: "https://satellitepull.cnr.cn/live/wxhnxwgb/playlist.m3u8", region: "河南"),
        RadioStation(name: "河南戏曲广播", url: "https://satellitepull.cnr.cn/live/wxhnxqgb/playlist.m3u8", region: "河南"),
        RadioStation(name: "河南农村广播", url: "https://satellitepull.cnr.cn/live/wxhnncgb/playlist.m3u8", region: "河南"),
        RadioStation(name: "河南旅游广播", url: "https://satellitepull.cnr.cn/live/wxhnlygb/playlist.m3u8", region: "河南"),
        RadioStation(name: "河南经济广播", url: "https://satellitepull.cnr.cn/live/wxhnjjgb/playlist.m3u8", region: "河南"),
        RadioStation(name: "河南信息广播", url: "https://satellitepull.cnr.cn/live/wxhnxxgb/playlist.m3u8", region: "河南"),
        RadioStation(name: "湖北之声", url: "https://satellitepull.cnr.cn/live/wx32hubzsgb/playlist.m3u8", region: "湖北"),
        RadioStation(name: "湖北经典音乐", url: "https://satellitepull.cnr.cn/live/wx32hubyygb/playlist.m3u8", region: "湖北"),
        RadioStation(name: "湖北经济广播", url: "https://satellitepull.cnr.cn/live/wx32hubjjgb/playlist.m3u8", region: "湖北"),
        RadioStation(name: "湖南新闻频道", url: "https://satellitepull.cnr.cn/live/wx32hunxwgb/playlist.m3u8", region: "湖南"),
        RadioStation(name: "湖南电台潇湘之声", url: "https://satellitepull.cnr.cn/live/wx32hunyygb/playlist.m3u8", region: "湖南"),
        RadioStation(name: "广东新闻广播", url: "https://satellitepull.cnr.cn/live/wxgdxwgb/playlist.m3u8", region: "广东"),
        RadioStation(name: "广东股市广播", url: "https://satellitepull.cnr.cn/live/wxgdgsgb/playlist.m3u8", region: "广东"),
        RadioStation(name: "广东音乐之声", url: "https://satellitepull.cnr.cn/live/wxgdyyzs/playlist.m3u8", region: "广东"),
        RadioStation(name: "广东文体广播", url: "https://satellitepull.cnr.cn/live/wxgdwtgb/playlist.m3u8", region: "广东"),
        RadioStation(name: "广东城市之声", url: "https://satellitepull.cnr.cn/live/wxgdcszs/playlist.m3u8", region: "广东"),
        RadioStation(name: "广东南粤之声", url: "https://satellitepull.cnr.cn/live/wxnyzs/playlist.m3u8", region: "广东"),
        RadioStation(name: "广东珠江经济台", url: "https://satellitepull.cnr.cn/live/wxgdzjjjt/playlist.m3u8", region: "广东"),
        RadioStation(name: "广东南方生活广播", url: "https://satellitepull.cnr.cn/live/wxgdnfshgb/playlist.m3u8", region: "广东"),
        RadioStation(name: "广东羊城交通广播", url: "https://satellitepull.cnr.cn/live/wxgdycjtt/playlist.m3u8", region: "广东"),
        RadioStation(name: "深圳交通频率", url: "https://satellitepull.cnr.cn/live/wxszjjpl/playlist.m3u8", region: "广东"),
        RadioStation(name: "深圳私家车广播", url: "https://satellitepull.cnr.cn/live/wxszsjcgb/playlist.m3u8", region: "广东"),
        RadioStation(name: "深圳飞扬971", url: "https://satellitepull.cnr.cn/live/wxszfy971/playlist.m3u8", region: "广东"),
        RadioStation(name: "广西人民广播", url: "https://satellitepull.cnr.cn/live/wx32gxrmgb/playlist.m3u8", region: "广西"),
        RadioStation(name: "广西经济广播", url: "https://satellitepull.cnr.cn/live/wx32gxjjgb/playlist.m3u8", region: "广西"),
        RadioStation(name: "广西教育生活广播", url: "https://satellitepull.cnr.cn/live/wx32gbjyshgb/playlist.m3u8", region: "广西"),
        RadioStation(name: "广西文艺广播", url: "https://satellitepull.cnr.cn/live/wx32gxwygb/playlist.m3u8", region: "广西"),
        RadioStation(name: "广西交通广播", url: "https://satellitepull.cnr.cn/live/wx32gxjtgb/playlist.m3u8", region: "广西"),
        RadioStation(name: "广西对外广播", url: "https://satellitepull.cnr.cn/live/wx32gxdwgb/playlist.m3u8", region: "广西"),
        RadioStation(name: "海南音乐广播", url: "https://satellitepull.cnr.cn/live/wxhainyygb/playlist.m3u8", region: "海南"),
        RadioStation(name: "海南交通广播", url: "https://satellitepull.cnr.cn/live/wxhainjtgb/playlist.m3u8", region: "海南"),
        RadioStation(name: "海南新闻广播", url: "https://satellitepull.cnr.cn/live/wxhainxwgb/playlist.m3u8", region: "海南"),
        RadioStation(name: "重庆音乐广播", url: "https://satellitepull.cnr.cn/live/wxcqyygb/playlist.m3u8", region: "重庆"),
        RadioStation(name: "重庆文艺广播", url: "https://satellitepull.cnr.cn/live/wxcqwygb/playlist.m3u8", region: "重庆"),
        RadioStation(name: "重庆经济广播", url: "https://satellitepull.cnr.cn/live/wxcqjjgb/playlist.m3u8", region: "重庆"),
        RadioStation(name: "重庆新闻广播", url: "https://satellitepull.cnr.cn/live/wxcqxwgb/playlist.m3u8", region: "重庆"),
        RadioStation(name: "重庆都市广播", url: "https://satellitepull.cnr.cn/live/wxcqdsgb/playlist.m3u8", region: "重庆"),
        RadioStation(name: "四川交通广播", url: "https://satellitepull.cnr.cn/live/wxscjtgb/playlist.m3u8", region: "四川"),
        RadioStation(name: "四川民族频率", url: "https://satellitepull.cnr.cn/live/wxscmzgb/playlist.m3u8", region: "四川"),
        RadioStation(name: "四川综合广播", url: "https://satellitepull.cnr.cn/live/wxsczhgb/playlist.m3u8", region: "四川"),
        RadioStation(name: "贵州综合广播", url: "https://satellitepull.cnr.cn/live/wx32gzwxwzhgb/playlist.m3u8", region: "贵州"),
        RadioStation(name: "贵州经济广播", url: "https://satellitepull.cnr.cn/live/wx32gzjjgb/playlist.m3u8", region: "贵州"),
        RadioStation(name: "贵州音乐广播", url: "https://satellitepull.cnr.cn/live/wx32gzyygb/playlist.m3u8", region: "贵州"),
        RadioStation(name: "贵州旅游广播", url: "https://satellitepull.cnr.cn/live/wx32gzlygb/playlist.m3u8", region: "贵州"),
        RadioStation(name: "贵州故事广播", url: "https://satellitepull.cnr.cn/live/wx32gzgsgb/playlist.m3u8", region: "贵州"),
        RadioStation(name: "贵州都市广播", url: "https://satellitepull.cnr.cn/live/wx32gzqcgb/playlist.m3u8", region: "贵州"),
        RadioStation(name: "云南交通广播", url: "https://satellitepull.cnr.cn/live/wxynjtgb/playlist.m3u8", region: "云南"),
        RadioStation(name: "云南音乐广播", url: "https://satellitepull.cnr.cn/live/wxynyygb/playlist.m3u8", region: "云南"),
        RadioStation(name: "云南新闻广播", url: "https://satellitepull.cnr.cn/live/wxynxwgb/playlist.m3u8", region: "云南"),
        RadioStation(name: "云南经济广播", url: "https://satellitepull.cnr.cn/live/wxynjjgb/playlist.m3u8", region: "云南"),
        RadioStation(name: "云南民族广播", url: "https://satellitepull.cnr.cn/live/wxynmzgb/playlist.m3u8", region: "云南"),
        RadioStation(name: "西藏藏语广播", url: "https://satellitepull.cnr.cn/live/wxxzzygb/playlist.m3u8", region: "西藏"),
        RadioStation(name: "西藏汉语广播", url: "https://satellitepull.cnr.cn/live/wxxzhygb/playlist.m3u8", region: "西藏"),
        RadioStation(name: "西藏对外交通广播", url: "https://satellitepull.cnr.cn/live/wxxzdwjtgb/playlist.m3u8", region: "西藏"),
        RadioStation(name: "西藏藏语康巴方言", url: "https://satellitepull.cnr.cn/live/wxxzzykbfy/playlist.m3u8", region: "西藏"),
        RadioStation(name: "西藏都市生活广播", url: "https://satellitepull.cnr.cn/live/wxxzdsshgb/playlist.m3u8", region: "西藏"),
        RadioStation(name: "陕西音乐广播", url: "https://satellitepull.cnr.cn/live/wxsxxyygb/playlist.m3u8", region: "陕西"),
        RadioStation(name: "陕西交通广播", url: "https://satellitepull.cnr.cn/live/wxsxxjtgb/playlist.m3u8", region: "陕西"),
        RadioStation(name: "陕西农村广播", url: "https://satellitepull.cnr.cn/live/wxsxxncgb/playlist.m3u8", region: "陕西"),
        RadioStation(name: "陕西青春广播", url: "https://satellitepull.cnr.cn/live/wxsxxqcgb/playlist.m3u8", region: "陕西"),
        RadioStation(name: "陕西新闻广播", url: "https://satellitepull.cnr.cn/live/wxsxxxwgb/playlist.m3u8", region: "陕西"),
        RadioStation(name: "陕西经济广播", url: "https://satellitepull.cnr.cn/live/wxsxxjjgb/playlist.m3u8", region: "陕西"),
        RadioStation(name: "甘肃新闻综合广播", url: "https://satellitepull.cnr.cn/live/wxgsxwzhgb/playlist.m3u8", region: "甘肃"),
        RadioStation(name: "甘肃农村广播", url: "https://satellitepull.cnr.cn/live/wxgsncgb/playlist.m3u8", region: "甘肃"),
        RadioStation(name: "甘肃交通广播", url: "https://satellitepull.cnr.cn/live/wxgsjtgb/playlist.m3u8", region: "甘肃"),
        RadioStation(name: "甘肃都市调频", url: "https://satellitepull.cnr.cn/live/wxgsdstb/playlist.m3u8", region: "甘肃"),
        RadioStation(name: "甘肃青春调频", url: "https://satellitepull.cnr.cn/live/wxgsqcgb/playlist.m3u8", region: "甘肃"),
        RadioStation(name: "甘肃黄河之声", url: "https://satellitepull.cnr.cn/live/wxgshhzs/playlist.m3u8", region: "甘肃"),
        RadioStation(name: "青海交通音乐广播", url: "https://satellitepull.cnr.cn/live/wx32qhjtyygb/playlist.m3u8", region: "青海"),
        RadioStation(name: "青海广播电视台经济广播", url: "https://satellitepull.cnr.cn/live/wx32qhjjgb/playlist.m3u8", region: "青海"),
        RadioStation(name: "青海新闻综合广播 青海之声", url: "https://satellitepull.cnr.cn/live/wx32qhwxzhgb/playlist.m3u8", region: "青海"),
        RadioStation(name: "青海藏语广播", url: "https://satellitepull.cnr.cn/live/wx32qhzygb/playlist.m3u8", region: "青海"),
        RadioStation(name: "宁夏新闻广播", url: "https://satellitepull.cnr.cn/live/wxnxxwgb/playlist.m3u8", region: "宁夏"),
        RadioStation(name: "宁夏音乐广播", url: "https://satellitepull.cnr.cn/live/wxnxyygb/playlist.m3u8", region: "宁夏"),
        RadioStation(name: "新疆新闻广播", url: "https://satellitepull.cnr.cn/live/wxxjxwgb/playlist.m3u8", region: "新疆"),
        RadioStation(name: "新疆交通广播", url: "https://satellitepull.cnr.cn/live/wxxjjtgb/playlist.m3u8", region: "新疆"),
        RadioStation(name: "新疆文化旅游广播", url: "https://satellitepull.cnr.cn/live/wxxjsjcgb/playlist.m3u8", region: "新疆"),
        RadioStation(name: "新疆维语综合广播", url: "https://satellitepull.cnr.cn/live/wxxjwyzhgb/playlist.m3u8", region: "新疆"),
        RadioStation(name: "新疆维吾尔语交通文艺广播", url: "https://satellitepull.cnr.cn/live/wxxjwyjtwygb/playlist.m3u8", region: "新疆"),
        RadioStation(name: "新疆蒙语广播", url: "https://satellitepull.cnr.cn/live/wxxjmygb/playlist.m3u8", region: "新疆"),
        RadioStation(name: "新疆哈语广播", url: "https://satellitepull.cnr.cn/live/wxxjhygb/playlist.m3u8", region: "新疆"),
        RadioStation(name: "新疆柯尔克孜语广播", url: "https://satellitepull.cnr.cn/live/wxxjkygb/playlist.m3u8", region: "新疆"),
        RadioStation(name: "新疆兵团综合广播", url: "https://satellitepull.cnr.cn/live/wxbtzs/playlist.m3u8", region: "新疆"),
        RadioStation(name: "新疆绿色广播", url: "https://satellitepull.cnr.cn/live/wxxjlsgb/playlist.m3u8", region: "新疆"),
    ]

    /// 置顶的常用台（按名字取）
    static func pinnedStations() -> [RadioStation] {
        pinnedNames.compactMap { name in builtin.first { $0.name == name } }
    }

    /// 用户自己加的台
    static func customStations() -> [RadioStation] {
        guard let raw = UserDefaults.standard.array(forKey: customKey) as? [[String: Any]] else { return [] }
        return raw.compactMap { item in
            guard let name = item["name"] as? String,
                  let url = item["url"] as? String,
                  !url.isEmpty else { return nil }
            return RadioStation(name: name, url: url, region: "我的电台", custom: true)
        }
    }

    static func allStations() -> [RadioStation] {
        builtin + customStations()
    }

    /// 添加自定义台；返回空字符串表示成功，否则是错误提示
    static func addCustom(name: String, url: String) -> String {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var cleanURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanURL.isEmpty else { return "地址不能空，贴个 m3u8 或 mp3 直链" }
        let lower = cleanURL.lowercased()
        if !lower.hasPrefix("http://") && !lower.hasPrefix("https://") {
            cleanURL = "https://" + cleanURL
        }
        guard let parsed = URL(string: cleanURL), parsed.host != nil else {
            return "这个地址看起来不完整"
        }
        if cleanName.isEmpty {
            return addCustom(name: "我加的台", url: cleanURL)
        }
        var list = UserDefaults.standard.array(forKey: customKey) as? [[String: Any]] ?? []
        if list.contains(where: { ($0["url"] as? String) == cleanURL }) {
            return "这个地址已经加过了"
        }
        if builtin.contains(where: { $0.url == cleanURL }) {
            return "这个台本来就在列表里"
        }
        list.append(["name": cleanName, "url": cleanURL])
        UserDefaults.standard.set(list, forKey: customKey)
        return ""
    }

    /// 删掉自己加的台：收藏 / 隐藏记录一起清掉
    static func deleteCustom(url: String) {
        var list = UserDefaults.standard.array(forKey: customKey) as? [[String: Any]] ?? []
        list.removeAll { ($0["url"] as? String) == url }
        UserDefaults.standard.set(list, forKey: customKey)
        removeFavorite(url: url)
    }

    // MARK: 收藏的台

    private static let favoriteKey = "radioFavoriteURLs"

    static func favoriteURLs() -> [String] {
        UserDefaults.standard.stringArray(forKey: favoriteKey) ?? []
    }

    static func isFavorite(_ station: RadioStation) -> Bool {
        favoriteURLs().contains(station.url)
    }

    static func toggleFavorite(_ station: RadioStation) {
        if isFavorite(station) {
            removeFavorite(url: station.url)
        } else {
            var list = favoriteURLs()
            list.insert(station.url, at: 0)
            UserDefaults.standard.set(list, forKey: favoriteKey)
        }
    }

    static func removeFavorite(url: String) {
        let list = favoriteURLs().filter { $0 != url }
        UserDefaults.standard.set(list, forKey: favoriteKey)
    }

    /// 收藏的台，按收藏顺序排
    static func favoriteStations() -> [RadioStation] {
        let all = builtin + customStations()
        return favoriteURLs().compactMap { url in all.first { $0.url == url } }
    }

    // MARK: 删掉的内置台（只是从列表藏起来，随时能恢复）

    private static let hiddenKey = "radioHiddenURLs"

    static func hiddenURLs() -> [String] {
        UserDefaults.standard.stringArray(forKey: hiddenKey) ?? []
    }

    static func isHidden(_ station: RadioStation) -> Bool {
        hiddenURLs().contains(station.url)
    }

    static func hide(urls: [String]) {
        var list = hiddenURLs()
        for url in urls where !list.contains(url) { list.append(url) }
        UserDefaults.standard.set(list, forKey: hiddenKey)
    }

    /// 恢复全部删掉的内置台，返回恢复的数量
    static func restoreHidden() -> Int {
        let count = hiddenURLs().count
        UserDefaults.standard.removeObject(forKey: hiddenKey)
        return count
    }

    static func unhide(url: String) {
        let list = hiddenURLs().filter { $0 != url }
        UserDefaults.standard.set(list, forKey: hiddenKey)
    }
}

/// 收音机播放核心：AVPlayer 拉直播流，和本地播放互斥
@MainActor
final class RadioEngine: NSObject, ObservableObject {

    @Published private(set) var station: RadioStation?
    @Published private(set) var isPlaying = false
    @Published private(set) var isBuffering = false
    /// 现在是不是收音机在出声（锁屏 / 车机命令归它管）
    @Published private(set) var isActive = false
    @Published var errorText: String?

    /// 收音机定时关闭
    @Published private(set) var sleepRemaining: TimeInterval = 0
    @Published var sleepNotice: String?

    /// 本地播放器：收音机出声时把它静音
    weak var audio: AudioEngine?
    /// 当前列表，锁屏 / 车机的「上一个下一个」靠它换台
    var stationList: [RadioStation] = []

    private let player = AVPlayer()
    private var itemObs: NSKeyValueObservation?
    private var timeControlObs: NSKeyValueObservation?
    private var observers: [NSObjectProtocol] = []
    private var wasPlayingBeforeInterruption = false

    private var sleepTimer: Timer?
    private var sleepEndDate: Date?

    private static let widgetSuiteName = "group.com.localmusicplayer.app"
    private static let lastStationKey = "radioLastStationURL"

    override init() {
        super.init()
        player.volume = 1
        player.automaticallyWaitsToMinimizeStalling = true
        timeControlObs = player.observe(\.timeControlStatus, options: [.new]) { [weak self] aPlayer, _ in
            let status = aPlayer.timeControlStatus
            Task { @MainActor in
                guard let self, self.isActive else { return }
                self.isPlaying = (status == .playing)
                self.isBuffering = (status == .waitingToPlayAtSpecifiedRate)
                self.updateNowPlaying()
                self.publishToWidget()
            }
        }
        observeSessionEvents()
    }

    // MARK: 播放控制

    func play(_ station: RadioStation) {
        guard let url = URL(string: station.url) else {
            errorText = "这个台地址不对：\(station.url)"
            return
        }

        audio?.silenceForRadio()
        audio?.setRemoteRadioMode(true)
        self.station = station
        errorText = nil
        sleepNotice = nil
        isActive = true
        UserDefaults.standard.set(station.url, forKey: Self.lastStationKey)

        let stationName = station.name
        let item = AVPlayerItem(url: url)

        itemObs?.invalidate()
        itemObs = item.observe(\.status, options: [.new, .initial]) { [weak self] anItem, _ in
            let status = anItem.status
            let reason = anItem.error?.localizedDescription
            Task { @MainActor in
                guard let self else { return }
                switch status {
                case .readyToPlay:
                    self.errorText = nil
                case .failed:
                    self.isPlaying = false
                    self.isBuffering = false
                    self.isActive = false
                    self.errorText = "「\(stationName)」播不了：\(reason ?? "网络断了或这台暂时没信号")"
                default:
                    break
                }
                self.updateNowPlaying()
                self.publishToWidget()
            }
        }

        player.replaceCurrentItem(with: item)
        activateSession()
        player.play()
        isBuffering = true
        updateNowPlaying()
        publishToWidget()
    }

    func resume() {
        guard let station else {
            if let last = Self.lastStation() {
                play(last)
            }
            return
        }
        if player.currentItem == nil {
            play(station)
            return
        }
        audio?.silenceForRadio()
        audio?.setRemoteRadioMode(true)
        isActive = true
        activateSession()
        player.play()
        isBuffering = true
        updateNowPlaying()
        publishToWidget()
    }

    func pause() {
        guard isActive else { return }
        player.pause()
        isPlaying = false
        isBuffering = false
        updateNowPlaying()
        publishToWidget()
    }

    func toggle() {
        if isPlaying || isBuffering { pause() } else { resume() }
    }

    /// 让位给本地播放：停掉电台但记住它，下次点一下还能接着听
    func stopForLocalPlayback() {
        guard isActive || station != nil else { return }
        cancelSleepTimer()
        audio?.setRemoteRadioMode(false)
        player.pause()
        player.replaceCurrentItem(with: nil)
        itemObs?.invalidate()
        itemObs = nil
        isPlaying = false
        isBuffering = false
        isActive = false
    }

    /// 彻底关掉收音机
    func shutdown() {
        cancelSleepTimer()
        audio?.setRemoteRadioMode(false)
        player.pause()
        player.replaceCurrentItem(with: nil)
        itemObs?.invalidate()
        itemObs = nil
        isPlaying = false
        isBuffering = false
        isActive = false
        if audio?.isPlaying != true {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            clearWidgetInfo()
            if #available(iOS 16.2, *) { LiveActivityBridge.shared.endAllNow() }
        }
    }

    func nextStation() {
        let list = stationList.isEmpty ? RadioCatalog.pinnedStations() : stationList
        guard !list.isEmpty else { return }
        let currentIndex = list.firstIndex { $0.id == station?.id } ?? -1
        play(list[(currentIndex + 1) % list.count])
    }

    func previousStation() {
        let list = stationList.isEmpty ? RadioCatalog.pinnedStations() : stationList
        guard !list.isEmpty else { return }
        let currentIndex = list.firstIndex { $0.id == station?.id } ?? 0
        play(list[(currentIndex - 1 + list.count) % list.count])
    }

    /// 冷启动时把上次听的台显示出来（不出声）
    func restoreLastStation() {
        guard station == nil else { return }
        station = Self.lastStation()
    }

    // MARK: 定时关闭收音机

    /// 到点自动关掉收音机（睡觉挂着电台用）
    func setSleepTimer(minutes: Int) {
        cancelSleepTimer()
        guard minutes > 0 else { return }

        sleepNotice = nil
        let end = Date().addingTimeInterval(Double(minutes) * 60)
        sleepEndDate = end
        sleepRemaining = Double(minutes) * 60

        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let endDate = self.sleepEndDate else { return }
                self.sleepRemaining = max(0, endDate.timeIntervalSinceNow)
                if self.sleepRemaining <= 0 {
                    self.cancelSleepTimer()
                    if self.isPlaying || self.isBuffering { self.pause() }
                    self.sleepNotice = "定时到了，收音机已经关掉"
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
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
        }
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    // MARK: 内部

    private static func lastStation() -> RadioStation? {
        guard let url = UserDefaults.standard.string(forKey: lastStationKey) else { return nil }
        return RadioCatalog.allStations().first { $0.url == url }
    }

    private func activateSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [])
        try? session.setActive(true)
    }

    private func updateNowPlaying() {
        guard isActive, let station else { return }
        var info: [String: Any] = [:]
        info[MPMediaItemPropertyTitle] = station.name
        info[MPMediaItemPropertyArtist] = "网络电台 · \(station.region)"
        info[MPMediaItemPropertyPlaybackDuration] = 0
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = 0
        info[MPNowPlayingInfoPropertyIsLiveStream] = true
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = 1.0
        info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
    }

    private func publishToWidget() {
        guard isActive, let station, let suite = UserDefaults(suiteName: Self.widgetSuiteName) else { return }
        let subtitle: String
        if isPlaying {
            subtitle = "网络电台 · 直播中"
        } else if isBuffering {
            subtitle = "网络电台 · 缓冲中"
        } else {
            subtitle = "网络电台 · 已暂停"
        }
        suite.set(station.name, forKey: "widgetTitle")
        suite.set(subtitle, forKey: "widgetSubtitle")
        suite.set(0, forKey: "widgetPosition")
        suite.set(0, forKey: "widgetDuration")
        suite.set(isPlaying, forKey: "widgetPlaying")
        suite.set(Date().timeIntervalSince1970, forKey: "widgetUpdated")

        if #available(iOS 16.2, *) {
            LiveActivityBridge.shared.sync(kind: "radio",
                                           title: station.name,
                                           subtitle: subtitle,
                                           isPlaying: isPlaying,
                                           isRadio: true,
                                           position: 0,
                                           duration: 0)
        }
    }

    private func clearWidgetInfo() {
        guard let suite = UserDefaults(suiteName: Self.widgetSuiteName) else { return }
        suite.removeObject(forKey: "widgetTitle")
        suite.removeObject(forKey: "widgetSubtitle")
        suite.removeObject(forKey: "widgetPosition")
        suite.removeObject(forKey: "widgetDuration")
        suite.removeObject(forKey: "widgetPlaying")
        suite.removeObject(forKey: "widgetUpdated")
    }

    /// 来电 / 拔耳机时收音机也要配合
    private func observeSessionEvents() {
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
                guard let self, self.isActive else { return }
                switch type {
                case .began:
                    self.wasPlayingBeforeInterruption = self.isPlaying
                    self.player.pause()
                    self.isPlaying = false
                    self.isBuffering = false
                    self.updateNowPlaying()
                case .ended:
                    guard self.wasPlayingBeforeInterruption else { return }
                    self.wasPlayingBeforeInterruption = false
                    self.activateSession()
                    self.player.play()
                    self.isBuffering = true
                    self.updateNowPlaying()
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
                Task { @MainActor in
                    guard let self, self.isActive, self.isPlaying else { return }
                    self.pause()
                }
            }
        })
    }
}

// MARK: - 灵动岛 / 锁屏实时活动

@available(iOS 16.2, *)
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

/// 把「现在在听什么」推给灵动岛和锁屏活动卡片，本地歌和电台共用一张卡
@available(iOS 16.2, *)
@MainActor
final class LiveActivityBridge {
    static let shared = LiveActivityBridge()

    private var activity: Activity<NowPlayingAttributes>?
    private var lastSignature = ""
    private var pauseEndTask: Task<Void, Never>?
    private var watchdog: Timer?
    private var lastSyncPlaying = false
    private var testHoldUntil: Date?
    /// 由 AudioEngine 注入：现在到底有没有在出声
    var playingCheck: (@MainActor () -> Bool)?

    func sync(kind: String,
              title: String,
              subtitle: String,
              isPlaying: Bool,
              isRadio: Bool,
              position: Double,
              duration: Double) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        guard !title.isEmpty else { end(); return }

        // 20 秒一个刻度，别每秒都去唤系统
        let bucket = duration > 0 ? Int(position / 20) : 0
        let signature = "\(kind)|\(title)|\(isPlaying)|\(bucket)|\(isRadio)"
        let state = NowPlayingAttributes.ContentState(title: title,
                                                      subtitle: subtitle,
                                                      isPlaying: isPlaying,
                                                      isRadio: isRadio,
                                                      position: position,
                                                      duration: duration,
                                                      anchor: Date())
        // 在播时 60 秒内必须收到下一次刷新；万一 App 被强杀，卡片会自动变灰过期，不会一直装作在播
        let content = ActivityContent(state: state,
                                      staleDate: Date().addingTimeInterval(isPlaying ? 60 : 600))

        lastSyncPlaying = isPlaying

        // 心跳：给小组件进程看，App 还活着才写
        UserDefaults(suiteName: "group.com.localmusicplayer.app")?
            .set(Date().timeIntervalSince1970, forKey: "islandHeartbeat")

        // 暂停 / 播完 / 从锁屏或控制中心按暂停，都是同一条 sync：停下来就 5 秒后把岛收掉
        if isPlaying {
            pauseEndTask?.cancel()
            pauseEndTask = nil
        } else {
            scheduleAutoEnd()
        }
        ensureWatchdog()
        if let activity {
            guard signature != lastSignature else { return }
            lastSignature = signature
            Task { await activity.update(content) }
        } else {
            do {
                activity = try Activity.request(attributes: NowPlayingAttributes(kind: kind),
                                                content: content,
                                                pushType: nil)
                lastSignature = signature
            } catch {
                print("灵动岛启动失败: \(error.localizedDescription)")
            }
        }
    }

    func end() {
        endAllNow()
    }

    /// 设置页「检测灵动岛」用：推一张测试卡，40 秒内不被自检收掉，到点自己消失
    func showTestCard() {
        testHoldUntil = Date().addingTimeInterval(40)
        sync(kind: "music",
             title: "灵动岛测试 · 糖敏飞",
             subtitle: "看到这行字说明显示正常",
             isPlaying: true,
             isRadio: false,
             position: 30,
             duration: 180)
    }

    /// 停止出声后几秒自动收岛；期间又开播就把这个任务取消
    private func scheduleAutoEnd() {
        pauseEndTask?.cancel()
        pauseEndTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 4_000_000_000) } catch { return }
            guard let self else { return }
            self.pauseEndTask = nil
            self.endAllNow()
        }
    }

    /// 把系统里本 App 的所有卡片（含上次被强杀留下的）一次全部结束
    func endAllNow() {
        testHoldUntil = nil
        UserDefaults(suiteName: "group.com.localmusicplayer.app")?
            .set(0, forKey: "islandHeartbeat")
        pauseEndTask?.cancel()
        pauseEndTask = nil
        stopWatchdog()
        activity = nil
        lastSignature = ""
        lastSyncPlaying = false
        let running = Activity<NowPlayingAttributes>.activities
        for item in running {
            Task { await item.end(nil, dismissalPolicy: .immediate) }
        }
    }

    /// App 重新启动时，清掉上次（比如被强杀）残留的卡片
    func clearResidualActivities() {
        endAllNow()
    }

    /// 每 3 秒自检一次：只要卡还在、而 App 这时确实没在出声，就收掉
    private func ensureWatchdog() {
        guard watchdog == nil else { return }
        watchdog = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.checkIdle()
            }
        }
    }

    private func stopWatchdog() {
        watchdog?.invalidate()
        watchdog = nil
    }

    private func checkIdle() {
        if let hold = testHoldUntil, Date() < hold { return }
        if Activity<NowPlayingAttributes>.activities.isEmpty {
            stopWatchdog()
            return
        }
        guard let playingCheck else { return }
        if playingCheck() { return }
        if lastSyncPlaying { lastSyncPlaying = false; return }
        endAllNow()
    }

    /// 跟着 App 生命周期走：退到后台且没在播就收掉，App 退出一律收掉
    private var lifecycleObserving = false

    func startLifecycleObserving(isAnyPlaying: @escaping @MainActor () -> Bool) {
        guard !lifecycleObserving else { return }
        lifecycleObserving = true

        NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification,
                                               object: nil, queue: .main) { _ in
            Task { @MainActor in LiveActivityBridge.shared.endAllNow() }
        }

        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                               object: nil, queue: .main) { _ in
            Task { @MainActor in
                // 给「切到后台马上还会接着放」留几秒缓冲
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                if !isAnyPlaying() {
                    LiveActivityBridge.shared.endAllNow()
                }
            }
        }

        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                               object: nil, queue: .main) { _ in
            Task { @MainActor in
                if !isAnyPlaying() {
                    LiveActivityBridge.shared.endAllNow()
                }
            }
        }
    }
}

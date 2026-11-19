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

/// 播放器核心：播放、进度、上一首/下一首、随机、循环、后台播放 + 锁屏控制
@MainActor
final class AudioEngine: NSObject, ObservableObject {

    @Published private(set) var current: Track?
    @Published private(set) var isPlaying = false
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var duration: Double = 0

    @Published var repeatMode: RepeatMode = .all
    @Published var shuffle = false

    /// 当前歌曲封面（从音频元数据里提取，没有就 nil）
    @Published var artwork: UIImage?

    /// 定时关闭：剩余秒数（0 表示未开启）
    @Published private(set) var sleepRemaining: TimeInterval = 0
    /// 播完当前这首就停
    @Published var stopAfterCurrent = false
    /// 定时/停止提示，UI 弹窗用
    @Published var sleepNotice: String?

    private var sleepTimer: Timer?
    private var sleepEndDate: Date?

    private var player: AVAudioPlayer?
    private var queue: [Track] = []
    private var index: Int = 0
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []

    override init() {
        super.init()
        configureSession()
        registerRemoteCommands()
        observeInterruptions()
    }

    // MARK: - 会话

    private func configureSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
        } catch {
            print("音频会话配置失败: \(error.localizedDescription)")
        }
    }

    // MARK: - 播放控制

    func play(_ track: Track, in list: [Track]) {
        queue = list.isEmpty ? [track] : list
        index = queue.firstIndex(of: track) ?? 0
        load(track)
    }

    func resume() {
        guard let player else {
            if !queue.isEmpty { load(queue[min(index, queue.count - 1)]) }
            return
        }
        if player.play() {
            isPlaying = true
            startTimer()
            updateNowPlaying()
        }
    }

    func pause() {
        player?.pause()
        isPlaying = false
        stopTimer()
        updateNowPlaying()
        savePlaybackState()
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
            // 播放超过 3 秒，先回到开头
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
        guard let player else { return }
        let clamped = min(max(0, time), max(player.duration, 0))
        player.currentTime = clamped
        elapsed = clamped
        updateNowPlaying()
        savePlaybackState()
    }

    // MARK: - 记忆播放位置

    private static let lastPathKey = "lastTrackPath"
    private static let lastTitleKey = "lastTrackTitle"
    private static let lastPositionKey = "lastTrackPosition"
    private var lastSaveSecond: Int = -1

    private var documentsPath: String {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].path
    }

    /// 记住当前歌曲和播放进度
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
    }

    /// 下次打开 App 时接着上次的歌曲和进度继续播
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

    func stop() {
        player?.stop()
        player = nil
        isPlaying = false
        current = nil
        elapsed = 0
        duration = 0
        artwork = nil
        queue = []
        index = 0
        cancelSleepTimer()
        clearSavedState()
        stopTimer()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    func cycleRepeatMode() {
        switch repeatMode {
        case .off: repeatMode = .all
        case .all: repeatMode = .one
        case .one: repeatMode = .off
        }
    }

    // MARK: - 定时关闭

    /// 设定 N 分钟后自动暂停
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

    /// 倒计时文案，例如 23:45
    var sleepRemainingText: String {
        guard sleepRemaining > 0 else { return "" }
        let total = Int(sleepRemaining.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    // MARK: - 内部

    private func load(_ track: Track) {
        do {
            player = try AVAudioPlayer(contentsOf: track.url)
            player?.delegate = self
            player?.prepareToPlay()
            player?.play()

            current = track
            duration = player?.duration ?? track.duration
            elapsed = 0
            isPlaying = true

            loadArtwork(track.url)
            startTimer()
            updateNowPlaying()
        } catch {
            print("播放失败 \(track.fileName): \(error.localizedDescription)")
            current = track
            isPlaying = false
        }
    }

    /// 从音频文件里提取专辑封面（没有就用渐变占位）
    private func loadArtwork(_ url: URL) {
        artwork = nil
        Task { @MainActor in
            let asset = AVURLAsset(url: url)
            guard let items = try? await asset.load(.commonMetadata) else { return }
            for item in items where item.commonKey == .commonKeyArtwork {
                if let data = try? await item.load(.dataValue),
                   let image = UIImage(data: data) {
                    self.artwork = image
                    return
                }
            }
        }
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
                    stopTimer()
                    updateNowPlaying()
                    return
                }
                index = 0
            }
        }
        load(queue[index])
    }

    private func startTimer() {
        stopTimer()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        guard let player, player.isPlaying else { return }
        elapsed = player.currentTime
        if duration <= 0 { duration = player.duration }

        // 每秒记一次播放进度
        let second = Int(elapsed)
        if second != lastSaveSecond {
            lastSaveSecond = second
            savePlaybackState()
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
        info[MPMediaItemPropertyArtist] = current.artist ?? "本地音乐"
        info[MPMediaItemPropertyPlaybackDuration] = duration
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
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
                if type == .began {
                    self?.pause()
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
}

extension AudioEngine: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            if self.repeatMode == .one {
                player.currentTime = 0
                _ = player.play()
                self.isPlaying = true
                self.elapsed = 0
                self.startTimer()
                self.updateNowPlaying()
            } else if self.stopAfterCurrent {
                // 播完这首就停
                self.stopAfterCurrent = false
                self.isPlaying = false
                self.stopTimer()
                self.sleepNotice = "这首播完了，已停止播放"
                self.updateNowPlaying()
            } else {
                self.advance(automatic: true)
            }
        }
    }
}

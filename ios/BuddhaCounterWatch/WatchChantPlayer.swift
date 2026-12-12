import AVFoundation
import Combine
import Foundation
import MediaPlayer
import WatchKit

struct WatchChantSong: Codable, Identifiable, Equatable {
  let id: Int
  let sourceAsset: String
  let watchFile: String
  let beatIntervalMs: Int?
  let phraseMarkersMs: [Int]?
  let titles: [String: String]
  let artists: [String: String]

  var effectiveMarkersMs: [Int] {
    phraseMarkersMs ?? []
  }

  var hasMarkers: Bool {
    !(phraseMarkersMs?.isEmpty ?? true)
  }

  var effectiveBeatIntervalMs: Int {
    if let interval = beatIntervalMs, interval > 0 {
      return interval
    }
    let markers = effectiveMarkersMs
    if let last = markers.last, !markers.isEmpty {
      return max(200, min(60000, last / markers.count))
    }
    return 4000
  }

  func beatsPerLoop(durationMs: Int) -> Int {
    if hasMarkers {
      return effectiveMarkersMs.count
    }
    return max(1, durationMs / effectiveBeatIntervalMs)
  }

  func localizedTitle(for lang: WatchLang) -> String {
    titles[lang.rawValue] ?? titles[WatchLang.zhHant.rawValue] ?? watchFile
  }

  func localizedArtist(for lang: WatchLang) -> String {
    artists[lang.rawValue] ?? artists[WatchLang.zhHant.rawValue] ?? ""
  }
}

/// Apple Watch 獨立離線佛曲播放器 ＋ 自動計數引擎。
///
/// - 全部 41 首佛曲已打包於 App Bundle 的 `BundledAudio/song_<id>.m4a`，完全不依賴 iPhone 連線。
/// - 使用針對本機音檔最佳化的 `AVAudioPlayer`（單曲循環 `numberOfLoops = -1` 由 CoreAudio 原生無縫循環，
///   列表循環設 `0` 並在 `audioPlayerDidFinishPlaying` 自動銜接下一首）。
/// - 內建 `WatchBeatTracker` 依佛號時間標記自動計數，支援「念滿目標聲數」與「定時停止」兩種互斥停止條件，
///   達成時自動停止播放並震動 `.success` 提醒。
final class WatchChantPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
  private enum Keys {
    static let lastSongId = "watch_last_song_id_v1"
    static let loopSingle = "watch_loop_single_v1"
    static let autoTargetBeats = "watch_auto_target_beats_v1"
    static let autoStopMinutes = "watch_auto_stop_minutes_v1"
    static let autoElapsedSeconds = "watch_auto_elapsed_seconds_v1"
  }

  @Published private(set) var songs: [WatchChantSong] = []
  @Published private(set) var currentSongId: Int = 0
  @Published private(set) var isPlaying: Bool = false
  @Published private(set) var isAutoCounting: Bool = false
  @Published private(set) var loopSingle: Bool = true
  @Published private(set) var autoTargetBeats: Int = 0
  @Published private(set) var autoStopMinutes: Int = 0
  @Published private(set) var autoElapsedSeconds: Int = 0
  @Published private(set) var lastErrorMessage: String?

  /// 依節拍算到新聲數時回呼（交給 WatchCounterStore 累加與同步）
  var onAutoBeats: ((Int) -> Void)?
  /// 查詢目前手錶自動計數的本回合累計聲數（用於檢查聲數停止條件）
  var currentAutoCountProvider: (() -> Int)?
  /// 達成停止條件時回呼（立即 flush 離線同步）
  var onAutoStopReached: (() -> Void)?

  private let defaults = UserDefaults.standard
  private var audioPlayer: AVAudioPlayer?
  private var beatTracker: WatchBeatTracker?
  private var autoTimer: Timer?
  private var lastAutoTickTime: Date?
  private var elapsedFractionSec: Double = 0
  private var interruptionObserver: NSObjectProtocol?
  private var routeChangeObserver: NSObjectProtocol?
  private var activeLang: WatchLang = WatchLang.resolve(syncedCode: nil)
  private var loadGeneration: Int = 0
  private var sessionConfigured = false
  private var resumeAutoCountAfterInterruption = false

  override init() {
    super.init()
    self.songs = Self.loadCatalog()
    if defaults.object(forKey: Keys.loopSingle) != nil {
      self.loopSingle = defaults.bool(forKey: Keys.loopSingle)
    } else {
      self.loopSingle = true
    }

    let savedTarget = max(0, defaults.integer(forKey: Keys.autoTargetBeats))
    let savedMinutes = max(0, defaults.integer(forKey: Keys.autoStopMinutes))
    if savedMinutes > 0 {
      self.autoStopMinutes = savedMinutes
      self.autoTargetBeats = 0
    } else {
      self.autoTargetBeats = savedTarget
      self.autoStopMinutes = 0
    }
    self.autoElapsedSeconds = max(0, defaults.integer(forKey: Keys.autoElapsedSeconds))

    let savedId = defaults.integer(forKey: Keys.lastSongId)
    if songs.contains(where: { $0.id == savedId }) {
      self.currentSongId = savedId
    } else if let first = songs.first {
      self.currentSongId = first.id
    }

    configureRemoteCommands()
    observeAudioSessionNotifications()
  }

  deinit {
    stopAutoTimer()
    audioPlayer?.stop()
    audioPlayer?.delegate = nil
    if let observer = interruptionObserver {
      NotificationCenter.default.removeObserver(observer)
    }
    if let observer = routeChangeObserver {
      NotificationCenter.default.removeObserver(observer)
    }
  }

  var currentSong: WatchChantSong? {
    songs.first(where: { $0.id == currentSongId }) ?? songs.first
  }

  var currentTrackIndex: Int {
    songs.firstIndex(where: { $0.id == currentSongId }) ?? 0
  }

  var hasStopCondition: Bool {
    autoTargetBeats > 0 || autoStopMinutes > 0
  }

  var autoStopRemainingSeconds: Int {
    guard autoStopMinutes > 0 else { return 0 }
    return max(0, autoStopMinutes * 60 - autoElapsedSeconds)
  }

  func formattedAutoElapsed() -> String {
    Self.formatTime(autoElapsedSeconds)
  }

  func formattedAutoRemaining() -> String {
    Self.formatTime(autoStopRemainingSeconds)
  }

  func updateLanguage(_ lang: WatchLang) {
    guard activeLang != lang else { return }
    activeLang = lang
    updateNowPlayingInfo()
  }

  // MARK: - Stop Conditions

  func setAutoTargetBeats(_ beats: Int) {
    autoTargetBeats = max(0, beats)
    if autoTargetBeats > 0 {
      autoStopMinutes = 0
    }
    persistAutoSettings()
    WKInterfaceDevice.current().play(.click)
  }

  func setAutoStopMinutes(_ minutes: Int) {
    autoStopMinutes = max(0, minutes)
    if autoStopMinutes > 0 {
      autoTargetBeats = 0
    }
    persistAutoSettings()
    WKInterfaceDevice.current().play(.click)
  }

  func clearAutoStopCondition() {
    autoTargetBeats = 0
    autoStopMinutes = 0
    persistAutoSettings()
    WKInterfaceDevice.current().play(.click)
  }

  func resetAutoElapsed() {
    autoElapsedSeconds = 0
    elapsedFractionSec = 0
    defaults.set(0, forKey: Keys.autoElapsedSeconds)
  }

  private func persistAutoSettings() {
    defaults.set(autoTargetBeats, forKey: Keys.autoTargetBeats)
    defaults.set(autoStopMinutes, forKey: Keys.autoStopMinutes)
  }

  // MARK: - Auto-Count Controls

  func toggleAutoCount() {
    if isAutoCounting {
      pause()
      WKInterfaceDevice.current().play(.click)
    } else {
      startAutoCount()
      WKInterfaceDevice.current().play(.start)
    }
  }

  func startAutoCount() {
    guard let song = currentSong else { return }
    resumeAutoCountAfterInterruption = false
    isAutoCounting = true

    if let player = audioPlayer, player.isPlaying {
      // 正在純聽同一首佛曲：無縫接上目前進度開始自動計數
      let posMs = Int((player.currentTime * 1000).rounded())
      let tracker = WatchBeatTracker(song: song)
      tracker.alignTo(positionMs: posMs, song: song)
      beatTracker = tracker
      startAutoTimer()
      return
    }

    if let player = audioPlayer, player.currentTime > 0.35 {
      // 暫停後繼續：從目前位置對齊續播
      let posMs = Int((player.currentTime * 1000).rounded())
      let tracker = WatchBeatTracker(song: song)
      tracker.alignTo(positionMs: posMs, song: song)
      beatTracker = tracker
      activateSessionAndStart(withAutoCount: true)
    } else {
      // 從頭開始
      let tracker = WatchBeatTracker(song: song)
      tracker.restart(song: song)
      beatTracker = tracker
      loadAndPlay(song: song, withAutoCount: true)
    }
  }

  // MARK: - Playback Controls

  /// 主頁迷你按鈕：若正在自動計數則一併暫停；否則單純開關佛曲播放
  func togglePlayPause() {
    if isPlaying || isAutoCounting {
      pause()
    } else {
      playCurrent()
    }
  }

  func selectSong(_ song: WatchChantSong, autoPlay: Bool = true, keepAutoCount: Bool? = nil) {
    let shouldAutoCount = keepAutoCount ?? isAutoCounting
    currentSongId = song.id
    defaults.set(song.id, forKey: Keys.lastSongId)
    lastErrorMessage = nil

    if autoPlay {
      resumeAutoCountAfterInterruption = false
      if shouldAutoCount {
        isAutoCounting = true
        let tracker = WatchBeatTracker(song: song)
        tracker.restart(song: song)
        beatTracker = tracker
      } else {
        stopAutoTimer()
        isAutoCounting = false
      }
      loadAndPlay(song: song, withAutoCount: shouldAutoCount)
    } else {
      stopAutoTimer()
      isAutoCounting = false
      audioPlayer?.stop()
      audioPlayer?.delegate = nil
      audioPlayer = nil
      isPlaying = false
      updateNowPlayingInfo()
    }
  }

  func playNext() {
    guard !songs.isEmpty else { return }
    let nextIdx = (currentTrackIndex + 1) % songs.count
    selectSong(songs[nextIdx], autoPlay: true, keepAutoCount: isAutoCounting)
  }

  func playPrevious() {
    guard !songs.isEmpty else { return }
    let prevIdx = (currentTrackIndex - 1 + songs.count) % songs.count
    selectSong(songs[prevIdx], autoPlay: true, keepAutoCount: isAutoCounting)
  }

  func toggleLoopMode() {
    loopSingle.toggle()
    defaults.set(loopSingle, forKey: Keys.loopSingle)
    audioPlayer?.numberOfLoops = loopSingle ? -1 : 0
    WKInterfaceDevice.current().play(.click)
  }

  func pause() {
    resumeAutoCountAfterInterruption = false
    stopAutoTimer()
    isAutoCounting = false
    audioPlayer?.pause()
    isPlaying = false
    updateNowPlayingInfo()
  }

  func stopAll() {
    resumeAutoCountAfterInterruption = false
    stopAutoTimer()
    isAutoCounting = false
    audioPlayer?.stop()
    audioPlayer?.currentTime = 0
    isPlaying = false
    updateNowPlayingInfo()
  }

  func playCurrent() {
    guard let song = currentSong else { return }
    resumeAutoCountAfterInterruption = false
    if audioPlayer != nil {
      activateSessionAndStart(withAutoCount: false)
    } else {
      loadAndPlay(song: song, withAutoCount: false)
    }
  }

  // MARK: - Internal Playback Engine

  private func loadAndPlay(song: WatchChantSong, withAutoCount: Bool) {
    stopAutoTimer()
    audioPlayer?.stop()
    audioPlayer?.delegate = nil
    audioPlayer = nil
    lastErrorMessage = nil

    guard let url = Self.resolveAudioURL(for: song) else {
      isPlaying = false
      isAutoCounting = false
      lastErrorMessage = WatchStrings(lang: activeLang).noAudioFound
      NSLog("WatchChantPlayer: audio file not found for %@", song.watchFile)
      return
    }

    do {
      let player = try AVAudioPlayer(contentsOf: url)
      player.delegate = self
      player.numberOfLoops = loopSingle ? -1 : 0
      player.prepareToPlay()
      audioPlayer = player
      loadGeneration += 1
      activateSessionAndStart(withAutoCount: withAutoCount)
    } catch {
      isPlaying = false
      isAutoCounting = false
      lastErrorMessage = WatchStrings(lang: activeLang).noAudioFound
      NSLog(
        "WatchChantPlayer: failed to init AVAudioPlayer (%@): %@",
        song.watchFile,
        error.localizedDescription
      )
    }
  }

  private func activateSessionAndStart(withAutoCount: Bool) {
    let session = AVAudioSession.sharedInstance()
    if !sessionConfigured {
      do {
        try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
        sessionConfigured = true
      } catch {
        NSLog("WatchChantPlayer: setCategory failed: %@", error.localizedDescription)
      }
    }

    let gen = loadGeneration
    session.activate(options: []) { [weak self] success, error in
      DispatchQueue.main.async {
        guard let self = self, self.loadGeneration == gen else { return }
        if let error = error {
          NSLog("WatchChantPlayer: session activate failed: %@", error.localizedDescription)
        }
        guard success, let player = self.audioPlayer else {
          self.isPlaying = false
          self.isAutoCounting = false
          self.stopAutoTimer()
          self.updateNowPlayingInfo()
          return
        }
        player.numberOfLoops = self.loopSingle ? -1 : 0
        let started = player.play()
        self.isPlaying = started
        if started && withAutoCount {
          self.isAutoCounting = true
          if self.beatTracker == nil, let song = self.currentSong {
            let tracker = WatchBeatTracker(song: song)
            tracker.restart(song: song)
            self.beatTracker = tracker
          }
          self.startAutoTimer()
        } else if !started {
          self.isAutoCounting = false
          self.stopAutoTimer()
        }
        self.updateNowPlayingInfo()
      }
    }
  }

  // MARK: - Auto-Count Timer Loop

  private func startAutoTimer() {
    stopAutoTimer()
    lastAutoTickTime = Date()
    let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
      self?.handleAutoTick()
    }
    RunLoop.main.add(timer, forMode: .common)
    autoTimer = timer
  }

  private func stopAutoTimer() {
    autoTimer?.invalidate()
    autoTimer = nil
    lastAutoTickTime = nil
  }

  private func handleAutoTick() {
    guard isAutoCounting, let player = audioPlayer, player.isPlaying else { return }

    let now = Date()
    let wallDeltaSec = max(0, now.timeIntervalSince(lastAutoTickTime ?? now))
    lastAutoTickTime = now
    let wallDeltaMs = Int((wallDeltaSec * 1000).rounded())

    // 1. 累計真實經過秒數（即使手腕放下 Timer 被合併仍準確）
    let prevElapsed = autoElapsedSeconds
    elapsedFractionSec += wallDeltaSec
    let wholeSec = Int(elapsedFractionSec)
    if wholeSec > 0 {
      elapsedFractionSec -= Double(wholeSec)
      autoElapsedSeconds += wholeSec
      defaults.set(autoElapsedSeconds, forKey: Keys.autoElapsedSeconds)
    }

    // 2. 追蹤佛號節拍（未達目標時限制最多剛好念滿；已達目標後按開始繼續念則不設上限）
    let currentCount = currentAutoCountProvider?() ?? 0
    let remainingBeats: Int? =
      (autoTargetBeats > 0 && currentCount < autoTargetBeats)
      ? (autoTargetBeats - currentCount)
      : nil

    let positionMs = Int((player.currentTime * 1000).rounded())
    let durationMs =
      (player.duration.isFinite && player.duration > 0)
      ? Int((player.duration * 1000).rounded())
      : nil

    if let beats = beatTracker?.advance(
      positionMs: positionMs,
      songDurationMs: durationMs,
      elapsedWallMs: wallDeltaMs,
      loopSingle: loopSingle,
      maxBeats: remainingBeats
    ), beats > 0 {
      onAutoBeats?(beats)
      if let remaining = remainingBeats, beats >= remaining {
        finishAutoSessionByStopCondition()
        return
      }
    }

    // 3. 檢查定時停止條件（同樣在尚未達標前觸發，達標後手動續念不擋）
    let stopLimitSec = autoStopMinutes * 60
    if autoStopMinutes > 0 && prevElapsed < stopLimitSec && autoElapsedSeconds >= stopLimitSec {
      finishAutoSessionByStopCondition()
    }
  }

  private func finishAutoSessionByStopCondition() {
    stopAll()
    WKInterfaceDevice.current().play(.success)
    onAutoStopReached?()
  }

  // MARK: - AVAudioPlayerDelegate

  func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
    DispatchQueue.main.async { [weak self] in
      guard let self = self, self.audioPlayer === player else { return }
      if !self.loopSingle && flag {
        // 列表循環：切換到下一首前先補完本曲尾端尚未算到的最後幾聲
        if self.isAutoCounting,
           player.duration.isFinite,
           player.duration > 0
        {
          let durationMs = Int((player.duration * 1000).rounded())
          let currentCount = self.currentAutoCountProvider?() ?? 0
          let remainingBeats: Int? =
            (self.autoTargetBeats > 0 && currentCount < self.autoTargetBeats)
            ? (self.autoTargetBeats - currentCount)
            : nil
          if let beats = self.beatTracker?.advance(
            positionMs: durationMs,
            songDurationMs: durationMs,
            elapsedWallMs: nil,
            loopSingle: false,
            maxBeats: remainingBeats
          ), beats > 0 {
            self.onAutoBeats?(beats)
            if let remaining = remainingBeats, beats >= remaining {
              self.finishAutoSessionByStopCondition()
              return
            }
          }
        }
        // 切換到下一首並維持是否自動計數
        self.playNext()
      } else {
        self.stopAutoTimer()
        self.isAutoCounting = false
        self.isPlaying = false
        self.updateNowPlayingInfo()
      }
    }
  }

  // MARK: - Now Playing & Remote Commands

  private func configureRemoteCommands() {
    let center = MPRemoteCommandCenter.shared()

    center.playCommand.isEnabled = true
    center.playCommand.addTarget { [weak self] _ in
      DispatchQueue.main.async { self?.playCurrent() }
      return .success
    }

    center.pauseCommand.isEnabled = true
    center.pauseCommand.addTarget { [weak self] _ in
      DispatchQueue.main.async { self?.pause() }
      return .success
    }

    center.togglePlayPauseCommand.isEnabled = true
    center.togglePlayPauseCommand.addTarget { [weak self] _ in
      DispatchQueue.main.async { self?.togglePlayPause() }
      return .success
    }

    center.nextTrackCommand.isEnabled = true
    center.nextTrackCommand.addTarget { [weak self] _ in
      DispatchQueue.main.async { self?.playNext() }
      return .success
    }

    center.previousTrackCommand.isEnabled = true
    center.previousTrackCommand.addTarget { [weak self] _ in
      DispatchQueue.main.async { self?.playPrevious() }
      return .success
    }
  }

  private func updateNowPlayingInfo() {
    guard let song = currentSong else { return }
    var info: [String: Any] = [
      MPMediaItemPropertyTitle: song.localizedTitle(for: activeLang),
      MPMediaItemPropertyArtist: song.localizedArtist(for: activeLang),
      MPMediaItemPropertyAlbumTitle: WatchStrings(lang: activeLang).appTitle,
      MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
    ]
    if let player = audioPlayer {
      if player.duration.isFinite && player.duration > 0 {
        info[MPMediaItemPropertyPlaybackDuration] = player.duration
      }
      if player.currentTime.isFinite && player.currentTime >= 0 {
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = player.currentTime
      }
    }
    MPNowPlayingInfoCenter.default().nowPlayingInfo = info
  }

  private func observeAudioSessionNotifications() {
    interruptionObserver = NotificationCenter.default.addObserver(
      forName: AVAudioSession.interruptionNotification,
      object: AVAudioSession.sharedInstance(),
      queue: .main
    ) { [weak self] notification in
      guard let self = self,
            let info = notification.userInfo,
            let rawType = info[AVAudioSessionInterruptionTypeKey] as? UInt,
            let type = AVAudioSession.InterruptionType(rawValue: rawType)
      else {
        return
      }
      switch type {
      case .began:
        let wasAuto = self.isAutoCounting
        self.pause()
        self.resumeAutoCountAfterInterruption = wasAuto
      case .ended:
        let shouldResumeAuto = self.resumeAutoCountAfterInterruption
        self.resumeAutoCountAfterInterruption = false
        if let rawOptions = info[AVAudioSessionInterruptionOptionKey] as? UInt,
           AVAudioSession.InterruptionOptions(rawValue: rawOptions).contains(.shouldResume)
        {
          if shouldResumeAuto {
            self.startAutoCount()
          } else {
            self.playCurrent()
          }
        }
      @unknown default:
        break
      }
    }

    routeChangeObserver = NotificationCenter.default.addObserver(
      forName: AVAudioSession.routeChangeNotification,
      object: AVAudioSession.sharedInstance(),
      queue: .main
    ) { [weak self] notification in
      guard let self = self,
            let info = notification.userInfo,
            let rawReason = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
            let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason)
      else {
        return
      }
      if reason == .oldDeviceUnavailable {
        self.pause()
      }
    }
  }

  // MARK: - Formatting & Bundle Loading

  private static func formatTime(_ totalSeconds: Int) -> String {
    let s = max(0, totalSeconds)
    let h = s / 3600
    let m = (s % 3600) / 60
    let sec = s % 60
    if h > 0 {
      return String(format: "%d:%02d:%02d", h, m, sec)
    }
    return String(format: "%02d:%02d", m, sec)
  }

  private static func loadCatalog() -> [WatchChantSong] {
    guard let url = Bundle.main.url(forResource: "chant_catalog", withExtension: "json"),
          let data = try? Data(contentsOf: url),
          let decoded = try? JSONDecoder().decode([WatchChantSong].self, from: data)
    else {
      NSLog("WatchChantPlayer: failed to load chant_catalog.json")
      return []
    }
    return decoded
  }

  private static func resolveAudioURL(for song: WatchChantSong) -> URL? {
    let nsName = song.watchFile as NSString
    let stem = nsName.deletingPathExtension
    let ext = nsName.pathExtension
    if let url = Bundle.main.url(forResource: stem, withExtension: ext, subdirectory: "BundledAudio") {
      return url
    }
    return Bundle.main.url(forResource: stem, withExtension: ext)
  }
}

import AVFoundation
import Combine
import Foundation
import MediaPlayer
import WatchKit

struct WatchChantSong: Codable, Identifiable, Equatable {
  let id: Int
  let sourceAsset: String
  let watchFile: String
  let titles: [String: String]
  let artists: [String: String]

  func localizedTitle(for lang: WatchLang) -> String {
    titles[lang.rawValue] ?? titles[WatchLang.zhHant.rawValue] ?? watchFile
  }

  func localizedArtist(for lang: WatchLang) -> String {
    artists[lang.rawValue] ?? artists[WatchLang.zhHant.rawValue] ?? ""
  }
}

/// Apple Watch 獨立離線佛曲播放器。
///
/// - 全部 41 首佛曲已打包於 App Bundle 的 `BundledAudio/song_<id>.m4a`，完全不依賴 iPhone 連線。
/// - 單曲循環使用 `AVQueuePlayer + AVPlayerLooper` 原生無縫循環（若失敗自動降級為原生 seek 歸零）。
/// - 使用 `AVAudioSession (.playback, policy: .longFormAudio)` + `UIBackgroundModes: audio`
///   支援放下手腕背景播放，並對接 `MPNowPlayingInfoCenter` 與 `MPRemoteCommandCenter`。
final class WatchChantPlayer: ObservableObject {
  private enum Keys {
    static let lastSongId = "watch_last_song_id_v1"
    static let loopSingle = "watch_loop_single_v1"
  }

  @Published private(set) var songs: [WatchChantSong] = []
  @Published private(set) var currentSongId: Int = 0
  @Published private(set) var isPlaying: Bool = false
  @Published private(set) var loopSingle: Bool = true
  @Published private(set) var lastErrorMessage: String?

  private let defaults = UserDefaults.standard
  private let player = AVQueuePlayer()
  private var asset: AVURLAsset?
  private var looper: AVPlayerLooper?
  private var looperStatusObservation: NSKeyValueObservation?
  private var endObserver: NSObjectProtocol?
  private var interruptionObserver: NSObjectProtocol?
  private var routeChangeObserver: NSObjectProtocol?
  private var looperUnavailable = false
  private var activeLang: WatchLang = WatchLang.resolve(syncedCode: nil)
  private var loadGeneration: Int = 0
  private var sessionConfigured = false

  init() {
    self.songs = Self.loadCatalog()
    if defaults.object(forKey: Keys.loopSingle) != nil {
      self.loopSingle = defaults.bool(forKey: Keys.loopSingle)
    } else {
      self.loopSingle = true
    }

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
    teardownPlayerItems()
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

  func updateLanguage(_ lang: WatchLang) {
    guard activeLang != lang else { return }
    activeLang = lang
    updateNowPlayingInfo()
  }

  // MARK: - Playback Controls

  func togglePlayPause() {
    if isPlaying {
      pause()
    } else {
      playCurrent()
    }
  }

  func selectSong(_ song: WatchChantSong, autoPlay: Bool = true) {
    currentSongId = song.id
    defaults.set(song.id, forKey: Keys.lastSongId)
    lastErrorMessage = nil
    if autoPlay {
      loadAndPlay(song: song)
    } else {
      teardownPlayerItems()
      asset = nil
      isPlaying = false
      updateNowPlayingInfo()
    }
  }

  func playNext() {
    guard !songs.isEmpty else { return }
    let nextIdx = (currentTrackIndex + 1) % songs.count
    selectSong(songs[nextIdx], autoPlay: true)
  }

  func playPrevious() {
    guard !songs.isEmpty else { return }
    let prevIdx = (currentTrackIndex - 1 + songs.count) % songs.count
    selectSong(songs[prevIdx], autoPlay: true)
  }

  func toggleLoopMode() {
    loopSingle.toggle()
    defaults.set(loopSingle, forKey: Keys.loopSingle)
    WKInterfaceDevice.current().play(.click)

    guard asset != nil, player.currentItem != nil else { return }
    if looperUnavailable { return }
    let wasPlaying = isPlaying
    let position = player.currentItem?.currentTime() ?? .zero
    buildQueue(startAt: position)
    if wasPlaying {
      player.playImmediately(atRate: 1.0)
    }
  }

  func pause() {
    player.pause()
    isPlaying = false
    updateNowPlayingInfo()
  }

  func playCurrent() {
    guard let song = currentSong else { return }
    if asset != nil && player.currentItem != nil {
      activateSessionAndStart()
    } else {
      loadAndPlay(song: song)
    }
  }

  // MARK: - Internal Playback Engine

  private func loadAndPlay(song: WatchChantSong) {
    player.pause()
    teardownPlayerItems()
    looperUnavailable = false
    lastErrorMessage = nil

    guard let url = Self.resolveAudioURL(for: song) else {
      isPlaying = false
      lastErrorMessage = WatchStrings(lang: activeLang).noAudioFound
      NSLog("WatchChantPlayer: audio file not found for %@", song.watchFile)
      return
    }

    loadGeneration += 1
    let gen = loadGeneration
    let newAsset = AVURLAsset(url: url)
    asset = newAsset

    newAsset.loadValuesAsynchronously(forKeys: ["duration", "playable"]) { [weak self] in
      DispatchQueue.main.async {
        guard let self = self, self.loadGeneration == gen, self.asset === newAsset else {
          return
        }
        var error: NSError?
        let status = newAsset.statusOfValue(forKey: "duration", error: &error)
        guard status == .loaded else {
          self.isPlaying = false
          self.lastErrorMessage = WatchStrings(lang: self.activeLang).noAudioFound
          NSLog(
            "WatchChantPlayer: load failed (%@): %@",
            song.watchFile,
            error?.localizedDescription ?? "unknown"
          )
          return
        }
        self.buildQueue(startAt: .zero)
        self.activateSessionAndStart()
      }
    }
  }

  private func activateSessionAndStart() {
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
        guard success else {
          self.isPlaying = false
          self.updateNowPlayingInfo()
          return
        }
        self.player.playImmediately(atRate: 1.0)
        self.isPlaying = true
        self.updateNowPlayingInfo()
      }
    }
  }

  private func buildQueue(startAt start: CMTime) {
    teardownPlayerItems()
    guard let asset = asset else { return }
    let template = AVPlayerItem(asset: asset)

    if loopSingle && !looperUnavailable {
      player.actionAtItemEnd = .advance
      let looper = AVPlayerLooper(player: player, templateItem: template)
      self.looper = looper
      looperStatusObservation = looper.observe(\.status, options: [.initial, .new]) {
        [weak self] observed, _ in
        if observed.status == .failed {
          DispatchQueue.main.async {
            self?.fallBackFromLooper(observed)
          }
        }
      }
    } else {
      player.actionAtItemEnd = .pause
      player.insert(template, after: nil)
      endObserver = NotificationCenter.default.addObserver(
        forName: .AVPlayerItemDidPlayToEndTime,
        object: template,
        queue: .main
      ) { [weak self] _ in
        self?.handleItemDidPlayToEnd()
      }
    }

    if CMTimeCompare(start, .zero) > 0 {
      player.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero)
    }
  }

  private func fallBackFromLooper(_ failed: AVPlayerLooper) {
    guard failed === looper else { return }
    NSLog(
      "WatchChantPlayer: AVPlayerLooper failed (%@), switching to seek fallback",
      failed.error?.localizedDescription ?? "unknown"
    )
    let wasPlaying = isPlaying
    let position = player.currentItem?.currentTime() ?? .zero
    looperUnavailable = true
    buildQueue(startAt: position)
    if wasPlaying {
      player.playImmediately(atRate: 1.0)
    }
  }

  private func handleItemDidPlayToEnd() {
    if loopSingle {
      player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
      player.playImmediately(atRate: 1.0)
    } else {
      playNext()
    }
  }

  private func teardownPlayerItems() {
    looperStatusObservation?.invalidate()
    looperStatusObservation = nil
    looper?.disableLooping()
    looper = nil
    if let observer = endObserver {
      NotificationCenter.default.removeObserver(observer)
      endObserver = nil
    }
    player.removeAllItems()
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
    if let duration = asset?.duration, duration.isNumeric {
      let sec = CMTimeGetSeconds(duration)
      if sec.isFinite && sec > 0 {
        info[MPMediaItemPropertyPlaybackDuration] = sec
      }
    }
    if let elapsed = player.currentItem?.currentTime(), elapsed.isNumeric {
      let sec = CMTimeGetSeconds(elapsed)
      if sec.isFinite && sec >= 0 {
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = sec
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
        self.pause()
      case .ended:
        if let rawOptions = info[AVAudioSessionInterruptionOptionKey] as? UInt,
           AVAudioSession.InterruptionOptions(rawValue: rawOptions).contains(.shouldResume)
        {
          self.playCurrent()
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

  // MARK: - Bundle Loading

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

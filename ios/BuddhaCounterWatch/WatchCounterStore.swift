import Combine
import Foundation
import WatchKit

struct WatchCountBatch: Codable, Equatable, Identifiable {
  let batchId: String
  let dateKey: String
  let delta: Int
  let autoDelta: Int
  let timestamp: Int64

  var id: String { batchId }
  var totalDelta: Int { delta + autoDelta }

  init(
    batchId: String,
    dateKey: String,
    delta: Int = 0,
    autoDelta: Int = 0,
    timestamp: Int64
  ) {
    self.batchId = batchId
    self.dateKey = dateKey
    self.delta = delta
    self.autoDelta = autoDelta
    self.timestamp = timestamp
  }

  private enum CodingKeys: String, CodingKey {
    case batchId, dateKey, delta, autoDelta, timestamp
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    batchId = try c.decode(String.self, forKey: .batchId)
    dateKey = try c.decode(String.self, forKey: .dateKey)
    delta = try c.decodeIfPresent(Int.self, forKey: .delta) ?? 0
    autoDelta = try c.decodeIfPresent(Int.self, forKey: .autoDelta) ?? 0
    timestamp = try c.decodeIfPresent(Int64.self, forKey: .timestamp) ?? 0
  }

  var payload: [String: Any] {
    [
      "batchId": batchId,
      "dateKey": dateKey,
      "delta": delta,
      "autoDelta": autoDelta,
      "timestamp": timestamp,
    ]
  }
}

/// Apple Watch 端獨立計數（手動 + 自動）與離線雙向同步狀態管理。
///
/// 語意與手機端完全一致：
/// - `sessionCount`（手動本回合）與 `autoSessionCount`（自動本回合）跨日不歸零；
///   `−1` 與 `歸零` 只改手錶本回合顯示，不動今日功課紀錄。
/// - 手動 `+1` 與自動計數累加的聲數，各自記於 `unsentManualDeltas[yyyy-MM-dd]` 與
///   `unsentAutoDeltas[yyyy-MM-dd]`，並在防抖或退背景時打包為不可變 `WatchCountBatch`
///   透過 WatchConnectivity 送給 iPhone，只累加到手機對應日期的功課月曆紀錄。
final class WatchCounterStore: ObservableObject {
  private enum Keys {
    static let sessionCount = "watch_session_count_v1"
    static let autoSessionCount = "watch_auto_session_count_v1"
    static let syncedTodayBase = "watch_synced_today_base_v1"
    static let syncedDateKey = "watch_synced_date_key_v1"
    static let dailyTargetCount = "watch_daily_target_count_v1"
    static let streakDays = "watch_streak_days_v1"
    static let syncedLanguageCode = "watch_synced_language_code_v1"
    static let unsentDeltas = "watch_unsent_deltas_v1"
    static let unsentAutoDeltas = "watch_unsent_auto_deltas_v1"
    static let inFlightBatches = "watch_in_flight_batches_v1"
  }

  @Published private(set) var sessionCount: Int
  @Published private(set) var autoSessionCount: Int
  @Published private(set) var syncedTodayBase: Int
  @Published private(set) var syncedDateKey: String
  @Published private(set) var dailyTargetCount: Int
  @Published private(set) var streakDays: Int
  @Published private(set) var syncedLanguageCode: String?
  @Published private(set) var unsentDeltas: [String: Int]
  @Published private(set) var unsentAutoDeltas: [String: Int]
  @Published private(set) var inFlightBatches: [WatchCountBatch]
  @Published private(set) var currentDateKey: String
  @Published private(set) var isPhoneReachable: Bool = false

  private let defaults = UserDefaults.standard
  private let sessionManager = WatchSessionManager.shared
  private var flushTimer: Timer?
  private static let dateFormatter: DateFormatter = {
    let f = DateFormatter()
    f.calendar = Calendar(identifier: .gregorian)
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd"
    return f
  }()

  init() {
    let todayKey = Self.formatDateKey(Date())
    self.currentDateKey = todayKey
    self.sessionCount = max(0, defaults.integer(forKey: Keys.sessionCount))
    self.autoSessionCount = max(0, defaults.integer(forKey: Keys.autoSessionCount))
    self.syncedTodayBase = max(0, defaults.integer(forKey: Keys.syncedTodayBase))
    self.syncedDateKey = defaults.string(forKey: Keys.syncedDateKey) ?? todayKey
    self.dailyTargetCount = max(0, defaults.integer(forKey: Keys.dailyTargetCount))
    self.streakDays = max(0, defaults.integer(forKey: Keys.streakDays))
    self.syncedLanguageCode = defaults.string(forKey: Keys.syncedLanguageCode)
    self.unsentDeltas = Self.decodeDictionary(defaults.data(forKey: Keys.unsentDeltas))
    self.unsentAutoDeltas = Self.decodeDictionary(defaults.data(forKey: Keys.unsentAutoDeltas))
    self.inFlightBatches = Self.decodeBatches(defaults.data(forKey: Keys.inFlightBatches))

    sessionManager.onReceiveContext = { [weak self] context in
      self?.applyPhoneContext(context)
    }
    sessionManager.onReachabilityChanged = { [weak self] reachable in
      self?.isPhoneReachable = reachable
      if reachable {
        self?.flushPendingToPhone(resendInFlight: true)
      }
    }
    sessionManager.activate()
  }

  deinit {
    flushTimer?.invalidate()
  }

  var lang: WatchLang {
    WatchLang.resolve(syncedCode: syncedLanguageCode)
  }

  var strings: WatchStrings {
    WatchStrings(lang: lang)
  }

  /// 零閃爍今日總聲數：iPhone 基準 + 尚未打包（手動＋自動） + 傳輸中批次
  var displayedTodayCount: Int {
    let base = (syncedDateKey == currentDateKey) ? syncedTodayBase : 0
    let unsentManual = unsentDeltas[currentDateKey] ?? 0
    let unsentAuto = unsentAutoDeltas[currentDateKey] ?? 0
    let inFlight = inFlightBatches
      .filter { $0.dateKey == currentDateKey }
      .reduce(0) { $0 + $1.totalDelta }
    return base + unsentManual + unsentAuto + inFlight
  }

  /// 尚未獲得 iPhone 確認的總聲數（涵蓋跨日離線累積）
  var pendingSyncTotal: Int {
    let unsentManual = unsentDeltas.values.reduce(0, +)
    let unsentAuto = unsentAutoDeltas.values.reduce(0, +)
    let inFlight = inFlightBatches.reduce(0) { $0 + $1.totalDelta }
    return unsentManual + unsentAuto + inFlight
  }

  var dailyGoalProgress: Double {
    guard dailyTargetCount > 0 else { return 0 }
    return min(1.0, Double(displayedTodayCount) / Double(dailyTargetCount))
  }

  // MARK: - Manual Counter Actions

  func increment() {
    refreshCurrentDate()
    let prevToday = displayedTodayCount

    sessionCount += 1
    unsentDeltas[currentDateKey, default: 0] += 1
    persistState()

    let nextToday = displayedTodayCount
    let hitDailyGoal =
      dailyTargetCount > 0 && prevToday < dailyTargetCount && nextToday >= dailyTargetCount
    let hit108Milestone = sessionCount > 0 && sessionCount % 108 == 0
    if hitDailyGoal || hit108Milestone {
      WKInterfaceDevice.current().play(.success)
    } else {
      WKInterfaceDevice.current().play(.click)
    }

    scheduleFlush()
  }

  /// 手動本回合 −1（不動今日功課紀錄）
  func decrement() {
    guard sessionCount > 0 else { return }
    sessionCount -= 1
    defaults.set(sessionCount, forKey: Keys.sessionCount)
    WKInterfaceDevice.current().play(.directionDown)
  }

  /// 手動本回合歸零（不動今日功課紀錄）
  func resetSession() {
    sessionCount = 0
    defaults.set(0, forKey: Keys.sessionCount)
    WKInterfaceDevice.current().play(.click)
  }

  // MARK: - Auto Counter Actions

  /// 自動計數依佛曲節拍累加 `beats` 聲（平時不震動省電，達成每日目標時震動提醒）
  func addAutoBeats(_ beats: Int) {
    guard beats > 0 else { return }
    refreshCurrentDate()
    let prevToday = displayedTodayCount

    autoSessionCount += beats
    unsentAutoDeltas[currentDateKey, default: 0] += beats
    persistState()

    let nextToday = displayedTodayCount
    if dailyTargetCount > 0 && prevToday < dailyTargetCount && nextToday >= dailyTargetCount {
      WKInterfaceDevice.current().play(.success)
    }

    scheduleFlush(delay: 3.0)
  }

  /// 自動計數本回合 −1（不動今日功課紀錄）
  func decrementAuto() {
    guard autoSessionCount > 0 else { return }
    autoSessionCount -= 1
    defaults.set(autoSessionCount, forKey: Keys.autoSessionCount)
    WKInterfaceDevice.current().play(.directionDown)
  }

  /// 自動計數本回合歸零（不動今日功課紀錄）
  func resetAutoSession() {
    autoSessionCount = 0
    defaults.set(0, forKey: Keys.autoSessionCount)
    WKInterfaceDevice.current().play(.click)
  }

  func refreshCurrentDate() {
    let today = Self.formatDateKey(Date())
    if today != currentDateKey {
      currentDateKey = today
    }
  }

  // MARK: - Sync

  private func scheduleFlush(delay: TimeInterval = 2.0) {
    flushTimer?.invalidate()
    let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
      self?.flushPendingToPhone(resendInFlight: false)
    }
    RunLoop.main.add(timer, forMode: .common)
    flushTimer = timer
  }

  /// 將尚未打包的手動／自動聲數依日期合併為不可變批次並交給 WatchConnectivity 送往 iPhone。
  func flushPendingToPhone(resendInFlight: Bool = false) {
    flushTimer?.invalidate()
    flushTimer = nil
    refreshCurrentDate()

    let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
    let allDateKeys = Set(unsentDeltas.keys).union(unsentAutoDeltas.keys).sorted()
    var newlyCreated: [WatchCountBatch] = []

    for dateKey in allDateKeys {
      let manual = unsentDeltas[dateKey] ?? 0
      let auto = unsentAutoDeltas[dateKey] ?? 0
      guard manual + auto > 0 else { continue }
      let batch = WatchCountBatch(
        batchId: UUID().uuidString,
        dateKey: dateKey,
        delta: manual,
        autoDelta: auto,
        timestamp: nowMs
      )
      inFlightBatches.append(batch)
      newlyCreated.append(batch)
    }
    unsentDeltas.removeAll()
    unsentAutoDeltas.removeAll()

    if !newlyCreated.isEmpty {
      persistState()
      for batch in newlyCreated {
        sessionManager.sendBatch(batch.payload)
      }
    }

    if resendInFlight && !inFlightBatches.isEmpty {
      for batch in inFlightBatches where !newlyCreated.contains(batch) {
        sessionManager.sendBatch(batch.payload)
      }
    }
  }

  func applyPhoneContext(_ context: [String: Any]) {
    refreshCurrentDate()

    if let acked = context["ackedBatchIds"] as? [String], !acked.isEmpty {
      let ackedSet = Set(acked)
      inFlightBatches.removeAll { ackedSet.contains($0.batchId) }
    }

    if let today = (context["todayCount"] as? NSNumber)?.intValue {
      syncedTodayBase = max(0, today)
    }
    if let dateKey = context["dateKey"] as? String, !dateKey.isEmpty {
      syncedDateKey = dateKey
    }
    if let target = (context["dailyTargetCount"] as? NSNumber)?.intValue {
      dailyTargetCount = max(0, target)
    }
    if let streak = (context["streakDays"] as? NSNumber)?.intValue {
      streakDays = max(0, streak)
    }
    if let lang = context["languageCode"] as? String, !lang.isEmpty {
      syncedLanguageCode = lang
    }

    persistState()
  }

  // MARK: - Persistence Helpers

  private func persistState() {
    defaults.set(sessionCount, forKey: Keys.sessionCount)
    defaults.set(autoSessionCount, forKey: Keys.autoSessionCount)
    defaults.set(syncedTodayBase, forKey: Keys.syncedTodayBase)
    defaults.set(syncedDateKey, forKey: Keys.syncedDateKey)
    defaults.set(dailyTargetCount, forKey: Keys.dailyTargetCount)
    defaults.set(streakDays, forKey: Keys.streakDays)
    if let lang = syncedLanguageCode {
      defaults.set(lang, forKey: Keys.syncedLanguageCode)
    }
    if let data = try? JSONEncoder().encode(unsentDeltas) {
      defaults.set(data, forKey: Keys.unsentDeltas)
    }
    if let data = try? JSONEncoder().encode(unsentAutoDeltas) {
      defaults.set(data, forKey: Keys.unsentAutoDeltas)
    }
    if let data = try? JSONEncoder().encode(inFlightBatches) {
      defaults.set(data, forKey: Keys.inFlightBatches)
    }
  }

  private static func decodeDictionary(_ data: Data?) -> [String: Int] {
    guard let data = data,
          let decoded = try? JSONDecoder().decode([String: Int].self, from: data)
    else {
      return [:]
    }
    return decoded
  }

  private static func decodeBatches(_ data: Data?) -> [WatchCountBatch] {
    guard let data = data,
          let decoded = try? JSONDecoder().decode([WatchCountBatch].self, from: data)
    else {
      return []
    }
    return decoded
  }

  static func formatDateKey(_ date: Date) -> String {
    dateFormatter.string(from: date)
  }
}

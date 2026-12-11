import Combine
import Foundation
import WatchKit

struct WatchCountBatch: Codable, Equatable, Identifiable {
  let batchId: String
  let dateKey: String
  let delta: Int
  let timestamp: Int64

  var id: String { batchId }

  var payload: [String: Any] {
    [
      "batchId": batchId,
      "dateKey": dateKey,
      "delta": delta,
      "timestamp": timestamp,
    ]
  }
}

/// Apple Watch 端獨立計數與離線雙向同步狀態管理。
///
/// 語意與手機端完全一致：
/// - `sessionCount`（本回合數字）跨日不歸零；`−1` 與 `歸零` 只改 `sessionCount`，不動今日功課紀錄。
/// - `+1` 同時加到 `sessionCount` 與 `unsentDeltas[todayKey]`，並在防抖或退背景時打包為
///   `WatchCountBatch` 透過 WatchConnectivity 送給 iPhone，只累加到手機對應日期的功課月曆紀錄。
final class WatchCounterStore: ObservableObject {
  private enum Keys {
    static let sessionCount = "watch_session_count_v1"
    static let syncedTodayBase = "watch_synced_today_base_v1"
    static let syncedDateKey = "watch_synced_date_key_v1"
    static let dailyTargetCount = "watch_daily_target_count_v1"
    static let streakDays = "watch_streak_days_v1"
    static let syncedLanguageCode = "watch_synced_language_code_v1"
    static let unsentDeltas = "watch_unsent_deltas_v1"
    static let inFlightBatches = "watch_in_flight_batches_v1"
  }

  @Published private(set) var sessionCount: Int
  @Published private(set) var syncedTodayBase: Int
  @Published private(set) var syncedDateKey: String
  @Published private(set) var dailyTargetCount: Int
  @Published private(set) var streakDays: Int
  @Published private(set) var syncedLanguageCode: String?
  @Published private(set) var unsentDeltas: [String: Int]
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
    self.syncedTodayBase = max(0, defaults.integer(forKey: Keys.syncedTodayBase))
    self.syncedDateKey = defaults.string(forKey: Keys.syncedDateKey) ?? todayKey
    self.dailyTargetCount = max(0, defaults.integer(forKey: Keys.dailyTargetCount))
    self.streakDays = max(0, defaults.integer(forKey: Keys.streakDays))
    self.syncedLanguageCode = defaults.string(forKey: Keys.syncedLanguageCode)
    self.unsentDeltas = Self.decodeDictionary(defaults.data(forKey: Keys.unsentDeltas))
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

  /// 零閃爍今日總聲數：iPhone 基準 + 尚未打包 delta + 傳輸中批次 delta
  var displayedTodayCount: Int {
    let base = (syncedDateKey == currentDateKey) ? syncedTodayBase : 0
    let unsent = unsentDeltas[currentDateKey] ?? 0
    let inFlight = inFlightBatches
      .filter { $0.dateKey == currentDateKey }
      .reduce(0) { $0 + $1.delta }
    return base + unsent + inFlight
  }

  /// 尚未獲得 iPhone 確認的總聲數（涵蓋跨日離線累積）
  var pendingSyncTotal: Int {
    let unsent = unsentDeltas.values.reduce(0, +)
    let inFlight = inFlightBatches.reduce(0) { $0 + $1.delta }
    return unsent + inFlight
  }

  var dailyGoalProgress: Double {
    guard dailyTargetCount > 0 else { return 0 }
    return min(1.0, Double(displayedTodayCount) / Double(dailyTargetCount))
  }

  // MARK: - User Actions

  func increment() {
    refreshCurrentDate()
    let prevToday = displayedTodayCount

    sessionCount += 1
    unsentDeltas[currentDateKey, default: 0] += 1
    persistState()

    let nextToday = displayedTodayCount
    let hitDailyGoal = dailyTargetCount > 0 && prevToday < dailyTargetCount && nextToday >= dailyTargetCount
    let hit108Milestone = sessionCount > 0 && sessionCount % 108 == 0
    if hitDailyGoal || hit108Milestone {
      WKInterfaceDevice.current().play(.success)
    } else {
      WKInterfaceDevice.current().play(.click)
    }

    scheduleFlush()
  }

  /// 本回合 −1（不動今日功課紀錄）
  func decrement() {
    guard sessionCount > 0 else { return }
    sessionCount -= 1
    defaults.set(sessionCount, forKey: Keys.sessionCount)
    WKInterfaceDevice.current().play(.directionDown)
  }

  /// 本回合歸零（不動今日功課紀錄）
  func resetSession() {
    sessionCount = 0
    defaults.set(0, forKey: Keys.sessionCount)
    WKInterfaceDevice.current().play(.click)
  }

  func refreshCurrentDate() {
    let today = Self.formatDateKey(Date())
    if today != currentDateKey {
      currentDateKey = today
    }
  }

  // MARK: - Sync

  private func scheduleFlush() {
    flushTimer?.invalidate()
    flushTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: false) { [weak self] _ in
      self?.flushPendingToPhone(resendInFlight: false)
    }
  }

  /// 將尚未打包的 `unsentDeltas` 封裝成不可變批次並交給 WatchConnectivity 送往 iPhone。
  func flushPendingToPhone(resendInFlight: Bool = false) {
    flushTimer?.invalidate()
    flushTimer = nil
    refreshCurrentDate()

    let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
    var newlyCreated: [WatchCountBatch] = []

    for (dateKey, delta) in unsentDeltas.sorted(by: { $0.key < $1.key }) where delta > 0 {
      let batch = WatchCountBatch(
        batchId: UUID().uuidString,
        dateKey: dateKey,
        delta: delta,
        timestamp: nowMs
      )
      inFlightBatches.append(batch)
      newlyCreated.append(batch)
    }
    unsentDeltas.removeAll()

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

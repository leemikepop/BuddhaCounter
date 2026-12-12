import Flutter
import Foundation
import WatchConnectivity

/// iOS 端與 Apple Watch 雙向同步的原生橋接器（WatchConnectivity）。
///
/// 對應 Dart 端：`lib/core/services/watch_sync_service.dart`
/// - MethodChannel：`buddha_counter/watch_sync`
/// - EventChannel：`buddha_counter/watch_sync/events`
///
/// 設計重點：
/// 1. 即使 iPhone App 處於背景或已關閉，iOS 收到手錶的 `transferUserInfo` 仍會喚醒 App。
///    此時 Flutter 引擎尚未監聽 EventChannel，因此先依 `batchId` 去重並持久化至 UserDefaults；
///    待 Dart 啟動或回前景時呼叫 `drainPendingBatches` 一次取出合併，確保零資料遺失。
/// 2. 合併完成後由 Dart 呼叫 `ackBatches` 與 `pushSnapshot`，
///    原生端將最近 200 筆 `ackedBatchIds` 附帶在 `updateApplicationContext` 送回手錶。
final class WatchSyncBridge: NSObject, FlutterPlugin, FlutterStreamHandler, WCSessionDelegate {
  static let shared = WatchSyncBridge()
  static let methodChannelName = "buddha_counter/watch_sync"
  static let eventChannelName = "buddha_counter/watch_sync/events"

  private static let pendingBatchesKey = "watch_sync_pending_batches_v1"
  private static let ackedBatchIdsKey = "watch_sync_acked_batch_ids_v1"
  private static let maxAckedIds = 200

  private var eventSink: FlutterEventSink?
  private var latestSnapshot: [String: Any]?
  private var sessionActivated = false

  private override init() {
    super.init()
  }

  static func register(with registrar: FlutterPluginRegistrar) {
    let instance = WatchSyncBridge.shared
    let methods = FlutterMethodChannel(
      name: methodChannelName,
      binaryMessenger: registrar.messenger()
    )
    registrar.addMethodCallDelegate(instance, channel: methods)
    let events = FlutterEventChannel(
      name: eventChannelName,
      binaryMessenger: registrar.messenger()
    )
    events.setStreamHandler(instance)
    instance.activateSession()
  }

  /// 在 AppDelegate 啟動早期即呼叫，確保背景喚醒時 WCSessionDelegate 已就位。
  func activateSession() {
    guard WCSession.isSupported() else { return }
    let session = WCSession.default
    if session.delegate == nil {
      session.delegate = self
    }
    if !sessionActivated || session.activationState == .notActivated {
      sessionActivated = true
      session.activate()
    }
  }

  // MARK: - FlutterStreamHandler

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink)
    -> FlutterError?
  {
    eventSink = events
    let pending = loadPendingBatches()
    if !pending.isEmpty {
      events(pending)
    }
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    eventSink = nil
    return nil
  }

  // MARK: - FlutterPlugin MethodChannel

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "drainPendingBatches":
      result(loadPendingBatches())
    case "ackBatches":
      let args = call.arguments as? [String: Any]
      let ids = args?["batchIds"] as? [String] ?? []
      ackBatches(ids)
      result(nil)
    case "pushSnapshot":
      guard let snapshot = call.arguments as? [String: Any] else {
        result(nil)
        return
      }
      latestSnapshot = snapshot
      pushApplicationContextIfPossible()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - WCSessionDelegate

  func session(
    _ session: WCSession,
    activationDidCompleteWith activationState: WCSessionActivationState,
    error: Error?
  ) {
    if let error = error {
      NSLog("WatchSyncBridge: activation error: %@", error.localizedDescription)
      return
    }
    if activationState == .activated {
      DispatchQueue.main.async { [weak self] in
        self?.pushApplicationContextIfPossible()
      }
    }
  }

  func sessionDidBecomeInactive(_ session: WCSession) {}

  func sessionDidDeactivate(_ session: WCSession) {
    session.activate()
  }

  func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
    DispatchQueue.main.async { [weak self] in
      self?.handleIncomingPayload(userInfo)
    }
  }

  func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
    DispatchQueue.main.async { [weak self] in
      self?.handleIncomingPayload(message)
    }
  }

  func session(
    _ session: WCSession,
    didReceiveMessage message: [String: Any],
    replyHandler: @escaping ([String: Any]) -> Void
  ) {
    DispatchQueue.main.async { [weak self] in
      let accepted = self?.handleIncomingPayload(message) ?? false
      replyHandler(["received": accepted])
    }
  }

  // MARK: - Persistence & Deduplication

  @discardableResult
  private func handleIncomingPayload(_ payload: [String: Any]) -> Bool {
    var rawBatches: [[String: Any]] = []
    if let list = payload["batches"] as? [[String: Any]] {
      rawBatches = list
    } else if payload["batchId"] != nil {
      rawBatches = [payload]
    }
    guard !rawBatches.isEmpty else { return false }

    var pending = loadPendingBatches()
    let ackedSet = Set(loadAckedBatchIds())
    var pendingIds = Set(pending.compactMap { $0["batchId"] as? String })
    var newlyAdded: [[String: Any]] = []

    for item in rawBatches {
      guard let batchId = item["batchId"] as? String, !batchId.isEmpty,
            let dateKey = item["dateKey"] as? String, !dateKey.isEmpty
      else {
        continue
      }
      let delta = (item["delta"] as? NSNumber)?.intValue ?? 0
      let autoDelta = (item["autoDelta"] as? NSNumber)?.intValue ?? 0
      guard delta >= 0, autoDelta >= 0, (delta + autoDelta) > 0 else {
        continue
      }
      if ackedSet.contains(batchId) || pendingIds.contains(batchId) {
        continue
      }
      let timestamp = (item["timestamp"] as? NSNumber)?.int64Value
        ?? Int64(Date().timeIntervalSince1970 * 1000)
      let normalized: [String: Any] = [
        "batchId": batchId,
        "dateKey": dateKey,
        "delta": delta,
        "autoDelta": autoDelta,
        "timestamp": timestamp,
      ]
      pending.append(normalized)
      pendingIds.insert(batchId)
      newlyAdded.append(normalized)
    }

    if !newlyAdded.isEmpty {
      savePendingBatches(pending)
      if let sink = eventSink {
        sink(newlyAdded)
      }
    } else if !ackedSet.isEmpty {
      // 若手錶重送已經 ack 過的批次，主動重推一次最新 context 讓手錶清掉 in-flight
      pushApplicationContextIfPossible()
    }
    return true
  }

  private func ackBatches(_ ids: [String]) {
    guard !ids.isEmpty else { return }
    let idSet = Set(ids)

    let remaining = loadPendingBatches().filter { item in
      guard let id = item["batchId"] as? String else { return false }
      return !idSet.contains(id)
    }
    savePendingBatches(remaining)

    var acked = loadAckedBatchIds()
    var existing = Set(acked)
    for id in ids where !id.isEmpty && !existing.contains(id) {
      acked.append(id)
      existing.insert(id)
    }
    if acked.count > Self.maxAckedIds {
      acked = Array(acked.suffix(Self.maxAckedIds))
    }
    saveAckedBatchIds(acked)
  }

  private func pushApplicationContextIfPossible() {
    guard WCSession.isSupported() else { return }
    let session = WCSession.default
    guard session.activationState == .activated,
          session.isPaired,
          session.isWatchAppInstalled
    else {
      return
    }
    guard var context = latestSnapshot else { return }
    context["ackedBatchIds"] = loadAckedBatchIds()
    do {
      try session.updateApplicationContext(context)
    } catch {
      NSLog("WatchSyncBridge: updateApplicationContext failed: %@", error.localizedDescription)
    }
  }

  private func loadPendingBatches() -> [[String: Any]] {
    UserDefaults.standard.array(forKey: Self.pendingBatchesKey) as? [[String: Any]] ?? []
  }

  private func savePendingBatches(_ batches: [[String: Any]]) {
    UserDefaults.standard.set(batches, forKey: Self.pendingBatchesKey)
  }

  private func loadAckedBatchIds() -> [String] {
    UserDefaults.standard.stringArray(forKey: Self.ackedBatchIdsKey) ?? []
  }

  private func saveAckedBatchIds(_ ids: [String]) {
    UserDefaults.standard.set(ids, forKey: Self.ackedBatchIdsKey)
  }
}

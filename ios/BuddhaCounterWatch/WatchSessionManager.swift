import Foundation
import WatchConnectivity

/// watchOS 端 WatchConnectivity 會話管理器。
///
/// - 傳送批次一律透過 `transferUserInfo` 排入系統保證送達佇列（完全離線也不會遺失）。
/// - 若當下 `isReachable == true`（iPhone App 在前景），會額外發一次 `sendMessage` 加速即時更新；
///   iPhone 端以 `batchId` 去重，絕不重複累加。
final class WatchSessionManager: NSObject, WCSessionDelegate {
  static let shared = WatchSessionManager()

  var onReceiveContext: (([String: Any]) -> Void)?
  var onReachabilityChanged: ((Bool) -> Void)?

  private var activated = false

  private override init() {
    super.init()
  }

  var isReachable: Bool {
    guard WCSession.isSupported() else { return false }
    return WCSession.default.isReachable
  }

  func activate() {
    guard WCSession.isSupported() else { return }
    let session = WCSession.default
    if session.delegate == nil {
      session.delegate = self
    }
    if !activated || session.activationState == .notActivated {
      activated = true
      session.activate()
    } else if !session.receivedApplicationContext.isEmpty {
      let context = session.receivedApplicationContext
      DispatchQueue.main.async { [weak self] in
        self?.onReceiveContext?(context)
      }
    }
  }

  /// 送出單一不可變計數批次到 iPhone。
  func sendBatch(_ payload: [String: Any]) {
    guard WCSession.isSupported() else { return }
    let session = WCSession.default
    if session.activationState != .activated {
      activate()
    }
    // 系統保證送達佇列（即使 iPhone 離線或 App 關閉，重新連線後會自動送出）
    session.transferUserInfo(payload)
    // 若 iPhone App 正在前景，同步發送即時訊息以縮短延遲
    if session.isReachable {
      session.sendMessage(payload, replyHandler: nil, errorHandler: nil)
    }
  }

  // MARK: - WCSessionDelegate (watchOS)

  func session(
    _ session: WCSession,
    activationDidCompleteWith activationState: WCSessionActivationState,
    error: Error?
  ) {
    if let error = error {
      NSLog("WatchSessionManager: activation error: %@", error.localizedDescription)
      return
    }
    let context = session.receivedApplicationContext
    let reachable = session.isReachable
    DispatchQueue.main.async { [weak self] in
      if !context.isEmpty {
        self?.onReceiveContext?(context)
      }
      self?.onReachabilityChanged?(reachable)
    }
  }

  func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
    DispatchQueue.main.async { [weak self] in
      self?.onReceiveContext?(applicationContext)
    }
  }

  func sessionReachabilityDidChange(_ session: WCSession) {
    let reachable = session.isReachable
    DispatchQueue.main.async { [weak self] in
      self?.onReachabilityChanged?(reachable)
    }
  }
}

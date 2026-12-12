import Foundation

/// 依佛曲播放進度判斷「又念了幾聲」（對齊 Dart 端 `BeatTracker` 演算法）。
///
/// - 有精準時間標記 (`phraseMarkersMs`) 的曲目：進度跨過一個標記算一聲。
/// - 沒有標記的曲目：每 `effectiveBeatIntervalMs` 算一聲。
/// - 針對 Apple Watch 放下手腕／背景播放時系統可能將 Timer 合併節流的特性，
///   額外以實際牆上經過時間 (`elapsedWallMs`) 與曲長 (`songDurationMs`) 補算完整循環圈數，
///   確保螢幕暗掉長時間念佛依然精準不漏算。
final class WatchBeatTracker {
  static let restartWindowMs = 350
  static let baseMaxMarkerLagMs = 3000

  private(set) var song: WatchChantSong
  private var nextBeatMs: Int = 0
  private var nextMarkerIndex: Int = 0
  private var lastPositionMs: Int = 0
  private var waitingRestartElapsedMs: Int = 0
  private(set) var isWaitingForRestart: Bool = false

  init(song: WatchChantSong) {
    self.song = song
    resetToStart()
  }

  /// 從頭開始計數（開始念、換曲目）
  func restart(song: WatchChantSong) {
    self.song = song
    resetToStart()
    lastPositionMs = 0
    waitingRestartElapsedMs = 0
    isWaitingForRestart = true
  }

  /// 從指定位置接續（暫停後續念）：下一聲是該位置之後的第一個標記或節拍
  func alignTo(positionMs: Int, song: WatchChantSong? = nil) {
    if let song = song {
      self.song = song
    }
    let markers = self.song.effectiveMarkersMs
    if let next = markers.firstIndex(where: { $0 > positionMs }) {
      nextMarkerIndex = next
    } else {
      nextMarkerIndex = markers.count
    }
    let interval = self.song.effectiveBeatIntervalMs
    nextBeatMs = (positionMs / interval + 1) * interval
    lastPositionMs = positionMs
    waitingRestartElapsedMs = 0
    isWaitingForRestart = false
  }

  /// 回報新的播放位置，回傳這次跨過幾聲；最多算到 `maxBeats`（念滿目標即止）
  func advance(
    positionMs: Int,
    songDurationMs: Int? = nil,
    elapsedWallMs: Int? = nil,
    loopSingle: Bool = true,
    maxBeats: Int? = nil
  ) -> Int {
    if isWaitingForRestart {
      waitingRestartElapsedMs += max(0, elapsedWallMs ?? 0)
      // 剛從頭啟動：若已正常回到開頭附近，開始追蹤；若累計等待超過 800ms 仍未讀到 <350ms 則直接對齊避免卡死
      if positionMs > Self.restartWindowMs && waitingRestartElapsedMs < 800 {
        return 0
      }
      isWaitingForRestart = false
      waitingRestartElapsedMs = 0
      resetToStart()
      lastPositionMs = positionMs
      if positionMs > Self.restartWindowMs {
        alignTo(positionMs: positionMs)
      }
      return 0
    }

    let limit = maxBeats ?? Int.max
    guard limit > 0 else {
      lastPositionMs = positionMs
      return 0
    }

    let effectiveLagMs = max(Self.baseMaxMarkerLagMs, (elapsedWallMs ?? 0) + 1500)

    // 背景計時器被 watchOS 合併節流時，依牆上經過時間與目前播放位置推算跨過的循環圈數
    if loopSingle,
       let durationMs = songDurationMs,
       durationMs > 2000,
       let wallMs = elapsedWallMs,
       wallMs > max(1500, durationMs / 2)
    {
      let wraps = max(
        0,
        Int((Double(wallMs - (positionMs - lastPositionMs)) / Double(durationMs)).rounded())
      )
      if wraps >= 1 {
        var total = 0
        // 1. 先補完原本那一遍剩餘的尾端佛號
        total += advanceWithinPass(
          positionMs: durationMs,
          limit: limit - total,
          maxLagMs: durationMs
        )
        // 2. 補算中間完整繞過的循環遍數
        let fullLoops = wraps - 1
        if fullLoops > 0 && total < limit {
          let perLoop = song.beatsPerLoop(durationMs: durationMs)
          let loopBeats = min(limit - total, fullLoops * perLoop)
          total += loopBeats
        }
        // 3. 進入最新這一遍，從頭算到目前的 positionMs
        resetToStart()
        if total < limit {
          total += advanceWithinPass(
            positionMs: positionMs,
            limit: limit - total,
            maxLagMs: durationMs
          )
        }
        lastPositionMs = positionMs
        return total
      }
    }

    let loopedBack =
      positionMs < lastPositionMs - 800 || (positionMs < 250 && lastPositionMs > 1000)

    var total = 0
    if loopedBack {
      // 單曲循環回頭前，先把上一遍尾端可能剛跨過的最後一兩個標記補完
      if let durationMs = songDurationMs, durationMs > lastPositionMs {
        total += advanceWithinPass(
          positionMs: durationMs,
          limit: limit - total,
          maxLagMs: effectiveLagMs
        )
      }
      resetToStart()
    }

    if total < limit {
      total += advanceWithinPass(
        positionMs: positionMs,
        limit: limit - total,
        maxLagMs: effectiveLagMs
      )
    }

    lastPositionMs = positionMs
    return total
  }

  private func advanceWithinPass(positionMs: Int, limit: Int, maxLagMs: Int) -> Int {
    guard limit > 0 else { return 0 }
    if song.hasMarkers {
      return advanceMarkers(positionMs: positionMs, limit: limit, maxLagMs: maxLagMs)
    }
    return advanceInterval(positionMs: positionMs, limit: limit)
  }

  private func advanceMarkers(positionMs: Int, limit: Int, maxLagMs: Int) -> Int {
    let markers = song.effectiveMarkersMs
    var beats = 0
    while beats < limit && nextMarkerIndex < markers.count && positionMs >= markers[nextMarkerIndex] {
      if positionMs - markers[nextMarkerIndex] <= maxLagMs {
        beats += 1
      }
      nextMarkerIndex += 1
    }
    return beats
  }

  private func advanceInterval(positionMs: Int, limit: Int) -> Int {
    if positionMs < nextBeatMs { return 0 }
    let interval = song.effectiveBeatIntervalMs
    var beats = 0
    while beats < limit && positionMs >= nextBeatMs {
      beats += 1
      nextBeatMs += interval
    }
    return beats
  }

  private func resetToStart() {
    nextBeatMs = song.effectiveBeatIntervalMs
    nextMarkerIndex = 0
  }
}

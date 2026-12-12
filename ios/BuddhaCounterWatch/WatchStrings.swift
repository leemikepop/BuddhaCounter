import Foundation

/// Apple Watch 介面語言與三語字串（繁中 / 簡中 / 英文）。
///
/// 優先採用從 iPhone 同步來的 `languageCode`；尚未同步前依手錶系統語系自動判斷。
enum WatchLang: String {
  case zhHant = "zh-Hant"
  case zhHans = "zh-Hans"
  case en = "en"

  static func resolve(syncedCode: String?) -> WatchLang {
    if let code = syncedCode, let matched = WatchLang(rawValue: code) {
      return matched
    }
    let preferred = Locale.preferredLanguages.first?.lowercased() ?? "zh-hant"
    if preferred.hasPrefix("zh") {
      if preferred.contains("hans") || preferred.contains("cn") || preferred.contains("sg") {
        return .zhHans
      }
      return .zhHant
    }
    return .en
  }
}

struct WatchStrings {
  let lang: WatchLang

  var appTitle: String {
    switch lang {
    case .zhHant: return "念佛計數器"
    case .zhHans: return "念佛计数器"
    case .en: return "Buddha Counter"
    }
  }

  var reset: String {
    switch lang {
    case .zhHant: return "歸零"
    case .zhHans: return "归零"
    case .en: return "Reset"
    }
  }

  var resetConfirmTitle: String {
    switch lang {
    case .zhHant: return "確定要歸零手錶計數？"
    case .zhHans: return "确定要归零手表计数？"
    case .en: return "Reset watch counter?"
    }
  }

  var resetAutoConfirmTitle: String {
    switch lang {
    case .zhHant: return "歸零自動計數與計時？"
    case .zhHans: return "归零自动计数与计时？"
    case .en: return "Reset auto count & timer?"
    }
  }

  var resetConfirmMessage: String {
    switch lang {
    case .zhHant: return "不會影響今日功課紀錄"
    case .zhHans: return "不会影响今日功课记录"
    case .en: return "Today's record stays intact"
    }
  }

  var cancel: String {
    switch lang {
    case .zhHant: return "取消"
    case .zhHans: return "取消"
    case .en: return "Cancel"
    }
  }

  var chantsTitle: String {
    switch lang {
    case .zhHant: return "佛曲"
    case .zhHans: return "佛曲"
    case .en: return "Chants"
    }
  }

  var autoCountTitle: String {
    switch lang {
    case .zhHant: return "自動計數"
    case .zhHans: return "自动计数"
    case .en: return "Auto Count"
    }
  }

  var stopConditionTitle: String {
    switch lang {
    case .zhHant: return "停止條件"
    case .zhHans: return "停止条件"
    case .en: return "Auto Stop"
    }
  }

  var unlimited: String {
    switch lang {
    case .zhHant: return "不限"
    case .zhHans: return "不限"
    case .en: return "None"
    }
  }

  var byCountSection: String {
    switch lang {
    case .zhHant: return "依聲數"
    case .zhHans: return "依声数"
    case .en: return "By Count"
    }
  }

  var byTimerSection: String {
    switch lang {
    case .zhHant: return "依時間"
    case .zhHans: return "依时间"
    case .en: return "By Timer"
    }
  }

  func countOption(_ n: Int) -> String {
    switch lang {
    case .zhHant: return "\(n) 聲"
    case .zhHans: return "\(n) 声"
    case .en: return "\(n) chants"
    }
  }

  func minutesOption(_ m: Int) -> String {
    switch lang {
    case .zhHant: return "\(m) 分鐘"
    case .zhHans: return "\(m) 分钟"
    case .en: return "\(m) min"
    }
  }

  func minutesShort(_ m: Int) -> String {
    switch lang {
    case .zhHant: return "\(m)分"
    case .zhHans: return "\(m)分"
    case .en: return "\(m)m"
    }
  }

  func remainingText(_ formatted: String) -> String {
    switch lang {
    case .zhHant: return "剩餘 \(formatted)"
    case .zhHans: return "剩余 \(formatted)"
    case .en: return "Left \(formatted)"
    }
  }

  func targetBeatsBadge(_ target: Int) -> String {
    switch lang {
    case .zhHant: return "目標 \(target)"
    case .zhHans: return "目标 \(target)"
    case .en: return "Goal \(target)"
    }
  }

  var loopSingle: String {
    switch lang {
    case .zhHant: return "單曲循環"
    case .zhHans: return "单曲循环"
    case .en: return "Loop One"
    }
  }

  var loopList: String {
    switch lang {
    case .zhHant: return "列表循環"
    case .zhHans: return "列表循环"
    case .en: return "Loop All"
    }
  }

  var moreActionsTitle: String {
    switch lang {
    case .zhHant: return "選項"
    case .zhHans: return "选项"
    case .en: return "Options"
    }
  }

  var minusOneAction: String {
    switch lang {
    case .zhHant: return "自動計數 −1"
    case .zhHans: return "自动计数 −1"
    case .en: return "Auto Count −1"
    }
  }

  var resetAutoAction: String {
    switch lang {
    case .zhHant: return "歸零自動計數"
    case .zhHans: return "归零自动计数"
    case .en: return "Reset Auto Count"
    }
  }

  var volumeAndOutput: String {
    switch lang {
    case .zhHant: return "音量與音訊輸出"
    case .zhHans: return "音量与音频输出"
    case .en: return "Volume & Audio"
    }
  }

  var noAudioFound: String {
    switch lang {
    case .zhHant: return "找不到音檔"
    case .zhHans: return "找不到音档"
    case .en: return "Audio unavailable"
    }
  }

  var todaySummaryTitle: String {
    switch lang {
    case .zhHant: return "今日功課"
    case .zhHans: return "今日功课"
    case .en: return "Today's Practice"
    }
  }

  func streakText(_ days: Int) -> String {
    switch lang {
    case .zhHant: return "連續 \(days) 天"
    case .zhHans: return "连续 \(days) 天"
    case .en: return "\(days)d streak"
    }
  }

  var syncedWithPhone: String {
    switch lang {
    case .zhHant: return "已與 iPhone 同步"
    case .zhHans: return "已与 iPhone 同步"
    case .en: return "Synced with iPhone"
    }
  }

  func pendingSyncText(_ count: Int) -> String {
    switch lang {
    case .zhHant: return "離線待同步 \(count) 聲"
    case .zhHans: return "离线待同步 \(count) 声"
    case .en: return "\(count) pending sync"
    }
  }

  var syncNow: String {
    switch lang {
    case .zhHant: return "立即同步"
    case .zhHans: return "立即同步"
    case .en: return "Sync Now"
    }
  }
}

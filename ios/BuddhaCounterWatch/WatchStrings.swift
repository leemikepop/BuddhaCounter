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

  var tapToCount: String {
    switch lang {
    case .zhHant: return "點擊計數"
    case .zhHans: return "点击计数"
    case .en: return "Tap"
    }
  }

  var todayPrefix: String {
    switch lang {
    case .zhHant: return "今日"
    case .zhHans: return "今日"
    case .en: return "Today"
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

  var songList: String {
    switch lang {
    case .zhHant: return "曲目"
    case .zhHans: return "曲目"
    case .en: return "List"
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

  var volumeAndOutput: String {
    switch lang {
    case .zhHant: return "音量"
    case .zhHans: return "音量"
    case .en: return "Audio"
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

  var dailyGoalLabel: String {
    switch lang {
    case .zhHant: return "每日目標"
    case .zhHans: return "每日目标"
    case .en: return "Daily Goal"
    }
  }

  var noGoalSet: String {
    switch lang {
    case .zhHant: return "未設定"
    case .zhHans: return "未设定"
    case .en: return "Not set"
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

import SwiftUI

@main
struct BuddhaCounterWatchApp: App {
  @StateObject private var store = WatchCounterStore()
  @StateObject private var player = WatchChantPlayer()
  @Environment(\.scenePhase) private var scenePhase

  var body: some Scene {
    WindowGroup {
      ContentView()
        .environmentObject(store)
        .environmentObject(player)
    }
    .onChange(of: scenePhase) { phase in
      switch phase {
      case .active:
        store.refreshCurrentDate()
        player.updateLanguage(store.lang)
      case .inactive, .background:
        // 放下手腕或切到背景時立即把離線計數打包交給 WatchConnectivity
        store.flushPendingToPhone(resendInFlight: false)
      @unknown default:
        break
      }
    }
  }
}

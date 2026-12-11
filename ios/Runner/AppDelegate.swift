import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // 盡早啟動 WCSession，確保手錶在背景送來計數批次時能即時接住並寫入佇列
    WatchSyncBridge.shared.activateSession()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    // 佛曲無縫循環播放器 (見 ChantLoopPlayer.swift)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "ChantLoopPlayer") {
      ChantLoopPlayer.register(with: registrar)
    }
    // Apple Watch 雙向計數同步橋接 (見 WatchSyncBridge.swift)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "WatchSyncBridge") {
      WatchSyncBridge.register(with: registrar)
    }
  }
}

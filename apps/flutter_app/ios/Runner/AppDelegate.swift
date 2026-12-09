import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let channel = FlutterMethodChannel(
      name: "aether/runtime_player",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    channel.setMethodCallHandler { call, result in
      let defaults = UserDefaults.standard
      let key = "AstryxShell"
      switch call.method {
      case "loadShell":
        result(defaults.string(forKey: key))
      case "saveShell":
        if let state = call.arguments as? String {
          defaults.set(state, forKey: key)
          result(nil)
        } else {
          result(FlutterError(code: "invalid_settings", message: nil, details: nil))
        }
      case "openExternalUrl":
        guard let value = call.arguments as? String, let url = URL(string: value),
              url.scheme == "https", let host = url.host, !host.isEmpty else {
          result(false)
          return
        }
        UIApplication.shared.open(url, options: [:]) { result($0) }
      case "chooseFolder":
        let isChinese = Locale.preferredLanguages.first?.hasPrefix("zh") ?? false
        result(FlutterError(
          code: "interface_preview",
          message: isChinese
            ? "此预览可试用游戏库和设置。iOS 游戏导入及播放尚未接入。"
            : "You can try the library and settings here. Game import and playback are not available on iOS yet.",
          details: nil
        ))
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}

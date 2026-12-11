import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {

}

final class FilesGameImportSceneDelegate: NSObject, FlutterSceneLifeCycleDelegate {
  func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions?
  ) -> Bool {
    accept(connectionOptions?.urlContexts ?? [])
  }

  func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) -> Bool {
    accept(URLContexts)
  }

  func sceneDidBecomeActive(_ scene: UIScene) {
    GameImportHost.flutter.consumePending()
  }

  private func accept(_ contexts: Set<UIOpenURLContext>) -> Bool {
    var accepted = false
    for context in contexts where context.url.isFileURL {
      if GameImportHost.flutter.acceptURL(context.url) { accepted = true }
    }
    return accepted
  }
}

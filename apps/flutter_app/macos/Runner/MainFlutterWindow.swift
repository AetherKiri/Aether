import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var flashLibrary: MediaLibraryPlugin?

  func finishFlash(_ completed: @escaping () -> Void) -> Bool {
    flashLibrary?.finishFlash(completed) ?? false
  }

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    AetherNativePlayer.register(with: flutterViewController.registrar(forPlugin: "AetherNativePlayer"))
    let mediaRegistrar = flutterViewController.registrar(forPlugin: "AetherMediaLibrary")
    for kind in MediaLibraryPlugin.Kind.allCases {
      let library = MediaLibraryPlugin(kind: kind, registry: mediaRegistrar.textures)
      library.window = self
      if kind == .flash { flashLibrary = library }
      library.register(flutterViewController.engine.binaryMessenger)
    }

    super.awakeFromNib()
  }
}

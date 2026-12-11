import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow, NSWindowDelegate {
  private var flashLibrary: MediaLibraryPlugin?
  private var nativePlayer: AetherNativePlayer?
  private var renpyPlayback: RenpyPlayback?

  override func sendEvent(_ event: NSEvent) {
    switch event.type {
    case .scrollWheel: nativePlayer?.recordWheelEvent(event)
    case .keyDown, .flagsChanged: nativePlayer?.interruptScrollMomentum()
    default: break
    }
    super.sendEvent(event)
  }

  func finishPlayback(_ completed: @escaping () -> Void) -> Bool {
    renpyPlayback?.finish()
    let finishFlash = { [flashLibrary] in
      if flashLibrary?.finishFlash(completed) != true { completed() }
    }
    if let nativePlayer {
      nativePlayer.finishPlayback(finishFlash)
      return true
    }
    return flashLibrary?.finishFlash(completed) ?? false
  }

  func windowDidFailToEnterFullScreen(_ window: NSWindow) {
    nativePlayer?.fullscreenTransitionFailed(for: window)
  }

  func windowDidFailToExitFullScreen(_ window: NSWindow) {
    nativePlayer?.fullscreenTransitionFailed(for: window)
  }

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    nativePlayer = AetherNativePlayer.registerPlayer(
      with: flutterViewController.registrar(forPlugin: "AetherNativePlayer"))
    let mediaRegistrar = flutterViewController.registrar(forPlugin: "AetherMediaLibrary")
    for kind in MediaLibraryPlugin.Kind.allCases {
      let library = MediaLibraryPlugin(kind: kind, registry: mediaRegistrar.textures)
      library.window = self
      if kind == .flash { flashLibrary = library }
      library.register(flutterViewController.engine.binaryMessenger)
    }
    let tyranoRegistrar = flutterViewController.registrar(forPlugin: "AetherTyranoPlayback")
    tyranoRegistrar.register(TyranoPlayback(messenger: tyranoRegistrar.messenger,
                                            resolveLocation: AppleGameGrant.macLocation),
                             withId: TyranoPlayback.channelName)
    let renpyRegistrar = flutterViewController.registrar(forPlugin: "AetherRenpyPlayback")
    let renpy = RenpyPlayback(messenger: renpyRegistrar.messenger, resolveLocation: AppleGameGrant.macLocation)
    renpyPlayback = renpy
    renpyRegistrar.register(renpy, withId: RenpyPlayback.channelName)

    super.awakeFromNib()
    if delegate == nil { delegate = self }
  }
}

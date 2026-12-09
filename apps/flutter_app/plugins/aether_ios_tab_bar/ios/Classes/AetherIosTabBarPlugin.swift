import Flutter
import UIKit

public final class AetherIosTabBarPlugin: NSObject, FlutterPlugin {
    private static let viewType = "aether/ios_tab_bar"

    public static func register(with registrar: FlutterPluginRegistrar) {
        let messenger = registrar.messenger()
        let channel = FlutterMethodChannel(name: viewType, binaryMessenger: messenger)
        channel.setMethodCallHandler { call, result in
            guard call.method == "isAvailable" else {
                result(FlutterMethodNotImplemented)
                return
            }
            if #available(iOS 26.0, *) {
                result(true)
            } else {
                result(false)
            }
        }
        if #available(iOS 26.0, *) {
            FlutterEventChannel(name: "\(viewType)/front_camera", binaryMessenger: messenger)
                .setStreamHandler(FrontCameraPosition())
            registrar.register(TabBarFactory(messenger: messenger), withId: viewType)
            registrar.register(GlassSurfaceFactory(), withId: "aether/ios_glass_surface")
        }
    }
}

@available(iOS 26.0, *)
private final class FrontCameraPosition: NSObject, FlutterStreamHandler {
    private var geometryObserver: NSKeyValueObservation?
    private var events: FlutterEventSink?

    func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        guard UIDevice.current.userInterfaceIdiom == .phone else {
            events(false)
            return nil
        }
        self.events = events
        NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey(_:)),
                                               name: UIWindow.didBecomeKeyNotification, object: nil)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let scene = scenes.first(where: { $0.keyWindow != nil }) {
            observe(scene)
        }
        return nil
    }

    func onCancel(withArguments arguments: Any?) -> FlutterError? {
        NotificationCenter.default.removeObserver(self, name: UIWindow.didBecomeKeyNotification, object: nil)
        geometryObserver = nil
        events = nil
        return nil
    }

    @objc private func windowBecameKey(_ notification: Notification) {
        if let scene = (notification.object as? UIWindow)?.windowScene {
            observe(scene)
        }
    }

    private func observe(_ scene: UIWindowScene) {
        geometryObserver = scene.observe(\.effectiveGeometry, options: [.initial, .new]) { [weak self] scene, _ in
            self?.events?(scene.effectiveGeometry.interfaceOrientation == .landscapeLeft)
        }
    }
}

@available(iOS 26.0, *)
private final class GlassSurfaceFactory: NSObject, FlutterPlatformViewFactory {
    func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
        FlutterStandardMessageCodec.sharedInstance()
    }

    func create(withFrame frame: CGRect, viewIdentifier id: Int64, arguments: Any?) -> FlutterPlatformView {
        GlassSurfaceView(frame: frame, dark: arguments as? Bool == true)
    }
}

@available(iOS 26.0, *)
private final class GlassSurfaceView: NSObject, FlutterPlatformView {
    private let surface: UIVisualEffectView

    init(frame: CGRect, dark: Bool) {
        surface = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
        super.init()
        surface.frame = frame
        surface.overrideUserInterfaceStyle = dark ? .dark : .light
        surface.cornerConfiguration = .capsule(maximumRadius: 22)
        surface.isUserInteractionEnabled = false
        surface.accessibilityElementsHidden = true
    }

    func view() -> UIView { surface }
}

private final class TabBarFactory: NSObject, FlutterPlatformViewFactory {
    private let messenger: FlutterBinaryMessenger

    init(messenger: FlutterBinaryMessenger) {
        self.messenger = messenger
    }

    func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
        FlutterStandardMessageCodec.sharedInstance()
    }

    func create(withFrame frame: CGRect, viewIdentifier id: Int64, arguments: Any?) -> FlutterPlatformView {
        let channel = FlutterMethodChannel(name: "aether/ios_tab_bar/\(id)", binaryMessenger: messenger)
        return TabBarView(frame: frame, channel: channel, arguments: arguments as? [String: Any] ?? [:])
    }
}

private final class TabBarContainer: UIView {
    let tabBar = UITabBar()

    override func layoutSubviews() {
        super.layoutSubviews()
        // The glass bar needs its UIKit fitting height to stack the icon and title.
        let height = tabBar.sizeThatFits(CGSize(width: bounds.width, height: 0)).height
        tabBar.frame = CGRect(x: 0, y: bounds.height - height - 4, width: bounds.width, height: height)
    }
}

private final class TabBarView: NSObject, FlutterPlatformView, UITabBarDelegate {
    private let container: TabBarContainer
    private let channel: FlutterMethodChannel
    private var selectedIndex = 0
    private var deferSelection = false
    private var selectionGeneration = 0

    init(frame: CGRect, channel: FlutterMethodChannel, arguments: [String: Any]) {
        container = TabBarContainer(frame: frame)
        self.channel = channel
        super.init()

        let bar = container.tabBar
        container.isOpaque = false
        container.addSubview(bar)
        bar.delegate = self
        bar.isTranslucent = true
        bar.tintColor = .label
        bar.unselectedItemTintColor = .label
        bar.semanticContentAttribute = arguments["rtl"] as? Bool == true ? .forceRightToLeft : .forceLeftToRight

        let labels = arguments["labels"] as? [String] ?? []
        let icons = arguments["icons"] as? [FlutterStandardTypedData] ?? []
        let selected = arguments["selectedIcons"] as? [FlutterStandardTypedData] ?? []
        bar.items = labels.enumerated().map { index, label in
            let icon = index < icons.count ? Self.image(icons[index]) : nil
            let selectedIcon = index < selected.count ? Self.image(selected[index]) : icon
            let item = UITabBarItem(title: label, image: icon, selectedImage: selectedIcon)
            item.accessibilityLabel = label
            item.tag = index
            return item
        }
        update(arguments)

        channel.setMethodCallHandler { [weak self] call, result in
            guard call.method == "update", let state = call.arguments as? [String: Any] else {
                result(FlutterMethodNotImplemented)
                return
            }
            self?.update(state)
            result(nil)
        }
    }

    deinit {
        channel.setMethodCallHandler(nil)
    }

    func view() -> UIView { container }

    func tabBar(_ tabBar: UITabBar, didSelect item: UITabBarItem) {
        selectionGeneration += 1
        let generation = selectionGeneration
        if deferSelection { selectCurrentItem() }
        channel.invokeMethod("select", arguments: item.tag) { [weak self] result in
            guard let self, generation == self.selectionGeneration,
                  result as? Bool != true else { return }
            self.selectCurrentItem()
        }
    }

    private func update(_ state: [String: Any]) {
        container.overrideUserInterfaceStyle = state["dark"] as? Bool == true ? .dark : .light
        if let labels = state["labels"] as? [String] {
            for (item, label) in zip(container.tabBar.items ?? [], labels) where item.title != label {
                item.title = label
                item.accessibilityLabel = label
            }
        }
        deferSelection = state["deferSelection"] as? Bool ?? false
        selectedIndex = state["selectedIndex"] as? Int ?? 0
        selectCurrentItem()
    }

    private func selectCurrentItem() {
        let bar = container.tabBar
        guard let items = bar.items, items.indices.contains(selectedIndex),
              bar.selectedItem !== items[selectedIndex] else { return }
        bar.selectedItem = items[selectedIndex]
    }

    private static func image(_ data: FlutterStandardTypedData) -> UIImage? {
        UIImage(data: data.data, scale: 3)?.withRenderingMode(.alwaysTemplate)
    }
}

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show PlatformViewHitTestBehavior;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

const _viewType = 'aether/ios_tab_bar';

class IosGlassSurface extends StatelessWidget {
  const IosGlassSurface({super.key, required this.dark});

  final bool dark;

  @override
  Widget build(BuildContext context) => UiKitView(
    key: ValueKey(dark),
    viewType: 'aether/ios_glass_surface',
    hitTestBehavior: PlatformViewHitTestBehavior.transparent,
    creationParamsCodec: const StandardMessageCodec(),
    creationParams: dark,
  );
}

class IosTabBar extends StatefulWidget {
  const IosTabBar({
    super.key,
    required this.labels,
    required this.icons,
    required this.selectedIcons,
    required this.selectedIndex,
    required this.dark,
    required this.deferSelection,
    required this.onSelected,
  });

  // The slot includes room for the glass rim and the raised selection lens.
  static const height = 112.0;

  final List<String> labels;
  final List<Uint8List> icons;
  final List<Uint8List> selectedIcons;
  final int selectedIndex;
  final bool dark;
  final bool deferSelection;
  final Future<bool> Function(int) onSelected;

  static final frontCameraOnRight = const EventChannel(
    '$_viewType/front_camera',
  ).receiveBroadcastStream().cast<bool>().distinct();

  static Future<bool> isAvailable() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return false;
    try {
      return await const MethodChannel(
            _viewType,
          ).invokeMethod<bool>('isAvailable') ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  State<IosTabBar> createState() => _IosTabBarState();
}

class _IosTabBarState extends State<IosTabBar> {
  MethodChannel? _channel;

  Map<String, Object> get _state => {
    'labels': widget.labels,
    'selectedIndex': widget.selectedIndex,
    'dark': widget.dark,
    'deferSelection': widget.deferSelection,
  };

  @override
  void didUpdateWidget(covariant IosTabBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedIndex != widget.selectedIndex ||
        oldWidget.dark != widget.dark ||
        oldWidget.deferSelection != widget.deferSelection ||
        !listEquals(oldWidget.labels, widget.labels)) {
      _sync();
    }
  }

  void _onCreated(int id) {
    final channel = MethodChannel('$_viewType/$id');
    _channel = channel;
    channel.setMethodCallHandler((call) async {
      if (call.method != 'select') throw MissingPluginException();
      final index = call.arguments;
      return mounted &&
              index is int &&
              index >= 0 &&
              index < widget.labels.length
          ? await widget.onSelected(index)
          : false;
    });
    _sync();
  }

  void _sync() => unawaited(_channel?.invokeMethod<void>('update', _state));

  @override
  void dispose() {
    _channel?.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    height: IosTabBar.height,
    child: UiKitView(
      viewType: _viewType,
      layoutDirection: Directionality.of(context),
      onPlatformViewCreated: _onCreated,
      gestureRecognizers: {Factory(EagerGestureRecognizer.new)},
      creationParamsCodec: const StandardMessageCodec(),
      creationParams: {
        ..._state,
        'icons': widget.icons,
        'selectedIcons': widget.selectedIcons,
        'rtl': Directionality.of(context) == TextDirection.rtl,
      },
    ),
  );
}

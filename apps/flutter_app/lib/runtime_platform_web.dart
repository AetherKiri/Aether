import 'dart:convert';
import 'dart:js_interop';
import 'dart:ui_web' as ui_web;

import 'package:flutter/rendering.dart' show PlatformViewHitTestBehavior;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_web_plugins/flutter_web_plugins.dart';

import 'shell_model.dart';

const _viewType = 'aether-runtime-canvas';
const _nearestViewType = 'aether-runtime-canvas-nearest';

@JS('aetherWeb.dispatch')
external JSPromise<JSString> _dispatch(JSString method, JSString arguments);

@JS('aetherWeb.subscribe')
external void _subscribe(JSFunction callback);

@JS('aetherWeb.canvas')
external JSObject _createCanvas(JSBoolean nearest);

@JS('aetherWeb.readRuntimeFile')
external JSUint8Array? _readRuntimeFile(JSString path);

bool get runtimeIsAndroid => false;
String get runtimeOperatingSystem => 'web';
String get runtimeOperatingSystemVersion => '';

String? runtimeEnvironment(String key) => null;

Future<Uint8List?> readRuntimeFile(String path) async =>
    _readRuntimeFile(path.toJS)?.toDart;

void initializeRuntimePlatform() {
  webPluginRegistrar.registerMessageHandler();
  final channel = MethodChannel(
    runtimeChannel.name,
    const StandardMethodCodec(),
    webPluginRegistrar,
  );
  channel.setMethodCallHandler((call) async {
    final json = await _dispatch(
      call.method.toJS,
      jsonEncode(call.arguments).toJS,
    ).toDart;
    final response = jsonDecode(json.toDart) as Map<String, Object?>;
    if (response['missing'] == true) throw MissingPluginException();
    if (response['error'] case final String error) {
      throw PlatformException(
        code: 'runtime_player',
        message: error,
        details: response['details'],
      );
    }
    return response['value'];
  });
  _subscribe(
    ((JSString method, JSString arguments) => channel
            .invokeMethod<Object?>(method.toDart, jsonDecode(arguments.toDart))
            .then((value) => jsonEncode(value).toJS)
            .toJS)
        .toJS,
  );
  ui_web.platformViewRegistry.registerViewFactory(
    _viewType,
    (int viewId) => _createCanvas(false.toJS),
  );
  ui_web.platformViewRegistry.registerViewFactory(
    _nearestViewType,
    (int viewId) => _createCanvas(true.toJS),
  );
}

Widget runtimeSurface(int textureId, FilterQuality filterQuality) =>
    HtmlElementView(
      key: ValueKey(textureId),
      hitTestBehavior: PlatformViewHitTestBehavior.transparent,
      viewType: filterQuality == FilterQuality.none
          ? _nearestViewType
          : _viewType,
    );

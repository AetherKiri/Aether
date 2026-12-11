import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';

bool get runtimeIsAndroid => Platform.isAndroid;
String get runtimeOperatingSystem => Platform.operatingSystem;
String get runtimeOperatingSystemVersion => Platform.operatingSystemVersion;

String? runtimeEnvironment(String key) => Platform.environment[key];

Future<Uint8List?> readRuntimeFile(String path) async {
  try {
    return await File(path).readAsBytes();
  } on FileSystemException {
    return null;
  }
}

void initializeRuntimePlatform() {}

Widget runtimeSurface(int textureId, FilterQuality filterQuality) =>
    Texture(textureId: textureId, filterQuality: filterQuality);

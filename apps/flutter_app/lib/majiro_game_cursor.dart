import 'dart:async';

import 'package:flutter/services.dart';

import 'shell_model.dart' show runtimeChannel;

/// The macOS host owns the decoded image. Flutter selects it over the game
/// surface through the same mouse tracking that arbitrates system cursors.
final class MajiroGameCursor extends MouseCursor {
  const MajiroGameCursor(this.session, this.revision);

  final int session;
  final int revision;

  @override
  MouseCursorSession createSession(int device) =>
      _MajiroCursorSession(this, device);

  @override
  String get debugDescription => 'Majiro game cursor';

  // Flutter removes a disconnected pointer without disposing its cursor session.
  void leave(int device) => unawaited(_update(device, active: false));

  Future<void> _update(
    int device, {
    int? revision,
    required bool active,
  }) async {
    try {
      await runtimeChannel.invokeMethod<void>('majiroCursorAppearance', {
        'session': session,
        'revision': ?revision,
        'device': device,
        'active': active,
      });
    } on MissingPluginException {
      // Playback can be closing while the pointer leaves the last texture.
    } on PlatformException {
      // A cursor update must not stop gameplay.
    }
  }
}

final class _MajiroCursorSession extends MouseCursorSession {
  _MajiroCursorSession(this.image, int device) : super(image, device);

  final MajiroGameCursor image;

  @override
  Future<void> activate() =>
      image._update(device, revision: image.revision, active: true);

  @override
  void dispose() =>
      unawaited(image._update(device, revision: image.revision, active: false));
}

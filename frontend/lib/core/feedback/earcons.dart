import 'package:flutter/services.dart';

/// Short sounds that mark the microphone opening and closing, like a phone
/// assistant: a soft rising chime when it starts listening and a falling one
/// when it stops. They tell a blind user exactly when to speak.
abstract class Earcons {
  Future<void> listenStart();
  Future<void> listenEnd();
}

/// Synthesised on Android (AudioTrack, no sound files). Elsewhere, the
/// system click.
class PlatformEarcons implements Earcons {
  static const _channel = MethodChannel('smartsight/earcon');

  Future<void> _play(String name) async {
    try {
      await _channel.invokeMethod<void>('play', {'name': name});
    } on MissingPluginException {
      await SystemSound.play(SystemSoundType.click);
    } on PlatformException {
      await SystemSound.play(SystemSoundType.click);
    }
  }

  /// Returns once the chime has finished, so the microphone does not hear it.
  @override
  Future<void> listenStart() => _play('listen_start');

  @override
  Future<void> listenEnd() => _play('listen_end');
}

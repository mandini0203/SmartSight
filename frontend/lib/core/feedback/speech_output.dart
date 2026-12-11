import 'package:flutter/semantics.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_tts/flutter_tts.dart';

import '../l10n/l10n.dart';
import 'pronunciation.dart';

/// How spoken feedback is delivered.
enum SpeechMode {
  /// Screen-reader announcements when TalkBack is on, otherwise the app voice.
  automatic,

  /// Always use the app's text-to-speech voice.
  appVoice,

  /// Always send announcements to the screen reader.
  screenReader,
}

abstract class SpeechOutput {
  Future<void> speak(String text, {bool interrupt = true});

  /// Speaks and returns once speech has finished, so the microphone can be
  /// opened without recording the app's own voice.
  Future<void> speakAndWait(String text);
  Future<void> stop();
  Future<void> setRate(double rate);
}

class DeviceSpeechOutput implements SpeechOutput {
  DeviceSpeechOutput({required this.modeProvider, required this.screenReaderActive});

  final SpeechMode Function() modeProvider;

  /// Whether a screen reader is running (from MediaQuery.accessibleNavigation).
  final bool Function() screenReaderActive;
  final FlutterTts _tts = FlutterTts();
  bool _ready = false;
  AppLanguage? _voiceFor;
  bool _translate = false;

  Future<void> _init() async {
    if (!_ready) {
      try {
        await _tts.awaitSpeakCompletion(false);
      } catch (_) {}
      _ready = true;
    }
    final language = L10n.current;
    if (_voiceFor == language) return;
    _voiceFor = language;
    _translate = false;
    try {
      for (final tag in [language.voice, ?language.alternativeVoice]) {
        if (language == AppLanguage.english || await _tts.isLanguageAvailable(tag) == true) {
          await _tts.setLanguage(tag);
          _translate = true;
          return;
        }
      }
      // No voice for this language on the phone: speak English instead of
      // letting an English voice read text it cannot pronounce.
      await _tts.setLanguage(AppLanguage.english.voice);
    } catch (_) {
      // Fall back to the engine's default voice.
    }
  }

  String _spoken(String text) => forSpeech(_translate ? L10n.tr(text) : text);

  bool get _useScreenReader {
    return switch (modeProvider()) {
      SpeechMode.screenReader => true,
      SpeechMode.appVoice => false,
      SpeechMode.automatic => screenReaderActive(),
    };
  }

  @override
  Future<void> speak(String text, {bool interrupt = true}) async {
    if (text.trim().isEmpty) return;
    if (_useScreenReader) {
      final view = WidgetsBinding.instance.platformDispatcher.implicitView;
      if (view != null) {
        await SemanticsService.sendAnnouncement(view, forSpeech(L10n.tr(text)), TextDirection.ltr);
      }
      return;
    }
    await _init();
    if (interrupt) await _tts.stop();
    await _tts.speak(_spoken(text));
  }

  @override
  Future<void> speakAndWait(String text) async {
    if (text.trim().isEmpty) return;
    if (_useScreenReader) {
      await speak(text);
      // The screen reader gives no completion signal: allow about 2.5 words a second.
      final words = text.split(RegExp(r'\s+')).length;
      await Future<void>.delayed(Duration(milliseconds: 600 + words * 400));
      return;
    }
    await _init();
    await _tts.stop();
    await _tts.awaitSpeakCompletion(true);
    try {
      await _tts.speak(_spoken(text));
    } finally {
      await _tts.awaitSpeakCompletion(false);
    }
  }

  @override
  Future<void> stop() => _tts.stop();

  @override
  Future<void> setRate(double rate) async {
    await _init();
    await _tts.setSpeechRate(rate.clamp(0.1, 1.0));
  }
}

/// Silences [inner] while [enabled] returns false ("voice off"). Stopping
/// and rate changes always pass through.
class SwitchableSpeechOutput implements SpeechOutput {
  SwitchableSpeechOutput(this.inner, {required this.enabled});

  final SpeechOutput inner;
  final bool Function() enabled;

  @override
  Future<void> speak(String text, {bool interrupt = true}) async {
    if (enabled()) await inner.speak(text, interrupt: interrupt);
  }

  @override
  Future<void> speakAndWait(String text) async {
    if (enabled()) await inner.speakAndWait(text);
  }

  @override
  Future<void> stop() => inner.stop();

  @override
  Future<void> setRate(double rate) => inner.setRate(rate);
}

import 'package:flutter/material.dart' show ThemeMode;

import '../api/api_exception.dart';
import '../api/models.dart';
import '../config/settings_controller.dart';
import '../app_dependencies.dart';
import '../feedback/haptics.dart';
import '../l10n/l10n.dart';
import '../../app/theme.dart';
import '../voice/command_interpreter.dart';
import '../voice/local_intent.dart';
import '../voice/voice_command.dart';

/// Where an utterance was handled — useful for UI feedback and tests.
enum DispatchOutcome { appCommand, taskIntent, clarification, unsupported, failed, empty }

/// Executes recognised speech or typed requests.
///
/// App commands (navigation, start/pause/resume/stop/repeat, capture, help)
/// are interpreted on the phone by the deterministic CommandInterpreter and
/// work offline.
/// Everything else is a real-world task intention and is sent to the
/// backend's rule-based intent resolver.
class CommandDispatcher {
  CommandDispatcher({
    required this.deps,
    required this.go,
    required this.canPop,
    required this.pop,
  });

  final AppDependencies deps;
  final void Function(String location) go;
  final bool Function() canPop;
  final void Function() pop;

  // --- Conversation memory -------------------------------------------------
  // Like a phone assistant, the app remembers the question it just asked and
  // the last task for a short while, so "yes", "the second one" or "and my
  // bag?" make sense. Nothing is stored after that.

  /// How long a question or the last task is remembered.
  static const followUpWindow = Duration(seconds: 45);

  _Pending? _pending;
  String? _lastIntent;
  DateTime? _lastAt;

  bool _fresh(DateTime? at) => at != null && DateTime.now().difference(at) <= followUpWindow;

  /// The canonical request for each task, used when an answer picks one.
  static const _taskPhrase = {
    'find_exit': 'find the exit',
    'find_seat': 'find a place to sit',
    'identify_colour': 'what colour is this',
    'describe_surroundings': 'describe my surroundings',
    'read_signs': 'read the signs',
  };

  /// Words that name each task in an answer ("the seat one").
  static final _taskWords = {
    'find_exit': RegExp(r'\b(exit|door|out|leave)\b'),
    'find_seat': RegExp(r'\b(seat|sit|chair)\b'),
    'identify_colour': RegExp(r'\b(colour|color)\b'),
    'describe_surroundings': RegExp(r'\b(describe|around|surroundings|see)\b'),
    'read_signs': RegExp(r'\b(sign|signs|read|toilet)\b'),
    'find_object': RegExp(r'\b(find|object|thing|item)\b'),
  };

  static final _yes = RegExp(r'^(yes|yeah|yep|yes please|ok|okay|sure|correct|right|that one|do it)$');
  static final _no = RegExp(r'^(no|nope|no thanks|cancel|never mind|nevermind|nothing|forget it|neither)$');

  Future<DispatchOutcome> handle(String said) async {
    final text = L10n.commandToEnglish(said);
    if (text.trim().isEmpty) {
      await deps.guidance.announce("I didn't hear anything. Please try again.", remember: false);
      return DispatchOutcome.empty;
    }
    final match = deps.interpreter.interpret(text);
    final answered = match == null || _no.hasMatch(CommandInterpreter.normalise(text)) ? await _answer(text) : null;
    if (answered != null) return answered;
    if (match != null) {
      _pending = null;
      await execute(match.command);
      return DispatchOutcome.appCommand;
    }
    return _resolveTask(_followUp(text) ?? text);
  }

  /// An answer to the question just asked, or null when it is not one.
  Future<DispatchOutcome?> _answer(String text) async {
    final p = _pending;
    if (p == null || !_fresh(p.at)) return null;
    _pending = null;
    final t = CommandInterpreter.normalise(text);
    if (_no.hasMatch(t)) {
      await deps.guidance.announce('OK.', remember: false);
      return DispatchOutcome.appCommand;
    }
    if (p.options.isEmpty) {
      // "What would you like me to find?" → "my keys", "the remote".
      return _resolveTask(RegExp(r'\b(find|look for|where)\b').hasMatch(t) ? t : 'find $t');
    }
    String? chosen;
    if (_yes.hasMatch(t) || RegExp(r'\b(first|former|one)\b').hasMatch(t)) chosen = p.options.first;
    if (RegExp(r'\b(second|latter|other|two)\b').hasMatch(t) && p.options.length > 1) chosen = p.options[1];
    chosen ??= p.options.where((o) => _taskWords[o]?.hasMatch(t) ?? false).firstOrNull;
    if (chosen == null) return null; // a new request instead
    return _resolveTask(_taskPhrase[chosen] ?? 'find $t');
  }

  /// "and my bag?", "what about the cup" right after a search.
  String? _followUp(String text) {
    if (_lastIntent != 'find_object' || !_fresh(_lastAt)) return null;
    final m = RegExp(r'^(?:and also|and what about|what about|how about|and|also|now|then) (.+)$')
        .firstMatch(CommandInterpreter.normalise(text));
    return m == null ? null : 'find ${m[1]}';
  }

  Future<void> execute(VoiceCommand command) async {
    final g = deps.guidance;
    switch (command) {
      case NavigateCommand(:final destination):
        await deps.haptics.play(HapticCue.tap);
        go(destination.path);
        await g.announce('${destination.title}.', remember: false);
      case BackCommand():
        if (canPop()) {
          pop();
        } else {
          go(AppDestination.home.path);
        }
        await g.announce('Back.', remember: false);
      case ControlCommand(:final action):
        switch (action) {
          case ControlAction.start:
            await g.start();
          case ControlAction.pause:
            await g.pause();
          case ControlAction.resume:
            await g.resume();
          case ControlAction.stop:
            await g.stop();
          case ControlAction.repeat:
            await g.repeat();
          case ControlAction.capture:
            await g.captureOnce();
        }
      case SignOutCommand():
        if (!deps.auth.isSignedIn) {
          await g.announce('You are not signed in.', remember: false);
          return;
        }
        await deps.auth.signOut();
        go(AppDestination.home.path);
        await g.announce('Signed out. You are now using SmartSight as a guest.', remember: false);
      case VoiceToggleCommand(:final on):
        await deps.setVoiceEnabled(on);
      case ZoomCommand(:final action, :final level):
        await _zoom(action, level);
      case HelpCommand():
        await g.announce(helpText, remember: false);
      case SettingCommand(:final action, :final value):
        await _setting(action, value);
    }
  }

  final _local = LocalIntentResolver();

  /// Asks a question and, like a phone assistant, listens for the answer
  /// once the question has been spoken.
  Future<void> _ask(String question) async {
    if (!deps.voiceEnabled || !deps.settings.value.listenForAnswers) {
      await deps.guidance.announce(question, remember: false);
      return;
    }
    // Finish speaking first, so the microphone does not hear the question.
    await deps.speechOutput.speakAndWait(question);
    deps.followUpListen.value++;
  }

  Future<void> _setting(SettingAction action, String? value) async {
    final s = deps.settings.value;
    final g = deps.guidance;
    Future<void> save(AppSettings v, String said) async {
      await deps.settings.update(v);
      await deps.haptics.play(HapticCue.tap);
      await g.announce(said, remember: false);
    }

    switch (action) {
      case SettingAction.slower || SettingAction.faster:
        final step = action == SettingAction.faster ? 0.1 : -0.1;
        final rate = ((s.speechRate + step) * 10).round() / 10;
        if (rate < 0.2 || rate > 1.0) {
          await g.announce(rate < 0.2 ? 'This is the slowest.' : 'This is the fastest.', remember: false);
          return;
        }
        await save(s.copyWith(speechRate: rate), action == SettingAction.faster ? 'Speaking faster.' : 'Speaking slower.');
      case SettingAction.biggerText || SettingAction.smallerText:
        final i = s.displaySize.index + (action == SettingAction.biggerText ? 1 : -1);
        if (i < 0 || i >= DisplaySize.values.length) {
          await g.announce(i < 0 ? 'This is the smallest text.' : 'This is the largest text.', remember: false);
          return;
        }
        await save(s.copyWith(displaySize: DisplaySize.values[i]), 'Screen size: ${DisplaySize.values[i].title}.');
      case SettingAction.darkMode:
        await save(s.copyWith(themeMode: ThemeMode.dark), 'Dark mode on.');
      case SettingAction.lightMode:
        await save(s.copyWith(themeMode: ThemeMode.light), 'Light mode on.');
      case SettingAction.offlineOn:
        try {
          await deps.onDevice.load();
        } catch (_) {
          await g.announce('Offline mode is not available on this phone.', remember: false);
          return;
        }
        await save(s.copyWith(offlineMode: true), 'Offline mode on. Smart Scan runs on this phone.');
      case SettingAction.offlineOff:
        await save(s.copyWith(offlineMode: false), 'Offline mode off. Smart Scan uses the server.');
      case SettingAction.language:
        final lang = AppLanguage.values.firstWhere((l) => l.name == value, orElse: () => AppLanguage.english);
        await save(s.copyWith(language: lang), 'Language: ${lang.nativeName}.');
      case SettingAction.palette:
        final p = ColourPalette.values.firstWhere((p) => p.title.toLowerCase() == value,
            orElse: () => ColourPalette.normal);
        await save(s.copyWith(colourPalette: p), 'Colours: ${p.title}.');
    }
  }

  static const helpText = 'You can say: smart scan, my items, doors and signs, colour finder, settings, or home. '
      'For your account say: my profile, log in, create account, or sign out. '
      'Say voice off to silence me, and voice on to hear me again. '
      'On a scanning screen say: capture, start, pause, resume, stop, or repeat. '
      'In Smart Scan say: zoom in, zoom out, zoom 2, or reset zoom. '
      'You can also ask: find my phone, where is the toilet, find a place to sit, what colour is this, '
      'read that sign, or what am I looking at. '
      'To change settings say: speak slower, bigger text, dark mode, glass theme, or change language to Sinhala.';

  /// Comfortable zoom steps for "zoom in" and "zoom out".
  static const zoomSteps = [1.0, 1.5, 2.0, 3.0, 4.0, 5.0, 6.0];

  Future<void> _zoom(ZoomAction? action, double? level) async {
    final f = deps.frames;
    if (deps.guidance.taskOwner != 'scan') {
      await deps.guidance.announce('Open Smart Scan to use zoom.', remember: false);
      return;
    }
    if (!f.canZoom) {
      await deps.guidance.announce('Zoom is not available on this camera.', remember: false);
      return;
    }
    final target = level ??
        switch (action!) {
          ZoomAction.zoomIn => zoomSteps.firstWhere((s) => s > f.zoom + 0.05, orElse: () => f.maxZoom),
          ZoomAction.zoomOut => zoomSteps.lastWhere((s) => s < f.zoom - 0.05, orElse: () => f.minZoom),
          ZoomAction.reset => 1.0,
          ZoomAction.max => f.maxZoom,
        };
    final atMost = target >= f.maxZoom, atLeast = target <= f.minZoom;
    await f.setZoom(target);
    await deps.haptics.play(HapticCue.tap);
    final limit = action == ZoomAction.reset
        ? ''
        : atMost
            ? ' This is the maximum.'
            : atLeast
                ? ' This is the minimum.'
                : '';
    await deps.guidance.announce('Zoom ${zoomText(f.zoom)} times.$limit', remember: false);
  }

  /// "2" or "1.5".
  static String zoomText(double zoom) {
    final t = zoom.toStringAsFixed(1);
    return t.endsWith('.0') ? t.substring(0, t.length - 2) : t;
  }

  Future<DispatchOutcome> _resolveTask(String text) async {
    final g = deps.guidance;
    IntentResult r;
    if (deps.offlineMode) {
      r = _local.resolve(text);
    } else {
      try {
        r = await deps.api.resolveIntent(text, useModel: deps.settings.value.smartUnderstanding);
      } on ApiException catch (e) {
        if (e.kind != ApiErrorKind.unreachable && e.kind != ApiErrorKind.timeout) {
          await deps.haptics.play(HapticCue.error);
          await g.announce(e.userMessage, remember: false);
          return DispatchOutcome.failed;
        }
        // No server: the phone understands the main requests itself.
        r = _local.resolve(text);
      }
    }

    switch (r.status) {
      case IntentStatus.needsClarification:
        final question = r.clarificationQuestion ?? r.message;
        _pending = _Pending(question.startsWith('Did you want') ? r.alternatives.take(2).toList() : const []);
        await _ask(question);
        return DispatchOutcome.clarification;
      case IntentStatus.unsupported:
        await g.announce(r.message, remember: false);
        return DispatchOutcome.unsupported;
      case IntentStatus.resolved:
        _pending = null;
        _lastIntent = r.intent;
        _lastAt = DateTime.now();
    }

    switch (r.intent) {
      case 'find_object':
        final label = r.targetLabel!;
        final item = r.personal ? deps.items.firstWithLabel(label) : null;
        if (item != null) {
          go('/items/find/${item.id}?autostart=1');
          await g.announce('Looking for ${item.name}.', remember: false);
        } else {
          go(Uri(path: '/scan', queryParameters: {'task': 'find_object', 'target': label, 'autostart': '1'})
              .toString());
          final note = r.personal ? ' You have not registered your ${r.targetObject}, so I will look for any.' : '';
          await g.announce('Looking for a ${r.targetObject}.$note', remember: false);
        }
      case 'find_seat':
        go('/scan?task=find_seat&autostart=1');
        await g.announce(r.message, remember: false);
      case 'find_exit' || 'read_signs':
        go('/doors-signs?autostart=1');
        await g.announce(r.message, remember: false);
      case 'identify_colour':
        go('/colour?autostart=1');
        await g.announce(r.message, remember: false);
      case 'describe_surroundings':
        go('/scan?task=describe_surroundings&autostart=1');
        await g.announce(r.message, remember: false);
      default:
        await g.announce("Sorry, I can't do that yet.", remember: false);
        return DispatchOutcome.unsupported;
    }
    return DispatchOutcome.taskIntent;
  }
}

/// A question the app has just asked.
class _Pending {
  _Pending(this.options) : at = DateTime.now();

  /// The tasks offered ("did you want to X or Y?"); empty for "what should I find?".
  final List<String> options;
  final DateTime at;
}

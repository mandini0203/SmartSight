import 'dart:math' as math;

import 'package:flutter/material.dart' hide Text;

import '../../core/l10n/l10n.dart';
import '../../app/theme.dart';
import 'glass.dart';

import '../../core/app_dependencies.dart';
import '../../core/feedback/haptics.dart';
import '../../core/permissions/permission_service.dart';

/// Bottom bar on every screen: speak a command, or repeat the last guidance.
class VoiceBar extends StatefulWidget {
  const VoiceBar({super.key});

  @override
  State<VoiceBar> createState() => _VoiceBarState();
}

class _VoiceBarState extends State<VoiceBar> {
  AppDependencies? _deps;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final deps = AppScope.of(context);
    if (!identical(deps, _deps)) {
      _deps?.followUpListen.removeListener(_answer);
      _deps = deps..followUpListen.addListener(_answer);
    }
  }

  @override
  void dispose() {
    _deps?.followUpListen.removeListener(_answer);
    super.dispose();
  }

  /// The app asked a question: listen for the answer without a button press.
  /// Only the bar of the screen in front answers, and only once.
  void _answer() {
    if (!mounted || (ModalRoute.of(context)?.isCurrent ?? true) == false) return;
    if (_deps!.listening.value) return;
    _listen(followUp: true);
  }

  Future<void> _listen({bool followUp = false}) async {
    final deps = AppScope.of(context);
    if (deps.listening.value) {
      await deps.speechInput.cancel();
      deps.listening.value = false;
      await deps.earcons.listenEnd();
      return;
    }
    final mic = await deps.permissions.requestMicrophone();
    if (mic != PermissionResult.granted) {
      await deps.guidance.announce(
        'Microphone permission is needed for voice commands. You can still use the buttons.',
        remember: false,
      );
      return;
    }
    await deps.speechOutput.stop(); // keep the app's own voice out of the microphone
    deps.lastHeard.value = null;
    deps.listening.value = true;
    // The chime says "speak now"; it has finished before the microphone opens.
    await Future.wait([deps.haptics.play(HapticCue.tap), deps.earcons.listenStart()]);
    final text = await deps.speechInput.listenOnce();
    if (!deps.listening.value) return; // stopped by a tap meanwhile
    deps.listening.value = false;
    deps.lastHeard.value = text;
    await deps.earcons.listenEnd();
    if (text == null) {
      // No answer to a question is fine: the user may have walked away.
      if (!followUp) await deps.guidance.announce("I didn't hear a command.", remember: false);
      return;
    }
    await deps.dispatcher.handle(text);
  }

  @override
  Widget build(BuildContext context) {
    final deps = AppScope.of(context);
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: Listenable.merge([deps.listening, deps.lastHeard, deps.settings]),
      builder: (context, _) => _bar(context, deps, scheme, deps.listening.value, deps.lastHeard.value),
    );
  }

  Widget _bar(BuildContext context, AppDependencies deps, ColorScheme scheme, bool listening, String? heard) {
    final action = BrandColours.of(context).action;
    return _Frame(
      color: scheme.surfaceContainerHigh,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!deps.voiceEnabled)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(children: [
                    Icon(Icons.volume_off, color: scheme.onSurfaceVariant),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text('Voice is off. Say "voice on" to turn it on.',
                          style: TextStyle(fontSize: 16, color: scheme.onSurfaceVariant)),
                    ),
                  ]),
                ),
              if (heard != null || listening)
                Semantics(
                  liveRegion: true,
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Row(children: [
                      if (listening) ...[ListeningWave(colour: action), const SizedBox(width: 12)],
                      Expanded(
                        child: Text(
                          listening ? 'Listening…' : 'Heard: "$heard"',
                          style: Theme.of(context).textTheme.bodyLarge,
                        ),
                      ),
                    ]),
                  ),
                ),
              Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: FilledButton.icon(
                      key: const Key('voice-command-button'),
                      onPressed: _listen,
                      style: FilledButton.styleFrom(backgroundColor: action, foregroundColor: onColour(action)),
                      icon: Icon(listening ? Icons.stop_circle_outlined : Icons.mic, size: DisplaySize.of(context).iconSize + 2),
                      label: Text(listening ? 'Stop listening' : 'Speak command'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 2,
                    child: OutlinedButton.icon(
                      key: const Key('repeat-button'),
                      onPressed: deps.guidance.repeat,
                      icon: Icon(Icons.replay, size: DisplaySize.of(context).iconSize),
                      // Shrinks rather than breaking the word at large text sizes.
                      label: const FittedBox(fit: BoxFit.scaleDown, child: Text('Repeat', maxLines: 1)),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Five bars rising and falling like a voice level while the microphone is
/// open. Holds still when the phone asks for fewer animations.
class ListeningWave extends StatefulWidget {
  const ListeningWave({super.key, required this.colour});

  final Color colour;

  @override
  State<ListeningWave> createState() => _ListeningWaveState();
}

class _ListeningWaveState extends State<ListeningWave> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (still) {
      _c.stop();
    } else if (!_c.isAnimating) {
      _c.repeat();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: SizedBox(
        key: const Key('listening-wave'),
        width: 46,
        height: 28,
        child: AnimatedBuilder(
          animation: _c,
          builder: (context, _) => Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              for (var i = 0; i < 5; i++)
                Container(
                  width: 6,
                  // Each bar follows the same wave a little later than the last.
                  height: 6 + 22 * (0.5 + 0.5 * math.sin((_c.value - i * 0.15) * 2 * math.pi)).abs(),
                  decoration: BoxDecoration(color: widget.colour, borderRadius: BorderRadius.circular(3)),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The bar's background: frosted glass in the Glass theme.
class _Frame extends StatelessWidget {
  const _Frame({required this.color, required this.child});

  final Color color;
  final Widget child;

  static const _radius = BorderRadius.vertical(top: Radius.circular(24));

  @override
  Widget build(BuildContext context) {
    if (GlassStyle.of(context).enabled) return GlassPanel(color: color, radius: _radius, child: child);
    return Material(
      color: color,
      elevation: 8,
      shape: const RoundedRectangleBorder(borderRadius: _radius),
      child: child,
    );
  }
}

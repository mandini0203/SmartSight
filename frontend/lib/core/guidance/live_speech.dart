import 'guidance_controller.dart';

/// Decides what live detection says, and when.
///
/// * A result must appear in two of the last three frames, so one wrong frame
///   is never spoken.
/// * A newly seen object is announced by its name only, which is quick enough
///   to keep up while the camera moves.
/// * The full sentence follows once the same object stays in view.
class LiveSpeech {
  static const dwell = Duration(milliseconds: 1500);

  /// Two objects that keep swapping places are not named over and over.
  static const renameAfter = Duration(seconds: 3);

  final List<String> _recent = [];
  final Map<String, DateTime> _namedAt = {};
  String? _key;
  DateTime? _since;
  String? _lastFull;
  DateTime? _fullAt;
  bool _detailed = false;

  void reset() {
    _recent.clear();
    _namedAt.clear();
    _key = null;
    _since = null;
    _lastFull = null;
    _fullAt = null;
    _detailed = false;
  }

  /// The text to speak for this frame's [outcome], or null to stay quiet.
  String? next(GuidanceOutcome outcome, DateTime now, {required Duration repeatEvery}) {
    final key = outcome.key ?? outcome.message;
    _recent.add(key);
    if (_recent.length > 3) _recent.removeAt(0);
    if (_recent.where((k) => k == key).length < 2) return null;

    if (key != _key) {
      _key = key;
      _since = now;
      _detailed = false;
      final name = outcome.shortMessage;
      final named = _namedAt[key];
      if (name == null || (named != null && now.difference(named) < renameAfter)) return null;
      _namedAt[key] = now;
      return name;
    }
    if (now.difference(_since!) < dwell) return null;
    if (!_detailed) {
      _detailed = true;
      return _full(outcome, now);
    }
    // Same object, but its position or distance is different now.
    final spoken = _speakingTime(_lastFull!);
    final wait = repeatEvery > spoken ? repeatEvery : spoken;
    if (outcome.message != _lastFull && now.difference(_fullAt!) >= wait) return _full(outcome, now);
    return null;
  }

  String _full(GuidanceOutcome outcome, DateTime now) {
    _lastFull = outcome.message;
    _fullAt = now;
    return outcome.message;
  }

  /// Rough time to say [text], so it is not cut off by its own update.
  static Duration _speakingTime(String text) =>
      Duration(milliseconds: 1500 + text.split(RegExp(r'\s+')).length * 400);
}

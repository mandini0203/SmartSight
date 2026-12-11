import 'package:flutter/material.dart' as m;

import 'phrases.dart';

/// Languages of the app's screens, voice and voice commands.
enum AppLanguage {
  english('English', 'en', 'en-GB'),
  sinhala('සිංහල', 'si', 'si-LK'),
  tamil('தமிழ்', 'ta', 'ta-LK', alternativeVoice: 'ta-IN'),
  japanese('日本語', 'ja', 'ja-JP');

  const AppLanguage(this.nativeName, this.code, this.voice, {this.alternativeVoice});

  final String nativeName;
  final String code;

  /// Language tag for speech output and recognition.
  final String voice;
  final String? alternativeVoice;
}

/// Translates English app text. The English text is the key, so anything
/// without a translation stays readable English.
class L10n {
  L10n._();

  static AppLanguage current = AppLanguage.english;

  static String tr(String text, [AppLanguage? language]) {
    final lang = language ?? current;
    if (lang == AppLanguage.english || text.isEmpty) return text;
    return _tr(text, lang.index - 1) ?? text;
  }

  static String? _tr(String text, int i) {
    final exact = kPhrases[text];
    if (exact != null) return exact[i];
    if (text.startsWith('You can say: smart scan')) return kHelp[i];
    if (text.contains('\n')) return text.split('\n').map((l) => _tr(l, i) ?? l).join('\n');

    // Navigation and object announcements: "Settings.", "Chair".
    final bare = text.endsWith('.') ? text.substring(0, text.length - 1) : text;
    final term = kPhrases[bare] ?? kPhrases[bare.toLowerCase()];
    if (term != null) return bare == text ? term[i] : '${term[i]}.';

    final sentences = text.split(RegExp(r'(?<=[.!?]) +(?=[A-Z])'));
    final whole = _pattern(text, i, sentences.length == 1);
    if (whole != null) return whole;
    if (sentences.length > 1) {
      // Known messages can themselves be several sentences: longest first.
      final out = <String>[];
      var found = false;
      for (var n = 0; n < sentences.length;) {
        var end = sentences.length;
        while (end > n + 1 && kPhrases[sentences.sublist(n, end).join(' ')] == null) {
          end--;
        }
        final part = sentences.sublist(n, end).join(' ');
        final translated = _tr(part, i);
        found = found || translated != null;
        out.add(translated ?? part);
        n = end;
      }
      return found ? out.join(i == 2 ? '' : ' ') : null;
    }
    return _term(text, i);
  }

  static String? _pattern(String text, int i, bool single) {
    for (final (pattern, templates) in kPatterns) {
      final match = pattern.firstMatch(text);
      if (match == null) continue;
      // A pattern for one sentence must not swallow several.
      if (!single && !text.startsWith(RegExp('From |Hello|Out of date'))) continue;
      var out = templates[i];
      for (var g = 1; g <= match.groupCount; g++) {
        final value = match.group(g) ?? '';
        out = out.replaceAll('{$g}', _tr(value, i) ?? value);
      }
      return out;
    }
    return null;
  }

  static const _people = {
    'people': 'person', 'couches': 'couch', 'benches': 'bench', 'knives': 'knife', 'sandwiches': 'sandwich',
    'buses': 'bus', 'wine glasses': 'wine glass', 'mice': 'mouse', 'skiss': 'skis', 'scissorss': 'scissors',
    'sheeps': 'sheep',
  };

  /// Noun phrases ("a chair", "3 cups", lists) and positions.
  static String? _term(String text, int i) {
    if (text.contains(', ') || text.contains(' and ')) {
      final parts = text.split(RegExp(r', | and '));
      final done = [for (final p in parts) _tr(p, i)];
      if (done.every((p) => p != null)) return done.join(i == 2 ? '、' : ', ');
      return null;
    }
    final article = RegExp(r'^(?:an?|the|your) (.+)$', caseSensitive: false).firstMatch(text);
    if (article != null) return _tr(article[1]!, i);
    final count = RegExp(r'^(\d+) (.+)$').firstMatch(text);
    if (count != null) {
      final plural = count[2]!;
      final single = _people[plural] ?? (plural.endsWith('s') ? plural.substring(0, plural.length - 1) : plural);
      final name = kPhrases[single];
      if (name != null) return i == 2 ? '${name[i]}${count[1]}' : '${name[i]} ${count[1]}';
    }
    return null;
  }

  /// Turns a command spoken or typed in the current language into the English
  /// command the app understands. Other text is returned unchanged.
  /// A label inside a sentence: "Email" -> "email", but abbreviations keep
  /// their capitals ("NIC number" stays "NIC number", said "N I C").
  static String inSentence(String label) =>
      label.split(' ').map((w) => RegExp(r'^[A-Z]{2,}$').hasMatch(w) ? w : w.toLowerCase()).join(' ');

  static String commandToEnglish(String text) {
    if (current == AppLanguage.english) return text;
    final i = current.index - 1;
    final said = text.trim().replaceAll(RegExp(r'[.。!！?？、,]'), '').toLowerCase();
    // Japanese is recognised with and without spaces.
    String flat(String s) => i == 2 ? s.replaceAll(RegExp(r'\s'), '') : s;
    for (final e in kCommands.entries) {
      if (e.value[i].any((p) => flat(p.toLowerCase()) == flat(said))) return e.key;
    }
    for (final e in kAnswers.entries) {
      if (e.value[i].any((p) => flat(p.toLowerCase()) == flat(said))) return e.key;
    }
    // A zoom level with a number: "සූම් 2", "ஜூம் 2", "ズーム2倍".
    final zoom = RegExp(r'^(?:සූම්|ஜூம்|ズーム)\s*(\d+(?:\.\d)?)').firstMatch(text.trim());
    if (zoom != null) return 'zoom ${zoom[1]}';
    // The longest matching name wins ("hand bag" before "bag").
    String? best;
    var length = 0;
    void consider(String label, String name) {
      if (name.length > length && flat(said).contains(flat(name.toLowerCase()))) {
        best = label;
        length = name.length;
      }
    }

    for (final label in kObjectNames) {
      consider(label, kPhrases[label]![i]);
    }
    for (final e in kSpokenNames.entries) {
      for (final name in e.value[i]) {
        consider(e.key, name);
      }
    }
    for (final e in kRequestWords.entries) {
      if (e.value[i].any((w) => flat(said).contains(flat(w)))) {
        // "What colour is the bag" is still about the colour.
        return e.key;
      }
    }
    return best == null ? text : 'find $best';
  }

  /// Detector classes: the part of [kPhrases] from "person" to "toothbrush".
  static final List<String> kObjectNames = () {
    final keys = kPhrases.keys.toList();
    return keys.sublist(keys.indexOf('person'), keys.indexOf('toothbrush') + 1);
  }();
}

/// Rebuilds translated text when the language changes.
class LanguageScope extends m.InheritedWidget {
  const LanguageScope({super.key, required this.language, required super.child});

  final AppLanguage language;

  static void depend(m.BuildContext context) => context.dependOnInheritedWidgetOfExactType<LanguageScope>();

  @override
  bool updateShouldNotify(LanguageScope oldWidget) => oldWidget.language != language;
}

extension Translate on m.BuildContext {
  String tr(String text) {
    LanguageScope.depend(this);
    return L10n.tr(text);
  }

  /// "Speak email": the microphone button next to a form field.
  String speakField(String label) {
    LanguageScope.depend(this);
    if (L10n.current == AppLanguage.english) return 'Speak ${L10n.inSentence(label)}';
    return kPhrases['Speak {1}']![L10n.current.index - 1].replaceAll('{1}', L10n.tr(label));
  }
}

/// Material's Text, showing the translation of its English [data].
class Text extends m.StatelessWidget {
  const Text(this.data, {super.key, this.style, this.textAlign, this.maxLines, this.overflow});

  final String data;
  final m.TextStyle? style;
  final m.TextAlign? textAlign;
  final int? maxLines;
  final m.TextOverflow? overflow;

  @override
  m.Widget build(m.BuildContext context) =>
      m.Text(context.tr(data), style: style, textAlign: textAlign, maxLines: maxLines, overflow: overflow);
}

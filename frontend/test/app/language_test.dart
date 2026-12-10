import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart' show Key, SizedBox;
import 'package:smartsight/app/app.dart';
import 'package:smartsight/core/api/models.dart';
import 'package:smartsight/core/l10n/l10n.dart';
import 'package:smartsight/core/l10n/phrases.dart';
import 'package:smartsight/core/voice/command_interpreter.dart';
import 'package:smartsight/core/voice/voice_command.dart';

import '../helpers/fakes.dart';

const translated = [AppLanguage.sinhala, AppLanguage.tamil, AppLanguage.japanese];

/// English words left over, apart from names that stay as they are.
/// Words read off a sign are quoted and stay as they were written.
Iterable<String> english(String s) => RegExp(r'[A-Za-z]{2,}')
    .allMatches(s.replaceAll(RegExp(r'"[^"]*"|「[^」]*」'), ''))
    .map((m) => m[0]!)
    .where((w) => w != 'SmartSight');

void main() {
  tearDown(() => L10n.current = AppLanguage.english);

  test('every phrase has all three translations', () {
    for (final e in kPhrases.entries) {
      expect(e.value.length, 3, reason: e.key);
      expect(e.value.every((t) => t.trim().isNotEmpty), isTrue, reason: e.key);
    }
    for (final (p, t) in kPatterns) {
      expect(t.length, 3, reason: p.pattern);
    }
    expect(L10n.kObjectNames.length, 80);
  });

  // Sentences in the exact form the server sends them.
  const sentences = [
    "I can see 3 people and a bus. The most prominent is a bus straight ahead, at 12 o'clock, about 5 metres away.",
    "I can see a chair. The most prominent is a chair on your left, at 11 o'clock, about 1 metre away. A chair may be free.",
    "I can see 2 wine glasses, a knife and 2 mice, and 3 other kinds of object. The most prominent is a knife slightly to your right, at 1 o'clock.",
    'I did not detect any recognisable objects. Try pointing the camera at a different area.',
    "Cell phone on your right, at 2 o'clock, less than a metre away, possibly on the dining table.",
    "Cell phone straight ahead, at 12 o'clock, about 1.5 metres away. I see 2 in total.",
    "I can't see a cell phone in this view. Move the camera slowly and try again.",
    "A chair that may be free is straight ahead, at 12 o'clock, about 2 metres away. Check by touch before sitting.",
    "There is a couch on your left, at 11 o'clock, but I can't tell if it is free.",
    "The chair straight ahead, at 12 o'clock appears to be occupied.",
    'The chairs I can see appear to be occupied.',
    "An exit sign may be straight ahead, at 12 o'clock, more than 10 metres away. This is a candidate; please confirm it.",
    "I can't see an exit sign or a door in this view. Turn slowly and scan again.",
    'Mostly navy blue, with some light grey.',
    'It looks red.',
    'Looking for your cell phone.',
    'Guidance started.',
    'Possible door',
    'chair',
    'Settings.',
    'chair, Possibly free',
    'chair, Something on it',
    "There is a chair on your left, at 11 o'clock, but something is on it.",
    "A seat that may be free is straight ahead, at 12 o'clock, about 2 metres away. Check by touch before sitting.",
    "I can see 2 seats and a person. The most prominent is a seat on your right, at 2 o'clock.",
    'bus · 89%',
    "A women's toilet sign may be on your left, at 11 o'clock.",
    "A men's toilet sign may be straight ahead, at 12 o'clock, about 4 metres away.",
    "A toilet sign for men and women may be on your right, at 2 o'clock.",
    "A sign on your right, at 1 o'clock, reads \"Pharmacy\".",
    "A door may be straight ahead, at 12 o'clock. It reads \"Room 12\".",
    "I can't see an exit sign, a door, a toilet sign or any writing in this view. Turn slowly and scan again.",
    "Possible women's toilet",
    'Cannot reach the SmartSight server. Check the connection and server address. Guidance paused. Say resume to try again.',
  ];
  for (final lang in translated) {
    test('${lang.name}: spoken guidance has no English left in it', () {
      for (final s in sentences) {
        final t = L10n.tr(s, lang);
        expect(t, isNot(s));
        expect(english(t), isEmpty, reason: '$s -> $t');
        expect(t.contains('{'), isFalse, reason: t);
      }
    });

    test('${lang.name}: every spoken command works', () {
      L10n.current = lang;
      final interpreter = CommandInterpreter();
      for (final e in kCommands.entries) {
        for (final said in e.value[lang.index - 1]) {
          final heard = L10n.commandToEnglish(said);
          expect(heard, e.key, reason: said);
          expect(interpreter.interpret(heard), isNotNull, reason: heard);
        }
      }
    });

    testWidgets('${lang.name}: chosen in Settings, used on every main screen', (tester) async {
      usePhoneScreen(tester);
      final env = TestEnv();
      await tester.pumpWidget(SmartSightApp(deps: env.deps, initialLocation: '/settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('language-dropdown')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(lang.nativeName).last);
      await tester.pumpAndSettle();
      expect(env.settings.value.language, lang);
      expect(find.text(L10n.tr('Settings', lang)), findsOneWidget);
      for (final (path, title) in [
        ('/', 'Home'),
        ('/scan', 'Smart Scan'),
        ('/doors-signs', 'Doors and Signs'),
        ('/colour', 'Colour Finder'),
        ('/items', 'My Items'),
      ]) {
        env.deps.dispatcher.go(path);
        await tester.pumpAndSettle();
        expect(find.text(L10n.tr(title, lang)), findsWidgets, reason: path);
        expect(find.text('Speak command'), findsNothing);
        expect(tester.takeException(), isNull, reason: 'layout on $path');
      }
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    });
  }

  test('toilet signs say whose they are, and signs carry their words', () {
    SignCandidate sign(String kind, {String? restroom, String? text}) => SignCandidate.fromJson({
          'kind': kind, 'confidence': 0.8, 'evidence': <String>[], 'restroom': restroom, 'text': text,
          'bbox': {'x1': 0, 'y1': 0, 'x2': 10, 'y2': 10},
          'position': {'horizontal': 'centre', 'vertical': 'middle', 'clock_label': "12 o'clock",
                       'apparent_size': 'small', 'description': 'straight ahead'},
        });
    expect(sign('restroom_sign', restroom: 'women').kindLabel, "Women's toilet");
    expect(sign('restroom_sign', restroom: 'men').kindLabel, "Men's toilet");
    expect(sign('restroom_sign').kindLabel, 'Toilet sign');
    final board = sign('sign', text: 'Pharmacy');
    expect([board.kindLabel, board.text], ['Sign', 'Pharmacy']);
    expect(L10n.tr("Women's toilet", AppLanguage.sinhala), isNot("Women's toilet"));
  });

  test('"Did you want X or Y?" is translated for any two tasks', () {
    expect(L10n.tr('Did you want to find exit or describe surroundings?', AppLanguage.sinhala),
        'ඔබට අවශ්‍ය පිටවීම සෙවීමද, වටපිටාව විස්තර කිරීමද?');
    expect(L10n.tr('Did you want to read signs or find seat?', AppLanguage.japanese), 'ご希望は看板を読む、それとも席をさがすですか？');
  });

  test('a seat with something on it is shown as such', () {
    final s = SeatAssessment.fromJson({
      'detection_id': 1, 'label': 'chair', 'status': 'HAS_OBJECT', 'confidence': 0.8, 'evidence': <String>[],
      'position': {'horizontal': 'centre', 'vertical': 'middle', 'clock_label': "12 o'clock",
                   'apparent_size': 'medium', 'description': 'straight ahead'},
    });
    expect(s.status, SeatStatus.hasObject);
    expect(s.status.label, 'Something on it');
  });

  test('requests in other languages', () {
    for (final (lang, said, expected) in [
      (AppLanguage.sinhala, 'මගේ දුරකථනය සොයන්න', 'find cell phone'),
      (AppLanguage.tamil, 'தொலைபேசியைக் கண்டுபிடி', 'find cell phone'),
      (AppLanguage.japanese, '電話をさがして', 'find cell phone'),
      (AppLanguage.sinhala, 'පිටවීම කොහෙද', 'find the exit'),
      (AppLanguage.japanese, 'これは何色ですか', 'what colour is this'),
      (AppLanguage.tamil, 'உட்கார இடம்', 'find a place to sit'),
    ]) {
      L10n.current = lang;
      expect(L10n.commandToEnglish(said), expected, reason: said);
    }
    L10n.current = AppLanguage.english;
    expect(L10n.commandToEnglish('smart scan'), 'smart scan');
    expect(CommandInterpreter().interpret('smart scan')?.command, const NavigateCommand(AppDestination.scan));
  });
}

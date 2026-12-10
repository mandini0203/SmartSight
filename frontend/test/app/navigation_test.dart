import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smartsight/app/app.dart';
import 'package:smartsight/app/theme.dart';
import 'package:smartsight/core/l10n/l10n.dart';
import 'package:smartsight/core/actions/command_dispatcher.dart';
import 'package:smartsight/core/voice/command_interpreter.dart';
import 'package:smartsight/core/voice/voice_command.dart';

import '../helpers/fakes.dart';

Finder appBarTitle(String title) =>
    find.descendant(of: find.byType(AppBar), matching: find.text(title));

Future<TestEnv> pumpApp(WidgetTester tester, {String initial = '/'}) async {
  usePhoneScreen(tester);
  final env = TestEnv();
  await tester.pumpWidget(SmartSightApp(deps: env.deps, initialLocation: initial));
  await tester.pumpAndSettle();
  return env;
}

void main() {
  group('voice navigation reaches the right screen for every navigation alias', () {
    for (final entry in CommandInterpreter.aliases.entries) {
      final cmd = entry.key;
      if (cmd is! NavigateCommand) continue;
      for (final phrase in entry.value) {
        testWidgets('"$phrase" -> ${cmd.destination.title}', (tester) async {
          // Start somewhere else so that navigating home is observable too.
          final env = await pumpApp(tester, initial: cmd.destination == AppDestination.home ? '/settings' : '/');
          final outcome = await env.deps.dispatcher.handle(phrase);
          await tester.pumpAndSettle();
          expect(outcome, DispatchOutcome.appCommand);
          final title = cmd.destination.title;
          expect(appBarTitle(title), findsOneWidget);
          expect(env.speechOut.spoken.last, '${cmd.destination.title}.');
        });
      }
    }
  });

  testWidgets('speaking through the Speak command button navigates', (tester) async {
    final env = await pumpApp(tester);
    env.speechIn.queue.add('open colour finder');
    await tester.tap(find.byKey(const Key('voice-command-button')));
    await tester.pumpAndSettle();
    expect(appBarTitle('Colour Finder'), findsOneWidget);
    expect(find.textContaining('Heard: "open colour finder"'), findsOneWidget);
  });

  testWidgets('back returns to home', (tester) async {
    final env = await pumpApp(tester, initial: '/scan');
    expect(appBarTitle('Smart Scan'), findsOneWidget);
    await env.deps.dispatcher.handle('go back');
    await tester.pumpAndSettle();
    expect(appBarTitle('Home'), findsOneWidget);
  });

  testWidgets('touch navigation from home tiles', (tester) async {
    await pumpApp(tester);
    for (final d in [AppDestination.scan, AppDestination.items, AppDestination.doorsSigns, AppDestination.colour,
        AppDestination.settings]) {
      await scrollTo(tester, find.byKey(Key('tile-${d.name}')));
      await tester.tap(find.byKey(Key('tile-${d.name}')));
      await tester.pumpAndSettle();
      expect(appBarTitle(d.title), findsOneWidget, reason: d.title);
      await tester.pageBack();
      await tester.pumpAndSettle();
    }
  });

  group('task intentions go to the backend and open the right screen', () {
    testWidgets('"where is my phone" opens Smart Scan in find-object mode', (tester) async {
      final env = await pumpApp(tester);
      final outcome = await env.deps.dispatcher.handle('where is my phone');
      await tester.pumpAndSettle();
      expect(outcome, DispatchOutcome.taskIntent);
      expect(env.backend.requests, contains('/api/v1/intent/resolve'));
      expect(appBarTitle('Smart Scan'), findsOneWidget);
      expect(find.text('Object to find'), findsOneWidget);
      // Autostart captured a frame and the real recorded scan result was shown.
      expect(env.frames.captures, 1);
      expect(env.backend.requests, contains('/api/v1/scan'));
    });

    testWidgets('a registered personal item is searched with the matcher', (tester) async {
      final env = TestEnv();
      await env.items.add(name: 'My phone', label: 'cell phone', photos: [fixtureBytes]);
      await tester.pumpWidget(SmartSightApp(deps: env.deps));
      await tester.pumpAndSettle();
      await env.deps.dispatcher.handle('where is my phone');
      await tester.pumpAndSettle();
      expect(appBarTitle('Find My phone'), findsOneWidget);
      expect(env.backend.requests, contains('/api/v1/items/match'));
    });

    testWidgets('unsupported object is explained, no navigation', (tester) async {
      final env = await pumpApp(tester);
      final outcome = await env.deps.dispatcher.handle('find my keys');
      await tester.pumpAndSettle();
      expect(outcome, DispatchOutcome.unsupported);
      expect(appBarTitle('Home'), findsOneWidget);
      expect(env.speechOut.spoken.last, contains("can't recognise keys"));
    });

    testWidgets('ambiguous request asks for clarification', (tester) async {
      final env = await pumpApp(tester);
      final outcome = await env.deps.dispatcher.handle('find');
      expect(outcome, DispatchOutcome.clarification);
      expect(env.speechOut.spoken.last, 'What would you like me to find?');
    });

    testWidgets('typed request on home uses the same path', (tester) async {
      final env = await pumpApp(tester);
      await scrollTo(tester, find.byKey(const Key('send-request')));
      await tester.enterText(find.byKey(const Key('request-field')), 'where is my phone');
      await tester.tap(find.byKey(const Key('send-request')));
      await tester.pumpAndSettle();
      expect(appBarTitle('Smart Scan'), findsOneWidget);
      expect(env.backend.requests, contains('/api/v1/intent/resolve'));
    });

    testWidgets('app commands still work when the backend is offline', (tester) async {
      final env = await pumpApp(tester);
      env.backend.offline = true;
      await env.deps.dispatcher.handle('open settings');
      await tester.pumpAndSettle();
      expect(appBarTitle('Settings'), findsOneWidget);
      // Without the server the phone still understands the main requests.
      final outcome = await env.deps.dispatcher.handle('find my phone');
      await tester.pumpAndSettle();
      expect(outcome, DispatchOutcome.taskIntent);
      expect(appBarTitle('Smart Scan'), findsOneWidget);
      expect(env.speechOut.spoken, contains(startsWith('Looking for a phone.')));
    });
  });

  group('talking like a phone assistant', () {
    testWidgets('a question is answered without pressing the button, after a chime', (tester) async {
      final env = await pumpApp(tester);
      env.speechIn.queue.add('my phone');
      expect(await env.deps.dispatcher.handle('find'), DispatchOutcome.clarification);
      await tester.pumpAndSettle();
      expect(env.speechOut.spoken, contains('What would you like me to find?'));
      expect(env.earcons.played, ['start', 'end']);
      expect(appBarTitle('Smart Scan'), findsOneWidget);
      expect(env.speechOut.spoken, contains(startsWith('Looking for a phone')));
    });

    testWidgets('the follow-up listening can be switched off', (tester) async {
      final env = await pumpApp(tester);
      await env.settings.update(env.settings.value.copyWith(listenForAnswers: false));
      env.speechIn.queue.add('my phone');
      await env.deps.dispatcher.handle('find');
      await tester.pumpAndSettle();
      expect(env.earcons.played, isEmpty);
      expect(env.speechIn.queue, ['my phone']);
    });

    testWidgets('"and my bag?" continues the last search; "no" cancels a question', (tester) async {
      final env = await pumpApp(tester);
      await env.settings.update(env.settings.value.copyWith(offlineMode: true)); // the phone's own resolver
      await env.deps.dispatcher.handle('find my phone');
      await tester.pumpAndSettle();
      await env.deps.dispatcher.handle('and my bag');
      await tester.pumpAndSettle();
      expect(env.speechOut.spoken, contains(startsWith('Looking for a bag')));
      // The new search runs on the new screen, not the old one.
      expect(env.speechOut.spoken, isNot(contains(startsWith('Open Smart Scan'))));
      await env.settings.update(env.settings.value.copyWith(listenForAnswers: false));
      await env.deps.dispatcher.handle('find');
      expect(await env.deps.dispatcher.handle('never mind'), DispatchOutcome.appCommand);
      expect(env.speechOut.spoken.last, 'OK.');
    });

    testWidgets('the microphone button chimes and shows the listening wave', (tester) async {
      final env = await pumpApp(tester);
      final heard = Completer<String?>();
      env.speechIn.pending = heard;
      await tester.tap(find.byKey(const Key('voice-command-button')));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const Key('listening-wave')), findsOneWidget);
      expect(env.earcons.played, ['start']);
      heard.complete('settings');
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('listening-wave')), findsNothing);
      expect(env.earcons.played, ['start', 'end']);
      expect(appBarTitle('Settings'), findsOneWidget);
    });

    testWidgets('settings change by voice', (tester) async {
      final env = await pumpApp(tester);
      final d = env.deps.dispatcher;
      await d.handle('speak slower');
      expect(env.speechOut.spoken.last, 'Speaking slower.');
      await d.handle('make the text bigger');
      expect(env.settings.value.displaySize, DisplaySize.larger);
      await d.handle('dark mode');
      expect(env.settings.value.themeMode, ThemeMode.dark);
      await d.handle('use the glass theme');
      expect(env.settings.value.colourPalette, ColourPalette.glass);
      await d.handle('change the language to Sinhala');
      await tester.pumpAndSettle();
      expect(env.settings.value.language, AppLanguage.sinhala);
      await d.handle('ඉංග්‍රීසි'); // "English", said in Sinhala
      await tester.pumpAndSettle();
      expect(env.settings.value.language, AppLanguage.english);
    });
  });

  testWidgets('the AI model is used only when "Smarter understanding" is on', (tester) async {
    final env = await pumpApp(tester);
    expect(env.settings.value.smartUnderstanding, isFalse, reason: 'rules only by default');
    await env.deps.dispatcher.handle('where is my phone');
    expect(env.backend.intentBodies.last.containsKey('use_model'), isFalse);

    await env.deps.dispatcher.handle('open settings');
    await tester.pumpAndSettle();
    final toggle = find.byKey(const Key('smart-understanding-switch'));
    await tester.scrollUntilVisible(toggle, 200, scrollable: find.byType(Scrollable).first);
    expect(find.text('Smarter understanding (AI model)'), findsOneWidget);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(env.settings.value.smartUnderstanding, isTrue);
    await env.deps.dispatcher.handle('where is my phone');
    expect(env.backend.intentBodies.last['use_model'], isTrue);
  });

  testWidgets('help lists commands', (tester) async {
    final env = await pumpApp(tester);
    await env.deps.dispatcher.handle('what can I say');
    expect(env.speechOut.spoken.last, CommandDispatcher.helpText);
  });
}

import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smartsight/app/app.dart';
import 'package:smartsight/core/l10n/l10n.dart';
import 'package:smartsight/core/voice/command_interpreter.dart';
import 'package:smartsight/core/voice/voice_command.dart';
import 'package:smartsight/features/scan/scan_screen.dart';

import '../helpers/fakes.dart';

Future<TestEnv> pumpAt(WidgetTester tester, String path, {double maxZoom = 6}) async {
  usePhoneScreen(tester);
  final env = TestEnv();
  env.frames.highestZoom = maxZoom;
  await tester.pumpWidget(SmartSightApp(deps: env.deps, initialLocation: path));
  await tester.pumpAndSettle();
  return env;
}

void main() {
  tearDown(() => L10n.current = AppLanguage.english);

  test('zoom levels can be spoken', () {
    final i = CommandInterpreter();
    for (final (said, level) in [
      ('zoom 2', 2.0),
      ('Zoom to 3x', 3.0),
      ('zoom 2.5', 2.5),
      ('zoom in three times', 3.0),
      ('set zoom to four', 4.0),
      ('zoom two point five', null),
    ]) {
      expect(i.interpret(said)?.command, level == null ? isNull : ZoomCommand.to(level), reason: said);
    }
    expect(i.interpret('zoom in')?.command, const ZoomCommand(ZoomAction.zoomIn));
    expect(i.interpret('zoom out please')?.command, const ZoomCommand(ZoomAction.zoomOut));
    expect(i.interpret('find the zoo'), isNull);
    for (final (lang, said) in [
      (AppLanguage.sinhala, 'සූම් 2'),
      (AppLanguage.tamil, 'ஜூம் 2'),
      (AppLanguage.japanese, 'ズーム2倍'),
    ]) {
      L10n.current = lang;
      expect(i.interpret(L10n.commandToEnglish(said))?.command, const ZoomCommand.to(2), reason: said);
    }
  });

  testWidgets('voice changes the zoom in Smart Scan', (tester) async {
    final env = await pumpAt(tester, '/scan');
    for (final (said, zoom, reply) in [
      ('zoom in', 1.5, 'Zoom 1.5 times.'),
      ('zoom in', 2.0, 'Zoom 2 times.'),
      ('zoom out', 1.5, 'Zoom 1.5 times.'),
      ('zoom 4', 4.0, 'Zoom 4 times.'),
      ('zoom 10', 6.0, 'Zoom 6 times. This is the maximum.'),
      ('zoom in', 6.0, 'Zoom 6 times. This is the maximum.'),
      ('reset zoom', 1.0, 'Zoom 1 times.'),
      ('zoom out', 1.0, 'Zoom 1 times. This is the minimum.'),
    ]) {
      await env.deps.dispatcher.handle(said);
      await tester.pumpAndSettle();
      expect(env.frames.zoom, zoom, reason: said);
      expect(env.speechOut.spoken.last, reply);
    }
  });

  testWidgets('buttons and slider change the zoom', (tester) async {
    final env = await pumpAt(tester, '/scan');
    await tester.tap(find.byKey(const Key('zoom-in')));
    await tester.pumpAndSettle();
    expect(env.frames.zoom, 1.5);
    expect(find.text('1.5×'), findsOneWidget);
    await tester.tap(find.byKey(const Key('zoom-out')));
    await tester.pumpAndSettle();
    expect(env.frames.zoom, 1);
    await tester.drag(find.byKey(const Key('zoom-slider')), const Offset(40, 0));
    await tester.pumpAndSettle();
    expect(env.frames.zoom, greaterThan(1.2));
  });

  testWidgets('a camera without zoom has no controls and says so', (tester) async {
    final env = await pumpAt(tester, '/scan', maxZoom: 1);
    expect(find.byKey(const Key('zoom-in')), findsNothing);
    await env.deps.dispatcher.handle('zoom in');
    expect(env.speechOut.spoken.last, 'Zoom is not available on this camera.');
  });

  testWidgets('zoom is only for Smart Scan and is reset on leaving', (tester) async {
    final env = await pumpAt(tester, '/scan');
    await env.deps.dispatcher.handle('zoom 3');
    env.deps.dispatcher.go('/colour');
    await tester.pumpAndSettle();
    expect(env.frames.zoom, 1);
    await env.deps.dispatcher.handle('zoom in');
    expect(env.frames.zoom, 1);
    expect(env.speechOut.spoken.last, 'Open Smart Scan to use zoom.');
  });

  test('distances use the narrower zoomed view', () {
    expect(zoomedFieldOfView(66, 1), closeTo(66, 1e-9));
    final half = math.tan(66 * math.pi / 360);
    expect(math.tan(zoomedFieldOfView(66, 2) * math.pi / 360), closeTo(half / 2, 1e-9));
    expect(zoomedFieldOfView(40, 6), greaterThan(2), reason: 'accepted by the server');
  });
}

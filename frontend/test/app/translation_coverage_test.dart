import 'package:flutter/material.dart' as m;
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smartsight/app/app.dart';
import 'package:smartsight/core/l10n/l10n.dart';

import '../helpers/fakes.dart';

/// Names, examples and addresses that stay as they are in every language.
const _kept = {
  'SmartSight', 'AI', 'Google', 'WhatsApp', 'BMI', 'NIC', 'Aa', 'http', 'backend', 'test', 'name', 'example', 'com',
};

bool _english(String t) => RegExp(r'[A-Za-z]{2,}').allMatches(t).any((m) => !_kept.contains(m[0]));

final found = <String, Set<String>>{};

void collect(WidgetTester tester, String where) {
  for (final e in find.byType(m.RichText, skipOffstage: false).evaluate()) {
    final t = (e.widget as m.RichText).text.toPlainText();
    if (_english(t)) {
      (found[t] ??= {}).add(where);
    }
  }
  for (final e in find.byType(m.EditableText, skipOffstage: false).evaluate()) {
    final t = (e.widget as m.EditableText).controller.text;
    if (_english(t)) (found['[field] $t'] ??= {}).add(where);
  }
  final root = tester.binding.pipelineOwner.semanticsOwner?.rootSemanticsNode;
  void walk(SemanticsNode n) {
    final d = n.getSemanticsData();
    for (final t in [d.label, d.hint, d.tooltip, d.value]) {
      if (_english(t)) (found['[sem] $t'] ??= {}).add(where);
    }
    n.visitChildren((c) { walk(c); return true; });
  }
  if (root != null) walk(root);
}

Future<void> sweep(WidgetTester tester, String where) async {
  collect(tester, where);
  final lists = find.byType(m.Scrollable);
  if (lists.evaluate().isEmpty) return;
  for (var i = 0; i < 15; i++) {
    await tester.drag(lists.first, const m.Offset(0, -300), warnIfMissed: false);
    await tester.pumpAndSettle();
    collect(tester, where);
  }
}

void main() {
  testWidgets('Sinhala: no English left on any screen, in screen-reader text or in speech', (tester) async {
    final handle = tester.ensureSemantics();
    usePhoneScreen(tester);
    final env = TestEnv();
    await env.settings.update(env.settings.value.copyWith(language: AppLanguage.sinhala));
    await tester.pumpWidget(SmartSightApp(deps: env.deps, initialLocation: '/'));
    await tester.pumpAndSettle();
    for (final path in ['/', '/scan', '/scan?task=find_seat', '/scan?task=find_object', '/items', '/items/register',
        '/doors-signs', '/colour', '/settings', '/login', '/register', '/profile']) {
      env.deps.dispatcher.go(path);
      await tester.pumpAndSettle();
      await sweep(tester, path);
      final ex = tester.takeException();
      if (ex != null) (found['[EXCEPTION] ${ex.toString().split(String.fromCharCode(10)).first}'] ??= {}).add(path);
      for (final k in ['capture-button', 'identify-colour-button']) {
        final b = find.byKey(m.Key(k));
        if (b.evaluate().isNotEmpty) {
          await tester.ensureVisible(b);
          await tester.pumpAndSettle();
          await tester.tap(b, warnIfMissed: false);
          await tester.pumpAndSettle();
          await sweep(tester, '$path (result)');
        }
      }
    }
    env.deps.dispatcher.go('/items');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const m.Key('items-help-button')));
    await tester.pumpAndSettle();
    collect(tester, 'items help');
    for (final s0 in env.speechOut.spoken) {
      final s = L10n.tr(s0, AppLanguage.sinhala);
      if (_english(s)) (found['[spoken] $s'] ??= {}).add('speech');
    }
    // The door detector's description comes from the server, in English.
    found.removeWhere((k, _) => k.contains('Door/sign detector:'));
    handle.dispose();
    expect([for (final e in found.entries) '${e.key}  (${e.value.join(', ')})'], isEmpty);
  });
}

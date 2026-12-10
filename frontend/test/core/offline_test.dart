import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart' show Key, Scrollable;
import 'package:flutter_test/flutter_test.dart';
import 'package:smartsight/app/app.dart';
import 'package:smartsight/core/offline/offline_scanner.dart';
import 'package:smartsight/core/offline/on_device_models.dart';

import '../helpers/fakes.dart';

/// Boxes here are hand-written test inputs, not model output.
List<OnDeviceBox> boxes(Object? rows) => [
      for (final r in (rows! as List).cast<List<Object?>>())
        OnDeviceBox(r[0]! as String, (r[1]! as num).toDouble(), (r[2]! as num).toDouble(), (r[3]! as num).toDouble(),
            (r[4]! as num).toDouble(), (r[5]! as num).toDouble()),
    ];

void main() {
  // Expected answers come from the server's own code:
  // backend/scripts/make_offline_parity_fixture.py
  final cases = (jsonDecode(File('test/fixtures/offline_parity.json').readAsStringSync()) as List)
      .cast<Map<String, dynamic>>();

  for (final c in cases) {
    test('offline answer matches the server: ${c['name']}', () async {
      final models = FakeOnDeviceModels()
        ..width = c['width'] as int
        ..height = c['height'] as int;
      models.boxes[OnDeviceModel.objects] = boxes(c['boxes']);
      models.boxes[OnDeviceModel.seats] = boxes(c['seat_boxes']);
      final r = await OfflineScanner(models).scan(Uint8List(0),
          task: c['task'] as String, targetLabel: c['target'] as String?, fovDegrees: (c['fov'] as num).toDouble());
      final e = c['expected'] as Map<String, dynamic>;
      expect(r.context.guidance.message, e['message']);
      expect(r.context.guidance.details, e['details']);
      expect(r.context.relevantObjectIds, e['relevant']);
      expect([for (final d in r.detection.detections) d.label], e['labels']);
      expect([for (final d in r.detection.detections) d.position!.clockLabel], e['clocks']);
      expect([for (final d in r.detection.detections) d.distance?.metres], e['distances']);
      expect([
        for (final s in r.context.seats) [s.detectionId, s.label, s.status.name, s.confidence],
      ], [
        for (final s in (e['seats'] as List).cast<List<Object?>>())
          [s[0], s[1], _status(s[2]! as String), s[3]],
      ]);
    });
  }

  testWidgets('the Settings switch turns offline mode on and off', (tester) async {
    usePhoneScreen(tester);
    final env = TestEnv();
    await tester.pumpWidget(SmartSightApp(deps: env.deps, initialLocation: '/settings'));
    await tester.pumpAndSettle();
    final toggle = find.byKey(const Key('offline-switch'));
    await tester.scrollUntilVisible(toggle, 100, scrollable: find.byType(Scrollable).first);
    // Middle of the screen, clear of the voice bar at the bottom.
    await Scrollable.ensureVisible(tester.element(toggle), alignment: 0.5);
    await tester.pumpAndSettle();
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(env.settings.value.offlineMode, isTrue);
    expect(env.onDevice.loads, 1);
    expect(env.speechOut.spoken.last, 'Offline mode on. Smart Scan runs on this phone.');
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(env.settings.value.offlineMode, isFalse);
    expect(env.speechOut.spoken.last, 'Offline mode off. Smart Scan uses the server.');
  });

  testWidgets('a phone that cannot load the models stays on the server', (tester) async {
    usePhoneScreen(tester);
    final env = TestEnv();
    env.onDevice.fails = true;
    await tester.pumpWidget(SmartSightApp(deps: env.deps, initialLocation: '/settings'));
    await tester.pumpAndSettle();
    final toggle = find.byKey(const Key('offline-switch'));
    await tester.scrollUntilVisible(toggle, 100, scrollable: find.byType(Scrollable).first);
    // Middle of the screen, clear of the voice bar at the bottom.
    await Scrollable.ensureVisible(tester.element(toggle), alignment: 0.5);
    await tester.pumpAndSettle();
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(env.settings.value.offlineMode, isFalse);
    expect(env.speechOut.spoken.last, 'Offline mode is not available on this phone.');
  });

  test('offline mode keeps Smart Scan off the server, but not doors and signs', () async {
    final env = TestEnv();
    await env.settings.update(env.settings.value.copyWith(offlineMode: true));
    env.onDevice.boxes[OnDeviceModel.objects] = [const OnDeviceBox('chair', 0.8, 600, 400, 800, 700)];
    for (final task in OfflineScanner.tasks) {
      final r = await env.deps.scan(Uint8List(0), task: task, targetLabel: 'chair');
      expect(r.detection.detections.single.label, 'chair');
    }
    expect(env.backend.requests.where((p) => p.endsWith('/scan')), isEmpty);
    await env.deps.scan(Uint8List(0), task: 'find_exit');
    expect(env.backend.requests.where((p) => p.endsWith('/scan')), hasLength(1));

    await env.settings.update(env.settings.value.copyWith(offlineMode: false));
    final before = env.onDevice.detections;
    await env.deps.scan(Uint8List(0), task: 'describe_surroundings');
    expect(env.onDevice.detections, before);
  });
}

String _status(String s) => switch (s) {
      'LIKELY_OCCUPIED' => 'likelyOccupied',
      'POTENTIALLY_UNOCCUPIED' => 'potentiallyUnoccupied',
      'HAS_OBJECT' => 'hasObject',
      _ => 'uncertain',
    };

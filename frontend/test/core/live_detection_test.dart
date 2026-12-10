import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smartsight/core/api/api_exception.dart';
import 'package:smartsight/core/api/models.dart';
import 'package:smartsight/core/app_dependencies.dart';
import 'package:smartsight/core/camera/frame_source.dart';
import 'package:smartsight/core/camera/scene_signature.dart';
import 'package:smartsight/core/config/settings_controller.dart';
import 'package:smartsight/core/guidance/guidance_controller.dart';
import 'package:smartsight/core/guidance/live_speech.dart';
import 'package:smartsight/shared/widgets/camera_panel.dart';

import '../helpers/fakes.dart';

GuidanceOutcome seen(String name, [String? sentence]) =>
    GuidanceOutcome(sentence ?? 'A $name straight ahead.', key: name, shortMessage: name);
const nothing = GuidanceOutcome('I can see nothing.', key: 'nothing');

class MovingFrameSource extends FakeFrameSource {
  bool moved = false;
  @override
  bool viewChangedSince(CapturedFrame frame) => moved;
}

void main() {
  group('what live detection says', () {
    final t0 = DateTime(2026);
    // One frame every 200 ms.
    List<String> run(List<GuidanceOutcome> frames) {
      final s = LiveSpeech();
      return [
        for (final (i, o) in frames.indexed)
          ?s.next(o, t0.add(Duration(milliseconds: 200 * i)), repeatEvery: const Duration(seconds: 4)),
      ];
    }

    test('moving from object to object says only the names', () {
      expect(run([for (final n in ['chair', 'cup', 'bottle']) ...List.filled(4, seen(n))]), ['chair', 'cup', 'bottle']);
    });

    test('holding still adds the full sentence once', () {
      expect(run(List.filled(15, seen('chair'))), ['chair', 'A chair straight ahead.']);
    });

    test('one wrong frame is never spoken', () {
      expect(run([...List.filled(3, seen('chair')), seen('dog'), ...List.filled(3, seen('chair'))]), ['chair']);
    });

    test('changing distances do not repeat the sentence every frame', () {
      final said = run([for (var i = 0; i < 40; i++) seen('chair', 'A chair, about $i metres.')]);
      expect(said.length, lessThanOrEqualTo(3));
    });

    test('two objects swapping places are not named over and over', () {
      final said = run([for (var i = 0; i < 12; i++) seen(i % 4 < 2 ? 'chair' : 'cup')]);
      expect(said, ['chair', 'cup']);
    });

    test('an empty view stays quiet while moving and is reported when held', () {
      expect(run(List.filled(5, nothing)), isEmpty);
      expect(run(List.filled(12, nothing)), ['I can see nothing.']);
    });
  });

  group('live loop', () {
    (GuidanceController, FakeSpeechOutput, FakeHaptics) make(FakeAsync async) {
      final clock = async.getClock(DateTime(2026));
      final speech = FakeSpeechOutput();
      final haptics = FakeHaptics();
      return (
        GuidanceController(
          frames: FakeFrameSource(clock: clock.now),
          speech: speech,
          haptics: haptics,
          settings: () => const AppSettings(),
          clock: clock.now,
        ),
        speech,
        haptics
      );
    }

    test('analyses several frames a second, one at a time', () {
      fakeAsync((async) {
        final (g, speech, haptics) = make(async);
        var calls = 0, inFlight = 0, worst = 0;
        g.attach('t', (f) async {
          calls++;
          worst = ++inFlight > worst ? inFlight : worst;
          await Future<void>.delayed(const Duration(milliseconds: 150));
          inFlight--;
          return seen('chair');
        }, live: true);
        g.start();
        async.elapse(const Duration(seconds: 3));
        expect(calls, greaterThanOrEqualTo(15));
        expect(worst, 1);
        expect(speech.spoken, ['Guidance started.', 'chair', 'A chair straight ahead.']);
        expect(haptics.cues.length, 3, reason: 'vibrates with speech, not with every frame');
        g.pause();
        async.elapse(const Duration(seconds: 1));
        final paused = calls;
        async.elapse(const Duration(seconds: 2));
        expect(calls, paused);
      });
    });

    test('a slow result is dropped, not spoken', () {
      fakeAsync((async) {
        final (g, speech, _) = make(async);
        g.attach('t', (f) async {
          await Future<void>.delayed(const Duration(milliseconds: 2500));
          return seen('chair');
        }, live: true);
        g.start();
        async.elapse(const Duration(seconds: 9));
        expect(speech.spoken, ['Guidance started.']);
        expect(g.resultsDiscardedAsStale, greaterThanOrEqualTo(2));
        g.stop();
        async.elapse(const Duration(seconds: 3));
      });
    });

    test('failures are retried slowly and then pause', () {
      fakeAsync((async) {
        final (g, _, _) = make(async);
        var calls = 0;
        g.attach('t', (f) async {
          calls++;
          throw const ApiException(ApiErrorKind.unreachable, 'Offline.');
        }, live: true);
        g.start();
        async.elapse(const Duration(seconds: 10));
        expect(calls, 3);
        expect(g.state, GuidanceState.paused);
      });
    });

    test('"capture" while running speaks the full sentence of the next frame', () {
      fakeAsync((async) {
        final (g, speech, _) = make(async);
        g.attach('t', (f) async => seen('chair'), live: true);
        g.start();
        async.elapse(const Duration(milliseconds: 500));
        g.captureOnce();
        async.elapse(const Duration(milliseconds: 300));
        expect(speech.spoken.last, 'A chair straight ahead.');
        g.stop();
        async.elapse(const Duration(seconds: 1));
      });
    });
  });

  group('scene change', () {
    SceneSignature picture(int Function(int x, int y) f) {
      final luma = Uint8List(160 * 120);
      for (var y = 0; y < 120; y++) {
        for (var x = 0; x < 160; x++) {
          luma[y * 160 + x] = f(x, y);
        }
      }
      return SceneSignature.fromLuma(luma, 160, 120, 160);
    }

    test('another view is noticed; noise and exposure are not', () {
      final a = picture((x, y) => x < 80 ? 60 : 180);
      expect(a.isDifferentView(picture((x, y) => (x < 80 ? 60 : 180) + (x * 7 + y * 3) % 9 - 4)), isFalse);
      expect(a.isDifferentView(picture((x, y) => x < 80 ? 90 : 210)), isFalse, reason: 'brighter');
      expect(a.isDifferentView(picture((x, y) => y < 60 ? 60 : 180)), isTrue);
      expect(a.isDifferentView(picture((x, y) => x < 40 ? 60 : 180)), isTrue, reason: 'panned by a quarter');
    });
  });

  group('boxes', () {
    Future<(ValueNotifier<FrameOverlay?>, MovingFrameSource)> pump(WidgetTester tester) async {
      final frames = MovingFrameSource();
      final env = TestEnv();
      final deps = AppDependencies(
        settings: env.settings,
        apiFactory: (_) => env.deps.api,
        speechInput: env.speechIn,
        speechOutput: env.speechOut,
        haptics: env.haptics,
        frames: frames,
        permissions: env.permissions,
        items: env.items,
        tokenStore: env.tokens,
        googleAuth: env.google,
      );
      final overlay = ValueNotifier<FrameOverlay?>(null);
      await tester.pumpWidget(MaterialApp(
          home: AppScope(deps: deps, child: Scaffold(body: CameraPanel(overlay: overlay)))));
      await tester.pumpAndSettle();
      return (overlay, frames);
    }

    FrameOverlay box(Duration age) => FrameOverlay(
          CapturedFrame(jpeg: Uint8List(0), capturedAt: DateTime.now().subtract(age), id: 'x'),
          const [OverlayBox(BoundingBox(0.2, 0.2, 0.6, 0.6), 'chair')],
          maxAge: FrameOverlay.liveAge,
        );

    // The box outline is the only rectangle drawn over the preview.
    bool shown(WidgetTester tester) => tester
        .renderObjectList(find.descendant(of: find.byType(CameraPanel), matching: find.byType(CustomPaint)))
        .any((r) => _drawsRect(r));

    testWidgets('disappear when the camera moves on', (tester) async {
      final (overlay, frames) = await pump(tester);
      overlay.value = box(Duration.zero);
      await tester.pump();
      expect(shown(tester), isTrue);
      frames.moved = true;
      await tester.pump(const Duration(milliseconds: 100));
      expect(shown(tester), isFalse);
    });

    testWidgets('of an old frame are never drawn', (tester) async {
      final (overlay, _) = await pump(tester);
      overlay.value = box(const Duration(seconds: 2));
      await tester.pump();
      expect(shown(tester), isFalse);
    });
  });
}

bool _drawsRect(RenderObject r) {
  try {
    expect(r, paints..rect());
    return true;
  } on TestFailure {
    return false;
  }
}

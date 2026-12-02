import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lecture_guard/screens/face_match_evaluation_screen.dart';
import 'package:lecture_guard/services/face_enrollment_service.dart';

void main() {
  testWidgets('is hidden when the debug gate is off', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: FaceMatchEvaluationScreen(
          available: false,
          captureFactory: () => _ScriptedCapture([]),
        ),
      ),
    );

    expect(find.byKey(const Key('face-eval-unavailable')), findsOneWidget);
    expect(find.byKey(const Key('face-eval-add-person')), findsNothing);
  });

  testWidgets('captures two people and generates a FAR/FRR table',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 3200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final captures = <_ScriptedCapture>[];
    final scripts = <List<List<double>>>[
      [_personA.first, _personA.second],
      [_personB.first, _personB.second],
    ];
    var scriptIndex = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: FaceMatchEvaluationScreen(
          available: true,
          captureFactory: () {
            final capture = _ScriptedCapture(scripts[scriptIndex++]);
            captures.add(capture);
            return capture;
          },
        ),
      ),
    );

    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('face-eval-add-person')))
          .onPressed,
      isNull,
    );

    await tester.tap(find.byKey(const Key('face-eval-consent')));
    await tester.pump();
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('face-eval-add-person')))
          .onPressed,
      isNotNull,
    );

    await _capturePerson(tester);
    expect(find.text('People: 1'), findsOneWidget);
    expect(find.text('Same-person comparisons: 1'), findsOneWidget);
    expect(find.text('Different-person comparisons: 0'), findsOneWidget);
    expect(captures.single.closed, isTrue);

    await _capturePerson(tester);
    expect(find.text('People: 2'), findsOneWidget);
    expect(find.text('Same-person comparisons: 2'), findsOneWidget);
    expect(find.text('Different-person comparisons: 4'), findsOneWidget);
    expect(captures, hasLength(2));
    expect(captures.last.closed, isTrue);

    expect(find.byKey(const Key('face-eval-threshold-table')), findsOneWidget);
    expect(_selectedThreshold(tester), contains('0.363'));
    expect(find.byKey(const Key('face-eval-histogram')), findsOneWidget);

    await tester.ensureVisible(
      find.byKey(const Key('face-eval-threshold-row-1')),
    );
    await tester.tap(find.byKey(const Key('face-eval-threshold-row-1')));
    await tester.pump();
    expect(_selectedThreshold(tester), contains('0.05'));

    await tester.ensureVisible(
      find.byKey(const Key('face-eval-reset-threshold')),
    );
    await tester.tap(find.byKey(const Key('face-eval-reset-threshold')));
    await tester.pump();
    expect(_selectedThreshold(tester), contains('0.363'));

    await tester.ensureVisible(find.byKey(const Key('face-eval-discard-0')));
    await tester.tap(find.byKey(const Key('face-eval-discard-0')));
    await tester.pumpAndSettle();
    expect(find.text('People: 1'), findsOneWidget);
    expect(find.text('Same-person comparisons: 1'), findsOneWidget);
    expect(find.text('Different-person comparisons: 0'), findsOneWidget);
  });

  testWidgets('cancelling a draft closes the camera and keeps no person',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final capture = _ScriptedCapture([_personA.first, _personA.second]);

    await tester.pumpWidget(
      MaterialApp(
        home: FaceMatchEvaluationScreen(
          available: true,
          captureFactory: () => capture,
        ),
      ),
    );

    await tester.tap(find.byKey(const Key('face-eval-consent')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('face-eval-add-person')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('face-eval-preview')), findsOneWidget);
    expect(find.text('Capture enrolment A'), findsOneWidget);

    await tester.ensureVisible(
      find.byKey(const Key('face-eval-cancel-capture')),
    );
    await tester.tap(find.byKey(const Key('face-eval-cancel-capture')));
    await tester.pumpAndSettle();

    expect(capture.closed, isTrue);
    expect(find.byKey(const Key('face-eval-preview')), findsNothing);
    expect(find.text('People: 0'), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(const Key('face-eval-message'))).data,
      contains('cancelled'),
    );
  });

  testWidgets('backgrounding an open draft closes the camera', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final capture = _ScriptedCapture([_personA.first, _personA.second]);

    await tester.pumpWidget(
      MaterialApp(
        home: FaceMatchEvaluationScreen(
          available: true,
          captureFactory: () => capture,
        ),
      ),
    );

    await tester.tap(find.byKey(const Key('face-eval-consent')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('face-eval-add-person')));
    await tester.pumpAndSettle();
    expect(capture.closed, isFalse);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(capture.closed, isTrue);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    expect(
      tester.widget<Text>(find.byKey(const Key('face-eval-message'))).data,
      contains('background'),
    );
    expect(find.byKey(const Key('face-eval-preview')), findsNothing);
  });

  testWidgets('clearing removes every captured person', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 3200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final scripts = <List<List<double>>>[
      [_personA.first, _personA.second],
      [_personB.first, _personB.second],
    ];
    var scriptIndex = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: FaceMatchEvaluationScreen(
          available: true,
          captureFactory: () => _ScriptedCapture(scripts[scriptIndex++]),
        ),
      ),
    );

    await tester.tap(find.byKey(const Key('face-eval-consent')));
    await tester.pump();
    await _capturePerson(tester);
    await _capturePerson(tester);
    expect(find.byKey(const Key('face-eval-threshold-table')), findsOneWidget);

    await tester.tap(find.byKey(const Key('face-eval-clear')));
    await tester.pumpAndSettle();

    expect(find.text('People: 0'), findsOneWidget);
    expect(find.byKey(const Key('face-eval-threshold-table')), findsNothing);
    expect(find.byKey(const Key('face-eval-people')), findsNothing);
  });

  testWidgets('clearing an open draft closes the camera', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final capture = _ScriptedCapture([_personA.first, _personA.second]);

    await tester.pumpWidget(
      MaterialApp(
        home: FaceMatchEvaluationScreen(
          available: true,
          captureFactory: () => capture,
        ),
      ),
    );

    await tester.tap(find.byKey(const Key('face-eval-consent')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('face-eval-add-person')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('face-eval-capture-sample')));
    await tester.pumpAndSettle();
    expect(find.text('Capture enrolment B'), findsOneWidget);

    await tester.tap(find.byKey(const Key('face-eval-clear')));
    await tester.pumpAndSettle();

    expect(capture.closed, isTrue);
    expect(find.byKey(const Key('face-eval-preview')), findsNothing);
    expect(find.text('People: 0'), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(const Key('face-eval-message'))).data,
      contains('cleared'),
    );

    await tester.tap(find.byKey(const Key('face-eval-add-person')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('face-eval-preview')), findsOneWidget);
  });

  testWidgets('capture controls fit a 360 dp wide phone', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final capture = _ScriptedCapture([_personA.first, _personA.second]);

    await tester.pumpWidget(
      MaterialApp(
        home: FaceMatchEvaluationScreen(
          available: true,
          captureFactory: () => capture,
        ),
      ),
    );

    await tester.ensureVisible(find.byKey(const Key('face-eval-consent')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('face-eval-consent')));
    await tester.pump();
    await tester.ensureVisible(find.byKey(const Key('face-eval-add-person')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('face-eval-add-person')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('face-eval-preview')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.ensureVisible(
      find.byKey(const Key('face-eval-capture-sample')),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byKey(const Key('face-eval-capture-sample'))).width,
      lessThanOrEqualTo(360),
    );
    expect(tester.takeException(), isNull);

    await tester.ensureVisible(
      find.byKey(const Key('face-eval-cancel-capture')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('face-eval-cancel-capture')));
    await tester.pumpAndSettle();

    expect(capture.closed, isTrue);
    expect(tester.takeException(), isNull);
  });
}

Future<void> _capturePerson(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('face-eval-add-person')));
  await tester.pumpAndSettle();
  expect(find.byKey(const Key('face-eval-preview')), findsOneWidget);

  await tester.tap(find.byKey(const Key('face-eval-capture-sample')));
  await tester.pumpAndSettle();
  expect(find.text('Capture enrolment B'), findsOneWidget);

  await tester.tap(find.byKey(const Key('face-eval-capture-sample')));
  await tester.pumpAndSettle();
}

String _selectedThreshold(WidgetTester tester) => tester
    .widget<Text>(find.byKey(const Key('face-eval-selected-threshold')))
    .data!;

class _PersonScript {
  final List<double> first;
  final List<double> second;

  const _PersonScript(this.first, this.second);
}

const _personA = _PersonScript(
  [1, 0, 0, 0],
  [0.997, 0.05, 0, 0],
);

const _personB = _PersonScript(
  [0.6, 0.8, 0, 0],
  [0.61, 0.79, 0, 0],
);

class _ScriptedCapture implements FaceEnrollmentCapture {
  final List<List<double>> _samples;
  int _index = 0;
  bool closed = false;

  _ScriptedCapture(this._samples);

  @override
  Widget buildPreview(BuildContext context) =>
      const ColoredBox(color: Colors.black);

  @override
  Future<void> open() async {}

  @override
  Future<FaceSampleResult> captureSample() async {
    if (_index >= _samples.length) {
      return const FaceSampleResult.rejected('No scripted sample available.');
    }
    return FaceSampleResult.accepted(
      FaceEnrollmentSample(_samples[_index++], 0.9),
    );
  }

  @override
  Future<void> close() async {
    closed = true;
  }
}

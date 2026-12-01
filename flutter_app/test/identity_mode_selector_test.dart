import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lecture_guard/services/face_verification_config.dart';
import 'package:lecture_guard/widgets/identity_mode_selector.dart';

void main() {
  testWidgets('face modes are disabled and explained when the model is missing',
      (tester) async {
    IdentityMode? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: IdentityModeSelector(
            selectedMode: IdentityMode.teacherAttested,
            faceModelInstalled: false,
            onChanged: (mode) => selected = mode,
          ),
        ),
      ),
    );

    final preferred = tester.widget<ChoiceChip>(
      find.byKey(const Key('identity-mode-face_preferred')),
    );
    final required = tester.widget<ChoiceChip>(
      find.byKey(const Key('identity-mode-face_required')),
    );
    expect(preferred.onSelected, isNull);
    expect(required.onSelected, isNull);
    expect(
      find.byKey(const Key('identity-mode-face-unavailable')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const Key('identity-mode-face_preferred')));
    await tester.pump();
    expect(selected, isNull);
  });

  testWidgets('face modes are selectable when the model is installed',
      (tester) async {
    IdentityMode? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: IdentityModeSelector(
            selectedMode: IdentityMode.teacherAttested,
            faceModelInstalled: true,
            onChanged: (mode) => selected = mode,
          ),
        ),
      ),
    );

    expect(
      find.byKey(const Key('identity-mode-face-unavailable')),
      findsNothing,
    );
    await tester.tap(find.byKey(const Key('identity-mode-face_required')));
    await tester.pump();
    expect(selected, IdentityMode.faceRequired);
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:lecture_guard/services/csv_export_service.dart';
import 'package:lecture_guard/services/report_identity_labels.dart';

void main() {
  test('identity methods have staff-readable labels', () {
    expect(identityMethodLabel('face_match'), 'Face match');
    expect(identityMethodLabel('device_biometric'), 'Teacher device check');
    expect(identityMethodLabel('teacher_pin_override'), 'Teacher PIN override');
    expect(identityMethodLabel('manual'), 'Manual');
    expect(identityMethodLabel(null), 'Not recorded');
    expect(identityMethodLabel(''), 'Not recorded');
  });

  test('match scores are reported as coarse bands, never raw scores', () {
    expect(matchScoreBand(0.7), 'High (>= 0.55)');
    expect(matchScoreBand(0.5), 'Medium (0.45-0.55)');
    expect(matchScoreBand(0.4), 'Threshold (0.363-0.45)');
    expect(matchScoreBand(0.2), 'Below threshold (< 0.363)');
    expect(matchScoreBand(double.nan), 'Not recorded');
    expect(matchScoreBand(double.infinity), 'Not recorded');
    expect(matchScoreBand(null), 'Not recorded');
    expect(compactMatchScoreBand(0.7), 'High');
    expect(compactMatchScoreBand(0.5), 'Medium');
    expect(compactMatchScoreBand(0.4), 'Threshold');
    expect(compactMatchScoreBand(0.2), 'Low');
    expect(compactMatchScoreBand(null), 'No score');
  });

  test('attendance export rows contain no raw score or embedding', () {
    const rawScore = 0.612345;
    final csv = encodeCsvRows([
      ['Identity Method', 'Match Score Band'],
      [identityMethodLabel('face_match'), matchScoreBand(rawScore)],
    ]);

    expect(csv, contains('Face match'));
    expect(csv, contains('High (>= 0.55)'));
    expect(csv, isNot(contains('0.612345')));
    expect(csv, isNot(contains('embedding')));
    expect(csv, isNot(contains('ciphertext')));
  });
}

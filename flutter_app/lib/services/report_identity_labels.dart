/// Human-readable identity labels for staff reports.
///
/// Reports expose the verification method and a coarse score band only. Raw
/// embeddings are never available to a report or export.
String identityMethodLabel(String? method) {
  return switch (method) {
    'face_match' => 'Face match',
    'device_biometric' => 'Teacher device check',
    'teacher_pin_override' => 'Teacher PIN override',
    'manual' => 'Manual',
    null || '' => 'Not recorded',
    _ => method,
  };
}

/// Coarse match-score band used in history/CSV output.
///
/// A raw score is deliberately not exported: it is device/model dependent and
/// can be mistaken for a legal identity confidence value.
String matchScoreBand(num? score) {
  if (score == null) return 'Not recorded';
  final value = score.toDouble();
  if (!value.isFinite) return 'Not recorded';
  if (value >= 0.55) return 'High (>= 0.55)';
  if (value >= 0.45) return 'Medium (0.45-0.55)';
  if (value >= 0.363) return 'Threshold (0.363-0.45)';
  return 'Below threshold (< 0.363)';
}

/// Short label for compact list rows.
String compactMatchScoreBand(num? score) {
  if (score == null) return 'No score';
  final value = score.toDouble();
  if (!value.isFinite) return 'No score';
  if (value >= 0.55) return 'High';
  if (value >= 0.45) return 'Medium';
  if (value >= 0.363) return 'Threshold';
  return 'Low';
}

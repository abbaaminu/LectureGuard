/// Central configuration for student face verification in Pass Mode.
///
/// The thresholds live in one file so a pilot school can tune them without
/// hunting through the matching, liveness, and UI code. The default similarity
/// threshold follows the published SFace cosine operating point; it is a
/// starting point, not a guarantee of identity.
///
/// Face verification is an assisted identity check, not proof of identity.
/// Liveness challenges reduce trivial photo/screen attacks but are not a
/// presentation-attack-detection system.
class FaceVerificationConfig {
  /// Cosine similarity at or above this value accepts a 1:1 match.
  final double matchThreshold;

  /// Stricter cosine threshold for optional 1:N quick scan.
  ///
  /// False matches are more likely when one live face is compared with an
  /// entire class, so quick scan uses a higher bar than a tapped 1:1 check.
  final double quickScanThreshold;

  /// Required gap between the best and second-best 1:N score.
  final double quickScanMargin;

  /// Failed 1:1 comparisons allowed before the student is locked out.
  final int maxAttemptsPerStudent;

  /// How long a student must wait after exhausting [maxAttemptsPerStudent].
  final Duration cooldown;

  /// Time allowed to complete one liveness challenge.
  final Duration livenessTimeout;

  /// Eye-open probability required to treat an eye as open.
  final double eyeOpenProbability;

  /// Eye-open probability at or below which an eye is treated as closed.
  final double eyeClosedProbability;

  /// Head yaw (degrees) that satisfies a left/right turn challenge.
  final double headTurnDegrees;

  /// Head yaw (degrees) within which a face counts as facing the camera.
  final double neutralHeadDegrees;

  const FaceVerificationConfig({
    this.matchThreshold = 0.363,
    this.quickScanThreshold = 0.45,
    this.quickScanMargin = 0.08,
    this.maxAttemptsPerStudent = 3,
    this.cooldown = const Duration(minutes: 2),
    this.livenessTimeout = const Duration(seconds: 15),
    this.eyeOpenProbability = 0.7,
    this.eyeClosedProbability = 0.25,
    this.headTurnDegrees = 22,
    this.neutralHeadDegrees = 9,
  })  : assert(maxAttemptsPerStudent > 0),
        assert(quickScanMargin >= 0),
        assert(matchThreshold >= -1 && matchThreshold <= 1),
        assert(quickScanThreshold >= -1 && quickScanThreshold <= 1);

  static const defaults = FaceVerificationConfig();
}

/// Local-only Pass Mode toggles persisted in SQLite.
///
/// These are device policies, not school-wide cloud settings: the invigilator
/// tablet decides whether optional 1:N quick scan is shown and whether leaving
/// Pass Mode also requires the teacher's device biometric.
class PassModeSettings {
  final bool quickScanEnabled;
  final bool teacherDeviceCheckOnExit;

  const PassModeSettings({
    this.quickScanEnabled = false,
    this.teacherDeviceCheckOnExit = false,
  });

  factory PassModeSettings.fromMap(Map<String, Object?> map) {
    return PassModeSettings(
      quickScanEnabled:
          map['quick_scan_enabled'] == true || map['quick_scan_enabled'] == 1,
      teacherDeviceCheckOnExit: map['teacher_device_check_on_exit'] == true ||
          map['teacher_device_check_on_exit'] == 1,
    );
  }

  Map<String, Object?> toSqliteMap() => {
        'id': 1,
        'quick_scan_enabled': quickScanEnabled ? 1 : 0,
        'teacher_device_check_on_exit': teacherDeviceCheckOnExit ? 1 : 0,
      };

  PassModeSettings copyWith({
    bool? quickScanEnabled,
    bool? teacherDeviceCheckOnExit,
  }) =>
      PassModeSettings(
        quickScanEnabled: quickScanEnabled ?? this.quickScanEnabled,
        teacherDeviceCheckOnExit:
            teacherDeviceCheckOnExit ?? this.teacherDeviceCheckOnExit,
      );
}

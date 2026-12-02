import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../services/face_enrollment_service.dart';
import '../services/face_match_evaluation.dart';
import '../services/face_template_cache.dart';
import '../services/face_verification_config.dart';

/// Developer-only screen for exploring face-matching thresholds.
///
/// Every capture is held in this widget's state only. Nothing is written to
/// SQLite, synced, logged or exported, and leaving the screen zeroes the
/// in-memory embeddings. The screen is reachable only when [available] is true,
/// which defaults to [kDebugMode].
class FaceMatchEvaluationScreen extends StatefulWidget {
  final FaceEnrollmentCaptureFactory captureFactory;
  final bool available;

  const FaceMatchEvaluationScreen({
    super.key,
    this.captureFactory = createCameraCapture,
    this.available = kDebugMode,
  });

  static FaceEnrollmentCapture createCameraCapture() =>
      CameraFaceEnrollmentCapture();

  @override
  State<FaceMatchEvaluationScreen> createState() =>
      _FaceMatchEvaluationScreenState();
}

class _FaceMatchEvaluationScreenState extends State<FaceMatchEvaluationScreen>
    with WidgetsBindingObserver {
  final List<_EvaluationPerson> _people = [];
  _EvaluationPerson? _draftPerson;
  FaceEnrollmentCapture? _capture;
  FaceMatchEvaluation? _evaluation;
  int _captureStep = 0;
  int _personSerial = 0;
  bool _working = false;
  bool _consentConfirmed = false;
  String? _message;
  String? _error;
  double _selectedThreshold = FaceVerificationConfig.defaults.matchThreshold;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    for (final person in _people) {
      person.clear();
    }
    _draftPerson?.clear();
    final capture = _capture;
    _capture = null;
    unawaited(_closeCapture(capture));
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed &&
        _capture != null &&
        _draftPerson != null) {
      unawaited(_cancelCapture(
        reason: 'Camera stopped while the app was in the background. '
            'The unfinished enrolments were discarded.',
      ));
    }
  }

  Future<void> _startCapture() async {
    if (!widget.available || _working || _capture != null) return;
    if (!_consentConfirmed) {
      setState(() {
        _error = 'Confirm that each participant has consented before opening '
            'the camera.';
      });
      return;
    }
    setState(() {
      _working = true;
      _error = null;
      _message = 'Opening the front camera...';
    });
    _personSerial += 1;
    final person = _EvaluationPerson(
      id: 'dev-person-$_personSerial',
      label: 'Person $_personSerial',
    );
    FaceEnrollmentCapture? capture;
    try {
      capture = widget.captureFactory();
      _capture = capture;
      await capture.open();
      if (!mounted || _capture != capture) {
        await _closeCapture(capture);
        return;
      }
      setState(() {
        _draftPerson = person;
        _captureStep = 1;
        _working = false;
        _message = 'Centre ${person.label} and capture enrolment A.';
      });
    } catch (error) {
      final current = _capture;
      _capture = null;
      _draftPerson = null;
      _captureStep = 0;
      person.clear();
      await _closeCapture(current);
      if (!mounted || current != capture) return;
      setState(() {
        _working = false;
        _error = _describeError(error);
      });
    }
  }

  Future<void> _captureEnrolment() async {
    final capture = _capture;
    final person = _draftPerson;
    if (capture == null || person == null || _working) return;
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      final result = await capture.captureSample();
      if (!mounted || _capture != capture || _draftPerson != person) return;
      if (!result.accepted) {
        setState(() {
          _working = false;
          _message = result.rejectionReason ?? 'The sample was rejected.';
        });
        return;
      }
      final embedding = normalizeFaceEmbedding(
        List<double>.of(result.sample!.embedding, growable: false),
      );
      if (_captureStep == 1) {
        person.firstEmbedding = embedding;
        setState(() {
          _captureStep = 2;
          _working = false;
          _message = 'Enrolment A is held in RAM. Change pose slightly and '
              'capture enrolment B.';
        });
        return;
      }
      person.secondEmbedding = embedding;
      _people.add(person);
      _draftPerson = null;
      _captureStep = 0;
      final captureToClose = _capture;
      _capture = null;
      await _closeCapture(captureToClose);
      if (!mounted) return;
      setState(() {
        _working = false;
        _message = '${person.label} captured. Nothing was written to disk.';
        _recalculate();
      });
    } catch (error) {
      if (!mounted || _capture != capture || _draftPerson != person) return;
      setState(() {
        _working = false;
        _error = _describeError(error);
      });
    }
  }

  Future<void> _cancelCapture({String? reason}) async {
    final capture = _capture;
    final draft = _draftPerson;
    _capture = null;
    _draftPerson = null;
    _captureStep = 0;
    draft?.clear();
    await _closeCapture(capture);
    if (!mounted) return;
    setState(() {
      _working = false;
      _message = reason ?? 'Capture cancelled. The draft was discarded.';
    });
  }

  void _discardPerson(int index) {
    if (index < 0 || index >= _people.length) return;
    final person = _people.removeAt(index);
    person.clear();
    setState(() {
      _message = '${person.label} discarded from memory.';
      _recalculate();
    });
  }

  Future<void> _clearAll() async {
    for (final person in _people) {
      person.clear();
    }
    _people.clear();
    _draftPerson?.clear();
    _draftPerson = null;
    _captureStep = 0;
    final capture = _capture;
    _capture = null;
    setState(() {
      _evaluation = null;
      _working = capture != null;
      _error = null;
      _message = 'All development captures were cleared from memory.';
    });
    await _closeCapture(capture);
    if (!mounted) return;
    setState(() => _working = false);
  }

  Future<void> _closeCapture(FaceEnrollmentCapture? capture) async {
    if (capture == null) return;
    try {
      await capture.close();
    } catch (_) {
      // The preview is already gone; a failing close must not keep state busy.
    }
  }

  void _recalculate() {
    if (_people.isEmpty) {
      _evaluation = null;
      return;
    }
    try {
      _evaluation = evaluateFaceMatches(
        people: _people.map((person) => person.toEnrolmentPair()),
      );
      _error = null;
    } catch (error) {
      _evaluation = null;
      _error = _describeError(error);
    }
  }

  String _describeError(Object error) => error
      .toString()
      .replaceFirst('Bad state: ', '')
      .replaceFirst('Invalid argument(s): ', '');

  @override
  Widget build(BuildContext context) {
    if (!widget.available) {
      return Scaffold(
        appBar: AppBar(title: const Text('Face match evaluation')),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              'Face match evaluation is available in debug builds only.',
              key: const Key('face-eval-unavailable'),
              textAlign: TextAlign.center,
            ),
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Face match evaluation'),
        actions: [
          IconButton(
            key: const Key('face-eval-clear'),
            onPressed:
                _people.isEmpty && _draftPerson == null ? null : _clearAll,
            icon: const Icon(Icons.delete_sweep_outlined),
            tooltip: 'Clear all in-memory captures',
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _buildPrivacyNotice(context),
          const SizedBox(height: 12),
          _buildCaptureCard(context),
          if (_people.isNotEmpty) ...[
            const SizedBox(height: 12),
            _buildPeopleCard(context),
          ],
          if (_evaluation != null) ...[
            const SizedBox(height: 12),
            _buildDistributionCard(context, _evaluation!),
            const SizedBox(height: 12),
            _buildThresholdCard(context, _evaluation!),
          ],
        ],
      ),
    );
  }

  Widget _buildPrivacyNotice(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      color: scheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.science_outlined, color: scheme.onErrorContainer),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Development build only',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          color: scheme.onErrorContainer,
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              'Captures stay in RAM on this screen. No images, frames or '
              'embeddings are written to SQLite, synced, logged or exported. '
              'Leaving the screen discards and zeroes them.',
              style: TextStyle(color: scheme.onErrorContainer),
            ),
            const SizedBox(height: 8),
            Text(
              'Use consenting volunteers only. Small samples and correlated '
              'pairs cannot validate a production threshold.',
              style: TextStyle(color: scheme.onErrorContainer),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCaptureCard(BuildContext context) {
    final capture = _capture;
    final evaluation = _evaluation;
    final sameCount = evaluation?.samePersonScores.length ?? 0;
    final differentCount = evaluation?.differentPersonScores.length ?? 0;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Capture two enrolments per person',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            Text(
              'Capture the same volunteer twice, changing pose or expression '
              'slightly between enrolments. Add at least two people to measure '
              'different-person scores.',
              style: TextStyle(color: Theme.of(context).colorScheme.outline),
            ),
            const SizedBox(height: 12),
            CheckboxListTile(
              key: const Key('face-eval-consent'),
              value: _consentConfirmed,
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              onChanged: _capture == null
                  ? (value) => setState(() {
                        _consentConfirmed = value ?? false;
                        _error = null;
                      })
                  : null,
              title: const Text(
                'Each participant has consented to this development capture.',
              ),
              subtitle: const Text(
                'The app does not record or store this acknowledgement. Follow '
                'your institution\'s consent process outside the app.',
              ),
            ),
            if (capture != null) ...[
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: SizedBox(
                  key: const Key('face-eval-preview'),
                  height: 240,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ColoredBox(
                        color: Colors.black,
                        child: capture.buildPreview(context),
                      ),
                      IgnorePointer(
                        child: Center(
                          child: Container(
                            width: 170,
                            height: 220,
                            decoration: BoxDecoration(
                              border: Border.all(
                                color: Colors.white70,
                                width: 3,
                              ),
                              borderRadius: BorderRadius.circular(100),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  FilledButton.icon(
                    key: const Key('face-eval-capture-sample'),
                    onPressed: _working ? null : _captureEnrolment,
                    icon: const Icon(Icons.camera_alt_outlined),
                    label: Text(
                      _captureStep == 1
                          ? 'Capture enrolment A'
                          : 'Capture enrolment B',
                    ),
                  ),
                  TextButton(
                    key: const Key('face-eval-cancel-capture'),
                    onPressed: _working ? null : () => _cancelCapture(),
                    child: const Text('Cancel'),
                  ),
                ],
              ),
            ] else ...[
              FilledButton.icon(
                key: const Key('face-eval-add-person'),
                onPressed:
                    _working || !_consentConfirmed ? null : _startCapture,
                icon: const Icon(Icons.person_add_alt_1_outlined),
                label: Text(
                  _people.isEmpty
                      ? 'Capture first person'
                      : 'Add another person',
                ),
              ),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 16,
              runSpacing: 4,
              children: [
                Text('People: ${_people.length}'),
                Text('Same-person comparisons: $sameCount'),
                Text('Different-person comparisons: $differentCount'),
              ],
            ),
            if (_message != null) ...[
              const SizedBox(height: 8),
              Text(
                _message!,
                key: const Key('face-eval-message'),
                style: TextStyle(color: Theme.of(context).colorScheme.primary),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                key: const Key('face-eval-error'),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildPeopleCard(BuildContext context) {
    return Card(
      key: const Key('face-eval-people'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Captured people (${_people.length})',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            for (var index = 0; index < _people.length; index++)
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                leading: const Icon(Icons.person_outline),
                title: Text(_people[index].label),
                subtitle: const Text('Enrolment A + enrolment B in RAM'),
                trailing: IconButton(
                  key: Key('face-eval-discard-$index'),
                  onPressed:
                      _capture == null ? () => _discardPerson(index) : null,
                  icon: const Icon(Icons.close),
                  tooltip: 'Discard ${_people[index].label}',
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildDistributionCard(
    BuildContext context,
    FaceMatchEvaluation evaluation,
  ) {
    final sameScores = evaluation.samePersonScores;
    final differentScores = evaluation.differentPersonScores;
    final sameStats = _scoreStats(sameScores);
    final differentStats = _scoreStats(differentScores);
    final maxCount = evaluation.histogram.fold<int>(
      0,
      (max, bin) {
        final localMax = bin.samePersonCount > bin.differentPersonCount
            ? bin.samePersonCount
            : bin.differentPersonCount;
        return localMax > max ? localMax : max;
      },
    );
    return Card(
      key: const Key('face-eval-distribution'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Score distributions',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text(
              sameStats,
              key: const Key('face-eval-same-stats'),
            ),
            Text(
              differentStats,
              key: const Key('face-eval-different-stats'),
            ),
            if (differentScores.isEmpty) ...[
              const SizedBox(height: 8),
              const Text(
                'Add a second person with two enrolments to measure '
                'different-person scores.',
              ),
            ],
            const SizedBox(height: 16),
            Wrap(
              spacing: 16,
              children: const [
                _LegendDot(color: Color(0xFF15803D), label: 'Same person'),
                _LegendDot(
                  color: Color(0xFFB45309),
                  label: 'Different people',
                ),
              ],
            ),
            const SizedBox(height: 8),
            Column(
              key: const Key('face-eval-histogram'),
              children: [
                for (final bin in evaluation.histogram)
                  if (!bin.isEmpty || evaluation.histogram.length <= 12)
                    _HistogramRow(bin: bin, maxCount: maxCount),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              'Cosine similarity in [-1, 1]. Bars are scaled to the largest '
              'bucket in this session.',
              style: TextStyle(
                color: Theme.of(context).colorScheme.outline,
                fontSize: 12,
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _scoreStats(List<FaceScorePair> pairs) {
    final label = pairs.isEmpty
        ? 'No comparisons yet'
        : pairs.first.samePerson
            ? 'Same person (n=${pairs.length})'
            : 'Different people (n=${pairs.length})';
    if (pairs.isEmpty) return label;
    var min = pairs.first.score;
    var max = pairs.first.score;
    var sum = 0.0;
    for (final pair in pairs) {
      if (pair.score < min) min = pair.score;
      if (pair.score > max) max = pair.score;
      sum += pair.score;
    }
    final mean = sum / pairs.length;
    return '$label · min ${min.toStringAsFixed(3)} · '
        'mean ${mean.toStringAsFixed(3)} · max ${max.toStringAsFixed(3)}';
  }

  Widget _buildThresholdCard(
    BuildContext context,
    FaceMatchEvaluation evaluation,
  ) {
    FaceThresholdRow? selected;
    for (final row in evaluation.thresholdTable) {
      if ((row.threshold - _selectedThreshold).abs() < 1e-9) {
        selected = row;
        break;
      }
    }
    return Card(
      key: const Key('face-eval-threshold-table'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Threshold explorer',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            Text(
              'A comparison is accepted when its score is greater than or '
              'equal to the threshold. FAR is the share of different-person '
              'comparisons accepted; FRR is the share of same-person '
              'comparisons rejected.',
              style: TextStyle(color: Theme.of(context).colorScheme.outline),
            ),
            const SizedBox(height: 12),
            Text(
              'Selected threshold: '
              '${formatFaceThreshold(_selectedThreshold)}',
              key: const Key('face-eval-selected-threshold'),
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            Container(
              decoration: BoxDecoration(
                border: Border.all(
                  color: Theme.of(context).colorScheme.outlineVariant,
                ),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                children: [
                  _thresholdHeaderRow(context),
                  for (var index = 0;
                      index < evaluation.thresholdTable.length;
                      index++)
                    _thresholdRow(
                      context,
                      evaluation.thresholdTable[index],
                      index,
                    ),
                ],
              ),
            ),
            if (selected != null) ...[
              const SizedBox(height: 12),
              Text(
                'At ${formatFaceThreshold(selected.threshold)}: '
                '${selected.trueAccepts}/${selected.samePersonComparisons} '
                'same-person comparisons accepted, '
                '${selected.falseAccepts}/'
                '${selected.differentPersonComparisons} different-person '
                'comparisons accepted.',
                key: const Key('face-eval-threshold-detail'),
              ),
            ],
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                TextButton.icon(
                  key: const Key('face-eval-reset-threshold'),
                  onPressed: () => setState(() {
                    _selectedThreshold =
                        FaceVerificationConfig.defaults.matchThreshold;
                  }),
                  icon: const Icon(Icons.restore),
                  label: const Text('Use production default'),
                ),
                Text(
                  'Production default is '
                  '${formatFaceThreshold(FaceVerificationConfig.defaults.matchThreshold)}.',
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.outline,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
            Text(
              'Measured only from the enrolments on this screen. '
              'Never treat these rates as device accuracy.',
              style: TextStyle(
                color: Theme.of(context).colorScheme.outline,
                fontSize: 12,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _thresholdHeaderRow(BuildContext context) {
    final style = TextStyle(
      color: Theme.of(context).colorScheme.outline,
      fontSize: 12,
      fontWeight: FontWeight.w700,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        children: [
          const SizedBox(width: 30),
          Expanded(flex: 3, child: Text('Threshold', style: style)),
          Expanded(flex: 3, child: Text('FAR', style: style)),
          Expanded(flex: 3, child: Text('FRR', style: style)),
        ],
      ),
    );
  }

  Widget _thresholdRow(
    BuildContext context,
    FaceThresholdRow row,
    int index,
  ) {
    final selected = (row.threshold - _selectedThreshold).abs() < 1e-9;
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      key: Key('face-eval-threshold-row-$index'),
      onTap: () => setState(() => _selectedThreshold = row.threshold),
      child: Container(
        color: selected ? scheme.secondaryContainer : null,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            SizedBox(
              width: 30,
              child: Icon(
                selected ? Icons.radio_button_checked : Icons.radio_button_off,
                size: 18,
                color: selected ? scheme.primary : scheme.outline,
              ),
            ),
            Expanded(
              flex: 3,
              child: Text(formatFaceThreshold(row.threshold)),
            ),
            Expanded(
              flex: 3,
              child: Text(formatFaceRate(row.falseAcceptRate)),
            ),
            Expanded(
              flex: 3,
              child: Text(formatFaceRate(row.falseRejectRate)),
            ),
          ],
        ),
      ),
    );
  }
}

String formatFaceThreshold(double value) {
  final fixed = value.toStringAsFixed(3);
  final trimmed = fixed.replaceFirst(RegExp(r'0+$'), '');
  return trimmed.endsWith('.')
      ? trimmed.substring(0, trimmed.length - 1)
      : trimmed;
}

String formatFaceRate(double? rate) =>
    rate == null ? '—' : '${(rate * 100).toStringAsFixed(1)}%';

class _HistogramRow extends StatelessWidget {
  final FaceScoreBin bin;
  final int maxCount;

  const _HistogramRow({required this.bin, required this.maxCount});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          SizedBox(
            width: 92,
            child: Text(
              '${bin.lowerBound.toStringAsFixed(1)} to '
              '${bin.upperBound.toStringAsFixed(1)}',
              style: const TextStyle(fontSize: 11),
            ),
          ),
          Expanded(
            child: Column(
              children: [
                _bar(
                  count: bin.samePersonCount,
                  color: const Color(0xFF15803D),
                ),
                const SizedBox(height: 2),
                _bar(
                  count: bin.differentPersonCount,
                  color: const Color(0xFFB45309),
                ),
              ],
            ),
          ),
          SizedBox(
            width: 54,
            child: Text(
              '${bin.samePersonCount}/${bin.differentPersonCount}',
              textAlign: TextAlign.right,
              style: const TextStyle(fontSize: 11),
            ),
          ),
        ],
      ),
    );
  }

  Widget _bar({required int count, required Color color}) {
    final fraction = maxCount == 0 ? 0.0 : count / maxCount;
    return Align(
      alignment: Alignment.centerLeft,
      child: FractionallySizedBox(
        widthFactor: fraction,
        child: Container(
          height: 7,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(4),
          ),
        ),
      ),
    );
  }
}

class _LegendDot extends StatelessWidget {
  final Color color;
  final String label;

  const _LegendDot({required this.color, required this.label});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 4),
        Text(label, style: const TextStyle(fontSize: 12)),
      ],
    );
  }
}

class _EvaluationPerson {
  final String id;
  final String label;
  List<double>? firstEmbedding;
  List<double>? secondEmbedding;

  _EvaluationPerson({required this.id, required this.label});

  FaceEnrolmentPair toEnrolmentPair() => FaceEnrolmentPair(
        personId: id,
        label: label,
        firstEmbedding: firstEmbedding!,
        secondEmbedding: secondEmbedding!,
      );

  void clear() {
    final first = firstEmbedding;
    if (first != null) zeroFaceEmbedding(first);
    final second = secondEmbedding;
    if (second != null) zeroFaceEmbedding(second);
    firstEmbedding = null;
    secondEmbedding = null;
  }
}

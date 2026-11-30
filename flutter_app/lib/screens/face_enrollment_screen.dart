import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../models/attendance_models.dart';
import '../services/face_enrollment_service.dart';
import '../services/local_database_service.dart';

class FaceEnrollmentScreen extends StatefulWidget {
  final Student student;
  final LocalDatabaseService database;
  final String teacherId;
  final FaceEnrollmentCaptureFactory captureFactory;

  const FaceEnrollmentScreen({
    super.key,
    required this.student,
    required this.database,
    required this.teacherId,
    this.captureFactory = createCameraCapture,
  });

  static FaceEnrollmentCapture createCameraCapture() =>
      CameraFaceEnrollmentCapture();

  @override
  State<FaceEnrollmentScreen> createState() => _FaceEnrollmentScreenState();
}

class _FaceEnrollmentScreenState extends State<FaceEnrollmentScreen>
    with WidgetsBindingObserver {
  final _consenterController = TextEditingController();
  final _samples = <FaceEnrollmentSample>[];
  FaceEnrollmentCapture? _capture;
  String _consentType = 'self';
  bool _consentChecked = false;
  bool _cameraOpen = false;
  bool _cameraPaused = false;
  bool _consentRecorded = false;
  bool _working = false;
  bool _saved = false;
  String? _message;
  String? _error;

  @override
  void initState() {
    super.initState();
    _consenterController.text = widget.student.displayName;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _consenterController.dispose();
    _clearSamples();
    final capture = _capture;
    if (capture != null) unawaited(capture.close());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && _cameraOpen) {
      unawaited(_pauseCamera());
    }
  }

  Future<void> _pauseCamera() async {
    final capture = _capture;
    setState(() {
      _cameraOpen = false;
      _cameraPaused = true;
      _message = 'Camera stopped while the app was in the background.';
    });
    if (capture != null) await capture.close();
    if (identical(_capture, capture)) _capture = null;
  }

  Future<void> _openCamera() async {
    if (!_consentChecked || _consenterController.text.trim().isEmpty) {
      setState(() => _error =
          'Record the consenter and explicitly confirm consent first.');
      return;
    }
    setState(() {
      _working = true;
      _error = null;
      _message = null;
    });
    try {
      if (!_consentRecorded) {
        final now = DateTime.now().toUtc();
        await widget.database.saveBiometricConsent(
          StudentBiometricConsent(
            id: const Uuid().v4(),
            studentId: widget.student.id,
            consentGivenBy: _consenterController.text.trim(),
            consentType: _consentType,
            consentedAt: now,
          ),
        );
        _consentRecorded = true;
      }
      final capture = widget.captureFactory();
      _capture = capture;
      await capture.open();
      if (!mounted) {
        await capture.close();
        return;
      }
      setState(() {
        _cameraOpen = true;
        _cameraPaused = false;
        _working = false;
        _message = 'Centre your face in the oval, then capture sample 1 of 5.';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _working = false;
        _cameraOpen = false;
        _error = error.toString().replaceFirst('Bad state: ', '');
      });
      final capture = _capture;
      _capture = null;
      if (capture != null) await capture.close();
    }
  }

  Future<void> _captureSample() async {
    final capture = _capture;
    if (capture == null || _working) return;
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      final result = await capture.captureSample();
      if (!mounted) return;
      if (!result.accepted) {
        setState(() {
          _working = false;
          _message = result.rejectionReason;
        });
        return;
      }
      _samples.add(result.sample!);
      if (_samples.length < 5) {
        setState(() {
          _working = false;
          _message = 'Good sample ${_samples.length} of 5. '
              'Slightly change your expression or head position.';
        });
        return;
      }
      final template = averageNormalizedEmbeddings(
        _samples.map((sample) => sample.embedding).toList(),
      );
      final templateBytes = _encodeEmbedding(template);
      await widget.database.saveFaceTemplate(
        id: const Uuid().v4(),
        studentId: widget.student.id,
        embedding: templateBytes,
        modelVersion: faceEmbeddingModelVersion,
        createdBy: widget.teacherId,
        qualityScore: _samples
                .map((sample) => sample.qualityScore)
                .fold<double>(0, (sum, score) => sum + score) /
            _samples.length,
      );
      templateBytes.fillRange(0, templateBytes.length, 0);
      template.fillRange(0, template.length, 0);
      _clearSamples();
      await capture.close();
      if (!mounted) return;
      setState(() {
        _cameraOpen = false;
        _capture = null;
        _saved = true;
        _working = false;
        _message =
            'Encrypted face template saved on this device and queued for sync.';
      });
    } catch (error) {
      _clearSamples();
      if (!mounted) return;
      setState(() {
        _working = false;
        _error = error.toString().replaceFirst('Bad state: ', '');
        _message =
            'Samples did not agree. Start again with five clear samples.';
      });
    }
  }

  Uint8List _encodeEmbedding(List<double> values) {
    final bytes = ByteData(values.length * 4);
    for (var index = 0; index < values.length; index++) {
      bytes.setFloat32(index * 4, values[index], Endian.little);
    }
    return bytes.buffer.asUint8List();
  }

  void _clearSamples() {
    for (final sample in _samples) {
      sample.embedding.fillRange(0, sample.embedding.length, 0);
    }
    _samples.clear();
  }

  Future<void> _deleteFaceData() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete face data?'),
        content: Text(
          'This revokes the active template, deletes it from this device, '
          'and queues the revocation for sync. Consent history is retained.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete face data'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      await widget.database.deleteStudentFaceData(widget.student.id);
      if (!mounted) return;
      setState(() {
        _working = false;
        _saved = false;
        _message = 'Face data deleted locally; revocation is queued for sync.';
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _working = false;
          _error = 'Could not delete face data: $error';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
            title: Text('Face enrolment · ${widget.student.displayName}')),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              if (!_cameraOpen && !_saved) ...[
                const Text(
                  'Consent is required before the camera opens. Face samples are '
                  'processed in memory; no photos are saved. The encrypted face '
                  'template is stored on this device and queued for later sync.',
                ),
                const SizedBox(height: 16),
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: 'self', label: Text('Student')),
                    ButtonSegment(value: 'guardian', label: Text('Guardian')),
                  ],
                  selected: {_consentType},
                  onSelectionChanged: _working
                      ? null
                      : (selection) => setState(() {
                            _consentType = selection.first;
                            _consenterController.text = _consentType == 'self'
                                ? widget.student.displayName
                                : '';
                            _consentChecked = false;
                            _consentRecorded = false;
                          }),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _consenterController,
                  enabled: !_working,
                  decoration: InputDecoration(
                    labelText: _consentType == 'self'
                        ? 'Student who consented'
                        : 'Guardian who consented',
                    border: const OutlineInputBorder(),
                  ),
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _consentChecked,
                  onChanged: _working
                      ? null
                      : (value) =>
                          setState(() => _consentChecked = value ?? false),
                  title: const Text(
                    'I confirm explicit consent for face enrolment.',
                  ),
                  controlAffinity: ListTileControlAffinity.leading,
                ),
                FilledButton.icon(
                  onPressed: _working || !_consentChecked ? null : _openCamera,
                  icon: const Icon(Icons.camera_alt),
                  label: Text(
                      _cameraPaused ? 'Resume camera' : 'Continue to camera'),
                ),
                if (widget.student.faceEnrolledAt != null)
                  OutlinedButton.icon(
                    onPressed: _working ? null : _deleteFaceData,
                    icon: const Icon(Icons.delete_outline),
                    label: const Text('Delete face data'),
                  ),
              ],
              if (_cameraOpen) ...[
                Text('Accepted samples: ${_samples.length} of 5'),
                const SizedBox(height: 12),
                AspectRatio(
                  aspectRatio: 3 / 4,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(16),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        _capture!.buildPreview(context),
                        const IgnorePointer(
                          child: CustomPaint(painter: _OvalGuidePainter()),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: _working ? null : _captureSample,
                  icon: _working
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.camera),
                  label: Text('Capture sample ${_samples.length + 1} of 5'),
                ),
              ],
              if (_saved)
                OutlinedButton.icon(
                  onPressed: _deleteFaceData,
                  icon: const Icon(Icons.delete_outline),
                  label: const Text('Delete face data'),
                ),
              if (_message != null) ...[
                const SizedBox(height: 12),
                Text(_message!, textAlign: TextAlign.center),
              ],
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                  textAlign: TextAlign.center,
                ),
              ],
              if (_working && !_cameraOpen)
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Center(child: CircularProgressIndicator()),
                ),
            ],
          ),
        ),
      );
}

class _OvalGuidePainter extends CustomPainter {
  const _OvalGuidePainter();

  @override
  void paint(Canvas canvas, Size size) {
    final guide = Rect.fromCenter(
      center: Offset(size.width / 2, size.height / 2),
      width: size.width * 0.62,
      height: size.height * 0.67,
    );
    canvas.drawOval(
      guide,
      Paint()
        ..color = Colors.white
        ..strokeWidth = 3
        ..style = PaintingStyle.stroke,
    );
  }

  @override
  bool shouldRepaint(covariant _OvalGuidePainter oldDelegate) => false;
}

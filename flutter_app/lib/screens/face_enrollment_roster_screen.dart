import 'package:flutter/material.dart';

import '../models/attendance_models.dart';
import '../services/face_enrollment_service.dart';
import '../services/local_database_service.dart';
import 'face_enrollment_screen.dart';

class FaceEnrollmentRosterScreen extends StatefulWidget {
  final Lecture lecture;
  final List<Student> students;
  final LocalDatabaseService database;
  final String teacherId;
  final FaceEnrollmentCaptureFactory captureFactory;

  const FaceEnrollmentRosterScreen({
    super.key,
    required this.lecture,
    required this.students,
    required this.database,
    required this.teacherId,
    this.captureFactory = FaceEnrollmentScreen.createCameraCapture,
  });

  @override
  State<FaceEnrollmentRosterScreen> createState() =>
      _FaceEnrollmentRosterScreenState();
}

class _FaceEnrollmentRosterScreenState
    extends State<FaceEnrollmentRosterScreen> {
  late List<Student> _students = widget.students;
  String? _error;

  Future<void> _openEnrollment(Student student) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => FaceEnrollmentScreen(
          student: student,
          database: widget.database,
          teacherId: widget.teacherId,
          captureFactory: widget.captureFactory,
        ),
      ),
    );
    try {
      final roster =
          await widget.database.getAlphabeticalRoster(widget.lecture.id);
      if (mounted) setState(() => _students = roster);
    } catch (error) {
      if (mounted) setState(() => _error = 'Could not refresh roster: $error');
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Student face enrolment')),
        body: _students.isEmpty
            ? const Center(
                child: Text('No students are enrolled in this lecture.'))
            : ListView(
                children: [
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(
                        _error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  for (final student in _students)
                    ListTile(
                      title: Text(student.displayName),
                      subtitle: Text(
                        student.faceEnrolledAt == null
                            ? 'Not enrolled'
                            : 'Face enrolled · ${MaterialLocalizations.of(context).formatShortDate(student.faceEnrolledAt!.toLocal())}',
                      ),
                      trailing: OutlinedButton(
                        onPressed: () => _openEnrollment(student),
                        child: Text(
                          student.faceEnrolledAt == null
                              ? 'Enrol face'
                              : 'Re-enrol',
                        ),
                      ),
                    ),
                ],
              ),
      );
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../providers/lecture_guard_providers.dart';

class AdminBiometricsScreen extends ConsumerStatefulWidget {
  /// Injectable for widget tests; production uses the Supabase singleton.
  final SupabaseClient? client;

  const AdminBiometricsScreen({super.key, this.client});

  @override
  ConsumerState<AdminBiometricsScreen> createState() =>
      _AdminBiometricsScreenState();
}

class _AdminBiometricsScreenState extends ConsumerState<AdminBiometricsScreen> {
  static const _pageSize = 50;

  final _searchController = TextEditingController();
  final _retentionController = TextEditingController();
  Timer? _searchDebounce;
  List<Map<String, dynamic>> _students = [];
  List<Map<String, dynamic>> _audit = [];
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = true;
  bool _savingRetention = false;
  bool _loadingAudit = false;
  bool _purging = false;
  Object? _error;
  Object? _auditError;
  int _requestId = 0;

  SupabaseClient get _client => widget.client ?? Supabase.instance.client;

  @override
  void initState() {
    super.initState();
    final retention =
        ref.read(lectureSessionProvider).faceTemplateRetentionMonths;
    _retentionController.text = '$retention';
    unawaited(_load());
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    _retentionController.dispose();
    super.dispose();
  }

  Future<void> _load({bool reset = true}) async {
    final requestId = ++_requestId;
    final offset = reset ? 0 : _students.length;
    setState(() {
      _error = null;
      if (reset) {
        _loading = true;
        _loadingMore = false;
        _hasMore = true;
        _students = [];
      } else {
        _loadingMore = true;
      }
    });
    try {
      final rows = await ref
          .read(lectureSessionProvider.notifier)
          .loadAdminBiometricStudents(
            search: _searchController.text,
            limit: _pageSize,
            offset: offset,
            client: _client,
          );
      if (!mounted || requestId != _requestId) return;
      setState(() {
        _students = reset ? rows : [..._students, ...rows];
        _hasMore = rows.length == _pageSize;
        _loading = false;
        _loadingMore = false;
      });
    } catch (error) {
      if (!mounted || requestId != _requestId) return;
      setState(() {
        _error = error;
        _loading = false;
        _loadingMore = false;
      });
    }
  }

  void _scheduleSearch() {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 350), _load);
  }

  Future<void> _saveRetention() async {
    final months = int.tryParse(_retentionController.text.trim());
    if (months == null || months < 1 || months > 120) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Enter a retention period of 1-120 months.'),
        ),
      );
      return;
    }
    setState(() => _savingRetention = true);
    try {
      await ref
          .read(lectureSessionProvider.notifier)
          .updateFaceRetentionMonths(months);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Face-template retention set to $months months.'),
          ),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not update retention: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _savingRetention = false);
    }
  }

  Future<void> _loadAudit() async {
    if (_loadingAudit) return;
    setState(() {
      _loadingAudit = true;
      _auditError = null;
    });
    try {
      final rows = await ref
          .read(lectureSessionProvider.notifier)
          .loadBiometricAudit(limit: 50, client: _client);
      if (mounted) setState(() => _audit = rows);
    } catch (error) {
      if (mounted) setState(() => _auditError = error);
    } finally {
      if (mounted) setState(() => _loadingAudit = false);
    }
  }

  Future<void> _purge(Map<String, dynamic> student) async {
    final reasonController = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Withdraw consent and purge face data?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'This withdraws biometric consent and deletes every face '
              'template for ${student['first_name']} ${student['last_name']} '
              'on the server. Cached devices remove their copy on the next '
              'roster sync. Attendance records are kept.',
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('biometric-purge-reason'),
              controller: reasonController,
              decoration: const InputDecoration(
                labelText: 'Reason (recommended)',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('biometric-purge-confirm'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Withdraw & purge'),
          ),
        ],
      ),
    );
    final reason = reasonController.text.trim();
    reasonController.dispose();
    if (confirmed != true || !mounted) return;

    setState(() => _purging = true);
    try {
      final deleted = await ref
          .read(lectureSessionProvider.notifier)
          .withdrawAndPurgeStudentFaceData(
            studentId: student['student_id'] as String,
            reason: reason,
            client: _client,
          );
      if (!mounted) return;
      await _load();
      await _loadAudit();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Consent withdrawn and $deleted face template(s) purged.',
            ),
          ),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not purge face data: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _purging = false);
    }
  }

  String _consentLabel(Map<String, dynamic> row) {
    return switch (row['consent_status']) {
      'active' => 'Consent active (${row['consent_type']})',
      'withdrawn' => 'Consent withdrawn',
      _ => 'No consent on record',
    };
  }

  String _dateLabel(Object? value) {
    if (value is! String || value.isEmpty) return 'not set';
    return MaterialLocalizations.of(context)
        .formatShortDate(DateTime.parse(value).toLocal());
  }

  String _auditLabel(Map<String, dynamic> row) {
    final action = switch (row['action']) {
      'enrolled' => 'Enrolled',
      're_enrolled' => 'Re-enrolled',
      'consent_withdrawn' => 'Consent withdrawn',
      'purged' => 'Purged',
      'retention_purged' => 'Retention purge',
      _ => '${row['action']}',
    };
    return '$action · ${_dateLabel(row['created_at'])}';
  }

  @override
  Widget build(BuildContext context) {
    final retention = ref.watch(
      lectureSessionProvider.select(
        (state) => state.faceTemplateRetentionMonths,
      ),
    );
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        itemCount: _students.length +
            (_hasMore || _loadingMore || _students.isEmpty ? 1 : 0) +
            3,
        itemBuilder: (context, index) {
          if (index == 0) return _privacyCard(retention);
          if (index == 1) {
            return TextField(
              controller: _searchController,
              decoration: const InputDecoration(
                labelText: 'Search student name or code',
                prefixIcon: Icon(Icons.search),
                border: OutlineInputBorder(),
              ),
              onChanged: (_) => _scheduleSearch(),
            );
          }
          if (index == 2) return _auditTile();
          return _studentTile(index - 3);
        },
      ),
    );
  }

  Widget _privacyCard(int retention) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Biometric privacy',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 4),
            const Text(
              'Face templates are encrypted; only consent status, metadata and '
              'counts are shown here. Raw embeddings are never displayed or '
              'exported.',
            ),
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: TextField(
                    key: const Key('biometric-retention-months'),
                    controller: _retentionController,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: 'Retention after student leaves (months)',
                      helperText:
                          'Current school setting: $retention months. The '
                          'scheduled purge uses this value.',
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  key: const Key('biometric-retention-save'),
                  onPressed: _savingRetention ? null : _saveRetention,
                  child: _savingRetention
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Save'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _auditTile() {
    return ExpansionTile(
      title: const Text('Recent biometric audit'),
      subtitle: const Text('Who enrolled, withdrew consent or purged'),
      onExpansionChanged: (expanded) {
        if (expanded && _audit.isEmpty) unawaited(_loadAudit());
      },
      children: [
        if (_loadingAudit) const LinearProgressIndicator(),
        if (_auditError != null)
          ListTile(
            title: Text('Could not load audit: $_auditError'),
            trailing: TextButton(
              onPressed: _loadAudit,
              child: const Text('Retry'),
            ),
          ),
        ..._audit.map(
          (row) => ListTile(
            dense: true,
            leading: const Icon(Icons.history),
            title: Text(_auditLabel(row)),
            subtitle: Text(
              'Student ${row['student_id']} · actor '
              '${row['actor_id'] ?? 'scheduler'}, model '
              '${row['model_version'] ?? 'n/a'}',
            ),
          ),
        ),
        if (!_loadingAudit && _audit.isEmpty && _auditError == null)
          const ListTile(title: Text('No audit entries loaded.')),
      ],
    );
  }

  Widget _studentTile(int rowIndex) {
    if (_error != null && _students.isEmpty) {
      return ListTile(
        title: Text('Could not load students: $_error'),
        trailing: TextButton(onPressed: _load, child: const Text('Retry')),
      );
    }
    if (_loading && _students.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (rowIndex == _students.length) {
      if (_loadingMore) {
        return const Padding(
          padding: EdgeInsets.all(16),
          child: Center(child: CircularProgressIndicator()),
        );
      }
      if (_hasMore && _students.isNotEmpty) {
        return Center(
          child: TextButton(
            onPressed: () => _load(reset: false),
            child: const Text('Load more students'),
          ),
        );
      }
      return const ListTile(title: Text('No students found.'));
    }

    final student = _students[rowIndex];
    final consent = _consentLabel(student);
    final templates = student['active_template_count'] ?? 0;
    final lastAudit = student['last_audit_action'] == null
        ? ''
        : ' · last ${student['last_audit_action']}';
    final departed = student['departed_at'] == null
        ? ''
        : ' · departed ${_dateLabel(student['departed_at'])}';
    return ListTile(
      leading: Icon(
        student['consent_status'] == 'active'
            ? Icons.verified_user_outlined
            : Icons.shield_outlined,
        color: student['consent_status'] == 'active'
            ? Colors.green
            : Theme.of(context).colorScheme.outline,
      ),
      title: Text('${student['last_name']}, ${student['first_name']}'),
      subtitle: Text(
        '${student['student_code']} · $consent · '
        '$templates active template(s) · enrolled '
        '${_dateLabel(student['face_enrolled_at'])}$departed$lastAudit',
      ),
      isThreeLine: true,
      trailing: IconButton(
        key: Key('biometric-purge-${student['student_id']}'),
        tooltip: 'Withdraw consent and purge face data',
        onPressed: _purging ? null : () => _purge(student),
        icon: const Icon(Icons.delete_forever_outlined),
      ),
    );
  }
}

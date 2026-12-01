import 'package:flutter/material.dart';

import '../services/face_verification_config.dart';

/// Device-local identity-mode control used by the teacher monitor.
///
/// Face modes are visibly present but disabled when the face model asset is
/// missing, so an invigilator cannot lock a class into a mode the device cannot
/// perform. The caller is responsible for asking for the lecturer PIN before
/// persisting a change.
class IdentityModeSelector extends StatelessWidget {
  final IdentityMode selectedMode;
  final bool faceModelInstalled;
  final ValueChanged<IdentityMode> onChanged;

  const IdentityModeSelector({
    super.key,
    required this.selectedMode,
    required this.faceModelInstalled,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final mode in IdentityMode.values)
              ChoiceChip(
                key: Key('identity-mode-${mode.storageValue}'),
                label: Text(mode.label),
                selected: selectedMode == mode,
                onSelected: mode.usesFace && !faceModelInstalled
                    ? null
                    : mode == selectedMode
                        ? null
                        : (_) => onChanged(mode),
              ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          selectedMode.description,
          style: theme.textTheme.bodySmall,
        ),
        if (!faceModelInstalled) ...[
          const SizedBox(height: 6),
          Text(
            'Face identity modes are disabled because the face model file is '
            'not installed on this device. Teacher-attested mode works without '
            'a camera.',
            key: const Key('identity-mode-face-unavailable'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: const Color(0xFF92400E),
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ],
    );
  }
}

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../ui/common.dart';
import '../ui/labels.dart';
import 'licence.dart';

/// The home strip's licence line, or null when there is nothing to say
/// (checks off, no Hub, or a paid subscription with more than a week left).
String? licenceNotice(AppLocalizations l10n, LicenceView? v) => switch (v) {
  null => null,
  (state: LicenceState.trial, :final daysLeft, onTrial: _) => l10n.licenceTrialDays(daysLeft),
  (state: LicenceState.active, :final daysLeft, onTrial: _) when daysLeft <= 7 => l10n.licenceEndsIn(daysLeft),
  (state: LicenceState.active, daysLeft: _, onTrial: _) => null,
  (state: LicenceState.grace, :final daysLeft, :final onTrial) =>
    onTrial ? l10n.licenceTrialGrace(daysLeft) : l10n.licenceGrace(daysLeft),
  (state: LicenceState.expired, daysLeft: _, onTrial: _) => l10n.licenceReadOnly,
  (state: LicenceState.suspended, daysLeft: _, onTrial: _) => l10n.licenceSuspended,
};

/// Wraps the till: after the grace period (or when suspended) selling stops and this
/// explains why. Everything else in the app keeps working.
class LicenceGate extends ConsumerWidget {
  const LicenceGate({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(readOnlyProvider)) return child;
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final suspended = ref.watch(licenceViewProvider)?.state == LicenceState.suspended;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.tileSell)),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: FormWidth(
            child: Column(
              key: const Key('licence-locked'),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Icon(Icons.lock_outline, size: 56, color: theme.colorScheme.error),
                const SizedBox(height: 16),
                Text(
                  suspended ? l10n.licenceSuspended : l10n.licenceReadOnly,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 12),
                Text(
                  l10n.licenceReadOnlyBody,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

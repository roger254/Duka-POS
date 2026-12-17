import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../auth/session.dart';
import '../hub/auto_signup.dart';
import '../hub/device_link.dart';
import '../hub/email_signup_screen.dart';
import '../hub/hub_config.dart';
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

/// Wraps the till: after the grace period, when suspended, or with no licence at all,
/// selling stops and this explains why. Everything else in the app keeps working.
class LicenceGate extends ConsumerWidget {
  const LicenceGate({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(readOnlyProvider)) return child;
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final missing = ref.watch(licenceMissingProvider);
    final suspended = ref.watch(licenceViewProvider)?.state == LicenceState.suspended;
    // No Hub at all (a shop set up before sign-up was required): the owner connects it.
    final notConnected =
        missing && ref.watch(hubConfigProvider).value == null && ref.watch(deviceLinkProvider).value == null;
    final owner = ref.watch(sessionProvider)?.user.isOwner ?? false;
    final String title;
    final String body;
    if (missing) {
      title = l10n.licenceMissingTitle;
      body = notConnected ? l10n.licenceMissingBody : l10n.licenceMissingOffline;
    } else {
      title = suspended ? l10n.licenceSuspended : l10n.licenceReadOnly;
      body = l10n.licenceReadOnlyBody;
    }
    return Scaffold(
      appBar: AppBar(title: Text(l10n.tileSell)),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: FormWidth(
            child: Column(
              key: Key(missing ? 'licence-missing' : 'licence-locked'),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Icon(missing ? Icons.cloud_off_outlined : Icons.lock_outline, size: 56, color: theme.colorScheme.error),
                const SizedBox(height: 16),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 12),
                Text(
                  body,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                ),
                if (missing && !notConnected) ...[
                  const SizedBox(height: 20),
                  OutlinedButton.icon(
                    key: const Key('licence-retry'),
                    onPressed: () => ref.invalidate(licenceProvider),
                    icon: const Icon(Icons.refresh),
                    label: Text(l10n.mpesaRetry),
                  ),
                ],
                if (notConnected && owner) ...[
                  const SizedBox(height: 20),
                  FilledButton.icon(
                    key: const Key('licence-connect'),
                    onPressed: () async {
                      await Navigator.of(
                        context,
                      ).push(MaterialPageRoute<void>(builder: (_) => const EmailSignUpScreen(hubUrl: kDefaultHubUrl)));
                      ref.invalidate(licenceProvider);
                    },
                    icon: const Icon(Icons.mail_outline),
                    label: Text(l10n.licenceMissingConnect),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

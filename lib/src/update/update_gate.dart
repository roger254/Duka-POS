import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../auth/session.dart';
import '../ui/common.dart';
import '../ui/labels.dart';
import 'app_update.dart';
import 'windows_updater.dart';

/// The Play Store listing for this app. Opening it is how an Android device updates:
/// Play installs the new version itself.
const kPlayStoreUrl = 'https://play.google.com/store/apps/details?id=ke.dukapos.duka_pos';

/// Wraps the whole app: when the Hub says `force`, nothing else can be used until the
/// device updates. With `prompt` the app works and shows an "update available" dialog
/// once; the owner can carry on.
///
/// Both are decided by the Hub (admin -> Settings -> App updates), so turning the policy
/// off there lets devices back in at their next check.
class UpdateGate extends ConsumerStatefulWidget {
  const UpdateGate({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<UpdateGate> createState() => _UpdateGateState();
}

class _UpdateGateState extends ConsumerState<UpdateGate> {
  /// The prompt was shown for this combination, so it is not shown again every rebuild.
  String? _promptedFor;

  /// Windows: the update is being downloaded (0..1) before the swap. While true the
  /// button is disabled and shows how far it got.
  bool _downloading = false;
  double _progress = 0;

  Future<void> _openStore(String downloadUrl) async {
    // Windows: the admin's download link (a GitHub release asset), downloaded and
    // swapped in place. Android: Play, which installs the new version itself.
    if (defaultTargetPlatform == TargetPlatform.windows && downloadUrl.isNotEmpty) {
      await _downloadWindowsUpdate(downloadUrl);
      return;
    }
    final url = defaultTargetPlatform == TargetPlatform.android ? kPlayStoreUrl : downloadUrl;
    if (url.isEmpty) return;
    final uri = Uri.tryParse(url);
    if (uri != null) await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  /// Windows: download the zip, start the swap script, then quit so the swap can run.
  Future<void> _downloadWindowsUpdate(String url) async {
    final l10n = context.l10n;
    setState(() => _downloading = true);
    try {
      final updater = ref.read(windowsUpdaterProvider);
      final zip = await updater.download(url, onProgress: (p) => setState(() => _progress = p));
      if (!mounted) return;
      await updater.startSwap(zip);
      exit(0);
    } catch (e) {
      if (!mounted) return;
      setState(() => _downloading = false);
      showMessage(context, l10n.updateFailed('$e'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(appUpdateProvider).value ?? AppUpdateState.none;

    if (state.isForce) {
      return _ForceUpdateScreen(
        state: state,
        onOpen: _openStore,
        downloading: _downloading,
        progress: _progress,
      );
    }

    // The prompt only over a logged-in app: showing it on the login screen would cover
    // the PIN pad and nobody could get in to carry on.
    final loggedIn = ref.watch(sessionProvider) != null;
    if (state.isPrompt && loggedIn) {
      // One dialog per distinct answer: re-showing on every rebuild would nag.
      final key = '${state.minVersion}|${state.notes}';
      if (_promptedFor != key) {
        _promptedFor = key;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _showPrompt(state);
        });
      }
    }
    return widget.child;
  }

  Future<void> _showPrompt(AppUpdateState state) async {
    final l10n = context.l10n;
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        key: const Key('update-prompt'),
        icon: const Icon(Icons.system_update_alt),
        title: Text(l10n.updateAvailableTitle),
        content: Text(state.notes.isEmpty ? l10n.updateAvailableBody : state.notes),
        actions: [
          TextButton(
            key: const Key('update-later'),
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.updateLater),
          ),
          FilledButton(
            key: const Key('update-now'),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.updateNow),
          ),
        ],
      ),
    );
    if (yes == true) await _openStore(state.downloadUrl);
  }
}

/// The blocking screen: the Hub said this version must update before the app is used.
class _ForceUpdateScreen extends StatelessWidget {
  const _ForceUpdateScreen({
    required this.state,
    required this.onOpen,
    this.downloading = false,
    this.progress = 0,
  });

  final AppUpdateState state;
  final Future<void> Function(String url) onOpen;
  final bool downloading;
  final double progress;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: FormWidth(
            child: Column(
              key: const Key('update-force'),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Icon(Icons.system_update_alt, size: 56, color: theme.colorScheme.primary),
                const SizedBox(height: 16),
                Text(
                  l10n.updateForceTitle,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 12),
                Text(
                  state.notes.isEmpty ? l10n.updateForceBody(state.minVersion) : state.notes,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                ),
                if (downloading) ...[
                  const SizedBox(height: 16),
                  LinearProgressIndicator(value: progress > 0 ? progress : null),
                  const SizedBox(height: 8),
                  Text(
                    l10n.updateDownloading((progress * 100).round()),
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall,
                  ),
                ],
                const SizedBox(height: 24),
                FilledButton.icon(
                  key: const Key('update-open'),
                  onPressed: downloading ? null : () => onOpen(state.downloadUrl),
                  icon: const Icon(Icons.download),
                  label: Text(l10n.updateNow),
                ),
                const SizedBox(height: 12),
                Text(
                  l10n.updateForceHint,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

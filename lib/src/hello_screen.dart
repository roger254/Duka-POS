import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/app_localizations.dart';
import 'app_info.dart';

/// Phase 0 placeholder home screen.
///
/// ConsumerWidget = StatelessWidget that can read providers through `ref`.
/// `ref.watch` subscribes: if the provider's value changes, this widget rebuilds
/// (similar to an observer/listener in Java, but automatic).
class HelloScreen extends ConsumerWidget {
  const HelloScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final version = ref.watch(appVersionProvider);

    return Scaffold(
      appBar: AppBar(title: Text(l10n.appTitle)),
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.storefront, size: 72),
            const SizedBox(height: 16),
            Text(
              l10n.helloMessage,
              style: Theme.of(context).textTheme.headlineSmall,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(l10n.versionLabel(version)),
          ],
        ),
      ),
    );
  }
}

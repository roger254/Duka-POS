import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../app_info.dart';
import '../data/database.dart';
import '../shop/branding_widgets.dart';
import 'auth_providers.dart';
import 'auth_service.dart';
import 'pin_pad.dart';
import 'session.dart';

/// "Who are you?" -> PIN pad. Shown whenever nobody is logged in.
class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key, required this.settings});
  final ShopSettings settings;

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  int? _selectedId;
  String? _error;

  Future<void> _login(String pin) async {
    final userId = _selectedId;
    if (userId == null) return;
    final result = await ref.read(authServiceProvider).login(userId, pin);
    if (!mounted) return;
    // A switch over a sealed class: the compiler makes sure every case is handled.
    switch (result) {
      case LoginOk(:final session):
        ref.read(sessionProvider.notifier).signIn(session);
      case LoginWrongPin(:final attemptsLeft):
        setState(() => _error = 'Wrong PIN. $attemptsLeft attempt${attemptsLeft == 1 ? '' : 's'} left.');
      case LoginLockedOut(:final remaining):
        setState(() => _error = 'Too many wrong PINs. Try again in ${_describe(remaining)}.');
      case LoginUnknownUser():
        setState(() {
          _error = 'That account is no longer active.';
          _selectedId = null;
        });
    }
  }

  static String _describe(Duration d) {
    final s = d.inSeconds + (d.inMilliseconds % 1000 > 0 ? 1 : 0);
    return s >= 60 ? '${(s / 60).ceil()} min' : '$s s';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final users = ref.watch(loginUsersProvider);

    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Center(
            child: Column(
              children: [
                ShopLogo(bytes: widget.settings.logo, size: 80),
                const SizedBox(height: 12),
                Text(widget.settings.shopName, style: Theme.of(context).textTheme.headlineSmall),
                const SizedBox(height: 24),
                users.when(
                  loading: () => const CircularProgressIndicator(),
                  error: (e, _) => Text('Could not load staff: $e'),
                  data: (list) => _body(context, list),
                ),
                const SizedBox(height: 24),
                Text(l10n.versionLabel(ref.watch(appVersionProvider)), style: Theme.of(context).textTheme.bodySmall),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _body(BuildContext context, List<User> users) {
    // Only one account (just the owner)? Skip the "who are you" step.
    final selectedId = _selectedId ?? (users.length == 1 ? users.single.id : null);
    final selected = users.where((u) => u.id == selectedId).firstOrNull;

    if (selected == null) {
      return Column(
        children: [
          Text('Who is using the till?', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 16),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            alignment: WrapAlignment.center,
            children: [
              for (final u in users)
                SizedBox(
                  width: 140,
                  child: Card(
                    child: InkWell(
                      key: Key('login-user-${u.id}'),
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => setState(() {
                        _selectedId = u.id;
                        _error = null;
                      }),
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          children: [
                            CircleAvatar(child: Text(u.name.characters.first.toUpperCase())),
                            const SizedBox(height: 8),
                            Text(u.name, textAlign: TextAlign.center, overflow: TextOverflow.ellipsis),
                            if (u.isOwner) Text('Owner', style: Theme.of(context).textTheme.bodySmall),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      );
    }

    return Column(
      children: [
        Text('Hello ${selected.name}, enter your PIN', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 12),
        // A new key per user resets the pad's typed digits when switching user.
        PinPad(key: ValueKey('pin-pad-${selected.id}'), onSubmit: _login, errorText: _error),
        if (users.length > 1)
          TextButton(
            key: const Key('login-switch-user'),
            onPressed: () => setState(() {
              _selectedId = null;
              _error = null;
            }),
            child: const Text('Not you? Choose another person'),
          ),
      ],
    );
  }
}

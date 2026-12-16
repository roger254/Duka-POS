import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app_info.dart';
import '../data/database.dart';
import '../shop/branding_widgets.dart';
import '../ui/auth_layout.dart';
import '../ui/labels.dart';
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

  /// [userId] comes from the PIN pad being shown, not from [_selectedId]: with a single
  /// account the pick step is skipped and [_selectedId] stays null.
  Future<void> _login(int userId, String pin) async {
    final result = await ref.read(authServiceProvider).login(userId, pin);
    if (!mounted) return;
    final l10n = context.l10n;
    // A switch over a sealed class: the compiler makes sure every case is handled.
    switch (result) {
      case LoginOk(:final session):
        ref.read(sessionProvider.notifier).signIn(session);
      case LoginWrongPin(:final attemptsLeft):
        setState(() => _error = l10n.loginWrongPin(attemptsLeft));
      case LoginLockedOut(:final remaining):
        setState(() => _error = l10n.loginLockedOut(l10n.waitTime(remaining)));
      case LoginUnknownUser():
        setState(() {
          _error = l10n.loginInactive;
          _selectedId = null;
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final users = ref.watch(loginUsersProvider);

    return AuthLayout(
      watermark: widget.settings.logo,
      background: widget.settings.brandBackground,
      brand: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ShopLogo(bytes: widget.settings.logo, size: 72),
          const SizedBox(height: 20),
          Text(
            widget.settings.shopName,
            style: theme.textTheme.headlineMedium?.copyWith(color: Colors.white, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 6),
          Text(l10n.loginWelcome, style: theme.textTheme.titleMedium?.copyWith(color: Colors.white70)),
          const SizedBox(height: 2),
          Text(
            MaterialLocalizations.of(context).formatFullDate(DateTime.now()),
            style: theme.textTheme.bodyMedium?.copyWith(color: Colors.white70),
          ),
        ],
      ),
      footer: Text(l10n.versionLabel(ref.watch(appVersionProvider)), style: theme.textTheme.bodySmall),
      child: users.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Text(l10n.loadFailed('$e')),
        data: (list) => StepSwitcher(child: _body(context, list)),
      ),
    );
  }

  Widget _body(BuildContext context, List<User> users) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    // Only one account (just the owner)? Skip the "who are you" step.
    final selectedId = _selectedId ?? (users.length == 1 ? users.single.id : null);
    final selected = users.where((u) => u.id == selectedId).firstOrNull;

    if (selected == null) {
      return Column(
        key: const ValueKey('login-pick'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(l10n.loginWhoIsUsing, style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w600)),
          const SizedBox(height: 20),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final u in users)
                SizedBox(
                  width: 136,
                  child: Card(
                    margin: EdgeInsets.zero,
                    child: InkWell(
                      key: Key('login-user-${u.id}'),
                      borderRadius: BorderRadius.circular(24),
                      onTap: () => setState(() {
                        _selectedId = u.id;
                        _error = null;
                      }),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 18),
                        child: Column(
                          children: [
                            _Avatar(name: u.name, size: 48),
                            const SizedBox(height: 10),
                            Text(
                              u.name,
                              textAlign: TextAlign.center,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontWeight: FontWeight.w600),
                            ),
                            Text(
                              u.isOwner ? l10n.loginOwner : ' ',
                              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                            ),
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
      key: ValueKey('login-pin-${selected.id}'),
      children: [
        _Avatar(name: selected.name, size: 64),
        const SizedBox(height: 12),
        Text(
          l10n.loginEnterPin(selected.name),
          textAlign: TextAlign.center,
          style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 16),
        // A new key per user resets the pad's typed digits when switching user.
        PinPad(key: ValueKey('pin-pad-${selected.id}'), onSubmit: (pin) => _login(selected.id, pin), errorText: _error),
        if (users.length > 1)
          TextButton.icon(
            key: const Key('login-switch-user'),
            onPressed: () => setState(() {
              _selectedId = null;
              _error = null;
            }),
            icon: const Icon(Icons.arrow_back, size: 18),
            label: Text(l10n.loginNotYou),
          ),
      ],
    );
  }
}

/// Initial in a circle tinted with the shop colour.
class _Avatar extends StatelessWidget {
  const _Avatar({required this.name, required this.size});
  final String name;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [scheme.primary, Color.lerp(scheme.primary, scheme.tertiary, 0.6)!],
        ),
      ),
      child: Text(
        name.characters.first.toUpperCase(),
        style: TextStyle(color: scheme.onPrimary, fontSize: size * 0.42, fontWeight: FontWeight.w700),
      ),
    );
  }
}

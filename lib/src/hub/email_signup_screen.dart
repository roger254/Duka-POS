import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/session.dart';
import '../core/errors.dart';
import '../shop/shop_settings_repository.dart';
import '../ui/common.dart';
import '../ui/labels.dart';
import 'hub_client.dart';
import 'hub_config.dart';

final _email = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

/// The owner connects the shop to the Hub with a code sent to their email. The Hub
/// then creates the shop's account, API key and free trial. Pops with the saved [HubConfig].
class EmailSignUpScreen extends ConsumerStatefulWidget {
  const EmailSignUpScreen({super.key, required this.hubUrl, this.shopName});

  final String hubUrl;

  /// The name typed in the setup wizard, before the shop is saved on this device.
  final String? shopName;

  @override
  ConsumerState<EmailSignUpScreen> createState() => _EmailSignUpScreenState();
}

class _EmailSignUpScreenState extends ConsumerState<EmailSignUpScreen> {
  final _emailField = TextEditingController();
  final _code = TextEditingController();
  String? _sentTo;
  bool _busy = false;

  @override
  void dispose() {
    _emailField.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final l10n = context.l10n;
    setState(() => _busy = true);
    final email = _emailField.text.trim().toLowerCase();
    final ok = await runGuarded(context, () async {
      if (!_email.hasMatch(email)) throw UserInputException(l10n.hubEmailInvalid);
      final url = HubConfig.parseUrl(widget.hubUrl);
      final shop = ref.read(shopSettingsProvider).value;
      await ref
          .read(hubClientProvider)
          .startEmailSignUp(
            url,
            email: email,
            shopName: shop?.shopName ?? widget.shopName ?? '',
            ownerName: ref.read(sessionProvider)?.user.name,
            ownerPhone: shop?.phone,
          );
    });
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (ok) {
        _sentTo = email;
        _code.clear();
      }
    });
  }

  Future<void> _verify() async {
    final l10n = context.l10n;
    final navigator = Navigator.of(context);
    setState(() => _busy = true);
    HubConfig? saved;
    await runGuarded(context, () async {
      final code = _code.text.trim();
      if (!RegExp(r'^\d{6}$').hasMatch(code)) throw UserInputException(l10n.hubEmailCodeInvalid);
      final url = HubConfig.parseUrl(widget.hubUrl);
      final config = await ref.read(hubClientProvider).verifyEmailSignUp(url, email: _sentTo!, code: code);
      await ref.read(hubConfigProvider.notifier).save(config);
      saved = config;
    });
    if (!mounted) return;
    setState(() => _busy = false);
    if (saved != null) {
      showMessage(context, l10n.hubEmailDone);
      navigator.pop(saved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final muted = TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant);
    final spinner = const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2));
    final sentTo = _sentTo;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.hubEmailTitle)),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: FormWidth(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: sentTo == null
                  ? [
                      Text(l10n.hubEmailIntro, style: muted),
                      const SizedBox(height: 20),
                      TextField(
                        key: const Key('hub-email'),
                        controller: _emailField,
                        keyboardType: TextInputType.emailAddress,
                        autocorrect: false,
                        maxLength: 254,
                        decoration: InputDecoration(labelText: l10n.hubEmailLabel, counterText: ''),
                        onSubmitted: (_) => _busy ? null : _send(),
                      ),
                      const SizedBox(height: 20),
                      FilledButton(
                        key: const Key('hub-email-send'),
                        onPressed: _busy ? null : _send,
                        child: _busy ? spinner : Text(l10n.hubEmailSend),
                      ),
                    ]
                  : [
                      Text(l10n.hubEmailCodeSent(sentTo), key: const Key('hub-email-sent'), style: muted),
                      const SizedBox(height: 20),
                      TextField(
                        key: const Key('hub-email-code'),
                        controller: _code,
                        keyboardType: TextInputType.number,
                        // Digits only, 6 at most: a stray barcode scan can't fill it with junk.
                        inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
                        style: const TextStyle(fontSize: 22, letterSpacing: 6, fontWeight: FontWeight.w600),
                        decoration: InputDecoration(labelText: l10n.hubEmailCodeLabel, counterText: ''),
                        onSubmitted: (_) => _busy ? null : _verify(),
                      ),
                      const SizedBox(height: 20),
                      FilledButton(
                        key: const Key('hub-email-verify'),
                        onPressed: _busy ? null : _verify,
                        child: _busy ? spinner : Text(l10n.hubEmailVerify),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          TextButton(
                            key: const Key('hub-email-change'),
                            onPressed: _busy ? null : () => setState(() => _sentTo = null),
                            child: Text(l10n.hubEmailChange),
                          ),
                          TextButton(
                            key: const Key('hub-email-resend'),
                            onPressed: _busy ? null : _send,
                            child: Text(l10n.hubEmailResend),
                          ),
                        ],
                      ),
                    ],
            ),
          ),
        ),
      ),
    );
  }
}

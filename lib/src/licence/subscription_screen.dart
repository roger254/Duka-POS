import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/errors.dart';
import '../core/money.dart';
import '../hub/hub_client.dart';
import '../hub/hub_config.dart';
import '../shop/shop_settings_repository.dart';
import '../ui/common.dart';
import '../ui/labels.dart';
import 'licence.dart';
import 'licence_widgets.dart';

/// Paying Duka POS directly (M-Pesa) is for the website and desktop builds only. In the
/// Play build Google's payments policy requires Play Billing, so no price, link or button
/// for paying another way may appear there. Force with `--dart-define=DUKA_DIRECT_BILLING=on|off`.
final directBillingProvider = Provider<bool>(
  (ref) => switch (const String.fromEnvironment('DUKA_DIRECT_BILLING')) {
    'on' => true,
    'off' => false,
    _ => !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS),
  },
);

final billingOfferProvider = FutureProvider.autoDispose<BillingOffer?>((ref) async {
  final config = await ref.watch(hubConfigProvider.future);
  if (config == null) return null;
  return ref.watch(hubClientProvider).getBillingPlans(config);
});

/// How often the screen asks the Hub whether the prompt was paid, and for how long.
const _pollEvery = Duration(seconds: 3);
const _pollFor = Duration(minutes: 3);

/// The shop's subscription: status for everyone; plans and "Pay with M-Pesa" on desktop.
class SubscriptionScreen extends ConsumerStatefulWidget {
  const SubscriptionScreen({super.key});

  @override
  ConsumerState<SubscriptionScreen> createState() => _SubscriptionScreenState();
}

class _SubscriptionScreenState extends ConsumerState<SubscriptionScreen> {
  final _phone = TextEditingController();
  String? _plan;
  bool _busy = false;
  SubscriptionPayment? _payment;

  @override
  void initState() {
    super.initState();
    _phone.text = ref.read(shopSettingsProvider).value?.phone ?? '';
  }

  @override
  void dispose() {
    _phone.dispose();
    super.dispose();
  }

  Future<void> _pay() async {
    final l10n = context.l10n;
    final config = ref.read(hubConfigProvider).value;
    if (config == null || _plan == null) return;
    final client = ref.read(hubClientProvider);
    setState(() => _busy = true);
    await runGuarded(context, () async {
      if (_phone.text.trim().isEmpty) throw UserInputException(l10n.subPhoneNeeded);
      var payment = await client.startSubscriptionPayment(config, plan: _plan!, phone: _phone.text.trim());
      if (mounted) setState(() => _payment = payment);
      final until = DateTime.now().add(_pollFor);
      while (!payment.isFinal && DateTime.now().isBefore(until)) {
        await Future<void>.delayed(_pollEvery);
        if (!mounted) return;
        payment = await client.getSubscriptionPayment(config, payment.requestId);
        if (mounted) setState(() => _payment = payment);
      }
      if (!mounted) return;
      if (payment.extended) {
        ref.invalidate(licenceProvider); // fetches the new licence from the Hub
        showMessage(context, l10n.subPaid);
      } else if (payment.isFinal) {
        showMessage(context, l10n.subNotPaid(payment.resultDesc ?? payment.status));
      } else {
        showMessage(context, l10n.subStillWaiting);
      }
    });
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final muted = TextStyle(color: theme.colorScheme.onSurfaceVariant);
    final m = MaterialLocalizations.of(context);
    final licence = ref.watch(licenceProvider).value;
    final view = ref.watch(licenceViewProvider);
    final direct = ref.watch(directBillingProvider);
    final hasHub = ref.watch(hubConfigProvider).value != null;

    return Scaffold(
      appBar: AppBar(title: Text(l10n.subTitle)),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: FormWidth(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: licence == null
                        ? Text(l10n.subNoLicence, key: const Key('sub-none'), style: muted)
                        : Column(
                            key: const Key('sub-status'),
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                licence.onTrial
                                    ? l10n.subTrialUntil(m.formatMediumDate(licence.paidUntil.toLocal()))
                                    : l10n.subPaidUntil(m.formatMediumDate(licence.paidUntil.toLocal())),
                                style: theme.textTheme.titleMedium,
                              ),
                              if (licenceNotice(l10n, view) case final notice?) ...[
                                const SizedBox(height: 6),
                                Text(notice, style: muted),
                              ],
                            ],
                          ),
                  ),
                ),
                if (direct && hasHub) ...[const SizedBox(height: 16), _payCard(context)],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _payCard(BuildContext context) {
    final l10n = context.l10n;
    final muted = TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant);
    final offer = ref.watch(billingOfferProvider);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: offer.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => Text(l10n.loadFailed('$e'), style: muted),
          data: (o) {
            if (o == null || !o.mpesa || o.plans.isEmpty) {
              return Text(l10n.subPayNotReady, key: const Key('sub-pay-off'), style: muted);
            }
            _plan ??= o.plans.first.code;
            final payment = _payment;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(l10n.subPayTitle, style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final p in o.plans)
                      ChoiceChip(
                        key: Key('sub-plan-${p.code}'),
                        label: Text(
                          p.period == 'year'
                              ? l10n.subPerYear(p.name, Money.shillings(p.price).format())
                              : l10n.subPerMonth(p.name, Money.shillings(p.price).format()),
                        ),
                        selected: _plan == p.code,
                        onSelected: _busy ? null : (_) => setState(() => _plan = p.code),
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                TextField(
                  key: const Key('sub-phone'),
                  controller: _phone,
                  enabled: !_busy,
                  keyboardType: TextInputType.phone,
                  // A stray barcode scan can't fill it with junk.
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'[0-9+ ]')),
                    LengthLimitingTextInputFormatter(16),
                  ],
                  decoration: InputDecoration(labelText: l10n.subPhoneLabel),
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  key: const Key('sub-pay'),
                  onPressed: _busy ? null : _pay,
                  icon: _busy
                      ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.phone_android),
                  label: Text(l10n.subPay),
                ),
                if (payment != null && !payment.isFinal) ...[
                  const SizedBox(height: 12),
                  Text(l10n.subCheckPhone(payment.amount), key: const Key('sub-waiting'), style: muted),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

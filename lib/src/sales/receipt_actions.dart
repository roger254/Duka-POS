import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/session.dart';
import '../core/money.dart';
import '../shop/shop_settings_repository.dart';
import '../ui/common.dart';
import '../ui/labels.dart';
import 'receipt.dart';
import 'sales_providers.dart';

/// Builds the receipt for [saleId] and hands it to the share sheet, as a PDF or
/// as a picture (for WhatsApp). Shows a message instead of crashing on failure.
Future<void> shareReceipt(BuildContext context, WidgetRef ref, int saleId, {required bool asImage}) async {
  final l10n = context.l10n;
  final material = MaterialLocalizations.of(context);
  final bundle = DefaultAssetBundle.of(context);
  final session = ref.read(sessionProvider);
  if (session == null) return;
  try {
    final view = await ref.read(salesServiceProvider).getSale(session, saleId);
    final shop = await ref.read(shopSettingsRepositoryProvider).watch().first;
    if (view == null || shop == null) return;
    final at = view.sale.createdAt;
    final receipt = buildReceipt(
      view: view,
      shop: shop,
      l10n: l10n,
      when: '${material.formatShortDate(at)}  ${material.formatTimeOfDay(TimeOfDay.fromDateTime(at))}',
    );
    final pdf = await receiptPdf(receipt, await ReceiptFonts.load(bundle));
    final sharer = ref.read(receiptSharerProvider);
    if (asImage) {
      await sharer.shareImage(pdf, receiptFileName(saleId, 'png'));
    } else {
      await sharer.sharePdf(pdf, receiptFileName(saleId, 'pdf'));
    }
  } catch (e) {
    // Sharing depends on the device (no share target, storage full...). The sale
    // itself is already saved, so this is only ever a message.
    if (context.mounted) showMessage(context, l10n.receiptShareFailed('$e'));
  }
}

/// The two receipt buttons, used on the sale details screen and after a sale.
class ReceiptButtons extends ConsumerWidget {
  const ReceiptButtons({super.key, required this.saleId, this.keyPrefix = 'sale'});
  final int saleId;

  /// Keys become `<prefix>-share-pdf` / `<prefix>-share-image`.
  final String keyPrefix;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      alignment: WrapAlignment.center,
      children: [
        OutlinedButton.icon(
          key: Key('$keyPrefix-share-image'),
          icon: const Icon(Icons.image_outlined),
          label: Text(l10n.receiptShareImage),
          onPressed: () => shareReceipt(context, ref, saleId, asImage: true),
        ),
        OutlinedButton.icon(
          key: Key('$keyPrefix-share-pdf'),
          icon: const Icon(Icons.picture_as_pdf_outlined),
          label: Text(l10n.receiptSharePdf),
          onPressed: () => shareReceipt(context, ref, saleId, asImage: false),
        ),
      ],
    );
  }
}

/// Shown after a completed sale: change or M-Pesa receipt, share buttons, New sale.
class SaleDoneDialog extends StatelessWidget {
  const SaleDoneDialog({
    super.key,
    required this.saleId,
    required this.change,
    this.paidByMpesa = false,
    this.mpesaReceipt,
  });

  final int saleId;
  final Money change;
  final bool paidByMpesa;
  final String? mpesaReceipt;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(l10n.saleDoneTitle),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (paidByMpesa) ...[
              Text(l10n.saleDonePaidMpesa, style: theme.textTheme.titleMedium),
              if (mpesaReceipt != null && mpesaReceipt!.isNotEmpty)
                Text(
                  l10n.saleDoneReceiptCode(mpesaReceipt!),
                  key: const Key('done-mpesa-receipt'),
                  style: theme.textTheme.headlineSmall,
                ),
            ] else ...[
              Text(
                change.isZero ? l10n.saleDoneNoChange : l10n.saleDoneGiveChange,
                style: theme.textTheme.titleMedium,
              ),
              if (!change.isZero)
                Text(change.format(), key: const Key('done-change'), style: theme.textTheme.displaySmall),
            ],
            const SizedBox(height: 16),
            ReceiptButtons(saleId: saleId, keyPrefix: 'done'),
          ],
        ),
      ),
      actions: [
        FilledButton(
          key: const Key('done-new-sale'),
          autofocus: true, // Enter (or the scanner's Enter) closes it and starts the next sale
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.saleDoneNewSale),
        ),
      ],
    );
  }
}

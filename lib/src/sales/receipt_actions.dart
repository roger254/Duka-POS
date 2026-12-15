import 'package:flutter/foundation.dart';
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
  final build = _pdfBuilder(context, ref, saleId);
  try {
    final pdf = await build();
    if (pdf == null) return;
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

/// Captures what's needed from [context] up front, then builds the receipt PDF
/// (null when the sale or shop is missing).
Future<Uint8List?> Function() _pdfBuilder(BuildContext context, WidgetRef ref, int saleId) {
  final l10n = context.l10n;
  final material = MaterialLocalizations.of(context);
  final bundle = DefaultAssetBundle.of(context);
  final session = ref.read(sessionProvider);
  return () async {
    if (session == null) return null;
    final view = await ref.read(salesServiceProvider).getSale(session, saleId);
    final shop = await ref.read(shopSettingsRepositoryProvider).watch().first;
    if (view == null || shop == null) return null;
    final at = view.sale.createdAt;
    final receipt = buildReceipt(
      view: view,
      shop: shop,
      l10n: l10n,
      when: '${material.formatShortDate(at)}  ${material.formatTimeOfDay(TimeOfDay.fromDateTime(at))}',
    );
    return receiptPdf(receipt, await ReceiptFonts.load(bundle));
  };
}

/// Shows the receipt on screen as a picture (works without any share target,
/// e.g. on a Windows till).
Future<void> viewReceipt(BuildContext context, WidgetRef ref, int saleId) {
  final build = _pdfBuilder(context, ref, saleId);
  final sharer = ref.read(receiptSharerProvider);
  final picture = build().then<Uint8List?>((pdf) async => pdf == null ? null : await sharer.preview(pdf));
  return showDialog<void>(
    context: context,
    builder: (context) => Dialog(
      key: const Key('receipt-view'),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420, maxHeight: 720),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: FutureBuilder<Uint8List?>(
                future: picture,
                builder: (context, snap) => switch (snap) {
                  AsyncSnapshot(hasError: true, :final error) => Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(context.l10n.receiptShareFailed('$error')),
                  ),
                  AsyncSnapshot(connectionState: ConnectionState.done, data: final png?) => InteractiveViewer(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(16),
                      child: Image.memory(png, key: const Key('receipt-image'), fit: BoxFit.fitWidth),
                    ),
                  ),
                  AsyncSnapshot(connectionState: ConnectionState.done) => const SizedBox(height: 24),
                  _ => const Padding(padding: EdgeInsets.all(48), child: CircularProgressIndicator()),
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: Wrap(
                spacing: 8,
                alignment: WrapAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text(MaterialLocalizations.of(context).closeButtonLabel),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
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
        FilledButton.tonalIcon(
          key: Key('$keyPrefix-view-receipt'),
          icon: const Icon(Icons.receipt_long_outlined),
          label: Text(l10n.receiptView),
          onPressed: () => viewReceipt(context, ref, saleId),
        ),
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

/// A green circle that pops in with a tick drawn inside it.
class _SuccessTick extends StatelessWidget {
  const _SuccessTick();

  @override
  Widget build(BuildContext context) {
    final green = Colors.green.shade600;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 700),
      builder: (context, t, _) {
        final pop = Curves.elasticOut.transform((t * 1.4).clamp(0.0, 1.0));
        final draw = Curves.easeOut.transform(((t - 0.35) / 0.65).clamp(0.0, 1.0));
        return Transform.scale(
          scale: pop,
          child: Container(
            width: 88,
            height: 88,
            decoration: BoxDecoration(
              color: green.withValues(alpha: 0.15),
              shape: BoxShape.circle,
              border: Border.all(color: green, width: 3),
            ),
            child: CustomPaint(painter: _TickPainter(draw, green)),
          ),
        );
      },
    );
  }
}

class _TickPainter extends CustomPainter {
  _TickPainter(this.progress, this.colour);
  final double progress;
  final Color colour;

  @override
  void paint(Canvas canvas, Size size) {
    if (progress <= 0) return;
    final path = Path()
      ..moveTo(size.width * 0.28, size.height * 0.52)
      ..lineTo(size.width * 0.44, size.height * 0.67)
      ..lineTo(size.width * 0.73, size.height * 0.36);
    final metric = path.computeMetrics().first;
    canvas.drawPath(
      metric.extractPath(0, metric.length * progress),
      Paint()
        ..color = colour
        ..style = PaintingStyle.stroke
        ..strokeWidth = 7
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_TickPainter old) => old.progress != progress || old.colour != colour;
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
    final scheme = theme.colorScheme;
    // Big and bold so the cashier (and the customer across the counter) can read it.
    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(28, 32, 28, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const _SuccessTick(),
              const SizedBox(height: 16),
              Text(l10n.saleDoneTitle, style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(height: 12),
              if (paidByMpesa) ...[
                Text(l10n.saleDonePaidMpesa, style: theme.textTheme.titleMedium),
                if (mpesaReceipt != null && mpesaReceipt!.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      l10n.saleDoneReceiptCode(mpesaReceipt!),
                      key: const Key('done-mpesa-receipt'),
                      style: theme.textTheme.headlineSmall?.copyWith(color: scheme.primary),
                    ),
                  ),
              ] else ...[
                Text(
                  change.isZero ? l10n.saleDoneNoChange : l10n.saleDoneGiveChange,
                  style: theme.textTheme.titleMedium,
                ),
                if (!change.isZero)
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      change.format(),
                      key: const Key('done-change'),
                      style: theme.textTheme.displayLarge?.copyWith(fontWeight: FontWeight.w800, color: scheme.primary),
                    ),
                  ),
              ],
              const SizedBox(height: 24),
              ReceiptButtons(saleId: saleId, keyPrefix: 'done'),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  key: const Key('done-new-sale'),
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
                  autofocus: true, // Enter (or the scanner's Enter) closes it and starts the next sale
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.add_shopping_cart),
                  label: Text(l10n.saleDoneNewSale),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

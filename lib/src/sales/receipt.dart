import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';

import '../../l10n/app_localizations.dart';
import '../core/money.dart';
import '../core/quantity.dart';
import '../core/tax.dart';
import '../data/database.dart';
import '../ui/labels.dart';
import 'sales_service.dart';

/// One item row on the receipt.
typedef ReceiptItem = ({String name, String detail, String amount});

/// Everything printed on a receipt, as plain text, in order.
///
/// Building this first (instead of drawing the PDF straight from the sale) keeps
/// the content testable without opening a PDF, and lets the PDF, the image and,
/// later, a thermal printer all print the same thing.
class Receipt {
  const Receipt({
    required this.shopName,
    required this.logo,
    required this.header,
    required this.title,
    required this.meta,
    required this.items,
    required this.totalLabel,
    required this.total,
    required this.vatLines,
    required this.paymentLines,
    required this.footer,
    required this.cancelled,
    this.accentArgb,
  });

  /// The shop's theme colour (0xAARRGGBB) for the shop name and top band on
  /// shared receipts. A thermal printer will just print it dark.
  final int? accentArgb;

  final String shopName;
  final Uint8List? logo;

  /// Location, phone, KRA PIN (only the ones the shop filled in).
  final List<String> header;
  final String title;

  /// Date/time and who served.
  final List<String> meta;
  final List<ReceiptItem> items;
  final String totalLabel;
  final String total;

  /// One line per tax class, e.g. "VAT B 16%: KES 41.38".
  final List<String> vatLines;
  final List<String> paymentLines;
  final List<String> footer;

  /// Non-null = this sale was cancelled; the text says by whom and why.
  final String? cancelled;
}

/// Works out the receipt text for [view]. [when] is the formatted date and time
/// (screens format it with the device locale).
Receipt buildReceipt({
  required SaleView view,
  required ShopSettings shop,
  required AppLocalizations l10n,
  required String when,
}) {
  // VAT per tax class, added up from the lines (each line's VAT was rounded when sold).
  final vatByCode = <String, (int rateBp, Money vat)>{};
  for (final line in view.lines) {
    final previous = vatByCode[line.taxCode]?.$2 ?? Money.zero;
    vatByCode[line.taxCode] = (line.taxRateBp, previous + Money.cents(line.vatCents));
  }
  final codes = vatByCode.keys.toList()..sort();

  return Receipt(
    accentArgb: shop.themeSeedArgb,
    shopName: shop.shopName,
    logo: shop.logo,
    header: [
      ?shop.location,
      if (shop.phone != null) l10n.receiptPhone(shop.phone!),
      if (shop.kraPin != null) l10n.receiptKraPin(shop.kraPin!),
    ],
    title: l10n.saleTitle(view.sale),
    meta: [when, l10n.saleServedBy(view.cashierName)],
    items: [
      for (final line in view.lines)
        (
          name: line.productName,
          detail: l10n.sellPriceEach(
            '${Quantity.milli(line.qtyMilli).format()} ${line.unit}',
            Money.cents(line.unitPriceCents).format(),
          ),
          amount: '${Money.cents(line.lineTotalCents).formatAmount()} ${line.taxCode}',
        ),
    ],
    totalLabel: l10n.sellTotal.toUpperCase(),
    total: view.total.format(),
    vatLines: [
      for (final code in codes)
        l10n.receiptVatLine(code, formatRate(vatByCode[code]!.$1), vatByCode[code]!.$2.format()),
    ],
    paymentLines: [
      for (final p in view.payments)
        if (p.method == PaymentMethod.cash)
          l10n.salePaidCash(
            Money.cents(p.tenderedCents ?? p.amountCents).format(),
            Money.cents(p.changeCents ?? 0).format(),
          )
        else if (p.method == PaymentMethod.mpesa)
          (p.reference != null && p.reference!.isNotEmpty) ? l10n.salePaidMpesa(p.reference!) : l10n.salePaidMpesaNoRef,
    ],
    footer: [l10n.receiptPricesIncludeVat, ?shop.receiptFooter],
    cancelled: view.isCancelled
        ? l10n.saleCancelledBy(view.cancelledByName ?? '?', view.sale.cancelReason ?? '')
        : null,
  );
}

/// The font receipts are drawn with: Noto Sans (bundled in assets/fonts, SIL Open
/// Font License). The PDF's built-in Helvetica only knows Western European letters
/// and logs "Helvetica has no Unicode support" on every receipt.
class ReceiptFonts {
  ReceiptFonts._(this.regular, this.bold, this._chars);

  final pw.Font regular;
  final pw.Font bold;

  /// Every character the font can draw.
  final Set<int> _chars;

  static ReceiptFonts? _cached;

  /// Loads the fonts once (about 1.2 MB) and keeps them for the next receipt.
  static Future<ReceiptFonts> load(AssetBundle bundle) async {
    final cached = _cached;
    if (cached != null) return cached;
    final regular = await bundle.load('assets/fonts/NotoSans-Regular.ttf');
    final bold = await bundle.load('assets/fonts/NotoSans-Bold.ttf');
    return _cached = ReceiptFonts._(
      pw.Font.ttf(regular),
      pw.Font.ttf(bold),
      TtfParser(regular).charToGlyphIndexMap.keys.toSet(),
    );
  }

  /// Replaces characters the font doesn't have (e.g. emoji) with "?", so nothing
  /// silently disappears from a receipt.
  String safe(String text) => String.fromCharCodes(text.runes.map((r) => r == 0x20 || _chars.contains(r) ? r : 0x3F));
}

/// Lays the receipt out on an 80 mm till-roll page (the page grows with the content),
/// so the PDF already looks like a printed till slip.
Future<Uint8List> receiptPdf(Receipt r, ReceiptFonts fonts) {
  final doc = pw.Document(
    title: r.title,
    creator: 'Duka POS',
    theme: pw.ThemeData.withFont(base: fonts.regular, bold: fonts.bold),
  );
  pw.Widget text(String s, {double size = 8, bool bold = false, pw.TextAlign align = pw.TextAlign.left}) => pw.Text(
    fonts.safe(s),
    textAlign: align,
    style: pw.TextStyle(fontSize: size, fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal),
  );
  pw.Widget centred(String s, {double size = 8, bool bold = false}) => pw.Center(
    child: text(s, size: size, bold: bold, align: pw.TextAlign.center),
  );
  final rule = pw.Divider(thickness: 0.5, height: 8);

  doc.addPage(
    pw.Page(
      pageFormat: PdfPageFormat.roll80,
      build: (_) => pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          if (r.accentArgb != null) ...[
            pw.Container(height: 4, color: PdfColor.fromInt(r.accentArgb!)),
            pw.SizedBox(height: 6),
          ],
          if (r.logo != null) pw.Center(child: pw.Image(pw.MemoryImage(r.logo!), height: 40, fit: pw.BoxFit.contain)),
          pw.Center(
            child: pw.Text(
              fonts.safe(r.shopName),
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(
                fontSize: 11,
                fontWeight: pw.FontWeight.bold,
                color: r.accentArgb == null ? null : PdfColor.fromInt(r.accentArgb!),
              ),
            ),
          ),
          for (final h in r.header) centred(h),
          rule,
          centred(r.title, size: 9, bold: true),
          for (final m in r.meta) centred(m),
          if (r.cancelled != null) ...[pw.SizedBox(height: 4), centred(r.cancelled!, size: 9, bold: true)],
          rule,
          for (final item in r.items)
            pw.Padding(
              padding: const pw.EdgeInsets.only(bottom: 3),
              child: pw.Row(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Expanded(
                    child: pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [text(item.name), text(item.detail, size: 7)],
                    ),
                  ),
                  text(item.amount),
                ],
              ),
            ),
          rule,
          pw.Row(
            children: [
              pw.Expanded(child: text(r.totalLabel, size: 10, bold: true)),
              text(r.total, size: 10, bold: true),
            ],
          ),
          for (final v in r.vatLines) text(v, size: 7, align: pw.TextAlign.right),
          pw.SizedBox(height: 4),
          for (final p in r.paymentLines) text(p, align: pw.TextAlign.right),
          rule,
          for (final f in r.footer) centred(f, size: 7),
        ],
      ),
    ),
  );
  return doc.save();
}

/// File name like "receipt-12.pdf".
String receiptFileName(int saleId, String extension) => 'receipt-$saleId.$extension';

/// Sends a receipt to another app (WhatsApp, email, Files...) through the
/// system share sheet. An interface so widget tests can swap in a fake: the
/// real one needs platform plugins that don't exist in `flutter test`.
abstract interface class ReceiptSharer {
  Future<void> sharePdf(Uint8List pdf, String fileName);

  /// Turns the first page of [pdf] into a PNG picture and shares that.
  /// WhatsApp shows pictures inline, which customers read more easily than a PDF.
  Future<void> shareImage(Uint8List pdf, String fileName);

  /// The first page of [pdf] as PNG bytes, for showing the receipt on screen.
  Future<Uint8List> preview(Uint8List pdf);
}

class PlatformReceiptSharer implements ReceiptSharer {
  const PlatformReceiptSharer();

  @override
  Future<void> sharePdf(Uint8List pdf, String fileName) => _share(pdf, fileName, 'application/pdf');

  @override
  Future<void> shareImage(Uint8List pdf, String fileName) async {
    // 200 dpi: sharp on a phone screen, still a small file (about 100-300 KB).
    final page = await Printing.raster(pdf, pages: const [0], dpi: 200).first;
    await _share(await page.toPng(), fileName, 'image/png');
  }

  @override
  Future<Uint8List> preview(Uint8List pdf) async {
    final page = await Printing.raster(pdf, pages: const [0], dpi: 150).first;
    return page.toPng();
  }

  /// Writes to the app's temp folder first: every platform's share sheet can
  /// take a real file, while in-memory data isn't supported everywhere.
  Future<void> _share(Uint8List bytes, String fileName, String mimeType) async {
    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}${Platform.pathSeparator}$fileName');
    await file.writeAsBytes(bytes, flush: true);
    await SharePlus.instance.share(ShareParams(files: [XFile(file.path, mimeType: mimeType)]));
  }
}

final receiptSharerProvider = Provider<ReceiptSharer>((ref) => const PlatformReceiptSharer());

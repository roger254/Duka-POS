import 'dart:convert';

import 'package:duka_pos/l10n/app_localizations.dart';
import 'package:duka_pos/src/data/database.dart';
import 'package:duka_pos/src/sales/receipt.dart';
import 'package:duka_pos/src/sales/sales_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  final when = DateTime(2026, 12, 14, 10, 30);

  ShopSettings shop({String? phone, String? location, String? kraPin, String? footer}) => ShopSettings(
    id: 1,
    shopName: 'Mama Njeri Hardware',
    themeSeedArgb: 0xFF1F6F43,
    createdAt: when,
    phone: phone,
    location: location,
    kraPin: kraPin,
    receiptFooter: footer,
    showIntro: true,
  );

  SaleLine line(
    int id,
    String name,
    int qtyMilli,
    int priceCents,
    String code,
    int rateBp,
    int totalCents,
    int vatCents,
  ) => SaleLine(
    id: id,
    saleId: 7,
    productId: id,
    productName: name,
    unit: 'pc',
    qtyMilli: qtyMilli,
    unitPriceCents: priceCents,
    taxCode: code,
    taxRateBp: rateBp,
    lineTotalCents: totalCents,
    vatCents: vatCents,
  );

  // Bulb 2 x 150 (B 16%), cable 2.5 m x 120 (B 16%), maize flour 1 x 200 (E exempt, 0%).
  SaleView view({bool cancelled = false}) => SaleView(
    sale: Sale(
      id: 7,
      status: cancelled ? SaleStatus.cancelled : SaleStatus.paid,
      userId: 2,
      totalCents: 80000,
      vatCents: 8276,
      createdAt: when,
      paidAt: when,
      cancelReason: cancelled ? 'Wrong item' : null,
    ),
    cashierName: 'Brian',
    cancelledByName: cancelled ? 'Amina' : null,
    lines: [
      line(1, 'Bulb 9W', 2000, 15000, 'B', 1600, 30000, 4138),
      line(2, 'Cable 2.5mm', 2500, 12000, 'B', 1600, 30000, 4138),
      line(3, 'Maize flour 2kg', 1000, 20000, 'E', 0, 20000, 0),
    ],
    payments: [
      Payment(
        id: 1,
        saleId: 7,
        method: PaymentMethod.cash,
        amountCents: 80000,
        tenderedCents: 100000,
        changeCents: 20000,
        createdAt: when,
      ),
    ],
  );

  test('receipt text: shop details, items, VAT per tax class, cash and change', () {
    final r = buildReceipt(
      view: view(),
      shop: shop(phone: '0712 345678', location: 'Moi Avenue, Nairobi', kraPin: 'P051234567X', footer: 'Karibu tena'),
      l10n: l10n,
      when: '14/12/2026 10:30',
    );
    expect(r.header, ['Moi Avenue, Nairobi', 'Tel: 0712 345678', 'KRA PIN: P051234567X']);
    expect(r.title, 'Sale #7');
    expect(r.meta, ['14/12/2026 10:30', 'Served by Brian']);
    expect(r.items[1], (name: 'Cable 2.5mm', detail: '2.5 pc x KES 120.00', amount: '300.00 B'));
    expect(r.total, 'KES 800.00');
    expect(r.vatLines, ['VAT B 16%: KES 82.76', 'VAT E 0%: KES 0.00']);
    expect(r.paymentLines, ['Cash KES 1,000.00, change KES 200.00']);
    expect(r.footer, ['Prices include VAT', 'Karibu tena']);
    expect(r.cancelled, isNull);
  });

  test('missing shop details are simply left out; cancelled sales say so', () {
    final r = buildReceipt(view: view(cancelled: true), shop: shop(), l10n: l10n, when: '-');
    expect(r.header, isEmpty);
    expect(r.footer, ['Prices include VAT']);
    expect(r.cancelled, 'Cancelled by Amina: Wrong item');
  });

  test('the PDF is generated (80 mm roll) with the bundled Unicode font', () async {
    TestWidgetsFlutterBinding.ensureInitialized(); // gives access to the app's assets
    final fonts = await ReceiptFonts.load(rootBundle);
    final r = buildReceipt(
      view: view(),
      shop: shop(footer: 'Asante 🙏'),
      l10n: l10n,
      when: '-',
    );
    final bytes = await receiptPdf(r, fonts);
    expect(ascii.decode(bytes.sublist(0, 5)), '%PDF-');
    // Noto Sans has accents, Greek and Cyrillic; emoji are shown as "?" instead of vanishing.
    expect(fonts.safe('Asante 🙏 café Привет'), 'Asante ? café Привет');
  });

  test('M-Pesa receipts show the M-Pesa receipt code', () {
    final mpesaView = SaleView(
      sale: view().sale,
      cashierName: 'Brian',
      lines: view().lines,
      payments: [
        Payment(
          id: 2,
          saleId: 7,
          method: PaymentMethod.mpesa,
          amountCents: 80000,
          reference: 'ULE2U6A2ZJ',
          createdAt: when,
        ),
      ],
    );
    final r = buildReceipt(view: mpesaView, shop: shop(), l10n: l10n, when: '-');
    expect(r.paymentLines, ['M-Pesa ULE2U6A2ZJ']);
  });
}

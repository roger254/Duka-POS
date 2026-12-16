import 'package:drift/drift.dart';

import '../auth/permission.dart';
import '../data/database.dart';
import '../hub/hub_client.dart';

/// A pulled record that can't be applied yet, e.g. a sale line whose sale isn't here.
/// The pull cursor stays before it, so it is tried again on the next sync.
class SyncApplyException implements Exception {
  const SyncApplyException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Writes records pulled from the Hub into the local database (multi-device Phase 3, step d).
///
/// Runs inside the caller's transaction with the `applying` flag set, so the outbox triggers
/// don't queue these rows to be sent back. Rules match the Hub's:
/// - stock movements, sale lines, payments and shift logs never change: insert if new;
/// - a sale only moves forward (awaiting payment -> paid -> cancelled);
/// - products, VAT rates, people and shop details: the copy the Hub has wins, unless this
///   device changed the same row and hasn't sent it yet (that change reaches the Hub later,
///   so it is the newer one there too).
class SyncApplier {
  SyncApplier(this._db);

  final AppDatabase _db;

  static const _saleRank = {SaleStatus.awaitingPayment: 0, SaleStatus.paid: 1, SaleStatus.cancelled: 2};

  Future<void> apply(PulledRecord r) async {
    final p = r.payload;
    switch (r.entity) {
      case 'shop_settings':
        return _shopSettings(p);
      case 'tax_classes':
        return _taxClass(r.uuid, p);
      case 'users':
        return _user(r.uuid, p);
      case 'products':
        return _product(r.uuid, p);
      case 'sales':
        return _sale(r.uuid, p);
      case 'sale_lines':
        return _saleLine(r.uuid, p);
      case 'payments':
        return _payment(r.uuid, p);
      case 'stock_ledger':
        return _ledger(r.uuid, p);
      case 'shift_logs':
        return _shiftLog(r.uuid, p);
    }
    // An entity from a newer app version: skipped.
  }

  // ---- lookups ----

  Future<int?> _idOf(String table, String? uuid) async {
    if (uuid == null) return null;
    final row = await _db
        .customSelect('SELECT id FROM $table WHERE uuid = ?', variables: [Variable.withString(uuid)])
        .getSingleOrNull();
    return row?.read<int>('id');
  }

  Future<int> _need(String table, String? uuid, String what) async =>
      await _idOf(table, uuid) ?? (throw SyncApplyException('Sync: $what ($uuid) has not arrived yet.'));

  /// This device changed the row and hasn't sent it yet.
  Future<bool> _pending(String entity, int rowId) async =>
      await _db
          .customSelect(
            'SELECT 1 FROM sync_outbox WHERE entity = ? AND row_id = ? LIMIT 1',
            variables: [Variable.withString(entity), Variable.withInt(rowId)],
          )
          .getSingleOrNull() !=
      null;

  /// A local row that is the same thing under another uuid (the seeded VAT rates on every
  /// device, or a person added on two devices): it takes the Hub's uuid and the Hub's copy,
  /// and its own unsent copy is dropped so the two don't fight.
  Future<void> _adopt(String table, String entity, int id, String uuid) async {
    await _db.customUpdate(
      'UPDATE $table SET uuid = ? WHERE id = ?',
      variables: [Variable.withString(uuid), Variable.withInt(id)],
    );
    await _db.customUpdate(
      'DELETE FROM sync_outbox WHERE entity = ? AND row_id = ?',
      variables: [Variable.withString(entity), Variable.withInt(id)],
    );
  }

  static DateTime? _time(Object? v) => v is String ? DateTime.tryParse(v) : null;

  static T? _enum<T extends Enum>(List<T> values, Object? name) {
    for (final v in values) {
      if (v.name == name) return v;
    }
    return null;
  }

  // ---- last write wins ----

  Future<void> _shopSettings(Map<String, Object?> p) async {
    if (await _pending('shop_settings', 1)) return;
    // Logo and login picture are not synced: the companion leaves them as they are.
    final c = ShopSettingsTableCompanion(
      id: const Value(1),
      shopName: Value(p['shop_name']! as String),
      themeSeedArgb: Value(p['theme_seed_argb']! as int),
      phone: Value(p['phone'] as String?),
      location: Value(p['location'] as String?),
      kraPin: Value(p['kra_pin'] as String?),
      receiptFooter: Value(p['receipt_footer'] as String?),
      showIntro: Value(p['show_intro'] as bool? ?? true),
      dashboardLayout: Value(p['dashboard_layout'] as String?),
      openTime: Value(p['open_time'] as String?),
      closeTime: Value(p['close_time'] as String?),
    );
    await _db.into(_db.shopSettingsTable).insertOnConflictUpdate(c);
  }

  Future<void> _taxClass(String uuid, Map<String, Object?> p) async {
    final code = p['code']! as String;
    var id = await _idOf('tax_classes', uuid);
    if (id == null) {
      final same = await (_db.select(_db.taxClasses)..where((t) => t.code.equals(code))).getSingleOrNull();
      if (same != null) await _adopt('tax_classes', 'tax_classes', id = same.id, uuid);
    } else if (await _pending('tax_classes', id)) {
      return;
    }
    final c = TaxClassesCompanion(
      code: Value(code),
      name: Value(p['name']! as String),
      rateBp: Value(p['rate_bp']! as int),
      active: Value(p['active'] as bool? ?? true),
      uuid: Value(uuid),
    );
    if (id == null) {
      await _db.into(_db.taxClasses).insert(c);
    } else {
      await (_db.update(_db.taxClasses)..where((t) => t.id.equals(id!))).write(c);
    }
  }

  Future<void> _user(String uuid, Map<String, Object?> p) async {
    final name = p['name']! as String;
    var id = await _idOf('users', uuid);
    if (id == null) {
      final same = await (_db.select(_db.users)..where((u) => u.name.equals(name))).getSingleOrNull();
      if (same != null) await _adopt('users', 'users', id = same.id, uuid);
    } else if (await _pending('users', id)) {
      return;
    }
    final c = UsersCompanion(
      name: Value(name),
      pinHash: Value(p['pin_hash']! as String),
      isOwner: Value(p['is_owner'] as bool? ?? false),
      active: Value(p['active'] as bool? ?? true),
      languageCode: Value(p['language_code'] as String?),
      themeChoice: Value(_enum(ThemeChoice.values, p['theme_choice'])),
      highContrast: Value(p['high_contrast'] as bool? ?? false),
      uuid: Value(uuid),
    );
    if (id == null) {
      id = await _db.into(_db.users).insert(c.copyWith(createdAt: Value.absentIfNull(_time(p['created_at']))));
    } else {
      final existing = id;
      await (_db.update(_db.users)..where((u) => u.id.equals(existing))).write(c);
    }
    final userId = id;
    await (_db.delete(_db.userPermissions)..where((x) => x.userId.equals(userId))).go();
    for (final name in (p['permissions'] as List? ?? const [])) {
      final perm = _enum(Permission.values, name);
      if (perm == null) continue; // a permission from a newer app version
      await _db
          .into(_db.userPermissions)
          .insert(
            UserPermissionsCompanion.insert(userId: userId, permission: perm),
            mode: InsertMode.insertOrIgnore,
          );
    }
  }

  Future<void> _product(String uuid, Map<String, Object?> p) async {
    var id = await _idOf('products', uuid);
    if (id != null && await _pending('products', id)) return;
    final taxId = await _need('tax_classes', p['tax_class_uuid'] as String?, 'VAT rate');
    // A code another product here already uses stays with that product.
    var sku = p['sku'] as String?;
    if (sku != null) {
      final other = await (_db.select(_db.products)..where((x) => x.sku.equals(sku!))).getSingleOrNull();
      if (other != null && other.id != id) sku = null;
    }
    final c = ProductsCompanion(
      name: Value(p['name']! as String),
      sku: Value(sku),
      taxClassId: Value(taxId),
      sellPriceCents: Value(p['sell_price_cents']! as int),
      costPriceCents: Value(p['cost_price_cents'] as int?),
      unit: Value(p['unit'] as String? ?? 'pc'),
      reorderLevelMilli: Value(p['reorder_level_milli'] as int? ?? 0),
      active: Value(p['active'] as bool? ?? true),
      category: Value(p['category'] as String?),
      updatedAt: Value.absentIfNull(_time(p['updated_at'])),
      uuid: Value(uuid),
    );
    if (id == null) {
      id = await _db.into(_db.products).insert(c.copyWith(createdAt: Value.absentIfNull(_time(p['created_at']))));
    } else {
      final existing = id;
      await (_db.update(_db.products)..where((x) => x.id.equals(existing))).write(c);
    }
    final productId = id;
    await (_db.delete(_db.productBarcodes)..where((b) => b.productId.equals(productId))).go();
    for (final code in (p['barcodes'] as List? ?? const []).cast<String>()) {
      // The latest product to claim a barcode gets it.
      await _db
          .into(_db.productBarcodes)
          .insert(
            ProductBarcodesCompanion.insert(productId: productId, barcode: code),
            mode: InsertMode.insertOrReplace,
          );
    }
  }

  // ---- sales move forward only ----

  Future<void> _sale(String uuid, Map<String, Object?> p) async {
    final status = _enum(SaleStatus.values, _statusName(p['status']));
    if (status == null) return;
    final cancelledBy = await _idOf('users', p['cancelled_by_uuid'] as String?);
    final c = SalesCompanion(
      status: Value(status),
      paidAt: Value(_time(p['paid_at'])),
      cancelledAt: Value(_time(p['cancelled_at'])),
      cancelledBy: Value(cancelledBy),
      cancelReason: Value(p['cancel_reason'] as String?),
      receiptNumber: Value(p['receipt_number'] as String?),
    );
    final id = await _idOf('sales', uuid);
    if (id != null) {
      final local = await (_db.select(_db.sales)..where((s) => s.id.equals(id))).getSingle();
      if (_saleRank[status]! <= _saleRank[local.status]!) return;
      await (_db.update(_db.sales)..where((s) => s.id.equals(id))).write(c);
      return;
    }
    await _db
        .into(_db.sales)
        .insert(
          c.copyWith(
            uuid: Value(uuid),
            userId: Value(await _need('users', p['user_uuid'] as String?, 'person')),
            totalCents: Value(p['total_cents']! as int),
            vatCents: Value(p['vat_cents']! as int),
            createdAt: Value.absentIfNull(_time(p['created_at'])),
          ),
        );
  }

  /// Wire names are snake_case (`awaiting_payment`); the enum is camelCase.
  static String? _statusName(Object? wire) => switch (wire) {
    'awaiting_payment' => SaleStatus.awaitingPayment.name,
    final String s => s,
    _ => null,
  };

  // ---- append-only: insert once ----

  Future<bool> _exists(String table, String uuid) async => await _idOf(table, uuid) != null;

  Future<void> _saleLine(String uuid, Map<String, Object?> p) async {
    if (await _exists('sale_lines', uuid)) return;
    await _db
        .into(_db.saleLines)
        .insert(
          SaleLinesCompanion.insert(
            uuid: Value(uuid),
            saleId: await _need('sales', p['sale_uuid'] as String?, 'sale'),
            productId: await _need('products', p['product_uuid'] as String?, 'product'),
            productName: p['product_name']! as String,
            unit: p['unit']! as String,
            qtyMilli: p['qty_milli']! as int,
            unitPriceCents: p['unit_price_cents']! as int,
            taxCode: p['tax_code']! as String,
            taxRateBp: p['tax_rate_bp']! as int,
            lineTotalCents: p['line_total_cents']! as int,
            vatCents: p['vat_cents']! as int,
            unitCostCents: Value(p['unit_cost_cents'] as int?),
          ),
        );
  }

  Future<void> _payment(String uuid, Map<String, Object?> p) async {
    if (await _exists('payments', uuid)) return;
    final method = _enum(PaymentMethod.values, p['method']);
    if (method == null) return;
    await _db
        .into(_db.payments)
        .insert(
          PaymentsCompanion.insert(
            uuid: Value(uuid),
            saleId: await _need('sales', p['sale_uuid'] as String?, 'sale'),
            method: method,
            amountCents: p['amount_cents']! as int,
            tenderedCents: Value(p['tendered_cents'] as int?),
            changeCents: Value(p['change_cents'] as int?),
            reference: Value(p['reference'] as String?),
            createdAt: Value.absentIfNull(_time(p['created_at'])),
          ),
        );
  }

  Future<void> _ledger(String uuid, Map<String, Object?> p) async {
    if (await _exists('stock_ledger', uuid)) return;
    final reason = _enum(LedgerReason.values, p['reason']);
    if (reason == null) return;
    final saleUuid = p['sale_uuid'] as String?;
    // Back to this device's "sale:<id>" form, so the movement links to its sale here too.
    final saleId = saleUuid == null ? null : await _need('sales', saleUuid, 'sale');
    await _db
        .into(_db.stockLedger)
        .insert(
          StockLedgerCompanion.insert(
            uuid: Value(uuid),
            productId: await _need('products', p['product_uuid'] as String?, 'product'),
            qtyDeltaMilli: p['qty_delta_milli']! as int,
            reason: reason,
            reference: Value(saleId != null ? 'sale:$saleId' : p['reference'] as String?),
            unitCostCents: Value(p['unit_cost_cents'] as int?),
            userId: Value(await _idOf('users', p['user_uuid'] as String?)),
            note: Value(p['note'] as String?),
            createdAt: Value.absentIfNull(_time(p['created_at'])),
          ),
        );
  }

  Future<void> _shiftLog(String uuid, Map<String, Object?> p) async {
    if (await _exists('shift_logs', uuid)) return;
    final event = _enum(ShiftEvent.values, p['event']);
    if (event == null) return;
    await _db
        .into(_db.shiftLogs)
        .insert(
          ShiftLogsCompanion.insert(
            uuid: Value(uuid),
            userId: await _need('users', p['user_uuid'] as String?, 'person'),
            event: event,
            occurredAt: Value.absentIfNull(_time(p['occurred_at'])),
            deviceLabel: Value(p['device_label'] as String?),
            note: Value(p['note'] as String?),
          ),
        );
  }
}

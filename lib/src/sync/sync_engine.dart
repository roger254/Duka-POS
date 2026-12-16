import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/database.dart';
import '../data/database_provider.dart';
import '../hub/device_link.dart';
import '../hub/hub_client.dart';

/// Keys in the `sync_state` table.
abstract final class SyncKeys {
  /// Present = this device syncs; the outbox triggers only record while it exists.
  static const enabled = 'enabled';

  /// Present while pulled rows are written, so the triggers don't send them back.
  static const applying = 'applying';

  /// Present until every existing row has been queued once (first sync).
  static const initialPush = 'initial_push';
  static const receiptPrefix = 'receipt_prefix';
  static const lastSyncAt = 'last_sync_at';
  static const lastError = 'last_error';
}

/// What the Shop settings card shows.
class SyncStatus {
  const SyncStatus({required this.enabled, required this.pending, this.lastSyncAt, this.lastError});

  final bool enabled;

  /// Changes not yet sent (rows in the outbox, before de-duplication).
  final int pending;
  final DateTime? lastSyncAt;
  final String? lastError;
}

/// Sends this device's changes to the Hub (multi-device Phase 3, step c).
///
/// Changes are collected by database triggers into `sync_outbox` (schema v11). A sync run
/// reads up to [batchSize] outbox rows, turns each changed row into a JSON record that
/// refers to other rows by uuid, pushes them, and only then deletes those outbox rows, so a
/// dropped connection just means the same records go again next time (the Hub keeps each
/// uuid once).
///
/// Pulling other devices' changes comes with step (d), when they can also be applied:
/// moving the pull cursor before that would skip them for good.
class SyncEngine {
  SyncEngine(this._db, this._client);

  final AppDatabase _db;
  final HubClient _client;

  static const batchSize = 500;

  /// Wire names of sale statuses (the Hub's merge rule ranks them).
  static const saleStatusNames = {
    SaleStatus.awaitingPayment: 'awaiting_payment',
    SaleStatus.paid: 'paid',
    SaleStatus.cancelled: 'cancelled',
  };

  Future<String?> _get(String key) async =>
      (await (_db.select(_db.syncState)..where((s) => s.key.equals(key))).getSingleOrNull())?.value;

  Future<void> _set(String key, String value) =>
      _db.into(_db.syncState).insertOnConflictUpdate(SyncStateCompanion.insert(key: key, value: value));

  Future<void> _remove(String key) => (_db.delete(_db.syncState)..where((s) => s.key.equals(key))).go();

  Future<bool> isEnabled() async => await _get(SyncKeys.enabled) != null;

  /// Switches sync on. The first run then sends every existing row once.
  Future<void> enable({required String receiptPrefix}) => _db.transaction(() async {
    await _set(SyncKeys.enabled, '1');
    await _set(SyncKeys.initialPush, '1');
    await _set(SyncKeys.receiptPrefix, receiptPrefix);
  });

  /// Re-emits whenever the outbox or the sync state changes.
  Stream<SyncStatus> watchStatus() => _db
      .customSelect('SELECT COUNT(*) AS n FROM sync_outbox', readsFrom: {_db.syncOutbox, _db.syncState})
      .watchSingle()
      .asyncMap((row) async {
        final state = await _db.select(_db.syncState).get();
        final map = {for (final r in state) r.key: r.value};
        return SyncStatus(
          enabled: map.containsKey(SyncKeys.enabled),
          pending: row.read<int>('n'),
          lastSyncAt: DateTime.tryParse(map[SyncKeys.lastSyncAt] ?? '')?.toLocal(),
          lastError: map[SyncKeys.lastError],
        );
      });

  /// Pushes everything waiting. Returns how many records were sent.
  /// On failure the error is remembered for the status card and rethrown; nothing is lost.
  Future<int> syncNow(DeviceLink link) async {
    if (!await isEnabled()) throw StateError('Sync is not switched on for this device.');
    try {
      if (await _get(SyncKeys.initialPush) != null) await _queueEverything();
      var sent = 0;
      while (true) {
        final batch =
            await (_db.select(_db.syncOutbox)
                  ..orderBy([(o) => OrderingTerm.asc(o.id)])
                  ..limit(batchSize))
                .get();
        if (batch.isEmpty) break;
        final records = await _records(batch);
        if (records.isNotEmpty) await _client.syncPush(link, records);
        // Only what was read: rows queued while pushing wait for the next round.
        await (_db.delete(_db.syncOutbox)..where((o) => o.id.isSmallerOrEqualValue(batch.last.id))).go();
        sent += records.length;
      }
      await _set(SyncKeys.lastSyncAt, DateTime.now().toUtc().toIso8601String());
      await _remove(SyncKeys.lastError);
      return sent;
    } catch (e) {
      await _set(SyncKeys.lastError, '$e'); // UserInputException prints its message
      rethrow;
    }
  }

  /// First sync: every existing row goes into the outbox once, parents first.
  Future<void> _queueEverything() => _db.transaction(() async {
    for (final (entity, table) in const [
      ('shop_settings', 'shop_settings'),
      ('tax_classes', 'tax_classes'),
      ('users', 'users'),
      ('products', 'products'),
      ('sales', 'sales'),
      ('sale_lines', 'sale_lines'),
      ('payments', 'payments'),
      ('stock_ledger', 'stock_ledger'),
      ('shift_logs', 'shift_logs'),
    ]) {
      await _db.customStatement(
        "INSERT INTO sync_outbox (entity, row_id) SELECT '$entity', id FROM $table ORDER BY id",
      );
    }
    await _remove(SyncKeys.initialPush);
  });

  /// Outbox rows -> Hub records. Each changed row is sent once per batch, with its
  /// current contents; rows that no longer exist are skipped.
  Future<List<SyncRecord>> _records(List<SyncOutboxEntry> batch) async {
    final ids = <String, Set<int>>{};
    for (final e in batch) {
      (ids[e.entity] ??= <int>{}).add(e.rowId);
    }
    final built = <String, Map<int, SyncRecord>>{};
    for (final MapEntry(key: entity, value: rowIds) in ids.entries) {
      built[entity] = await _build(entity, rowIds.toList());
    }
    // Keep outbox order (parents were usually changed before their children).
    final seen = <(String, int)>{};
    return [
      for (final e in batch)
        if (seen.add((e.entity, e.rowId)) && built[e.entity]?[e.rowId] != null) built[e.entity]![e.rowId]!,
    ];
  }

  Future<Map<int, String>> _uuids(String table, Iterable<int?> ids) async {
    final wanted = ids.nonNulls.toSet().toList();
    if (wanted.isEmpty) return {};
    final rows = await _db
        .customSelect(
          'SELECT id, uuid FROM $table WHERE id IN (${List.filled(wanted.length, '?').join(',')})',
          variables: [for (final id in wanted) Variable.withInt(id)],
        )
        .get();
    return {for (final r in rows) r.read<int>('id'): r.read<String>('uuid')};
  }

  static String? _time(DateTime? t) => t?.toUtc().toIso8601String();

  static final _saleRef = RegExp(r'^sale:(\d+)$');

  Future<Map<int, SyncRecord>> _build(String entity, List<int> ids) async {
    SyncRecord rec(String uuid, Map<String, Object?> payload) => (entity: entity, uuid: uuid, payload: payload);
    switch (entity) {
      case 'shop_settings':
        final s = await _db.select(_db.shopSettingsTable).getSingleOrNull();
        if (s == null) return {};
        // Logo and login picture stay on this device in v1 (size).
        return {
          1: rec('shop', {
            'shop_name': s.shopName,
            'theme_seed_argb': s.themeSeedArgb,
            'phone': s.phone,
            'location': s.location,
            'kra_pin': s.kraPin,
            'receipt_footer': s.receiptFooter,
            'show_intro': s.showIntro,
            'dashboard_layout': s.dashboardLayout,
          }),
        };
      case 'tax_classes':
        final rows = await (_db.select(_db.taxClasses)..where((t) => t.id.isIn(ids))).get();
        return {
          for (final t in rows)
            if (t.uuid != null)
              t.id: rec(t.uuid!, {'code': t.code, 'name': t.name, 'rate_bp': t.rateBp, 'active': t.active}),
        };
      case 'users':
        final rows = await (_db.select(_db.users)..where((u) => u.id.isIn(ids))).get();
        final perms = await (_db.select(_db.userPermissions)..where((p) => p.userId.isIn(ids))).get();
        return {
          for (final u in rows)
            if (u.uuid != null)
              u.id: rec(u.uuid!, {
                'name': u.name,
                'pin_hash': u.pinHash, // bcrypt, so staff can log in on linked devices
                'is_owner': u.isOwner,
                'active': u.active,
                'language_code': u.languageCode,
                'theme_choice': u.themeChoice?.name,
                'high_contrast': u.highContrast,
                'permissions': [
                  for (final p in perms)
                    if (p.userId == u.id) p.permission.name,
                ]..sort(),
                'created_at': _time(u.createdAt),
              }),
        };
      case 'products':
        final rows = await (_db.select(_db.products)..where((p) => p.id.isIn(ids))).get();
        final codes = await (_db.select(_db.productBarcodes)..where((b) => b.productId.isIn(ids))).get();
        final taxes = await _uuids('tax_classes', rows.map((p) => p.taxClassId));
        return {
          for (final p in rows)
            if (p.uuid != null)
              p.id: rec(p.uuid!, {
                'name': p.name,
                'sku': p.sku,
                'tax_class_uuid': taxes[p.taxClassId],
                'sell_price_cents': p.sellPriceCents,
                'cost_price_cents': p.costPriceCents,
                'unit': p.unit,
                'reorder_level_milli': p.reorderLevelMilli,
                'active': p.active,
                'category': p.category,
                'barcodes': [
                  for (final b in codes)
                    if (b.productId == p.id) b.barcode,
                ]..sort(),
                'created_at': _time(p.createdAt),
                'updated_at': _time(p.updatedAt),
              }),
        };
      case 'stock_ledger':
        final rows = await (_db.select(_db.stockLedger)..where((l) => l.id.isIn(ids))).get();
        final products = await _uuids('products', rows.map((l) => l.productId));
        final users = await _uuids('users', rows.map((l) => l.userId));
        final saleIds = {for (final l in rows) l.id: int.tryParse(_saleRef.firstMatch(l.reference ?? '')?[1] ?? '')};
        final sales = await _uuids('sales', saleIds.values);
        return {
          for (final l in rows)
            if (l.uuid != null)
              l.id: rec(l.uuid!, {
                'product_uuid': products[l.productId],
                'qty_delta_milli': l.qtyDeltaMilli,
                'reason': l.reason.name,
                // "sale:<local id>" means nothing elsewhere: the sale's uuid goes along instead.
                'reference': saleIds[l.id] == null ? l.reference : null,
                'sale_uuid': sales[saleIds[l.id]],
                'unit_cost_cents': l.unitCostCents,
                'user_uuid': users[l.userId],
                'note': l.note,
                'created_at': _time(l.createdAt),
              }),
        };
      case 'sales':
        final rows = await (_db.select(_db.sales)..where((s) => s.id.isIn(ids))).get();
        final users = await _uuids('users', [
          for (final s in rows) ...[s.userId, s.cancelledBy],
        ]);
        return {
          for (final s in rows)
            if (s.uuid != null)
              s.id: rec(s.uuid!, {
                'status': saleStatusNames[s.status],
                'user_uuid': users[s.userId],
                'total_cents': s.totalCents,
                'vat_cents': s.vatCents,
                'receipt_number': s.receiptNumber,
                'created_at': _time(s.createdAt),
                'paid_at': _time(s.paidAt),
                'cancelled_at': _time(s.cancelledAt),
                'cancelled_by_uuid': users[s.cancelledBy],
                'cancel_reason': s.cancelReason,
              }),
        };
      case 'sale_lines':
        final rows = await (_db.select(_db.saleLines)..where((l) => l.id.isIn(ids))).get();
        final sales = await _uuids('sales', rows.map((l) => l.saleId));
        final products = await _uuids('products', rows.map((l) => l.productId));
        return {
          for (final l in rows)
            if (l.uuid != null)
              l.id: rec(l.uuid!, {
                'sale_uuid': sales[l.saleId],
                'product_uuid': products[l.productId],
                'product_name': l.productName,
                'unit': l.unit,
                'qty_milli': l.qtyMilli,
                'unit_price_cents': l.unitPriceCents,
                'tax_code': l.taxCode,
                'tax_rate_bp': l.taxRateBp,
                'line_total_cents': l.lineTotalCents,
                'vat_cents': l.vatCents,
                'unit_cost_cents': l.unitCostCents,
              }),
        };
      case 'payments':
        final rows = await (_db.select(_db.payments)..where((p) => p.id.isIn(ids))).get();
        final sales = await _uuids('sales', rows.map((p) => p.saleId));
        return {
          for (final p in rows)
            if (p.uuid != null)
              p.id: rec(p.uuid!, {
                'sale_uuid': sales[p.saleId],
                'method': p.method.name,
                'amount_cents': p.amountCents,
                'tendered_cents': p.tenderedCents,
                'change_cents': p.changeCents,
                'reference': p.reference,
                'created_at': _time(p.createdAt),
              }),
        };
      case 'shift_logs':
        final rows = await (_db.select(_db.shiftLogs)..where((s) => s.id.isIn(ids))).get();
        final users = await _uuids('users', rows.map((s) => s.userId));
        return {
          for (final s in rows)
            if (s.uuid != null)
              s.id: rec(s.uuid!, {
                'user_uuid': users[s.userId],
                'event': s.event.name,
                'occurred_at': _time(s.occurredAt),
                'device_label': s.deviceLabel,
                'note': s.note,
              }),
        };
    }
    return {}; // an entity this version doesn't know: dropped with its outbox row
  }
}

final syncEngineProvider = Provider<SyncEngine>(
  (ref) => SyncEngine(ref.watch(appDatabaseProvider), ref.watch(hubClientProvider)),
);

final syncStatusProvider = StreamProvider<SyncStatus>((ref) => ref.watch(syncEngineProvider).watchStatus());

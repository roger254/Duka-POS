import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/app_log_service.dart';
import '../data/database.dart';
import '../data/database_provider.dart';
import '../hub/device_link.dart';
import '../hub/hub_client.dart';
import 'sync_apply.dart';

/// Keys in the `sync_state` table.
abstract final class SyncKeys {
  /// Present = this device syncs; the outbox triggers only record while it exists.
  static const enabled = 'enabled';

  /// Present while pulled rows are written, so the triggers don't send them back.
  static const applying = 'applying';

  /// Left by builds before step (d), which queued existing rows on the first run instead
  /// of when sync was switched on; still honoured.
  static const initialPush = 'initial_push';

  /// Hub `seq` of the last record applied here.
  static const pullSeq = 'pull_seq';
  static const receiptPrefix = 'receipt_prefix';

  /// Last receipt number used with a prefix: `receipt_counter:TILL1` = `42`. Kept when
  /// sync is switched off, so a prefix used again never repeats a number.
  static String receiptCounter(String prefix) => 'receipt_counter:$prefix';
  static const lastSyncAt = 'last_sync_at';
  static const lastError = 'last_error';

  /// JSON list of records the Hub refused in the last run (subscription limits).
  static const rejected = 'rejected';
}

/// What the Shop settings card shows.
class SyncStatus {
  const SyncStatus({
    required this.enabled,
    required this.pending,
    this.lastSyncAt,
    this.lastError,
    this.refusedProducts = 0,
    this.refusedSales = 0,
  });

  final bool enabled;

  /// Changes not yet sent (rows in the outbox, before de-duplication).
  final int pending;
  final DateTime? lastSyncAt;
  final String? lastError;

  /// New products the Hub refused: past the trial's product limit.
  final int refusedProducts;

  /// Sales the Hub refused: made after the shop went read-only.
  final int refusedSales;
}

/// Keeps this device and the Hub in step (multi-device Phase 3, steps c and d).
///
/// A run first pulls what other devices sent and applies it ([SyncApplier]), then pushes.
/// Pulling first matters: a pulled row this device also changed (and hasn't sent) is left
/// alone, and the push that follows makes the local change the latest on the Hub.
///
/// Changes are collected by database triggers into `sync_outbox` (schema v11). A sync run
/// reads up to [batchSize] outbox rows, turns each changed row into a JSON record that
/// refers to other rows by uuid, pushes them, and only then deletes those outbox rows, so a
/// dropped connection just means the same records go again next time (the Hub keeps each
/// uuid once). Likewise the pull cursor only moves in the same transaction that applied
/// the rows, so nothing pulled is skipped.
class SyncEngine {
  SyncEngine(this._db, this._client);

  final AppDatabase _db;
  final HubClient _client;

  static const batchSize = 500;

  /// The run in progress, so a timer and a button tap don't sync twice at once.
  Future<int>? _running;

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

  /// Switches sync on and queues every existing row once, so the first run sends them.
  /// Queued now, not at the first run, so rows pulled from the Hub aren't sent back.
  Future<void> enable({required String receiptPrefix}) => _db.transaction(() async {
    if (await isEnabled()) return;
    await _set(SyncKeys.enabled, '1');
    await _set(SyncKeys.receiptPrefix, receiptPrefix);
    // A device that joined a shop has nothing of its own yet, only the seeded VAT rates;
    // sending those would give the Hub a second set. It takes the shop's on its first pull.
    if (await _db.select(_db.shopSettingsTable).getSingleOrNull() != null) await _queueEverything();
  });

  /// Switches sync off and forgets what was waiting (used when a device is unlinked).
  /// Receipt counters stay.
  Future<void> disable() => _db.transaction(() async {
    await (_db.delete(_db.syncState)..where((s) => s.key.like('receipt_counter:%').not())).go();
    await _db.delete(_db.syncOutbox).go();
  });

  /// Re-emits whenever the outbox or the sync state changes.
  Stream<SyncStatus> watchStatus() => _db
      .customSelect('SELECT COUNT(*) AS n FROM sync_outbox', readsFrom: {_db.syncOutbox, _db.syncState})
      .watchSingle()
      .asyncMap((row) async {
        final state = await _db.select(_db.syncState).get();
        final map = {for (final r in state) r.key: r.value};
        final refused = _decodeRejected(map[SyncKeys.rejected]);
        return SyncStatus(
          refusedProducts: refused.where((r) => r.reason == 'product_limit').length,
          refusedSales: refused.where((r) => r.reason == 'read_only').length,
          enabled: map.containsKey(SyncKeys.enabled),
          pending: row.read<int>('n'),
          lastSyncAt: DateTime.tryParse(map[SyncKeys.lastSyncAt] ?? '')?.toLocal(),
          lastError: map[SyncKeys.lastError],
        );
      });

  /// Pulls and applies other devices' records, then pushes everything waiting.
  /// Returns how many records were sent. On failure the error is remembered for the status
  /// card and rethrown; nothing is lost.
  Future<int> syncNow(DeviceLink link) {
    final running = _running;
    if (running != null) return running;
    return _running = _syncNow(link).whenComplete(() => _running = null);
  }

  Future<int> _syncNow(DeviceLink link) async {
    if (!await isEnabled()) throw StateError('Sync is not switched on for this device.');
    try {
      if (await _get(SyncKeys.initialPush) != null) await _queueEverything();
      await _pull(link);
      // Refused records are offered again each run: the Hub takes them once the shop
      // subscribes, and they stay listed until it does.
      await _requeue(_decodeRejected(await _get(SyncKeys.rejected)));
      final rejected = <SyncRejection>[];
      var sent = 0;
      while (true) {
        final batch =
            await (_db.select(_db.syncOutbox)
                  ..orderBy([(o) => OrderingTerm.asc(o.id)])
                  ..limit(batchSize))
                .get();
        if (batch.isEmpty) break;
        final records = await _records(batch);
        if (records.isNotEmpty) rejected.addAll((await _client.syncPush(link, records)).rejected);
        // Only what was read: rows queued while pushing wait for the next round.
        await (_db.delete(_db.syncOutbox)..where((o) => o.id.isSmallerOrEqualValue(batch.last.id))).go();
        sent += records.length;
      }
      await _set(SyncKeys.lastSyncAt, DateTime.now().toUtc().toIso8601String());
      await _remove(SyncKeys.lastError);
      if (rejected.isEmpty) {
        await _remove(SyncKeys.rejected);
      } else {
        await _set(
          SyncKeys.rejected,
          jsonEncode([
            for (final r in rejected) {'entity': r.entity, 'uuid': r.uuid, 'reason': r.reason},
          ]),
        );
      }
      return sent;
    } catch (e) {
      await _set(SyncKeys.lastError, '$e'); // UserInputException prints its message
      rethrow;
    }
  }

  static List<SyncRejection> _decodeRejected(String? json) {
    if (json == null) return const [];
    return [
      for (final x in (jsonDecode(json) as List<dynamic>).cast<Map<String, dynamic>>())
        (entity: x['entity'] as String, uuid: x['uuid'] as String, reason: x['reason'] as String),
    ];
  }

  /// Puts refused records back in the outbox, parents first.
  Future<void> _requeue(List<SyncRejection> refused) async {
    if (refused.isEmpty) return;
    for (final (entity, _) in _tables) {
      final uuids = [
        for (final r in refused)
          if (r.entity == entity) r.uuid,
      ];
      if (uuids.isEmpty || entity == 'shop_settings') continue;
      await _db.customStatement(
        "INSERT INTO sync_outbox (entity, row_id) SELECT '$entity', id FROM $entity "
        'WHERE uuid IN (${List.filled(uuids.length, '?').join(',')}) ORDER BY id',
        uuids,
      );
    }
  }

  /// Synced tables, parents first (the entity name is the table name).
  static const _tables = [
    ('shop_settings', 'shop_settings'),
    ('tax_classes', 'tax_classes'),
    ('users', 'users'),
    ('products', 'products'),
    ('sales', 'sales'),
    ('sale_lines', 'sale_lines'),
    ('payments', 'payments'),
    ('stock_ledger', 'stock_ledger'),
    ('shift_logs', 'shift_logs'),
  ];

  /// First sync: every existing row goes into the outbox once, parents first.
  Future<void> _queueEverything() => _db.transaction(() async {
    for (final (entity, table) in _tables) {
      await _db.customStatement(
        "INSERT INTO sync_outbox (entity, row_id) SELECT '$entity', id FROM $table ORDER BY id",
      );
    }
    await _remove(SyncKeys.initialPush);
  });

  Future<void> _pull(DeviceLink link) async {
    final applier = SyncApplier(_db);
    while (true) {
      final since = int.tryParse(await _get(SyncKeys.pullSeq) ?? '') ?? 0;
      final page = await _client.syncPull(link, since: since, limit: batchSize);
      await _db.transaction(() async {
        await _set(SyncKeys.applying, '1');
        for (final r in page.records) {
          // The Hub keeps the latest copy and who sent it: ours is already here.
          if (r.deviceId == link.deviceId) continue;
          await applier.apply(r);
        }
        await _remove(SyncKeys.applying);
        await _set(SyncKeys.pullSeq, '${page.next}');
      });
      if (!page.more || page.records.isEmpty) break;
    }
  }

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
            // The Hub ends approved phone shifts at close_time.
            'open_time': s.openTime,
            'close_time': s.closeTime,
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

/// How often a linked device with sync switched on syncs by itself.
const autoSyncEvery = Duration(minutes: 2);

/// Watched by the app root: while this device is linked, sync once now and then every
/// [autoSyncEvery]. Errors are already kept in `last_error` for the Sync card.
final autoSyncProvider = Provider<void>((ref) {
  final link = ref.watch(deviceLinkProvider).value;
  if (link == null) return;
  final engine = ref.watch(syncEngineProvider);
  final log = ref.read(appLogProvider);
  Future<void> tick() async {
    try {
      if (await engine.isEnabled()) await engine.syncNow(link);
    } catch (e, s) {
      // Offline or refused: shown on the Sync card; the next tick tries again.
      // Also kept in the app log, so a till that silently never syncs leaves a trail.
      logQuietly(log, 'sync', e, s);
    }
  }

  final timer = Timer.periodic(autoSyncEvery, (_) => tick());
  ref.onDispose(timer.cancel);
  unawaited(tick());
});

final syncStatusProvider = StreamProvider<SyncStatus>((ref) => ref.watch(syncEngineProvider).watchStatus());

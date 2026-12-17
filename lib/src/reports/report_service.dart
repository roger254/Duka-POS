import 'package:drift/drift.dart';

import '../auth/permission.dart';
import '../auth/session.dart';
import '../core/money.dart';
import '../core/quantity.dart';
import '../data/database.dart';

/// Which slice of time a report covers.
enum ReportRange { day, week, month }

/// A period such as "Mon 15 Dec 2026", "the week of 15 Dec" or "December 2026".
///
/// [from] is inclusive, [to] exclusive, both local midnight. Weeks start on Monday.
/// Built with DateTime(y, m, d) arithmetic (never by adding Durations), so
/// month lengths and daylight-saving changes can't shift a boundary.
class ReportPeriod {
  ReportPeriod._(this.range, this.from, this.to);

  /// The period of [range] that contains [day].
  factory ReportPeriod.containing(ReportRange range, DateTime day) {
    final d = DateTime(day.year, day.month, day.day);
    return switch (range) {
      ReportRange.day => ReportPeriod._(range, d, DateTime(d.year, d.month, d.day + 1)),
      ReportRange.week => () {
        final monday = DateTime(d.year, d.month, d.day - (d.weekday - DateTime.monday));
        return ReportPeriod._(range, monday, DateTime(monday.year, monday.month, monday.day + 7));
      }(),
      ReportRange.month => ReportPeriod._(range, DateTime(d.year, d.month), DateTime(d.year, d.month + 1)),
    };
  }

  final ReportRange range;
  final DateTime from;
  final DateTime to;

  /// The last day inside the period (for labels like "15 – 21 Dec").
  DateTime get lastDay => DateTime(to.year, to.month, to.day - 1);

  /// The period [steps] before (negative) or after (positive) this one.
  ReportPeriod shift(int steps) => switch (range) {
    ReportRange.day => ReportPeriod.containing(range, DateTime(from.year, from.month, from.day + steps)),
    ReportRange.week => ReportPeriod.containing(range, DateTime(from.year, from.month, from.day + 7 * steps)),
    ReportRange.month => ReportPeriod.containing(range, DateTime(from.year, from.month + steps)),
  };

  bool contains(DateTime t) => !t.isBefore(from) && t.isBefore(to);

  /// How many points the trend chart has: hours of a day, or days of a week/month.
  int get bucketCount => switch (range) {
    ReportRange.day => 24,
    ReportRange.week => 7,
    ReportRange.month => DateTime(from.year, from.month + 1, 0).day,
  };

  /// Which trend point [t] falls in (the hour for a day, else the day number from 0).
  int bucketOf(DateTime t) =>
      range == ReportRange.day ? t.hour : (DateTime(t.year, t.month, t.day).difference(from).inHours / 24).round();

  @override
  bool operator ==(Object other) => other is ReportPeriod && other.range == range && other.from == from;

  @override
  int get hashCode => Object.hash(range, from);
}

/// Totals for one cashier. Refunds = their sales in the period that were later
/// cancelled (whoever pressed Cancel), shown so the owner can spot a pattern.
typedef CashierTotal = ({int userId, String name, int saleCount, Money total, int refundCount, Money refundTotal});

/// Gross profit on the paid sales whose lines have a cost price.
///
/// profit = sales excluding VAT − cost price × quantity. The cost price is taken
/// as entered on the product (what the shop paid per unit, excluding VAT it can
/// claim back) and is copied onto each sale line when sold. Lines without a cost
/// (no cost price set, or sold before schema v7) are left out, and [coveredLines]
/// of [allLines] says how complete the figure is. Before rent, wages and other expenses.
typedef ProfitSummary = ({Money netSales, Money cost, int coveredLines, int allLines});

/// One line of the best-sellers list.
typedef ProductTotal = ({int productId, String name, String unit, Quantity quantity, Money total});

/// How a custom report groups its paid sales.
enum CustomGroup { product, category, cashier, payment, day }

/// One line of a custom report. [quantity] and [unit] only for products.
///
/// [profit] is the gross profit on the row's lines that carry a cost price, worked out as in
/// [ProfitSummary]. It is null when none of them do, and always null for cashier and
/// payment rows.
typedef CustomRow = ({String? label, String? unit, int sales, Quantity? quantity, Money total, Money? profit});

/// Everything on the Reports screen for one period.
///
/// Rule (same as the Sales screen): a sale belongs to the period it was *started*
/// in, and only **paid** sales count towards money totals. Cancelled and
/// still-awaiting-M-Pesa sales are only counted, so the owner can see them.
class SalesReport {
  const SalesReport({
    required this.period,
    required this.saleCount,
    required this.total,
    required this.vat,
    required this.cancelledCount,
    required this.cancelledTotal,
    required this.awaitingCount,
    required this.byMethod,
    required this.byCashier,
    required this.topProducts,
    this.trend = const [],
    this.busyHours = const [],
    this.previousTotal = Money.zero,
    this.previousSaleCount = 0,
    this.profit,
  });

  /// Null when no paid sale line in the period has a cost price.
  final ProfitSummary? profit;

  Money? get grossProfit => profit == null ? null : profit!.netSales - profit!.cost;

  /// Gross profit as a share of the sales it covers (0.25 = 25%).
  double? get margin =>
      profit == null || profit!.netSales.cents == 0 ? null : grossProfit!.cents / profit!.netSales.cents;

  final ReportPeriod period;
  final int saleCount;

  /// VAT-inclusive takings.
  final Money total;

  /// VAT contained in [total].
  final Money vat;
  final int cancelledCount;
  final Money cancelledTotal;
  final int awaitingCount;
  final Map<PaymentMethod, Money> byMethod;

  /// Highest takings first.
  final List<CashierTotal> byCashier;

  /// Up to [ReportService.topProductLimit], highest takings first.
  final List<ProductTotal> topProducts;

  /// Paid takings per [ReportPeriod.bucketCount] point (hours of a day, days of a week or month).
  final List<Money> trend;

  /// Paid sale counts by weekday (0 = Monday) and hour (0-23): when the shop is busy.
  final List<List<int>> busyHours;

  /// The same figures for the period before, for the "+12% vs last week" badges.
  final Money previousTotal;
  final int previousSaleCount;

  /// Change against the previous period as a fraction (0.12 = +12%); null when there is nothing to compare.
  double? get totalChange =>
      previousTotal.cents == 0 ? null : (total.cents - previousTotal.cents) / previousTotal.cents;
  double? get countChange => previousSaleCount == 0 ? null : (saleCount - previousSaleCount) / previousSaleCount;

  bool get isEmpty => saleCount == 0 && cancelledCount == 0 && awaitingCount == 0;

  /// Takings without VAT.
  Money get netOfVat => total - vat;

  /// Average paid sale, rounded down to the cent (zero when there are no sales).
  Money get averageSale => saleCount == 0 ? Money.zero : Money.cents(total.cents ~/ saleCount);
}

/// Read-only figures for owners and managers. Needs [Permission.viewReports];
/// reports cover every cashier (unlike the Sales screen, which a cashier sees
/// only for their own sales).
///
/// The sums are done by SQLite (GROUP BY), not by loading every sale into Dart,
/// so a busy month stays fast on a cheap phone.
class ReportService {
  ReportService(this._db);
  final AppDatabase _db;

  static const topProductLimit = 10;

  /// The report for [period], recalculated whenever a sale, payment or product changes.
  ///
  /// How: a tiny query that "reads from" those tables is watched. Drift re-runs a
  /// watched query (and emits) every time one of its tables is written, so each
  /// emission is our cue to rebuild the report. `asyncMap` = map with an await,
  /// one at a time, in order.
  Stream<SalesReport> watchSalesReport(Session actor, ReportPeriod period) {
    _require(actor);
    final trigger = _db.customSelect(
      'SELECT 1',
      readsFrom: {_db.sales, _db.payments, _db.saleLines, _db.users, _db.products},
    );
    return trigger.watch().asyncMap((_) => salesReport(actor, period));
  }

  Future<SalesReport> salesReport(Session actor, ReportPeriod period) async {
    _require(actor);
    final s = _db.sales;
    final inPeriod = s.createdAt.isBiggerOrEqualValue(period.from) & s.createdAt.isSmallerThanValue(period.to);
    final paid = inPeriod & s.status.equalsValue(SaleStatus.paid);

    // 1. Count and sum per status.
    final count = s.id.count();
    final total = s.totalCents.sum();
    final vat = s.vatCents.sum();
    final perStatus =
        await (_db.selectOnly(s)
              ..addColumns([s.status, count, total, vat])
              ..where(inPeriod)
              ..groupBy([s.status]))
            .get();
    final byStatus = {
      for (final r in perStatus)
        SaleStatus.values.byName(r.read(s.status)!): (
          count: r.read(count) ?? 0,
          total: Money.cents(r.read(total) ?? 0),
          vat: Money.cents(r.read(vat) ?? 0),
        ),
    };
    final paidRow = byStatus[SaleStatus.paid];

    // 2. Paid takings per payment method.
    final p = _db.payments;
    final amount = p.amountCents.sum();
    final perMethod =
        await (_db.selectOnly(p).join([innerJoin(s, s.id.equalsExp(p.saleId), useColumns: false)])
              ..addColumns([p.method, amount])
              ..where(paid)
              ..groupBy([p.method]))
            .get();

    // 3. Per cashier: paid and refunded (= later cancelled) sales by status.
    final u = _db.users;
    final perCashier =
        await (_db.selectOnly(s).join([innerJoin(u, u.id.equalsExp(s.userId), useColumns: false)])
              ..addColumns([u.id, u.name, s.status, count, total])
              ..where(inPeriod & s.status.isIn([SaleStatus.paid.name, SaleStatus.cancelled.name]))
              ..groupBy([u.id, u.name, s.status]))
            .get();
    final cashiers = <int, CashierTotal>{};
    for (final r in perCashier) {
      final id = r.read(u.id)!;
      final c =
          cashiers[id] ??
          (userId: id, name: r.read(u.name)!, saleCount: 0, total: Money.zero, refundCount: 0, refundTotal: Money.zero);
      final n = r.read(count) ?? 0;
      final sum = Money.cents(r.read(total) ?? 0);
      cashiers[id] = r.read(s.status) == SaleStatus.paid.name
          ? (userId: id, name: c.name, saleCount: n, total: sum, refundCount: c.refundCount, refundTotal: c.refundTotal)
          : (userId: id, name: c.name, saleCount: c.saleCount, total: c.total, refundCount: n, refundTotal: sum);
    }
    final byCashier = cashiers.values.toList()
      ..sort(
        (a, b) => b.total.cents != a.total.cents ? b.total.cents.compareTo(a.total.cents) : a.name.compareTo(b.name),
      );

    // 4. Best sellers by takings. The product's *current* name is shown, so a
    //    renamed product appears once instead of under every old name.
    final l = _db.saleLines;
    final pr = _db.products;
    final qty = l.qtyMilli.sum();
    final lineTotal = l.lineTotalCents.sum();
    final perProduct =
        await (_db.selectOnly(l).join([
                innerJoin(s, s.id.equalsExp(l.saleId), useColumns: false),
                innerJoin(pr, pr.id.equalsExp(l.productId), useColumns: false),
              ])
              ..addColumns([pr.id, pr.name, pr.unit, qty, lineTotal])
              ..where(paid)
              ..groupBy([pr.id, pr.name, pr.unit])
              ..orderBy([OrderingTerm.desc(lineTotal), OrderingTerm.asc(pr.name)])
              ..limit(topProductLimit))
            .get();

    // 4b. Gross profit on lines that carry a cost (see [ProfitSummary]).
    final lineNet = (l.lineTotalCents - l.vatCents).sum();
    final lineCostMilli = (l.unitCostCents * l.qtyMilli).sum();
    final lineCount = l.id.count();
    final costed =
        await (_db.selectOnly(l).join([innerJoin(s, s.id.equalsExp(l.saleId), useColumns: false)])
              ..addColumns([lineNet, lineCostMilli, lineCount])
              ..where(paid & l.unitCostCents.isNotNull()))
            .getSingle();
    final allLines =
        await (_db.selectOnly(l).join([innerJoin(s, s.id.equalsExp(l.saleId), useColumns: false)])
              ..addColumns([lineCount])
              ..where(paid))
            .getSingle();
    final covered = costed.read(lineCount) ?? 0;
    final ProfitSummary? profit = covered == 0
        ? null
        : (
            netSales: Money.cents(costed.read(lineNet) ?? 0),
            // cost (cents per unit) × quantity (thousandths) ÷ 1000, rounded once for the whole period.
            cost: Money.cents(((costed.read(lineCostMilli) ?? 0) / 1000).round()),
            coveredLines: covered,
            allLines: allLines.read(lineCount) ?? 0,
          );

    // 5. Trend and busy hours. These need each sale's local time, so the paid
    //    sales' (time, total) pairs are read and bucketed here: two small columns,
    //    a few thousand rows at most for a month.
    final times =
        await (_db.selectOnly(s)
              ..addColumns([s.createdAt, s.totalCents])
              ..where(paid))
            .get();
    final trend = List.filled(period.bucketCount, 0);
    final busy = List.generate(7, (_) => List.filled(24, 0));
    for (final r in times) {
      final at = r.read(s.createdAt)!;
      final i = period.bucketOf(at);
      if (i >= 0 && i < trend.length) trend[i] += r.read(s.totalCents)!;
      busy[at.weekday - 1][at.hour]++;
    }

    // 6. The period before, for comparison.
    final before = period.shift(-1);
    final prev =
        await (_db.selectOnly(s)
              ..addColumns([count, total])
              ..where(
                s.createdAt.isBiggerOrEqualValue(before.from) &
                    s.createdAt.isSmallerThanValue(before.to) &
                    s.status.equalsValue(SaleStatus.paid),
              ))
            .getSingle();

    return SalesReport(
      period: period,
      trend: [for (final c in trend) Money.cents(c)],
      busyHours: busy,
      previousTotal: Money.cents(prev.read(total) ?? 0),
      previousSaleCount: prev.read(count) ?? 0,
      profit: profit,
      byCashier: byCashier,
      saleCount: paidRow?.count ?? 0,
      total: paidRow?.total ?? Money.zero,
      vat: paidRow?.vat ?? Money.zero,
      cancelledCount: byStatus[SaleStatus.cancelled]?.count ?? 0,
      cancelledTotal: byStatus[SaleStatus.cancelled]?.total ?? Money.zero,
      awaitingCount: byStatus[SaleStatus.awaitingPayment]?.count ?? 0,
      byMethod: {
        for (final r in perMethod) PaymentMethod.values.byName(r.read(p.method)!): Money.cents(r.read(amount) ?? 0),
      },
      topProducts: [
        for (final r in perProduct)
          (
            productId: r.read(pr.id)!,
            name: r.read(pr.name)!,
            unit: r.read(pr.unit)!,
            quantity: Quantity.milli(r.read(qty) ?? 0),
            total: Money.cents(r.read(lineTotal) ?? 0),
          ),
      ],
    );
  }

  /// A custom report: paid sales from [from] (inclusive) to [to] (exclusive),
  /// grouped by [group], biggest total first (by day: oldest first).
  ///
  /// [CustomRow.label] is the product, category, cashier or payment method name,
  /// or the day as yyyy-mm-dd; null = no category.
  Future<List<CustomRow>> customReport(
    Session actor, {
    required DateTime from,
    required DateTime to,
    required CustomGroup group,
  }) async {
    _require(actor);
    if (!to.isAfter(from)) return const [];
    final s = _db.sales;
    final paid =
        s.createdAt.isBiggerOrEqualValue(from) &
        s.createdAt.isSmallerThanValue(to) &
        s.status.equalsValue(SaleStatus.paid);
    final l = _db.saleLines;
    final pr = _db.products;
    final sales = l.saleId.count(distinct: true);
    final qty = l.qtyMilli.sum();
    final lineTotal = l.lineTotalCents.sum();
    JoinedSelectStatement<HasResultSet, dynamic> lines() => _db.selectOnly(l).join([
      innerJoin(s, s.id.equalsExp(l.saleId), useColumns: false),
      innerJoin(pr, pr.id.equalsExp(l.productId), useColumns: false),
    ]);
    final linesQuery = lines();
    final costedNet = (l.lineTotalCents - l.vatCents).sum();
    final costMilli = (l.unitCostCents * l.qtyMilli).sum();
    // cost (cents per unit) × quantity (thousandths) ÷ 1000, rounded once per row.
    int profitCents(TypedResult r) => (r.read(costedNet) ?? 0) - ((r.read(costMilli) ?? 0) / 1000).round();

    /// Profit per [key] from the lines that have a cost price.
    Future<Map<Object?, Money>> profitBy(Expression<Object> key) async {
      final rows =
          await (lines()
                ..addColumns([key, costedNet, costMilli])
                ..where(paid & l.unitCostCents.isNotNull())
                ..groupBy([key]))
              .get();
      return {for (final r in rows) r.read(key): Money.cents(profitCents(r))};
    }

    switch (group) {
      case CustomGroup.product:
        final profits = await profitBy(pr.id);
        final rows =
            await (linesQuery
                  ..addColumns([pr.id, pr.name, pr.unit, sales, qty, lineTotal])
                  ..where(paid)
                  ..groupBy([pr.id, pr.name, pr.unit])
                  ..orderBy([OrderingTerm.desc(lineTotal), OrderingTerm.asc(pr.name)]))
                .get();
        return [
          for (final r in rows)
            (
              label: r.read(pr.name),
              unit: r.read(pr.unit),
              sales: r.read(sales) ?? 0,
              quantity: Quantity.milli(r.read(qty) ?? 0),
              total: Money.cents(r.read(lineTotal) ?? 0),
              profit: profits[r.read(pr.id)],
            ),
        ];
      case CustomGroup.category:
        final profits = await profitBy(pr.category);
        final rows =
            await (linesQuery
                  ..addColumns([pr.category, sales, lineTotal])
                  ..where(paid)
                  ..groupBy([pr.category])
                  ..orderBy([OrderingTerm.desc(lineTotal)]))
                .get();
        return [
          for (final r in rows)
            (
              label: r.read(pr.category),
              unit: null,
              sales: r.read(sales) ?? 0,
              quantity: null,
              total: Money.cents(r.read(lineTotal) ?? 0),
              profit: profits[r.read(pr.category)],
            ),
        ];
      case CustomGroup.cashier:
        final u = _db.users;
        final count = s.id.count();
        final total = s.totalCents.sum();
        final rows =
            await (_db.selectOnly(s).join([innerJoin(u, u.id.equalsExp(s.userId), useColumns: false)])
                  ..addColumns([u.name, count, total])
                  ..where(paid)
                  ..groupBy([u.id, u.name])
                  ..orderBy([OrderingTerm.desc(total)]))
                .get();
        return [
          for (final r in rows)
            (
              label: r.read(u.name),
              unit: null,
              sales: r.read(count) ?? 0,
              quantity: null,
              total: Money.cents(r.read(total) ?? 0),
              profit: null,
            ),
        ];
      case CustomGroup.payment:
        final p = _db.payments;
        final count = p.saleId.count(distinct: true);
        final amount = p.amountCents.sum();
        final rows =
            await (_db.selectOnly(p).join([innerJoin(s, s.id.equalsExp(p.saleId), useColumns: false)])
                  ..addColumns([p.method, count, amount])
                  ..where(paid)
                  ..groupBy([p.method])
                  ..orderBy([OrderingTerm.desc(amount)]))
                .get();
        return [
          for (final r in rows)
            (
              label: r.read(p.method),
              unit: null,
              sales: r.read(count) ?? 0,
              quantity: null,
              total: Money.cents(r.read(amount) ?? 0),
              profit: null,
            ),
        ];
      case CustomGroup.day:
        // Local calendar days, so bucketed here (as the trend chart does).
        final rows =
            await (_db.selectOnly(s)
                  ..addColumns([s.createdAt, s.totalCents])
                  ..where(paid))
                .get();
        final perDay = <String, (int, int)>{};
        String dayKey(DateTime utc) {
          final at = utc.toLocal();
          return '${at.year}-${at.month.toString().padLeft(2, '0')}-${at.day.toString().padLeft(2, '0')}';
        }

        for (final r in rows) {
          final key = dayKey(r.read(s.createdAt)!);
          final (n, sum) = perDay[key] ?? (0, 0);
          perDay[key] = (n + 1, sum + r.read(s.totalCents)!);
        }
        // Profit per local day, from the costed lines (net and cost per line, summed in Dart
        // because the day is local time; rounded once per day).
        final lineNet = l.lineTotalCents - l.vatCents;
        final lineCostMilli = l.unitCostCents * l.qtyMilli;
        final costedLines =
            await (_db.selectOnly(l).join([innerJoin(s, s.id.equalsExp(l.saleId), useColumns: false)])
                  ..addColumns([s.createdAt, lineNet, lineCostMilli])
                  ..where(paid & l.unitCostCents.isNotNull()))
                .get();
        final costPerDay = <String, (int, int)>{};
        for (final r in costedLines) {
          final key = dayKey(r.read(s.createdAt)!);
          final (net, milli) = costPerDay[key] ?? (0, 0);
          costPerDay[key] = (net + r.read(lineNet)!, milli + r.read(lineCostMilli)!);
        }
        final days = perDay.keys.toList()..sort();
        return [
          for (final d in days)
            (
              label: d,
              unit: null,
              sales: perDay[d]!.$1,
              quantity: null,
              total: Money.cents(perDay[d]!.$2),
              profit: switch (costPerDay[d]) {
                null => null,
                (final net, final milli) => Money.cents(net - (milli / 1000).round()),
              },
            ),
        ];
    }
  }

  static void _require(Session actor) {
    if (!actor.can(Permission.viewReports)) throw const PermissionDenied(Permission.viewReports);
  }
}

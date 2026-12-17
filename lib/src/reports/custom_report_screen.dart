import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../auth/session.dart';
import '../core/money.dart';
import '../data/database.dart';
import '../ui/common.dart';
import '../ui/labels.dart';
import 'report_service.dart';
import 'reports_screen.dart';

/// Build your own report: any date range, grouped by product, category,
/// cashier, payment method or day. Copy the table as CSV for a spreadsheet.
class CustomReportScreen extends ConsumerStatefulWidget {
  const CustomReportScreen({super.key});

  @override
  ConsumerState<CustomReportScreen> createState() => _CustomReportScreenState();
}

class _CustomReportScreenState extends ConsumerState<CustomReportScreen> {
  late DateTimeRange _range = _preset(0);
  CustomGroup _group = CustomGroup.product;
  Future<List<CustomRow>>? _rows;

  /// 0 today, 1 this week (from Monday), 2 this month, 3 last 30 days.
  static DateTimeRange _preset(int which) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    return switch (which) {
      1 => DateTimeRange(
        start: today.subtract(Duration(days: today.weekday - 1)),
        end: today,
      ),
      2 => DateTimeRange(start: DateTime(today.year, today.month), end: today),
      3 => DateTimeRange(start: today.subtract(const Duration(days: 29)), end: today),
      _ => DateTimeRange(start: today, end: today),
    };
  }

  @override
  void initState() {
    super.initState();
    _run();
  }

  void _run() {
    final session = ref.read(sessionProvider);
    if (session == null) return;
    final end = _range.end;
    setState(() {
      _rows = ref
          .read(reportServiceProvider)
          .customReport(session, from: _range.start, to: DateTime(end.year, end.month, end.day + 1), group: _group);
    });
  }

  Future<void> _pickRange() async {
    final now = DateTime.now();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: now,
      initialDateRange: _range,
    );
    if (picked == null) return;
    _range = picked;
    _run();
  }

  String _label(AppLocalizations l10n, MaterialLocalizations m, CustomRow r) => switch (_group) {
    CustomGroup.category => r.label ?? l10n.customNoCategory,
    CustomGroup.payment => r.label == PaymentMethod.mpesa.name ? l10n.sellPayMpesa : l10n.sellPayCash,
    CustomGroup.day => m.formatMediumDate(DateTime.parse(r.label!)),
    _ => r.label ?? '',
  };

  static String _plainAmount(Money m) {
    final c = m.cents;
    return '${c ~/ 100}.${(c.abs() % 100).toString().padLeft(2, '0')}';
  }

  static String _csvCell(String s) => s.contains(RegExp('[",\n]')) ? '"${s.replaceAll('"', '""')}"' : s;

  Future<void> _copyCsv(List<CustomRow> rows) async {
    final l10n = context.l10n;
    final m = MaterialLocalizations.of(context);
    final lines = [
      [
        l10n.customColName,
        l10n.customColSales,
        l10n.customColQuantity,
        l10n.customColTotal,
        l10n.customColProfit,
      ].join(','),
      for (final r in rows)
        [
          _csvCell(_label(l10n, m, r)),
          '${r.sales}',
          r.quantity == null ? '' : _csvCell('${r.quantity!.format()} ${r.unit ?? ''}'.trim()),
          _plainAmount(r.total),
          r.profit == null ? '' : _plainAmount(r.profit!),
        ].join(','),
    ];
    await Clipboard.setData(ClipboardData(text: lines.join('\n')));
    if (mounted) showMessage(context, l10n.customCopied(rows.length));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final m = MaterialLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final groups = [
      (CustomGroup.product, l10n.customByProduct),
      (CustomGroup.category, l10n.customByCategory),
      (CustomGroup.cashier, l10n.customByCashier),
      (CustomGroup.payment, l10n.customByPayment),
      (CustomGroup.day, l10n.customByDay),
    ];
    final presets = [l10n.reportRangeDay, l10n.customThisWeek, l10n.customThisMonth, l10n.customLast30];

    return Scaffold(
      appBar: AppBar(title: Text(l10n.customReportTitle)),
      body: PageBody(
        maxWidth: 1000,
        child: FutureBuilder<List<CustomRow>>(
          future: _rows,
          builder: (context, snap) {
            final rows = snap.data ?? const <CustomRow>[];
            final total = rows.fold(Money.zero, (sum, r) => sum + r.total);
            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
              children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(l10n.customPeriod, style: Theme.of(context).textTheme.titleSmall),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            ActionChip(
                              key: const Key('custom-range'),
                              avatar: Icon(Icons.date_range, size: 18, color: scheme.primary),
                              label: Text('${m.formatMediumDate(_range.start)} – ${m.formatMediumDate(_range.end)}'),
                              onPressed: _pickRange,
                            ),
                            for (final (i, label) in presets.indexed)
                              ChoiceChip(
                                key: Key('custom-preset-$i'),
                                label: Text(label),
                                selected: _range == _preset(i),
                                onSelected: (_) {
                                  _range = _preset(i);
                                  _run();
                                },
                              ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        Text(l10n.customGroupBy, style: Theme.of(context).textTheme.titleSmall),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final (g, label) in groups)
                              ChoiceChip(
                                key: Key('custom-group-${g.name}'),
                                label: Text(label),
                                selected: _group == g,
                                onSelected: (_) {
                                  _group = g;
                                  _run();
                                },
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                if (snap.connectionState != ConnectionState.done)
                  const Padding(
                    padding: EdgeInsets.all(32),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (snap.hasError)
                  Text(l10n.loadFailed('${snap.error}'))
                else if (rows.isEmpty)
                  EmptyState(icon: Icons.insights_outlined, text: l10n.reportNoSales)
                else
                  ReportPanel(
                    key: const Key('custom-result'),
                    title: l10n.customResultTitle(rows.length, total.format()),
                    child: Column(
                      children: [
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton.icon(
                            key: const Key('custom-copy'),
                            icon: const Icon(Icons.copy_all_outlined, size: 18),
                            label: Text(l10n.customCopyCsv),
                            onPressed: () => _copyCsv(rows),
                          ),
                        ),
                        for (final (i, r) in rows.indexed)
                          ReportRow(
                            'custom-row-$i',
                            _label(l10n, m, r),
                            r.total.format(),
                            detail: [
                              l10n.reportSalesCount(r.sales),
                              if (r.quantity != null) '${r.quantity!.format()} ${r.unit ?? ''}'.trim(),
                              if (r.profit != null) l10n.customRowProfit(r.profit!.format()),
                            ].join(' · '),
                          ),
                      ],
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

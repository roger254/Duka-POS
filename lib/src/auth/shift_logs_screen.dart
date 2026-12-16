import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/database.dart';
import '../ui/common.dart';
import '../ui/labels.dart';
import 'auth_providers.dart';
import 'shift_log_repository.dart';

/// Shows staff login and logout times on this device (Today / Yesterday / Last 7 days).
class ShiftLogsScreen extends ConsumerStatefulWidget {
  const ShiftLogsScreen({super.key});

  @override
  ConsumerState<ShiftLogsScreen> createState() => _ShiftLogsScreenState();
}

class _ShiftLogsScreenState extends ConsumerState<ShiftLogsScreen> {
  int _preset = 0; // 0 = today, 1 = yesterday, 2 = last 7 days
  int? _userId;

  (DateTime, DateTime) _bounds() {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    return switch (_preset) {
      1 => (today.subtract(const Duration(days: 1)), today),
      2 => (today.subtract(const Duration(days: 6)), today.add(const Duration(days: 1))),
      _ => (today, today.add(const Duration(days: 1))),
    };
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final m = MaterialLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final (from, to) = _bounds();
    final staff = ref.watch(staffListProvider).value ?? const [];
    final entriesStream = ref.watch(shiftLogRepositoryProvider).watchRecent(from: from, to: to, userId: _userId);
    final presets = [l10n.reportRangeDay, l10n.shiftYesterday, l10n.shiftLast7Days];
    final green = scheme.brightness == Brightness.dark ? const Color(0xFF4ADE80) : const Color(0xFF15803D);

    return Scaffold(
      appBar: AppBar(title: Text(l10n.shiftLogsTitle)),
      body: PageBody(
        maxWidth: 960,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final (i, label) in presets.indexed)
                      ChoiceChip(
                        key: Key('shift-preset-$i'),
                        label: Text(label),
                        selected: _preset == i,
                        onSelected: (_) => setState(() => _preset = i),
                      ),
                    if (staff.length > 1)
                      PopupMenuButton<int?>(
                        key: const Key('shift-user-filter'),
                        tooltip: l10n.shiftAllStaff,
                        onSelected: (id) => setState(() => _userId = id),
                        itemBuilder: (_) => [
                          PopupMenuItem<int?>(value: null, child: Text(l10n.shiftAllStaff)),
                          for (final member in staff)
                            PopupMenuItem<int?>(value: member.user.id, child: Text(member.user.name)),
                        ],
                        child: Chip(
                          avatar: const Icon(Icons.person_outline, size: 18),
                          label: Text(
                            _userId == null
                                ? l10n.shiftAllStaff
                                : (staff.where((s) => s.user.id == _userId).firstOrNull?.user.name ??
                                      l10n.shiftAllStaff),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            Expanded(
              child: StreamBuilder<List<ShiftLogEntry>>(
                stream: entriesStream,
                builder: (context, snap) {
                  if (snap.hasError) return Center(child: Text(l10n.loadFailed('${snap.error}')));
                  if (!snap.hasData) return const SkeletonList(rows: 4);
                  final entries = snap.data!;
                  if (entries.isEmpty) {
                    return EmptyState(icon: Icons.schedule_outlined, text: l10n.shiftLogsEmpty);
                  }
                  return ListPanel(
                    itemCount: entries.length,
                    itemBuilder: (context, i) {
                      final e = entries[i];
                      return ListTile(
                        key: Key('shift-log-${e.log.id}'),
                        leading: InitialsBadge(name: e.userName),
                        title: Text(e.userName),
                        subtitle: Text(
                          [
                            m.formatShortDate(e.log.occurredAt),
                            m.formatTimeOfDay(TimeOfDay.fromDateTime(e.log.occurredAt)),
                            ?e.log.deviceLabel,
                          ].join(' · '),
                        ),
                        trailing: StatusChip(
                          text: e.log.event == ShiftEvent.login ? l10n.shiftLoggedIn : l10n.shiftLoggedOut,
                          color: e.log.event == ShiftEvent.login ? green : scheme.onSurfaceVariant,
                        ),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

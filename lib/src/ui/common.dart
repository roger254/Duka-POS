import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../auth/session.dart';
import '../core/errors.dart';
import 'labels.dart';
import 'theme.dart';

/// Shows a short message at the bottom of the screen.
void showMessage(BuildContext context, String text) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));
}

/// Runs [action] and turns the errors a user can fix into a message instead of a crash.
/// Returns true when the action succeeded.
///
/// Dart idea: `on X catch (e)` is Java's `catch (X e)`. Anything else is rethrown
/// so real bugs still surface during testing.
///
/// Known gap: [UserInputException] messages come from the services in English;
/// translating them needs message codes (planned, see CHANGELOG "Known gaps").
Future<bool> runGuarded(BuildContext context, Future<void> Function() action) async {
  try {
    await action();
    return true;
  } on UserInputException catch (e) {
    if (context.mounted) showMessage(context, e.message);
  } on ProductLimitReached catch (e) {
    if (context.mounted) showMessage(context, context.l10n.productLimitReached(e.limit));
  } on PermissionDenied catch (e) {
    if (context.mounted) {
      final l10n = context.l10n;
      showMessage(context, l10n.errorNotAllowed(l10n.permission(e.permission)));
    }
  } on ArgumentError catch (e) {
    if (context.mounted) showMessage(context, '${e.message}');
  }
  return false;
}

/// Centres content and stops it getting too wide on a desktop screen.
class FormWidth extends StatelessWidget {
  const FormWidth({super.key, required this.child, this.maxWidth = 520});
  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: child,
      ),
    );
  }
}

/// Page content on the shared look: padded and kept to a readable width on wide screens.
class PageBody extends StatelessWidget {
  const PageBody({super.key, required this.child, this.maxWidth = 960});
  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: child,
    ),
  );
}

/// A scrolling list drawn as one rounded panel with hairlines between rows
/// (the dashboard card look). The panel is only as tall as its rows, and rows
/// are still built lazily, so long product lists stay fast.
class ListPanel extends StatelessWidget {
  const ListPanel({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
    this.padding = const EdgeInsets.fromLTRB(16, 8, 16, 96),
    this.header,
  });

  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final EdgeInsets padding;

  /// Optional widget above the panel that scrolls with it.
  final Widget? header;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return CustomScrollView(
      slivers: [
        if (header != null)
          SliverPadding(
            padding: EdgeInsets.fromLTRB(padding.left, padding.top, padding.right, 0),
            sliver: SliverToBoxAdapter(child: header),
          ),
        SliverPadding(
          padding: header == null ? padding : padding.copyWith(top: 12),
          sliver: DecoratedSliver(
            decoration: BoxDecoration(
              color: scheme.surfaceContainer,
              borderRadius: BorderRadius.circular(kCardRadius),
              border: Border.all(color: scheme.outlineVariant),
            ),
            sliver: SliverPadding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              sliver: SliverList.separated(
                itemCount: itemCount,
                separatorBuilder: (_, _) => const Divider(indent: 16, endIndent: 16),
                // A see-through Material per row so tap ripples draw above the panel colour.
                itemBuilder: (context, i) => Material(
                  type: MaterialType.transparency,
                  child: Padding(padding: const EdgeInsets.symmetric(horizontal: 6), child: itemBuilder(context, i)),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Pulsing grey rows shaped like a [ListPanel], shown while a list first loads.
class SkeletonList extends StatefulWidget {
  const SkeletonList({super.key, this.rows = 6, this.padding = const EdgeInsets.fromLTRB(16, 12, 16, 16)});
  final int rows;
  final EdgeInsets padding;

  @override
  State<SkeletonList> createState() => _SkeletonListState();
}

class _SkeletonListState extends State<SkeletonList> with SingleTickerProviderStateMixin {
  late final _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 900))
    ..repeat(reverse: true);

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final grey = scheme.surfaceContainerHighest;
    Widget bar(double w, double h) => Container(
      width: w,
      height: h,
      decoration: BoxDecoration(color: grey, borderRadius: BorderRadius.circular(6)),
    );
    return Padding(
      key: const Key('list-loading'),
      padding: widget.padding,
      child: Align(
        alignment: Alignment.topCenter,
        child: FadeTransition(
          opacity: Tween(begin: 0.45, end: 1.0).animate(_pulse),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 22),
              child: Column(
                children: [
                  for (var i = 0; i < widget.rows; i++)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Row(
                        children: [
                          Container(
                            width: 42,
                            height: 42,
                            decoration: BoxDecoration(color: grey, borderRadius: BorderRadius.circular(12)),
                          ),
                          const SizedBox(width: 16),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [bar(160.0 + (i % 3) * 40, 12), const SizedBox(height: 8), bar(110, 10)],
                            ),
                          ),
                          bar(60, 14),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Lifts its child slightly when the mouse is over it (desktop tills); no effect on touch.
class HoverLift extends StatefulWidget {
  const HoverLift({super.key, required this.child});
  final Widget child;

  @override
  State<HoverLift> createState() => _HoverLiftState();
}

class _HoverLiftState extends State<HoverLift> {
  bool _over = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (_) => setState(() => _over = true),
    onExit: (_) => setState(() => _over = false),
    child: AnimatedSlide(
      offset: _over ? const Offset(0, -0.015) : Offset.zero,
      duration: const Duration(milliseconds: 150),
      curve: Curves.easeOut,
      child: AnimatedScale(
        scale: _over ? 1.015 : 1,
        duration: const Duration(milliseconds: 150),
        curve: Curves.easeOut,
        child: widget.child,
      ),
    ),
  );
}

/// "Nothing here yet" with a soft icon, used by every list screen.
class EmptyState extends StatelessWidget {
  const EmptyState({super.key, required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircleAvatar(
              radius: 32,
              backgroundColor: scheme.primary.withValues(alpha: 0.12),
              child: Icon(icon, size: 30, color: scheme.primary),
            ),
            const SizedBox(height: 16),
            Text(
              text,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}

/// A rounded square with a name's first letters (or an icon), the leading item of list rows.
class InitialsBadge extends StatelessWidget {
  const InitialsBadge({super.key, this.name, this.icon, this.muted = false, this.color});
  final String? name;
  final IconData? icon;
  final bool muted;

  /// Null = the shop colour (or grey when [muted]).
  final Color? color;

  static String initials(String name) {
    final words = name.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (words.isEmpty) return '?';
    final first = words.first.characters.first;
    final second = words.length > 1 ? words[1].characters.first : '';
    return (first + second).toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fg = color ?? (muted ? scheme.onSurfaceVariant : scheme.primary);
    return Container(
      width: 42,
      height: 42,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: fg.withValues(alpha: muted ? 0.08 : 0.14),
        borderRadius: BorderRadius.circular(12),
      ),
      child: icon != null
          ? Icon(icon, size: 22, color: fg)
          : Text(
              initials(name ?? ''),
              style: TextStyle(color: fg, fontWeight: FontWeight.w700, fontSize: 15),
            ),
    );
  }
}

/// A titled card grouping related form fields ("Branding", "Receipt details"...).
class SectionCard extends StatelessWidget {
  const SectionCard({super.key, required this.icon, required this.title, this.hint, required this.children});
  final IconData icon;
  final String title;
  final String? hint;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                InitialsBadge(icon: icon),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
                      if (hint != null) Text(hint!, style: theme.textTheme.bodySmall),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            ...children,
          ],
        ),
      ),
    );
  }
}

/// A small rounded label, e.g. "Low", "Cancelled", "Owner".
class StatusChip extends StatelessWidget {
  const StatusChip({super.key, required this.text, this.color});
  final String text;

  /// Null = the shop colour.
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = color ?? Theme.of(context).colorScheme.primary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      decoration: BoxDecoration(color: c.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(20)),
      child: Text(
        text,
        style: TextStyle(color: c, fontSize: 12, fontWeight: FontWeight.w600),
      ),
    );
  }
}

/// A text field for typing a PIN (digits only, hidden).
class PinField extends StatelessWidget {
  const PinField({super.key, required this.controller, required this.label, this.onSubmitted});
  final TextEditingController controller;
  final String label;
  final ValueChanged<String>? onSubmitted;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      obscureText: true,
      keyboardType: TextInputType.number,
      maxLength: 6,
      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      decoration: InputDecoration(labelText: label, helperText: context.l10n.pinHelper, counterText: ''),
      onSubmitted: onSubmitted,
    );
  }
}

/// A date label in a rounded pill; tapping it opens a calendar to jump to any
/// past day (no future dates).
class DatePill extends StatelessWidget {
  const DatePill({super.key, required this.label, required this.initial, required this.onPicked, this.labelKey});
  final String label;
  final DateTime initial;
  final ValueChanged<DateTime> onPicked;
  final Key? labelKey;

  Future<void> _pick(BuildContext context) async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: initial.isAfter(now) ? now : initial,
      firstDate: DateTime(2020),
      lastDate: now,
    );
    if (picked != null) onPicked(picked);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: MaterialLocalizations.of(context).datePickerHelpText,
      child: InkWell(
        key: const Key('date-pill'),
        borderRadius: BorderRadius.circular(20),
        onTap: () => _pick(context),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: scheme.surfaceContainer,
            border: Border.all(color: scheme.outlineVariant),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.calendar_today_outlined, size: 16, color: scheme.primary),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  label,
                  key: labelKey,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

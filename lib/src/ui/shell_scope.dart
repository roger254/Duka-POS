import 'package:flutter/material.dart';

/// Put above a screen shown inside the wide sidebar layout: [trailing] (Hub dot,
/// who is logged in, light/dark, lock) then appears on the right of that
/// screen's top bar, so the window has one header like an admin dashboard.
class ShellScope extends InheritedWidget {
  const ShellScope({super.key, required this.trailing, required super.child});
  final Widget trailing;

  static Widget? trailingOf(BuildContext context) => context.dependOnInheritedWidgetOfExactType<ShellScope>()?.trailing;

  @override
  bool updateShouldNotify(ShellScope old) => old.trailing != trailing;
}

/// The top bar every screen uses: bold title on the left, the screen's own
/// [actions], then (inside the sidebar layout) the shared header items.
class DukaAppBar extends StatelessWidget implements PreferredSizeWidget {
  const DukaAppBar({super.key, required this.title, this.actions = const []});
  final String title;
  final List<Widget> actions;

  static const double height = 64;

  @override
  Size get preferredSize => const Size.fromHeight(height);

  @override
  Widget build(BuildContext context) {
    final trailing = ShellScope.trailingOf(context);
    return AppBar(
      toolbarHeight: height,
      title: Text(title),
      actions: [
        ...actions,
        if (trailing != null) ...[
          if (actions.isNotEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 8),
              child: SizedBox(height: 28, child: VerticalDivider(width: 1)),
            ),
          trailing,
        ],
        const SizedBox(width: 12),
      ],
    );
  }
}

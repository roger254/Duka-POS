import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Layout for the login and first-time setup screens: a panel in the shop's
/// colour (logo, name, greeting) and the form. Wide screens put them side by
/// side; phones show a shorter panel on top. The form fades up on first show.
class AuthLayout extends StatelessWidget {
  const AuthLayout({super.key, required this.brand, required this.child, this.footer, this.watermark, this.background});

  /// Optional picture filling the panel (Shop settings), under a shop-colour tint.
  final Uint8List? background;

  /// Content of the coloured panel (white text reads on it).
  final Widget brand;

  /// The shop logo, drawn large and faint in the corner of the wide panel.
  final Uint8List? watermark;
  final Widget child;
  final Widget? footer;

  static const double wideBreakpoint = 840;

  @override
  Widget build(BuildContext context) {
    final form = _FadeUp(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          child,
          if (footer != null) ...[const SizedBox(height: 24), Center(child: footer)],
        ],
      ),
    );

    return Scaffold(
      body: LayoutBuilder(
        builder: (context, box) {
          if (box.maxWidth >= wideBreakpoint) {
            return Row(
              children: [
                Expanded(
                  flex: 5,
                  child: _BrandPanel(wide: true, watermark: watermark, background: background, child: brand),
                ),
                Expanded(
                  flex: 6,
                  child: Center(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(32),
                      child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 460), child: form),
                    ),
                  ),
                ),
              ],
            );
          }
          return SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _BrandPanel(wide: false, background: background, child: brand),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 24, 20, 24),
                  child: Center(
                    child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 460), child: form),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// Gradient panel in the shop colour with two soft circles for depth.
class _BrandPanel extends StatelessWidget {
  const _BrandPanel({required this.wide, required this.child, this.watermark, this.background});
  final bool wide;
  final Widget child;
  final Uint8List? watermark;
  final Uint8List? background;

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    final deep = Color.lerp(primary, Colors.black, 0.6)!;
    final radius = BorderRadius.circular(wide ? 32 : 28);
    return Container(
      margin: wide ? const EdgeInsets.all(16) : const EdgeInsets.fromLTRB(12, 12, 12, 0),
      decoration: BoxDecoration(
        borderRadius: radius,
        gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [primary, deep]),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          if (background case final picture?) ...[
            Positioned.fill(
              child: Image.memory(
                picture,
                key: const Key('brand-background'),
                fit: BoxFit.cover,
                gaplessPlayback: true,
              ),
            ),
            // Shop-colour tint so the white text stays readable on any picture.
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [primary.withValues(alpha: 0.45), deep.withValues(alpha: 0.85)],
                  ),
                ),
              ),
            ),
          ],
          Positioned(right: -60, top: -60, child: _Circle(size: 220)),
          Positioned(left: -40, bottom: -80, child: _Circle(size: 180)),
          if (watermark case final logo?)
            Positioned(
              right: -40,
              bottom: -40,
              child: IgnorePointer(
                child: Opacity(
                  key: const Key('brand-watermark'),
                  opacity: 0.10,
                  child: Image.memory(logo, width: 280, height: 280, fit: BoxFit.contain, gaplessPlayback: true),
                ),
              ),
            ),
          SafeArea(
            bottom: false,
            child: Padding(
              padding: EdgeInsets.all(wide ? 48 : 24),
              child: DefaultTextStyle.merge(
                style: const TextStyle(color: Colors.white),
                child: IconTheme.merge(
                  data: const IconThemeData(color: Colors.white),
                  child: wide ? Center(child: child) : child,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Circle extends StatelessWidget {
  const _Circle({required this.size});
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(shape: BoxShape.circle, color: Colors.white.withValues(alpha: 0.07)),
  );
}

class _FadeUp extends StatelessWidget {
  const _FadeUp({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 450),
      curve: Curves.easeOutCubic,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(offset: Offset(0, 16 * (1 - t)), child: child),
      ),
      child: child,
    );
  }
}

/// The animated swap between steps of a form (who are you → PIN, shop → owner).
class StepSwitcher extends StatelessWidget {
  const StepSwitcher({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: const Duration(milliseconds: 260),
    switchInCurve: Curves.easeOutCubic,
    switchOutCurve: Curves.easeInCubic,
    layoutBuilder: (current, previous) => Stack(alignment: Alignment.topCenter, children: [...previous, ?current]),
    transitionBuilder: (child, animation) => FadeTransition(
      opacity: animation,
      child: SlideTransition(
        position: Tween(begin: const Offset(0.04, 0), end: Offset.zero).animate(animation),
        child: child,
      ),
    ),
    child: child,
  );
}

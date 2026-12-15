import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../data/database.dart';
import '../shop/branding_widgets.dart';
import '../ui/labels.dart';

/// Whether the feature tour has been shown since the app started.
class IntroDone extends Notifier<bool> {
  @override
  bool build() => false;

  void done() => state = true;
}

/// For tests (and anything else that wants to skip the tour).
class IntroAlreadyDone extends IntroDone {
  @override
  bool build() => true;
}

final introDoneProvider = NotifierProvider<IntroDone, bool>(IntroDone.new);

/// Welcome tour before the login screen: the shop's name and logo, then a few
/// features sliding past on their own (every 4 seconds), each with a small
/// floating picture. "Get started" or "Skip" goes to the login screen.
class IntroScreen extends StatefulWidget {
  const IntroScreen({super.key, required this.settings, required this.onDone});
  final ShopSettings settings;
  final VoidCallback onDone;

  @override
  State<IntroScreen> createState() => _IntroScreenState();
}

class _IntroScreenState extends State<IntroScreen> with SingleTickerProviderStateMixin {
  final _pages = PageController();
  late final AnimationController _float = AnimationController(vsync: this, duration: const Duration(seconds: 3));
  Timer? _auto;
  int _page = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // No movement for people who switched animations off.
    if (MediaQuery.disableAnimationsOf(context)) {
      _float.stop();
      _auto?.cancel();
      _auto = null;
    } else if (_auto == null) {
      _float.repeat();
      _auto = Timer.periodic(const Duration(seconds: 4), (_) => _next(loop: true));
    }
  }

  @override
  void dispose() {
    _auto?.cancel();
    _float.dispose();
    _pages.dispose();
    super.dispose();
  }

  void _next({bool loop = false}) {
    if (!_pages.hasClients) return;
    final count = _features(context.l10n).length;
    final target = _page + 1 >= count ? (loop ? 0 : _page) : _page + 1;
    _pages.animateToPage(target, duration: const Duration(milliseconds: 500), curve: Curves.easeOutCubic);
  }

  List<(IconData, Color, String, String)> _features(AppLocalizations l10n) => [
    (Icons.point_of_sale, const Color(0xFF22C55E), l10n.introSellTitle, l10n.introSellBody),
    (Icons.phone_android, const Color(0xFF0EA5E9), l10n.introPayTitle, l10n.introPayBody),
    (Icons.inventory_2_outlined, const Color(0xFFF59E0B), l10n.introStockTitle, l10n.introStockBody),
    (Icons.insights_outlined, const Color(0xFF8B5CF6), l10n.introReportsTitle, l10n.introReportsBody),
    (Icons.people_outline, const Color(0xFFEC4899), l10n.introStaffTitle, l10n.introStaffBody),
    (Icons.cloud_off_outlined, const Color(0xFF14B8A6), l10n.introOfflineTitle, l10n.introOfflineBody),
  ];

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    final deep = Color.lerp(primary, Colors.black, 0.65)!;
    final features = _features(l10n);
    final background = widget.settings.brandBackground;

    return Scaffold(
      key: const Key('intro'),
      body: Stack(
        fit: StackFit.expand,
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [primary, deep]),
            ),
          ),
          if (background != null) ...[
            Image.memory(background, fit: BoxFit.cover, gaplessPlayback: true),
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [primary.withValues(alpha: 0.55), deep.withValues(alpha: 0.9)],
                ),
              ),
            ),
          ],
          // Slow drifting circles for a bit of life.
          AnimatedBuilder(
            animation: _float,
            builder: (context, _) {
              final t = _float.value * 2 * math.pi;
              return Stack(
                children: [
                  Positioned(right: -80 + 20 * math.sin(t), top: -60 + 14 * math.cos(t), child: const _Bubble(260)),
                  Positioned(left: -60 + 16 * math.cos(t), bottom: -90 + 18 * math.sin(t), child: const _Bubble(220)),
                ],
              );
            },
          ),
          SafeArea(
            child: DefaultTextStyle.merge(
              style: const TextStyle(color: Colors.white),
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 20, 12, 0),
                    child: Row(
                      children: [
                        ShopLogo(bytes: widget.settings.logo, size: 44),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            widget.settings.shopName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleLarge?.copyWith(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        TextButton(
                          key: const Key('intro-skip'),
                          onPressed: widget.onDone,
                          style: TextButton.styleFrom(foregroundColor: Colors.white70),
                          child: Text(l10n.introSkip),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: PageView(
                      controller: _pages,
                      onPageChanged: (i) => setState(() => _page = i),
                      children: [
                        for (final (i, (icon, colour, title, body)) in features.indexed)
                          _Slide(
                            key: Key('intro-slide-$i'),
                            icon: icon,
                            colour: colour,
                            title: title,
                            body: body,
                            float: _float,
                          ),
                      ],
                    ),
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      for (var i = 0; i < features.length; i++)
                        AnimatedContainer(
                          duration: const Duration(milliseconds: 250),
                          margin: const EdgeInsets.symmetric(horizontal: 4),
                          width: i == _page ? 22 : 8,
                          height: 8,
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: i == _page ? 0.95 : 0.4),
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 24, 24, 32),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 360),
                      child: SizedBox(
                        width: double.infinity,
                        height: 52,
                        child: FilledButton(
                          key: const Key('intro-start'),
                          style: FilledButton.styleFrom(
                            backgroundColor: Colors.white,
                            foregroundColor: deep,
                            textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                          ),
                          onPressed: widget.onDone,
                          child: Text(l10n.introStart),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// One feature: a gently floating icon in a glowing circle, a title and a line of text.
class _Slide extends StatelessWidget {
  const _Slide({
    super.key,
    required this.icon,
    required this.colour,
    required this.title,
    required this.body,
    required this.float,
  });
  final IconData icon;
  final Color colour;
  final String title;
  final String body;
  final Animation<double> float;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedBuilder(
                animation: float,
                builder: (context, child) =>
                    Transform.translate(offset: Offset(0, 8 * math.sin(float.value * 2 * math.pi)), child: child),
                child: TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0.6, end: 1),
                  duration: const Duration(milliseconds: 600),
                  curve: Curves.elasticOut,
                  builder: (context, s, child) => Transform.scale(scale: s, child: child),
                  child: Container(
                    width: 140,
                    height: 140,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.white.withValues(alpha: 0.95),
                      boxShadow: [BoxShadow(color: colour.withValues(alpha: 0.55), blurRadius: 40, spreadRadius: 4)],
                    ),
                    child: Icon(icon, size: 64, color: colour),
                  ),
                ),
              ),
              const SizedBox(height: 36),
              Text(
                title,
                textAlign: TextAlign.center,
                style: theme.textTheme.headlineSmall?.copyWith(color: Colors.white, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 12),
              Text(
                body,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyLarge?.copyWith(color: Colors.white.withValues(alpha: 0.85), height: 1.4),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble(this.size);
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(shape: BoxShape.circle, color: Colors.white.withValues(alpha: 0.07)),
  );
}

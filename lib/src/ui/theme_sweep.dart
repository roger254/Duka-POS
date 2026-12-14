import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// Switching light/dark: the new look spreads out in a circle from where the
/// person tapped.
///
/// How: just before the switch, take a picture of the screen; switch the theme
/// underneath; draw the old picture on top with a growing hole cut out of it.
/// Put this in `MaterialApp.builder` so it wraps every screen.
class ThemeSweep extends StatefulWidget {
  const ThemeSweep({super.key, required this.child});
  final Widget child;

  static const duration = Duration(milliseconds: 650);

  /// Runs [change] (which switches the theme), sweeping from [origin] (global
  /// position). Without a ThemeSweep above [context], or with animations
  /// turned off on the device, it just runs [change].
  static Future<void> run(BuildContext context, Offset origin, Future<void> Function() change) {
    final state = context.findAncestorStateOfType<_ThemeSweepState>();
    if (state == null || MediaQuery.disableAnimationsOf(context)) return change();
    return state._run(origin, change);
  }

  @override
  State<ThemeSweep> createState() => _ThemeSweepState();
}

class _ThemeSweepState extends State<ThemeSweep> with SingleTickerProviderStateMixin {
  final _boundary = GlobalKey();
  late final _anim = AnimationController(vsync: this, duration: ThemeSweep.duration);
  ui.Image? _old;
  Offset _origin = Offset.zero;

  Future<void> _run(Offset origin, Future<void> Function() change) async {
    final box = _boundary.currentContext?.findRenderObject() as RenderRepaintBoundary?;
    ui.Image? picture;
    try {
      picture = box?.toImageSync(pixelRatio: MediaQuery.devicePixelRatioOf(context));
    } catch (_) {
      picture = null; // no picture, no sweep: the switch itself still happens
    }
    if (picture == null) return change();

    setState(() {
      _old?.dispose();
      _old = picture;
      _origin = (box!.globalToLocal(origin));
    });
    try {
      await change();
      await _anim.forward(from: 0);
    } finally {
      if (mounted) {
        setState(() {
          _old?.dispose();
          _old = null;
        });
      }
    }
  }

  @override
  void dispose() {
    _anim.dispose();
    _old?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final old = _old;
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(key: _boundary, child: widget.child),
        if (old != null)
          IgnorePointer(
            child: AnimatedBuilder(
              animation: CurvedAnimation(parent: _anim, curve: Curves.easeInOutCubic),
              builder: (context, _) => ClipPath(
                clipper: _OutsideCircle(_origin, Curves.easeInOutCubic.transform(_anim.value)),
                child: RawImage(image: old, fit: BoxFit.fill),
              ),
            ),
          ),
      ],
    );
  }
}

/// The whole area minus a circle that grows from [centre] until it covers every corner.
class _OutsideCircle extends CustomClipper<Path> {
  _OutsideCircle(this.centre, this.progress);
  final Offset centre;
  final double progress;

  @override
  Path getClip(Size size) {
    final corners = [Offset.zero, Offset(size.width, 0), Offset(0, size.height), Offset(size.width, size.height)];
    final maxRadius = corners.map((c) => (c - centre).distance).reduce(math.max);
    return Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addOval(Rect.fromCircle(center: centre, radius: maxRadius * progress));
  }

  @override
  bool shouldReclip(_OutsideCircle old) => old.progress != progress || old.centre != centre;
}

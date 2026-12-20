import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../app/preferences.dart';

/// Shows page view item [index] as [turn] has it at the scroll position of
/// [controller].
///
/// [PageTurn.slide] is the page view's own movement. For the others, the
/// page before the scroll position is the one turning, held in place, and
/// the one after it waits in place beneath, showing where the turning page
/// has uncovered it. Items further away are left where the page view put
/// them. The tree is the same at every position, so pages keep their state.
class PageTurnEffect extends StatelessWidget {
  const PageTurnEffect({
    super.key,
    required this.turn,
    required this.controller,
    required this.index,
    required this.child,
  });

  final PageTurn turn;
  final PageController controller;
  final int index;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (turn == PageTurn.slide) return child;
    return LayoutBuilder(
      builder: (context, constraints) => AnimatedBuilder(
        animation: controller,
        builder: (context, child) {
          final size = constraints.biggest;
          final position =
              controller.hasClients && controller.position.haveDimensions
              ? controller.page ?? index.toDouble()
              : index.toDouble();
          // Where this item is from the scroll position, in pages: below 0
          // it is turning, above 0 it is beneath the turning page.
          final t = size.width > 0 ? index - position : 0.0;
          final turning = t > -1 && t < 0;
          final beneath = t > 0 && t < 1;
          final shift = turning || beneath ? -t * size.width : 0.0;
          // How far over the turning page is.
          final progress = turning ? -t : (beneath ? 1 - t : 0.0);
          return Transform.translate(
            offset: Offset(shift, 0),
            child: switch (turn) {
              PageTurn.flip => _flip(size, progress, turning, beneath, child!),
              _ => _curl(size, progress, turning, beneath, child!),
            },
          );
        },
        child: child,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Flip: the page swings towards the reader around its left edge.

  /// A page [progress] of the way over (0 flat, 1 edge-on), about its left
  /// edge, with some perspective. The angle is picked so that the page's
  /// edge moves about evenly with [progress] (a steady rotation barely
  /// moves it at first, so a drag would seem to stall).
  static Matrix4 _swing(double progress, double width) => Matrix4.identity()
    ..setEntry(3, 2, 0.25 / width)
    ..rotateY(math.acos(1 - progress.clamp(0.0, 1.0)));

  Widget _flip(
    Size size,
    double progress,
    bool turning,
    bool beneath,
    Widget child,
  ) {
    // The turning page covers up to its right edge.
    final clipFrom = beneath
        ? MatrixUtils.transformPoint(
            _swing(progress, size.width),
            Offset(size.width, 0),
          ).dx.clamp(0.0, size.width)
        : 0.0;
    final shade = turning
        ? 0.5 * progress
        : beneath
        ? 0.4 * (1 - progress)
        : 0.0;
    return Transform(
      alignment: Alignment.centerLeft,
      transform: turning ? _swing(progress, size.width) : Matrix4.identity(),
      child: ClipRect(
        clipper: _ClipFrom(clipFrom),
        child: Stack(
          fit: StackFit.expand,
          children: [
            child,
            IgnorePointer(
              child: ColoredBox(color: Colors.black.withValues(alpha: shade)),
            ),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Curl: the bottom right corner is lifted and folded back over the page.

  Widget _curl(
    Size size,
    double progress,
    bool turning,
    bool beneath,
    Widget child,
  ) {
    final fold = turning || beneath ? _Fold(size, progress) : null;
    return Stack(
      fit: StackFit.expand,
      children: [
        ClipPath(
          clipper: _FoldClipper(fold, keepTurned: beneath),
          child: child,
        ),
        IgnorePointer(
          child: CustomPaint(
            painter: turning
                ? _FlapPainter(fold!)
                : beneath
                ? _FoldShadowPainter(fold!)
                : null,
          ),
        ),
      ],
    );
  }
}

/// Clips away everything left of [left].
class _ClipFrom extends CustomClipper<Rect> {
  const _ClipFrom(this.left);

  final double left;

  @override
  Rect getClip(Size size) =>
      Rect.fromLTRB(left, 0, math.max(left, size.width), size.height);

  @override
  bool shouldReclip(_ClipFrom old) => old.left != left;
}

/// Where a page curled [progress] of the way over is folded.
///
/// The bottom right corner is carried along an arc to the left edge and
/// beyond; the fold is the line halfway between the corner's place and
/// where it is now, so the part of the page past the fold lies mirrored on
/// the rest. At 1 the whole page is over.
class _Fold {
  factory _Fold(Size size, double progress) {
    final p = progress.clamp(0.0, 1.0);
    final corner = Offset(size.width, size.height);
    if (p <= 0) {
      // Not yet lifted: a fold past the corner, so nothing is over.
      return _Fold._(size, corner + const Offset(1, 1), const Offset(1, 0));
    }
    final lifted = Offset(
      size.width * (1 - 2 * p),
      size.height * (1 - 0.3 * math.sin(math.pi * p)),
    );
    final away = corner - lifted;
    return _Fold._(size, (corner + lifted) / 2, away / away.distance);
  }

  const _Fold._(this.size, this.point, this.normal);

  final Size size;

  /// A point on the fold line.
  final Offset point;

  /// The fold line's unit normal, towards the part of the page that is over.
  final Offset normal;

  /// How far past the fold [p] is (negative on the part still flat).
  double side(Offset p) =>
      (p.dx - point.dx) * normal.dx + (p.dy - point.dy) * normal.dy;

  Offset mirror(Offset p) => p - normal * (2 * side(p));

  List<Offset> get _page => [
    Offset.zero,
    Offset(size.width, 0),
    Offset(size.width, size.height),
    Offset(0, size.height),
  ];

  /// The part of the page still flat ([turned] false) or already over.
  List<Offset> part({required bool turned}) {
    final sign = turned ? -1.0 : 1.0;
    final polygon = _page;
    final kept = <Offset>[];
    for (var i = 0; i < polygon.length; i++) {
      final a = polygon[i];
      final b = polygon[(i + 1) % polygon.length];
      final sa = sign * side(a);
      final sb = sign * side(b);
      if (sa <= 0) kept.add(a);
      if ((sa < 0 && sb > 0) || (sa > 0 && sb < 0)) {
        kept.add(a + (b - a) * (sa / (sa - sb)));
      }
    }
    return kept;
  }

  /// The turned part, folded back over the flat one: the back of the page.
  List<Offset> get flap => [for (final p in part(turned: true)) mirror(p)];

  static Path path(List<Offset> points) => Path()..addPolygon(points, true);
}

/// Keeps the flat part of the page, or with [keepTurned] the part the fold
/// has uncovered (for the page beneath). No fold keeps everything.
class _FoldClipper extends CustomClipper<Path> {
  _FoldClipper(this.fold, {required this.keepTurned});

  final _Fold? fold;
  final bool keepTurned;

  @override
  Path getClip(Size size) {
    final fold = this.fold;
    if (fold == null) return Path()..addRect(Offset.zero & size);
    return _Fold.path(fold.part(turned: keepTurned));
  }

  @override
  bool shouldReclip(_FoldClipper old) =>
      old.fold?.point != fold?.point ||
      old.fold?.normal != fold?.normal ||
      old.keepTurned != keepTurned;
}

/// The back of the turning page, lying on its front, with a shadow under
/// it and shading that gives it a curve near the fold.
class _FlapPainter extends CustomPainter {
  _FlapPainter(this.fold);

  final _Fold fold;

  @override
  void paint(Canvas canvas, Size size) {
    final flap = fold.flap;
    if (flap.length < 3) return;
    final path = _Fold.path(flap);
    canvas.drawShadow(path, Colors.black, 8, false);
    // Across the flap, from the fold to its furthest point.
    final reach = flap.map((p) => -fold.side(p)).reduce(math.max);
    final from = fold.point;
    final to = fold.point - fold.normal * math.max(reach, 1);
    canvas.drawPath(
      path,
      Paint()
        ..shader = ui.Gradient.linear(
          from,
          to,
          const [Color(0xFFB9B5AC), Color(0xFFF3F0E8), Color(0xFFE6E2D9)],
          const [0, 0.3, 1],
        ),
    );
  }

  @override
  bool shouldRepaint(_FlapPainter old) =>
      old.fold.point != fold.point || old.fold.normal != fold.normal;
}

/// The turning page's shadow on the page beneath, along the fold.
class _FoldShadowPainter extends CustomPainter {
  _FoldShadowPainter(this.fold);

  final _Fold fold;

  @override
  void paint(Canvas canvas, Size size) {
    final uncovered = fold.part(turned: true);
    if (uncovered.length < 3) return;
    final width = size.shortestSide * 0.08;
    canvas.drawPath(
      _Fold.path(uncovered),
      Paint()
        ..shader = ui.Gradient.linear(
          fold.point,
          fold.point + fold.normal * width,
          [Colors.black.withValues(alpha: 0.45), Colors.transparent],
        ),
    );
  }

  @override
  bool shouldRepaint(_FoldShadowPainter old) =>
      old.fold.point != fold.point || old.fold.normal != fold.normal;
}

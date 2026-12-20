import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show Drag;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../app/preferences.dart';
import '../app/providers.dart';
import '../core/sources/page_source.dart';
import '../data/book_extensions.dart';
import '../data/database.dart';
import '../platform/window.dart';
import 'book_info_dialog.dart';
import 'end_of_book.dart';
import 'fit_mode.dart';
import 'open_book.dart';
import 'reader_chrome.dart';
import 'reader_settings.dart';
import 'spreads.dart';
import 'zoomable_page.dart';

/// Full-screen reader showing one page or a two-page spread at a time.
///
/// Owns [source] and closes it when disposed. Saves reading progress on
/// every turn and remembers display settings per book.
class ReaderScreen extends ConsumerStatefulWidget {
  const ReaderScreen({
    super.key,
    required this.source,
    this.book,
    this.initialPage = 0,
  });

  final PageSource source;

  /// The stored row for this book (settings, cached sizes, metadata).
  final Book? book;
  final int initialPage;

  @override
  ConsumerState<ReaderScreen> createState() => _ReaderScreenState();
}

class _ReaderScreenState extends ConsumerState<ReaderScreen> {
  static const _preloadRadius = 2;
  static const _turnDuration = Duration(milliseconds: 220);
  static const _doubleTapWindow = Duration(milliseconds: 250);

  late ReaderSettings _settings;
  late List<Size?> _sizes;

  /// Reading units (one page or a spread). Rebuilt when the layout, the
  /// viewport orientation or the known page sizes change.
  List<List<int>> _units = const [];
  PageController? _controller;
  int _unit = 0;

  /// First page of the current unit: the reading position that survives
  /// re-pairing, and what is saved as progress.
  late int _anchorPage;

  bool _chromeVisible = false;
  bool _locked = false; // current unit is zoomed/pannable
  Size _viewport = Size.zero;
  Timer? _singleTapTimer;
  final _pageKeys = <int, GlobalKey<ZoomablePageState>>{};

  PageSource get _src => widget.source;

  /// The end card ([EndOfBook]) is one more item after the last unit.
  int get _endIndex => _units.length;
  bool get _atEnd => _unit == _endIndex;
  ZoomablePageState? get _current => _pageKeys[_unit]?.currentState;
  String get _title => widget.book?.displayTitle ?? _src.title;

  static bool get _isMobile => Platform.isAndroid || Platform.isIOS;

  @override
  void initState() {
    super.initState();
    final defaults = ref.read(readerDefaultsProvider);
    _settings = widget.book?.settingsOver(defaults) ?? defaults;
    _anchorPage = widget.initialPage.clamp(0, _src.pageCount - 1);
    final cached = widget.book?.cachedPageSizes;
    _sizes = cached ?? List.filled(_src.pageCount, null);
    if (cached == null) unawaited(_probeSizes());
    unawaited(setWindowTitle('$_title — Panelist'));
    if (_isMobile) {
      unawaited(
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky),
      );
    }
  }

  @override
  void dispose() {
    _singleTapTimer?.cancel();
    _controller?.dispose();
    unawaited(_src.close());
    unawaited(setWindowTitle('Panelist'));
    if (_isMobile) {
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    }
    super.dispose();
  }

  /// Learns page sizes (for spread pairing) in the background and caches
  /// them, after giving the first page a head start.
  Future<void> _probeSizes() async {
    await Future<void>.delayed(const Duration(milliseconds: 300));
    if (!mounted) return;
    try {
      final sizes = await _src.probePageSizes();
      if (!mounted) return;
      setState(() => _sizes = sizes);
      await ref
          .read(databaseProvider)
          .savePageSizes(_src.id, encodePageSizes(sizes));
    } on Object {
      // Pairing falls back to treating pages as portrait.
    }
  }

  // ---------------------------------------------------------------------------
  // Units

  /// Rebuilds the units if needed for [viewport]; keeps the anchor page in
  /// view by starting a fresh controller at its unit.
  void _syncUnits(Size viewport) {
    final units = buildSpreads(
      _sizes,
      twoPages: _settings.showsTwoPages(viewport),
      coverAlone: _settings.coverAlone,
    );
    if (_controller != null && _sameUnits(units, _units)) return;
    _units = units;
    _unit = unitOfPage(units, _anchorPage);
    _locked = false;
    _pageKeys.clear();
    final old = _controller;
    _controller = PageController(initialPage: _unit);
    if (old != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
  }

  static bool _sameUnits(List<List<int>> a, List<List<int>> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!listEquals(a[i], b[i])) return false;
    }
    return true;
  }

  void _updateSettings(ReaderSettings s) {
    if (s == _settings) return;
    setState(() => _settings = s);
    ref.read(readerDefaultsProvider.notifier).set(s);
    unawaited(
      ref
          .read(databaseProvider)
          .saveBookSettings(
            _src.id,
            fitMode: s.fit.name,
            layoutMode: s.layout.name,
            coverAlone: s.coverAlone,
          ),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _preload(_unit);
    });
  }

  // ---------------------------------------------------------------------------
  // Navigation

  void _goTo(int unit, {bool animate = true}) {
    final target = unit.clamp(0, _endIndex);
    final controller = _controller;
    if (target == _unit || controller == null) return;
    if (animate && (target - _unit).abs() == 1) {
      unawaited(
        controller.animateToPage(
          target,
          duration: _turnDuration,
          curve: Curves.easeOutCubic,
        ),
      );
    } else {
      controller.jumpToPage(target);
    }
  }

  void _next() => _goTo(_unit + 1);
  void _prev() => _goTo(_unit - 1);

  /// Scrolls the current unit by [fraction] of the viewport height in
  /// direction [dir], or turns the page if it's already at that edge.
  void _scrollOrTurn(int dir, double fraction) {
    final dy = dir * fraction * _viewport.height;
    final scrolled = _current?.scrollBy(dy, animate: true) ?? false;
    if (!scrolled) _goTo(_unit + dir);
  }

  void _onUnitChanged(int unit) {
    if (unit == _endIndex) {
      setState(() {
        _unit = unit;
        _locked = false;
      });
      // Reaching the end finishes the book, even if it ends on a spread.
      unawaited(
        ref.read(databaseProvider).saveProgress(_src.id, _src.pageCount - 1),
      );
      return;
    }
    setState(() {
      _unit = unit;
      _anchorPage = _units[unit].first;
      _locked = false; // the new unit reports its own state
    });
    _pageKeys.removeWhere((i, _) => (i - unit).abs() > _preloadRadius + 2);
    unawaited(ref.read(databaseProvider).saveProgress(_src.id, _anchorPage));
    _preload(unit);
  }

  void _preload(int around) {
    if (_viewport == Size.zero) return;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    for (var d = 1; d <= _preloadRadius; d++) {
      for (final u in [around + d, around - d]) {
        if (u < 0 || u >= _units.length) continue;
        final unit = _units[u];
        for (final page in unit) {
          // Errors are ignored here; the page shows them when it's visited.
          unawaited(
            precacheImage(
              unitPageProvider(
                _src,
                page,
                unit.length,
                _settings.fit,
                _viewport,
                dpr,
              ),
              context,
              onError: (_, _) {},
            ),
          );
        }
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Input

  /// Edge taps turn pages immediately. In the centre, a single tap toggles
  /// the overlay and a double tap zooms, so centre single taps wait briefly
  /// for a possible second tap; edge taps never wait.
  void _onTapUp(TapUpDetails d) {
    final x = d.localPosition.dx / _viewport.width;
    if (x < 0.3 || x > 0.7) {
      _singleTapTimer?.cancel();
      x < 0.3 ? _prev() : _next();
      return;
    }
    if (_singleTapTimer?.isActive ?? false) {
      _singleTapTimer!.cancel();
      _current?.toggleZoomAt(d.globalPosition);
      return;
    }
    _singleTapTimer = Timer(_doubleTapWindow, () {
      if (mounted) setState(() => _chromeVisible = !_chromeVisible);
    });
  }

  Future<void> _escape() async {
    if (await isFullScreen()) {
      await setFullScreen(false);
    } else if (mounted) {
      await Navigator.of(context).maybePop();
    }
  }

  void _cycleFit() =>
      _updateSettings(_settings.copyWith(fit: _settings.fit.next));

  void _cycleLayout() => _updateSettings(
    _settings.copyWith(
      layout: LayoutMode
          .values[(_settings.layout.index + 1) % LayoutMode.values.length],
    ),
  );

  void _toggleCover() =>
      _updateSettings(_settings.copyWith(coverAlone: !_settings.coverAlone));

  void _zoom(double factor) => _current?.zoomBy(factor);

  void _showInfo() {
    final book = widget.book;
    if (book == null) return;
    unawaited(
      showDialog<void>(
        context: context,
        builder: (_) => BookInfoDialog(book: book),
      ),
    );
  }

  Map<ShortcutActivator, VoidCallback> get _shortcuts => {
    const SingleActivator(LogicalKeyboardKey.arrowRight): _next,
    const SingleActivator(LogicalKeyboardKey.arrowLeft): _prev,
    const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
        _scrollOrTurn(1, 0.2),
    const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
        _scrollOrTurn(-1, 0.2),
    const SingleActivator(LogicalKeyboardKey.space): () =>
        _scrollOrTurn(1, 0.9),
    const SingleActivator(LogicalKeyboardKey.space, shift: true): () =>
        _scrollOrTurn(-1, 0.9),
    const SingleActivator(LogicalKeyboardKey.pageDown): () =>
        _scrollOrTurn(1, 0.9),
    const SingleActivator(LogicalKeyboardKey.pageUp): () =>
        _scrollOrTurn(-1, 0.9),
    const SingleActivator(LogicalKeyboardKey.home): () =>
        _goTo(0, animate: false),
    const SingleActivator(LogicalKeyboardKey.end): () =>
        _goTo(_units.length - 1, animate: false),
    const SingleActivator(LogicalKeyboardKey.equal): () => _zoom(1.25),
    const SingleActivator(LogicalKeyboardKey.numpadAdd): () => _zoom(1.25),
    const SingleActivator(LogicalKeyboardKey.minus): () => _zoom(0.8),
    const SingleActivator(LogicalKeyboardKey.numpadSubtract): () => _zoom(0.8),
    const SingleActivator(LogicalKeyboardKey.digit0): () =>
        _current?.resetZoom(),
    const SingleActivator(LogicalKeyboardKey.keyM): _cycleFit,
    const SingleActivator(LogicalKeyboardKey.keyD): _cycleLayout,
    const SingleActivator(LogicalKeyboardKey.keyO): _toggleCover,
    const SingleActivator(LogicalKeyboardKey.keyI): _showInfo,
    const SingleActivator(LogicalKeyboardKey.keyF): toggleFullScreen,
    const SingleActivator(LogicalKeyboardKey.f11): toggleFullScreen,
    const SingleActivator(LogicalKeyboardKey.escape): _escape,
  };

  // ---------------------------------------------------------------------------

  Widget _item(BuildContext context, int u, Size viewport) => u == _endIndex
      ? EndOfBook(
          bookId: _src.id,
          title: _title,
          onOpenNext: (next) =>
              openInReader(context, ref, next.location, replace: true),
          onClose: () => Navigator.of(context).maybePop(),
        )
      : ZoomablePage(
          key: _pageKeys.putIfAbsent(u, GlobalKey.new),
          source: _src,
          pages: _units[u],
          fit: _settings.fit,
          viewport: viewport,
          isCurrent: u == _unit,
          onLockChanged: (locked) {
            if (u == _unit && locked != _locked) {
              setState(() => _locked = locked);
            }
          },
          onScrollPastEdge: (dir) {
            if (u == _unit) _goTo(_unit + dir);
          },
          onPageDrag: (_) => _PageDrag(_controller!),
        );

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: _shortcuts,
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: Colors.black,
          body: LayoutBuilder(
            builder: (context, constraints) {
              final viewport = constraints.biggest;
              if (viewport != _viewport) {
                _viewport = viewport;
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) _preload(_unit);
                });
              }
              _syncUnits(viewport);
              final unit = _units[_atEnd ? _endIndex - 1 : _unit];
              final flip =
                  ref.watch(appPrefsProvider).pageTurn == PageTurn.flip;
              return Stack(
                children: [
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapUp: _onTapUp,
                    child: PageView.builder(
                      key: ObjectKey(_controller),
                      controller: _controller,
                      physics: _locked
                          ? const NeverScrollableScrollPhysics()
                          : null,
                      itemCount: _units.length + 1,
                      onPageChanged: _onUnitChanged,
                      itemBuilder: (context, u) => flip
                          ? _FlipTurn(
                              controller: _controller!,
                              index: u,
                              width: viewport.width,
                              child: _item(context, u, viewport),
                            )
                          : _item(context, u, viewport),
                    ),
                  ),
                  ReaderChrome(
                    visible: _chromeVisible,
                    title: _title,
                    pages: unit,
                    pageCount: _src.pageCount,
                    unit: _atEnd ? _endIndex - 1 : _unit,
                    unitCount: _units.length,
                    settings: _settings,
                    onSeek: (u) => _goTo(u, animate: false),
                    onSettingsChanged: _updateSettings,
                    onInfo: widget.book == null ? null : _showInfo,
                    onBack: () => Navigator.of(context).maybePop(),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// A page turn driven by a finger on the zoomable page (see
/// [ZoomablePage.onPageDrag]).
///
/// Moves the page view with `jumpTo` rather than `ScrollPosition.drag`: a
/// scroll drag makes the page view ignore new pointers on its pages, which
/// would keep a second finger (a pinch) from reaching the page.
class _PageDrag implements Drag {
  _PageDrag(this._controller);

  final PageController _controller;
  static const _flingVelocity = 300.0; // logical px/s

  ScrollPosition get _pos => _controller.position;

  @override
  void update(DragUpdateDetails details) {
    final p = _pos;
    final target = p.pixels - (details.primaryDelta ?? details.delta.dx);
    p.jumpTo(target.clamp(p.minScrollExtent, p.maxScrollExtent));
  }

  @override
  void end(DragEndDetails details) {
    final page = _controller.page ?? 0;
    // Finger moving left (negative velocity) means the next page.
    final v = -(details.primaryVelocity ?? 0);
    final target = v.abs() > _flingVelocity
        ? (v > 0 ? page.floor() + 1 : page.ceil() - 1)
        : page.round();
    _settle(target);
  }

  @override
  void cancel() => _settle((_controller.page ?? 0).round());

  void _settle(int target) {
    final p = _pos;
    final width = p.viewportDimension;
    final last = width > 0 ? (p.maxScrollExtent / width).round() : 0;
    final page = target.clamp(0, last);
    final distance = (page * width - p.pixels).abs();
    final ms = width > 0 ? (120 + 180 * distance / width).round() : 0;
    unawaited(
      _controller.animateToPage(
        page,
        duration: Duration(milliseconds: ms),
        curve: Curves.easeOutCubic,
      ),
    );
  }
}

/// The [PageTurn.flip] turn for page view item [index]: the page before
/// the scroll position swings away around its left edge, towards the
/// reader, and the one after it stays put beneath, uncovered as the turning
/// page's edge passes. Elsewhere the item is left where the page view put
/// it. The tree is the same at every position, so pages keep their state.
class _FlipTurn extends StatelessWidget {
  const _FlipTurn({
    required this.controller,
    required this.index,
    required this.width,
    required this.child,
  });

  final PageController controller;
  final int index;
  final double width;
  final Widget child;

  /// The turn of a page [fraction] of the way over (0 flat, 1 edge-on),
  /// about its left edge, with some perspective. The angle is picked so
  /// that the page's edge moves about evenly with [fraction] (a steady
  /// rotation barely moves it at first, so a drag would seem to stall).
  Matrix4 _turn(double fraction) => Matrix4.identity()
    ..setEntry(3, 2, 0.25 / width)
    ..rotateY(math.acos(1 - fraction.clamp(0.0, 1.0)));

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: controller,
    builder: (context, child) {
      final position =
          controller.hasClients && controller.position.haveDimensions
          ? controller.page ?? index.toDouble()
          : index.toDouble();
      // Where this item is from the scroll position, in pages: below 0 it
      // is turning away, above 0 it is beneath the turning page.
      final t = index - position;
      var shift = 0.0;
      var turn = 0.0;
      var clipFrom = 0.0;
      var shade = 0.0;
      if (width > 0 && t > -1 && t < 0) {
        shift = -t * width;
        turn = -t;
        shade = 0.5 * -t;
      } else if (width > 0 && t > 0 && t < 1) {
        shift = -t * width;
        // The turning page covers up to its right edge.
        clipFrom = MatrixUtils.transformPoint(
          _turn(1 - t),
          Offset(width, 0),
        ).dx.clamp(0.0, width);
        shade = 0.4 * t;
      }
      return Transform.translate(
        offset: Offset(shift, 0),
        child: Transform(
          alignment: Alignment.centerLeft,
          transform: _turn(turn),
          child: ClipRect(
            clipper: _ClipFrom(clipFrom),
            child: Stack(
              fit: StackFit.expand,
              children: [
                child!,
                IgnorePointer(
                  child: ColoredBox(
                    color: Colors.black.withValues(alpha: shade),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
    child: child,
  );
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

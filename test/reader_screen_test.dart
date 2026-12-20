import 'dart:ui' show ImageByteFormat, PictureRecorder;

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:panelist/app/preferences.dart';
import 'package:panelist/app/providers.dart';
import 'package:panelist/core/sources/page_source.dart';
import 'package:panelist/data/book_extensions.dart';
import 'package:panelist/data/database.dart';
import 'package:panelist/library/library_model.dart';
import 'package:panelist/library/library_providers.dart';
import 'package:panelist/reader/fit_mode.dart';
import 'package:panelist/reader/reader_screen.dart';
import 'package:panelist/reader/reader_settings.dart';
import 'package:panelist/reader/spreads.dart';
import 'package:panelist/reader/zoomable_page.dart';

const _portrait = Size(1000, 1500);
const _wide = Size(2000, 1500);

class _FakeSource implements EncodedPageSource {
  _FakeSource(this.sizes, [this.bytes]);

  final List<Size?> sizes;

  /// Encoded bytes for every page; null means undecodable pages.
  final Uint8List? bytes;
  bool closed = false;

  @override
  String get id => 'fake';
  @override
  String get title => 'Fake Comic';
  @override
  int get pageCount => sizes.length;
  // Empty bytes: every page is undecodable, which must not crash the reader.
  @override
  Future<Uint8List> page(int index) async => bytes ?? Uint8List(0);
  @override
  Future<List<Size?>> probePageSizes() async => sizes;
  @override
  Future<String?> readComicInfo() async => null;
  @override
  Future<void> close() async => closed = true;
}

void main() {
  late AppDatabase db;

  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  /// Opens the reader on a fake book whose page sizes are already cached
  /// (so pairing is deterministic). The test viewport is 800x600, i.e.
  /// landscape.
  Future<(_FakeSource, ProviderContainer)> pump(
    WidgetTester tester, {
    List<Size?> sizes = const [
      _portrait,
      _portrait,
      _portrait,
      _portrait,
      _portrait,
    ],
    int initialPage = 0,
    ReaderSettings defaults = const ReaderSettings(layout: LayoutMode.single),
    Uint8List? bytes,
    List<LibraryComic> library = const [],
    PageTurn pageTurn = PageTurn.slide,
  }) async {
    final src = _FakeSource(sizes, bytes);
    final book = (await tester.runAsync(() async {
      await db.recordOpened(
        id: 'fake',
        path: '/x',
        title: 'x',
        pageCount: sizes.length,
      );
      await db.savePageSizes('fake', encodePageSizes(sizes));
      return db.book('fake');
    }))!;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          readerDefaultsProvider.overrideWith(
            () => ReaderDefaultsNotifier(defaults),
          ),
          libraryComicsProvider.overrideWithValue(library),
          appPrefsProvider.overrideWith(
            () => AppPrefsNotifier((pageTurn: pageTurn, minimizeToTray: false)),
          ),
        ],
        child: MaterialApp(
          home: ReaderScreen(source: src, book: book, initialPage: initialPage),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ReaderScreen)),
    );
    return (src, container);
  }

  Future<void> key(WidgetTester tester, LogicalKeyboardKey k) async {
    await tester.sendKeyEvent(k);
    await tester.pumpAndSettle();
  }

  Future<Book> stored(WidgetTester tester) async =>
      (await tester.runAsync(() => db.book('fake')))!;

  testWidgets('keyboard navigation moves between pages', (tester) async {
    await pump(tester);
    expect(find.text('1 / 5'), findsOneWidget);

    await key(tester, LogicalKeyboardKey.arrowRight);
    await key(tester, LogicalKeyboardKey.space);
    expect(find.text('3 / 5'), findsOneWidget);

    await key(tester, LogicalKeyboardKey.arrowLeft);
    expect(find.text('2 / 5'), findsOneWidget);

    await key(tester, LogicalKeyboardKey.end);
    expect(find.text('5 / 5'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.arrowRight); // the end card
    expect(find.text('Finished'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.arrowRight); // clamps there
    expect(find.text('Finished'), findsOneWidget);
    expect(find.text('5 / 5'), findsOneWidget);

    await key(tester, LogicalKeyboardKey.home);
    expect(find.text('1 / 5'), findsOneWidget);
  });

  LibraryComic comic(String file, String? bookId, String number) =>
      LibraryComic(
        LibraryEntry(
          location: '/lib/S/$file',
          rootId: 1,
          folder: 'S',
          fileName: file,
          size: 1,
          modified: 0,
          bookId: bookId,
          series: 'Saga',
          number: number,
        ),
        null,
      );

  testWidgets('the end card finishes the book and offers the next issue', (
    tester,
  ) async {
    await pump(
      tester,
      // Ends on a spread, so the last page itself is never the anchor.
      sizes: const [_portrait, _portrait, _portrait, _portrait],
      defaults: const ReaderSettings(
        layout: LayoutMode.double,
        coverAlone: false,
      ),
      library: [
        comic('saga1.cbz', 'fake', '1'),
        comic('saga3.cbz', null, '3'),
        comic('saga2.cbz', null, '2'),
      ],
    );
    await key(tester, LogicalKeyboardKey.end);
    expect((await stored(tester)).currentPage, 2);
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(find.text('Finished'), findsOneWidget);
    expect(find.text('Next in Saga'), findsOneWidget);
    expect(find.text('Read #2'), findsOneWidget);
    expect((await stored(tester)).currentPage, 3); // the last page: read

    await key(tester, LogicalKeyboardKey.arrowLeft);
    expect(find.text('Finished'), findsNothing);
  });

  testWidgets('the end card without a next issue', (tester) async {
    await pump(tester, library: [comic('saga9.cbz', 'fake', '9')]);
    await key(tester, LogicalKeyboardKey.end);
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(find.text('Finished'), findsOneWidget);
    expect(find.textContaining('Next in'), findsNothing);
    expect(find.text('Back to library'), findsOneWidget);
  });

  testWidgets('edge taps turn pages without delay', (tester) async {
    await pump(tester);
    final size = tester.getSize(find.byType(ReaderScreen));
    await tester.tapAt(Offset(size.width * 0.9, size.height / 2));
    await tester.pumpAndSettle();
    expect(find.text('2 / 5'), findsOneWidget);
    await tester.tapAt(Offset(size.width * 0.1, size.height / 2));
    await tester.pumpAndSettle();
    expect(find.text('1 / 5'), findsOneWidget);
  });

  /// Opens the reader on real, decodable pages, so the zoomable page (and
  /// its touch handling) is built.
  Future<void> pumpDecodable(WidgetTester tester) async {
    final png = (await tester.runAsync(() async {
      final recorder = PictureRecorder();
      Canvas(recorder).drawRect(
        const Rect.fromLTWH(0, 0, 100, 150),
        Paint()..color = const Color(0xFF336699),
      );
      final image = await recorder.endRecording().toImage(100, 150);
      final data = await image.toByteData(format: ImageByteFormat.png);
      return data!.buffer.asUint8List();
    }))!;
    await pump(tester, sizes: List.filled(5, const Size(100, 150)), bytes: png);
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(Durations.short2));
      await tester.pump();
    }
    expect(find.byType(InteractiveViewer), findsWidgets);
  }

  /// The current page's zoom.
  double scale(WidgetTester tester) => tester
      .widgetList<InteractiveViewer>(find.byType(InteractiveViewer))
      .map((v) => v.transformationController!.value.getMaxScaleOnAxis())
      .reduce((a, b) => a > b ? a : b);

  Future<void> drag(
    WidgetTester tester,
    Offset from,
    List<Offset> moves,
  ) async {
    final g = await tester.startGesture(from);
    for (final m in moves) {
      await tester.pump(const Duration(milliseconds: 8));
      await g.moveBy(m);
    }
    await g.up();
    await tester.pumpAndSettle();
  }

  testWidgets('a fast flick turns the page even over a zoomable page', (
    tester,
  ) async {
    await pumpDecodable(tester);
    // A drag whose first move crosses every recognizer's slop at once (as
    // fast flicks do), ending past halfway.
    await drag(tester, const Offset(600, 300), [
      for (var i = 0; i < 5; i++) const Offset(-120, 0),
    ]);
    expect(find.text('2 / 5'), findsOneWidget);
  });

  for (final turn in [PageTurn.flip, PageTurn.curl]) {
    testWidgets('${turn.name}: the page turns in place over the next one', (
      tester,
    ) async {
      await pump(tester, pageTurn: turn);
      final controller = tester
          .widget<PageView>(find.byType(PageView))
          .controller!;
      controller.jumpTo(800 * 0.5); // halfway from page 1 to page 2
      await tester.pump();
      // Both pages stay where the screen is, not slid aside.
      final pages = find.byType(ZoomablePage);
      expect(pages, findsNWidgets(2));
      for (final page in pages.evaluate()) {
        final box = page.renderObject! as RenderBox;
        final origin = box.localToGlobal(Offset.zero);
        expect(origin.dx, closeTo(0, 1));
      }
      controller.jumpTo(800); // turned over
      await tester.pumpAndSettle();
      expect(find.text('2 / 5'), findsOneWidget);
      await key(tester, LogicalKeyboardKey.arrowRight);
      expect(find.text('3 / 5'), findsOneWidget);
    });
  }

  testWidgets('a pinch zooms even if the first finger drifts sideways', (
    tester,
  ) async {
    await pumpDecodable(tester);
    // First finger wanders far enough to start a page drag...
    final a = await tester.startGesture(const Offset(400, 300));
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(milliseconds: 8));
      await a.moveBy(const Offset(-20, 0));
    }
    // ...then the second lands and the fingers spread.
    final b = await tester.startGesture(const Offset(460, 300));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 8));
      await a.moveBy(const Offset(-20, 0));
      await b.moveBy(const Offset(20, 0));
    }
    await a.up();
    await b.up();
    await tester.pumpAndSettle();
    expect(find.text('1 / 5'), findsOneWidget);
    expect(scale(tester), greaterThan(1.5));
  });

  testWidgets('a pinch led by the newest finger zooms, not turns', (
    tester,
  ) async {
    await pumpDecodable(tester);
    // Both fingers down; the second one moves out sideways first (the page
    // view's drag watches only the newest finger).
    final a = await tester.startGesture(const Offset(380, 300));
    await tester.pump(const Duration(milliseconds: 20));
    final b = await tester.startGesture(const Offset(420, 300));
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 8));
      await b.moveBy(const Offset(12, 0));
    }
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 8));
      await a.moveBy(const Offset(-12, 0));
      await b.moveBy(const Offset(12, 0));
    }
    await a.up();
    await b.up();
    await tester.pumpAndSettle();
    expect(find.text('1 / 5'), findsOneWidget);
    expect(scale(tester), greaterThan(1.5));
  });

  testWidgets('zoomed: panning stays on the page, pulling past the edge '
      'turns it', (tester) async {
    await pumpDecodable(tester);
    // Zoom in (about 3x) with a pinch.
    final a = await tester.startGesture(const Offset(380, 300));
    final b = await tester.startGesture(const Offset(420, 300));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 8));
      await a.moveBy(const Offset(-5, 0));
      await b.moveBy(const Offset(5, 0));
    }
    await a.up();
    await b.up();
    await tester.pumpAndSettle();
    expect(scale(tester), inInclusiveRange(2.5, 3.5));

    // A long pan that runs into the right edge and keeps pushing stays on
    // this page.
    await drag(tester, const Offset(700, 300), [
      for (var i = 0; i < 40; i++) const Offset(-30, 0),
    ]);
    expect(find.text('1 / 5'), findsOneWidget);
    expect(scale(tester), greaterThan(2.5));

    // Starting at the edge, pulling further turns the page.
    await drag(tester, const Offset(600, 300), [
      for (var i = 0; i < 8; i++) const Offset(-30, 0),
    ]);
    expect(find.text('2 / 5'), findsOneWidget);
  });

  testWidgets('centre tap toggles the overlay', (tester) async {
    await pump(tester);
    final size = tester.getSize(find.byType(ReaderScreen));
    double opacity() =>
        tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity;
    expect(opacity(), 0);
    await tester.tapAt(size.center(Offset.zero));
    await tester.pump(const Duration(milliseconds: 300)); // double-tap window
    await tester.pumpAndSettle();
    expect(opacity(), 1);
  });

  testWidgets('opens at the saved page and saves progress', (tester) async {
    await pump(tester, initialPage: 3);
    expect(find.text('4 / 5'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect((await stored(tester)).currentPage, 4);
  });

  testWidgets('two-page layout: cover alone, then spreads', (tester) async {
    await pump(
      tester,
      defaults: const ReaderSettings(layout: LayoutMode.double),
    );
    expect(find.text('1 / 5'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(find.text('2–3 / 5'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(find.text('4–5 / 5'), findsOneWidget);
    // Progress is the first page of the spread.
    expect((await stored(tester)).currentPage, 3);
  });

  testWidgets('wide pages are never paired', (tester) async {
    await pump(
      tester,
      sizes: const [_portrait, _portrait, _wide, _portrait, _portrait],
      defaults: const ReaderSettings(layout: LayoutMode.double),
    );
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(find.text('2 / 5'), findsOneWidget); // can't pair with the wide 3
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(find.text('3 / 5'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(find.text('4–5 / 5'), findsOneWidget);
  });

  testWidgets('auto layout uses spreads in landscape', (tester) async {
    await pump(tester, defaults: const ReaderSettings());
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(find.text('2–3 / 5'), findsOneWidget);
  });

  testWidgets('changing layout keeps the reading position', (tester) async {
    await pump(tester, initialPage: 3); // single layout, page 4
    await key(tester, LogicalKeyboardKey.keyD); // -> two pages
    expect(find.text('4–5 / 5'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.keyD); // -> auto (landscape)
    expect(find.text('4–5 / 5'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.keyD); // -> single
    expect(find.text('4 / 5'), findsOneWidget);
  });

  testWidgets('cover toggle re-pairs pages', (tester) async {
    await pump(
      tester,
      defaults: const ReaderSettings(layout: LayoutMode.double),
    );
    await key(tester, LogicalKeyboardKey.keyO);
    expect(find.text('1–2 / 5'), findsOneWidget);
  });

  testWidgets('settings are saved per book and become the default', (
    tester,
  ) async {
    final (_, container) = await pump(tester);
    await key(tester, LogicalKeyboardKey.keyM); // fit: screen -> width
    await key(tester, LogicalKeyboardKey.keyD); // layout: single -> double
    final book = await stored(tester);
    expect(book.fitMode, 'width');
    expect(book.layoutMode, 'double');
    expect(container.read(readerDefaultsProvider).fit, FitMode.width);
    expect(container.read(readerDefaultsProvider).layout, LayoutMode.double);
  });

  testWidgets('closes the source when disposed', (tester) async {
    final (src, _) = await pump(tester);
    await tester.pumpWidget(const SizedBox());
    expect(src.closed, isTrue);
  });
}

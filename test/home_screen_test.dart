import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:panelist/app/providers.dart';
import 'package:panelist/data/database.dart';
import 'package:panelist/home/home_screen.dart';
import 'package:panelist/library/library_providers.dart';
import 'package:panelist/library/library_scanner.dart';
import 'package:panelist/share/remote_library.dart';
import 'package:panelist/share/share_protocol.dart';

void main() {
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

  late _Scanner scanner;
  late _Remote remote;

  Future<void> pump(
    WidgetTester tester, {
    int? shown,
    List<LibraryRoot> roots = const [],
  }) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    scanner = _Scanner();
    remote = _Remote(1);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          coversDirProvider.overrideWithValue(Directory('/nowhere')),
          recentBooksProvider.overrideWith((ref) => Stream.value([])),
          bookProgressProvider.overrideWith((ref) => Stream.value({})),
          libraryRootsProvider.overrideWith((ref) => Stream.value(roots)),
          libraryComicsProvider.overrideWithValue([]),
          libraryScanProvider.overrideWith(() => scanner),
          remoteLibrariesProvider.overrideWith(
            (ref) => Stream.value([
              const RemoteLibrary(
                id: 1,
                serverId: 'pc',
                name: 'Desktop',
                address: '127.0.0.1:1',
                token: 't',
              ),
            ]),
          ),
          remoteComicsProvider.overrideWith2((_) => remote),
          shownLibraryProvider.overrideWith(() => ShownLibrary(shown)),
        ],
        child: const MaterialApp(home: HomeScreen()),
      ),
    );
    await tester.pumpAndSettle();
    scanner.scans = 0; // The one at start.
  }

  testWidgets(
    'a paired library is searched and refreshed with no folder here',
    (tester) async {
      await pump(tester, shown: 1);
      await tester.tap(find.byTooltip('Refresh library'));
      await tester.pumpAndSettle();
      expect((remote.refreshes, scanner.scans), (1, 0));

      await tester.tap(find.byTooltip('Search library'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'saga');
      await tester.pumpAndSettle();
      expect(find.text('Saga #1'), findsWidgets);
      expect(find.text('Bone #1'), findsNothing);
    },
  );

  testWidgets('this device’s library is rescanned', (tester) async {
    await pump(
      tester,
      roots: [const LibraryRoot(id: 1, location: '/nowhere', name: 'C')],
    );
    await tester.tap(find.byTooltip('Rescan library'));
    await tester.pumpAndSettle();
    expect((remote.refreshes, scanner.scans), (0, 1));
    expect(find.byTooltip('Search library'), findsOneWidget);
  });

  testWidgets('nothing to search or rescan without a folder', (tester) async {
    await pump(tester);
    expect(find.text('Choose library folder'), findsOneWidget);
    expect(find.byTooltip('Search library'), findsNothing);
    expect(find.byTooltip('Rescan library'), findsNothing);
  });
}

class _Scanner extends LibraryScanner {
  int scans = 0;

  @override
  Future<void> scan() async => scans++;
}

class _Remote extends RemoteComicsNotifier {
  _Remote(super.library);
  int refreshes = 0;

  @override
  RemoteComics build() => const RemoteComics(
    comics: [
      RemoteComic(
        id: 'a',
        folder: '',
        fileName: 'Saga 001.cbz',
        size: 1,
        series: 'Saga',
        number: '1',
      ),
      RemoteComic(
        id: 'b',
        folder: '',
        fileName: 'Bone 001.cbz',
        size: 1,
        series: 'Bone',
        number: '1',
      ),
    ],
  );

  @override
  Future<void> refresh() async => refreshes++;
}

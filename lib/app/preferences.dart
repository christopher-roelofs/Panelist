import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/database.dart';
import '../platform/window.dart' as window;
import 'providers.dart';

/// How the reader moves from one page to the next.
enum PageTurn {
  /// Pages slide sideways.
  slide('Slide'),

  /// The page swings away around its left edge, like a book's, showing
  /// the next one beneath it.
  flip('Flip'),

  /// The bottom right corner lifts and the page folds back over itself,
  /// showing the next one past the fold.
  curl('Curl');

  const PageTurn(this.label);

  final String label;
}

typedef AppPrefs = ({PageTurn pageTurn, bool minimizeToTray});

const AppPrefs defaultAppPrefs = (
  pageTurn: PageTurn.slide,
  minimizeToTray: false,
);

final appPrefsProvider = NotifierProvider<AppPrefsNotifier, AppPrefs>(
  AppPrefsNotifier.new,
);

/// App-wide preferences that aren't about looks ([AppThemeNotifier]) or a
/// book's display ([ReaderDefaultsNotifier]).
class AppPrefsNotifier extends Notifier<AppPrefs> {
  AppPrefsNotifier([this._initial = defaultAppPrefs]);

  static const _pageTurnKey = 'reader.pageTurn';
  static const _trayKey = 'window.minimizeToTray';

  /// Loads the stored preferences (call before building the app) and
  /// passes the window ones to the runner.
  static Future<AppPrefs> load(AppDatabase db) async {
    final name = await db.setting(_pageTurnKey);
    final prefs = (
      pageTurn:
          PageTurn.values.where((v) => v.name == name).firstOrNull ??
          defaultAppPrefs.pageTurn,
      minimizeToTray: await db.setting(_trayKey) == 'true',
    );
    if (prefs.minimizeToTray) unawaited(window.setMinimizeToTray(true));
    return prefs;
  }

  final AppPrefs _initial;

  @override
  AppPrefs build() => _initial;

  void setPageTurn(PageTurn turn) {
    state = (pageTurn: turn, minimizeToTray: state.minimizeToTray);
    unawaited(ref.read(databaseProvider).setSetting(_pageTurnKey, turn.name));
  }

  void setMinimizeToTray(bool on) {
    state = (pageTurn: state.pageTurn, minimizeToTray: on);
    unawaited(window.setMinimizeToTray(on));
    unawaited(ref.read(databaseProvider).setSetting(_trayKey, '$on'));
  }
}

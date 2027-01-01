import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/l10n/app_localizations_en.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/services/app_actions.dart';
import 'package:mornye/widgets/desktop/desktop_tray.dart';

/// The desktop tray no longer offers the removed recognition action.
void main() {
  test('desktop tray menu has no recognition action', () {
    final menu = desktopTrayMenu((
      behavior: DesktopCloseBehavior.quit,
      playing: false,
      downloading: false,
      remote: false,
      title: '',
      artist: '',
    ), AppLocalizationsEn());
    expect(menu.keys, isNot(contains('recognize')));
    expect(menu.keys, containsAll(['show', 'hide', 'downloads', 'quit']));
    expect(
      AppAction.values.map((action) => action.name),
      isNot(contains('recognize')),
    );
  });
}

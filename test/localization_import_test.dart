import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/constants/language_choices.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/l10n/supported_locales.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('selectable languages have generated localizations', () async {
    for (final choice in appLanguageChoices) {
      if (choice.$1 == 'system') continue;
      final parts = choice.$1.split('_');
      final locale = Locale(parts.first, parts.length == 2 ? parts.last : null);
      expect(AppLocalizations.delegate.isSupported(locale), isTrue);
      final strings = await AppLocalizations.delegate.load(locale);
      expect(strings.settingsTitle, isNotEmpty);
    }
    expect(appLanguageChoices.map((choice) => choice.$1), [
      'system',
      'en',
      'ar',
      'fr',
    ]);
    expect(AppLocalizations.supportedLocales, const [
      Locale('en'),
      Locale('ar'),
      Locale('fr'),
    ]);
  });

  test('kept locale resolution follows the app matrix', () {
    final supported = AppLocalizations.supportedLocales;
    expect(
      resolveSupportedLocale(const Locale('ar', 'EG'), supported),
      const Locale('ar'),
    );
    expect(
      resolveSupportedLocale(const Locale('fr', 'CA'), supported),
      const Locale('fr'),
    );
    expect(
      resolveSupportedLocale(const Locale('de'), supported),
      const Locale('en'),
    );
    expect(
      resolveSupportedLocale(const Locale('zh', 'CN'), supported),
      const Locale('en'),
    );
    expect(resolveSupportedLocale(null, supported), const Locale('en'));

    expect(appLocalizationsFor('ar').settingsTitle, 'الإعدادات');
    expect(appLocalizationsFor('fr').settingsTitle, 'Paramètres');
    expect(appLocalizationsFor('de').settingsTitle, 'Settings');

    final dispatcher = TestWidgetsFlutterBinding.instance.platformDispatcher;
    dispatcher
      ..localeTestValue = const Locale('fr', 'CA')
      ..localesTestValue = const [Locale('fr', 'CA')];
    addTearDown(() {
      dispatcher
        ..clearLocaleTestValue()
        ..clearLocalesTestValue();
    });
    expect(appLocalizationsFor('system').settingsTitle, 'Paramètres');
    dispatcher
      ..localeTestValue = const Locale('de', 'DE')
      ..localesTestValue = const [Locale('de', 'DE')];
    expect(appLocalizationsFor('system').settingsTitle, 'Settings');
  });

  test('missing translations fall back to English', () {
    final en = lookupAppLocalizations(const Locale('en'));
    final ar = lookupAppLocalizations(const Locale('ar'));
    final fr = lookupAppLocalizations(const Locale('fr'));
    expect(en.appIconMatchColor, 'Match the app color');
    expect(ar.appIconMatchColor, en.appIconMatchColor);
    expect(fr.appIconMatchColor, en.appIconMatchColor);
    expect(ar.localeName, 'ar');
    expect(fr.localeName, 'fr');
  });

  test('imported messages keep device names and real counts', () {
    expect(appLocalizationsFor('fr').linkPaired('DEVICE'), contains('DEVICE'));
    for (final strings in [
      appLocalizationsFor('ar'),
      appLocalizationsFor('fr'),
      appLocalizationsFor('en'),
    ]) {
      for (final count in [1, 2, 5, 11, 21, 22, 51, 101]) {
        for (final label in [
          strings.lyricsPickerLineCount(count),
          strings.linkDownloadQueuedOnDesktop(count, 'DEVICE'),
          strings.lyricsTranslationClearCacheSubtitle(count),
          strings.listeningRewindPlays(count),
          strings.listeningRewindNewArtistsBody(count),
          strings.playlistsCount(count),
          strings.queuePlaylistCount(count),
          strings.timeMinutesAgo(count),
          strings.libraryFindMovedDownloadsResult(count, 0),
        ]) {
          expect(label, contains('$count'), reason: label);
        }
      }
      for (final label in [
        strings.linkSendSending,
        strings.linkTransferPhoneReceiving,
        strings.linkTransferPhoneOffered,
      ]) {
        expect(label(1, 'TITLE', 'DEVICE'), contains('TITLE'));
        expect(label(21, '', 'DEVICE'), contains('21'));
      }
    }
  });

  test(
    'imported conversion labels keep format and quality arguments',
    () async {
      for (final locale in AppLocalizations.supportedLocales) {
        final strings = await AppLocalizations.delegate.load(locale);
        final lossless = strings.trackConvertActionLabelLossless(
          'SOURCE_FORMAT',
          'TARGET_FORMAT',
          'QUALITY',
        );
        final lossy = strings.trackConvertActionLabelLossy(
          'SOURCE_FORMAT',
          'TARGET_FORMAT',
          'BITRATE',
        );
        for (final value in ['SOURCE_FORMAT', 'TARGET_FORMAT', 'QUALITY']) {
          expect(lossless, contains(value), reason: locale.toString());
        }
        for (final value in ['SOURCE_FORMAT', 'TARGET_FORMAT', 'BITRATE']) {
          expect(lossy, contains(value), reason: locale.toString());
        }
      }
    },
  );

  test('duplicate warnings keep only the two count arguments', () async {
    for (final locale in AppLocalizations.supportedLocales) {
      final strings = await AppLocalizations.delegate.load(locale);
      final message = strings.duplicatesKeepBestAllMessage(19, 7);
      expect(message, contains('19'), reason: locale.toString());
      expect(message, contains('7'), reason: locale.toString());
    }
  });

  test('paused scan notifications retain the scanned file count', () async {
    for (final locale in AppLocalizations.supportedLocales) {
      final strings = await AppLocalizations.delegate.load(locale);
      expect(
        strings.notifLibraryScanPausedBody(37),
        contains('37'),
        reason: locale.toString(),
      );
    }
  });

  for (final (locale, title) in [
    (const Locale('en'), 'Settings'),
    (const Locale('ar'), 'الإعدادات'),
    (const Locale('fr'), 'Paramètres'),
  ]) {
    testWidgets('kept locale $locale loads through the app delegates', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          locale: locale,
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: appLocalizationsDelegates,
          home: Builder(
            builder: (context) => Scaffold(
              body: Text(AppLocalizations.of(context).settingsTitle),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(title), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final (locale, direction, title) in [
    (const Locale('ar'), TextDirection.rtl, 'الإعدادات'),
    (const Locale('fr'), TextDirection.ltr, 'Paramètres'),
  ]) {
    testWidgets('$locale lays out in $direction', (tester) async {
      late TextDirection directionality;
      await tester.pumpWidget(
        MaterialApp(
          locale: locale,
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: appLocalizationsDelegates,
          home: Builder(
            builder: (context) {
              directionality = Directionality.of(context);
              return Scaffold(
                body: Text(AppLocalizations.of(context).settingsTitle),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(directionality, direction);
      expect(find.text(title), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}

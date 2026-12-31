import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/l10n/app_localizations.dart';
import 'package:mornye/l10n/app_localizations_en.dart';

import '../scripts/gen_l10n.dart';

void main() {
  test('a translation loses stray spaces, and an empty one is English', () {
    expect(
      cleanTranslation(
        {'title': 'Layout', 'joiner': ' and ', 'label': 'Exclusive access'},
        {'@@locale': 'xx', 'title': 'Aspecto\n', 'joiner': ' e ', 'label': ''},
      ),
      {'@@locale': 'xx', 'title': 'Aspecto', 'joiner': ' e '},
    );
  });

  test('Crowdin source has no duplicate ARB metadata keys', () {
    // Inspect each entry before the decoded map discards repeated keys.
    final seen = <String>{};
    final duplicates = <String>{};
    jsonDecode(
      File('lib/l10n/arb/app_en.arb').readAsStringSync(),
      reviver: (key, value) {
        if (key is String && key.startsWith('@') && !seen.add(key)) {
          duplicates.add(key);
        }
        return value;
      },
    );
    expect(duplicates, isEmpty);
  });

  test('French settings labels and counts survive compact generation', () {
    final fr = lookupAppLocalizations(const Locale('fr'));
    final en = lookupAppLocalizations(const Locale('en'));
    for (final (localized, english) in [
      (fr.linkDesktopSettingsTitle, en.linkDesktopSettingsTitle),
      (fr.linkDesktopSettingsSubtitle, en.linkDesktopSettingsSubtitle),
    ]) {
      expect(localized, isNotEmpty);
      expect(localized, isNot(english));
    }
    expect(fr.audioAnalysisChannelNumber(2), 'Ch 2');
    expect(fr.settingsPodcastDownloadsSize('12 MB'), contains('12 MB'));
    for (final count in [1, 2, 5, 21, 22]) {
      expect(fr.linkDesktopStatusRunning(count), contains('$count'));
      expect(fr.linkDesktopCatalogSongs(count), contains('$count'));
    }
  });

  test(
    'album and artist counts preserve the actual totals in every locale',
    () {
      for (final locale in AppLocalizations.supportedLocales) {
        final l10n = lookupAppLocalizations(locale);
        for (final count in [0, 1, 2, 11, 21, 51, 111, 121]) {
          for (final (kind, text, expected) in [
            ('tracks', l10n.tracksCount(count), [count]),
            ('queue', l10n.queueTrackCount(count), [count]),
            ('footer', l10n.albumFooterLength(count, 121), [count, 121]),
            (
              'artist',
              l10n.libraryArtistAlbumsAndSongs(count, 121),
              [count, 121],
            ),
          ]) {
            final numbers = RegExp(
              r'\d+',
            ).allMatches(text).map((m) => int.parse(m[0]!));
            // Arabic grammar spells out zero, one and two without a digit.
            if (locale.languageCode == 'ar' &&
                (kind == 'tracks' || kind == 'queue') &&
                count <= 2) {
              expect(
                text,
                const {
                  0: 'لا توجد أغاني محددة',
                  1: 'أغنية واحدة',
                  2: 'أغنيتين',
                }[count],
                reason: '$locale: $text',
              );
              continue;
            }
            expect(numbers, expected, reason: '$locale: $text');
          }
        }
      }
    },
  );

  test('generated supportedLocales contains every ARB with English first', () {
    final codes = AppLocalizations.supportedLocales
        .map((locale) => locale.toString())
        .toList();
    expect(codes, ['en', 'ar', 'fr']);
    final files =
        Directory('lib/l10n/arb')
            .listSync()
            .whereType<File>()
            .map((file) => file.uri.pathSegments.last)
            .where((name) => name.startsWith('app_') && name.endsWith('.arb'))
            .map((name) => name.substring(4, name.length - 4))
            .toList()
          ..sort();
    expect(codes.toSet(), files.toSet());
  });

  test('translations keep escapes, word order and English fallbacks', () {
    Map<String, dynamic> arb(String code) =>
        jsonDecode(File('lib/l10n/arb/app_$code.arb').readAsStringSync())
            as Map<String, dynamic>;
    final en = arb('en');
    for (final locale in AppLocalizations.supportedLocales) {
      final strings = lookupAppLocalizations(locale);
      final values = cleanTranslation(en, arb(locale.toString()));
      for (final (key, value) in [
        ('settingsTitle', strings.settingsTitle),
        ('deviceTransfer', strings.deviceTransfer),
        (
          'trackRedownloadConfirmMessage',
          strings.trackRedownloadConfirmMessage,
        ),
        ('precisePlayerVolumeHint', strings.precisePlayerVolumeHint),
      ]) {
        expect(value, values[key] ?? en[key], reason: '$locale.$key');
      }
      // Some languages put the device first. An argument that resembles a
      // second placeholder must pass through verbatim.
      const args = {'action': r'Move {name}', 'name': r"Max's \$1"};
      final template =
          (values['linkFileActionOn'] ?? en['linkFileActionOn']) as String;
      expect(
        strings.linkFileActionOn(args['action']!, args['name']!),
        template.replaceAllMapped(
          RegExp(r'\{(action|name)\}'),
          (m) => args[m[1]]!,
        ),
        reason: '$locale.linkFileActionOn',
      );
    }
    // A formatting locale does not change the implementation being used.
    final english = AppLocalizationsEn('fr');
    expect(english.localeName, 'fr');
    expect(english.settingsTitle, en['settingsTitle']);
    expect(english.linkFileActionOn('Move', 'A'), 'Move on A');
  });

  test('active locales resolve and inherit en', () {
    final en = lookupAppLocalizations(const Locale('en'));
    for (final locale in AppLocalizations.supportedLocales) {
      final l10n = lookupAppLocalizations(locale);
      expect(l10n, isA<AppLocalizationsEn>(), reason: '$locale');
      expect(l10n.settingsTitle, isNotEmpty, reason: '$locale');
      expect(
        l10n.libraryLyricsSearchDescription,
        isNotEmpty,
        reason: '$locale',
      );
      expect(l10n.libraryLyricsIndexing(3), isNotEmpty, reason: '$locale');
    }

    // Translated locales emit their localized strings while untranslated
    // keys inherit cleanly from English.
    final fr = lookupAppLocalizations(const Locale('fr'));
    expect(fr.settingsTitle, isNot(en.settingsTitle));
    expect(fr.appIconMatchColor, en.appIconMatchColor);
    final ar = lookupAppLocalizations(const Locale('ar'));
    expect(ar.settingsTitle, isNot(en.settingsTitle));
    expect(ar.appIconMatchColor, en.appIconMatchColor);
  });
}

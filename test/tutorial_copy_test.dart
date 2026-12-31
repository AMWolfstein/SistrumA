import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/l10n/app_localizations.dart';

void main() {
  group('setup and tutorial copy', () {
    test('uses the current app name and extension-based workflow', () {
      for (final locale in AppLocalizations.supportedLocales) {
        final strings = lookupAppLocalizations(locale);
        final setupTagline = strings
            .onboardingExtensionsMessage('Store')
            .toLowerCase();
        final firstTip = strings.onboardingFindMessage.toLowerCase();

        expect(
          strings.onboardingWelcomeTitle,
          contains('Mornye'),
          reason: 'Unexpected app name for $locale',
        );
        expect(
          strings.onboardingOpenApp,
          contains('Mornye'),
          reason: 'Unexpected app name in onboarding action for $locale',
        );
        expect(strings.appName, 'Mornye', reason: 'App name for $locale');
        expect(
          setupTagline,
          isNot(contains('spotify')),
          reason: 'Provider-specific onboarding tagline for $locale',
        );
        expect(
          firstTip,
          isNot(anyOf(contains('spotify'), contains('deezer'))),
          reason: 'Provider-specific onboarding tip for $locale',
        );
      }
    });

    test('English and French describe the current feature set', () {
      final english = lookupAppLocalizations(const Locale('en'));
      final french = lookupAppLocalizations(const Locale('fr'));

      expect(
        english.onboardingExtensionsMessage('Store'),
        contains('Extensions'),
      );
      expect(english.onboardingFindMessage, contains('paste a link'));
      expect(english.onboardingSaveMessage, contains('without internet'));
      expect(english.onboardingLibraryMessage, contains('playlists'));
      expect(
        french.onboardingExtensionsMessage('Réglages'),
        contains('Les extensions'),
      );
      expect(french.onboardingFindMessage, contains('collez un lien'));
      expect(french.onboardingSaveMessage, contains('hors ligne'));
      expect(french.onboardingLibraryMessage, contains('playlists'));
    });

    test('English and French present a music app, not a downloader', () {
      final strings = <String Function(AppLocalizations)>[
        (l) => l.onboardingWelcomeTitle,
        (l) => l.onboardingWelcomeMessage,
        (l) => l.onboardingLanguageTitle,
        (l) => l.onboardingLanguageMessage,
        (l) => l.onboardingPermissionsTitle(1),
        (l) => l.onboardingPermissionsMessage,
        (l) => l.onboardingTicketStorageNote,
        (l) => l.onboardingTicketNotifications,
        (l) => l.onboardingTicketNotificationsNote,
        (l) => l.onboardingTicketNearbyNote,
        (l) => l.onboardingTicketAllowed,
        (l) => l.onboardingFolderTitle,
        (l) => l.onboardingFolderMessage,
        (l) => l.onboardingFolderChosen,
        (l) => l.onboardingExtensionsTitle,
        (l) => l.onboardingExtensionsMessage('Store'),
        (l) => l.onboardingExtensionSongInfo,
        (l) => l.onboardingExtensionSources,
        (l) => l.onboardingFindTitle,
        (l) => l.onboardingFindMessage,
        (l) => l.onboardingFindHint,
        (l) => l.onboardingSaveTitle,
        (l) => l.onboardingSaveMessage,
        (l) => l.onboardingQualitySmall,
        (l) => l.onboardingPlaysOffline,
        (l) => l.onboardingLibraryTitle,
        (l) => l.onboardingLibraryMessage,
        (l) => l.onboardingSongCount(2),
        (l) => l.onboardingLookTitle,
        (l) => l.onboardingLookMessage,
        (l) => l.onboardingReadyTitle,
        (l) => l.onboardingReadyMessage,
        (l) => l.onboardingOpenApp,
        (l) => l.onboardingSkip,
        (l) => l.onboardingFolderChange,
        (l) => l.onboardingFolderDropHint,
        (l) => l.onboardingFolderDrop,
        (l) => l.onboardingFolderJoins,
        (l) => l.onboardingFolderReady,
        (l) => l.onboardingFolderSongs(2),
        (l) => l.onboardingSampleFolder,
        (l) => l.onboardingExtensionSearchNote,
        (l) => l.onboardingExtensionSongInfoNote,
        (l) => l.onboardingExtensionSourcesNote,
        (l) => l.onboardingExtensionLyricsNote,
        (l) => l.onboardingQualityHiResNote,
        (l) => l.onboardingQualityLosslessNote,
        (l) => l.onboardingQualitySmallNote,
        (l) => l.onboardingKeyboardTitle,
        (l) => l.onboardingKeyboardMessage('Ctrl'),
        (l) => l.onboardingVolume(50),
      ];
      // Every live onboarding string of the English source is checked.
      final source =
          jsonDecode(File('lib/l10n/arb/app_en.arb').readAsStringSync())
              as Map<String, dynamic>;
      expect(
        source.keys.where((key) => key.startsWith('onboarding')),
        hasLength(strings.length),
      );
      // tutorialLibraryTitle remains for the profile's Ways entry; the old
      // tutorial panels and their other strings were removed with TV support.
      expect(
        source.keys.where((key) => key.startsWith('tutorial')).toList(),
        equals(['tutorialLibraryTitle']),
      );
      for (final code in ['en', 'fr']) {
        final l10n = lookupAppLocalizations(Locale(code));
        for (final read in strings) {
          final text = read(l10n).toLowerCase();
          expect(
            text,
            isNot(
              anyOf(
                contains('download'),
                contains('unduh'),
                contains('télécharg'),
              ),
            ),
            reason: '$code: ${read(l10n)}',
          );
        }
        expect(l10n.tutorialLibraryTitle, isNotEmpty, reason: code);
        expect(
          l10n.tutorialLibraryTitle.toLowerCase(),
          isNot(
            anyOf(
              contains('download'),
              contains('unduh'),
              contains('télécharg'),
            ),
          ),
          reason: '$code: ${l10n.tutorialLibraryTitle}',
        );
      }
    });
  });
}

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/providers/extension_provider.dart';
import 'package:mornye/providers/lyrics_translation_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/providers/theme_provider.dart';
import 'package:mornye/screens/settings/lyrics_translation_settings_page.dart';
import 'package:mornye/screens/settings/lyrics_settings_page.dart';
import 'package:mornye/screens/settings/places/place_parts.dart';
import 'package:mornye/screens/settings/places/settings_place.dart';
import 'package:mornye/services/lyrics_translation.dart';
import 'package:mornye/theme/app_theme.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/utils/desktop_platform.dart';
import 'package:mornye/utils/settings_search_catalog.dart';
import 'package:mornye/widgets/settings_group.dart';
import 'package:mornye/widgets/settings_previews.dart';
import 'package:mornye/widgets/settings_previews_lyrics.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/settings_part_page.dart';
import 'support/tooltip_finder.dart';

class _Extensions extends ExtensionNotifier {
  @override
  ExtensionState build() => const ExtensionState();
}

class _Cache extends LyricsTranslationCache {
  @override
  Future<LyricsTranslationResult?> read(String key) async => null;
  @override
  Future<void> write(String key, LyricsTranslationResult result) async {}
  @override
  Future<int> count() async => 2;
  @override
  Future<void> clear() async {}
}

/// Pumps [home] on a 400 dp phone, or a 900 dp tablet with [tablet].
Future<ProviderContainer> _pump(
  WidgetTester tester,
  Widget home, {
  AppSettings settings = const AppSettings(),
  bool mornye = false,
  bool dark = false,
  bool tablet = false,
}) async {
  SharedPreferences.setMockInitialValues({});
  tester.view.physicalSize = tablet
      ? const Size(900, 1300)
      : const Size(400, 2600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final container = ProviderContainer(
    overrides: [
      initialSettingsProvider.overrideWithValue(settings),
      extensionProvider.overrideWith(_Extensions.new),
      lyricsTranslationCacheProvider.overrideWithValue(_Cache()),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: mornye
            ? MornyeTheme.build(dark ? Brightness.dark : Brightness.light)
            : dark
            ? AppTheme.dark()
            : AppTheme.light(),
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: mornye ? MornyeSettingsTheme(child: home) : home,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

final _l10n = lookupAppLocalizations(const Locale('en'));

Finder _switch(String title) => find.byWidgetPredicate(
  (widget) => widget is SettingsSwitchItem && widget.title == title,
);

// A drawing draws its own box.
T _preview<T extends Widget>(WidgetTester tester) => tester.widget<T>(
  find.ancestor(of: find.byType(SettingsPreviewRow), matching: find.byType(T)),
);

void main() {
  testWidgets('every Lyrics search result lands on its row', (tester) async {
    final parts = settingsPartEntries(
      _l10n,
      SettingsSearchCatalog(_l10n, mornye: false),
    );
    // Lock screen rows are hidden and the lyric line is off, so the
    // results also open reveals.
    for (final part in SettingsPlace.lyrics.parts) {
      expect(parts[part], isNotEmpty, reason: part.name);
      for (final entry in parts[part]!) {
        // A fresh page, which reads its search target once.
        await tester.pumpWidget(const SizedBox.shrink());
        await _pump(tester, SettingsPartPage(part, target: entry.targetLabel));
        await tester.pump(const Duration(seconds: 1));
        expect(
          find.byKey(ValueKey('settings-highlight:${entry.targetLabel}')),
          findsOneWidget,
          reason: entry.title,
        );
        await tester.pumpAndSettle(const Duration(seconds: 2));
      }
    }
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('reading has the text size and the timing', (tester) async {
    final container = await _pump(
      tester,
      const SettingsPartPage(SettingsPart.reading),
    );
    expect(find.text('100%'), findsOneWidget);
    container
        .read(themeProvider.notifier)
        .setLyricsTextScale(1.2, persist: false);
    await tester.pumpAndSettle();
    expect(find.text('120%'), findsOneWidget);
    // The slider row carries its own reset.
    await tester.tap(findByTooltip(_l10n.libraryFilterReset).first);
    await tester.pumpAndSettle();
    expect(container.read(themeProvider).lyricsTextScale, 1);

    expect(find.byKey(const ValueKey('lyrics-offset-all-songs')), findsOne);
    final awake = container.read(settingsProvider).keepScreenOnLyrics;
    await tester.tap(_switch(_l10n.lyricsKeepScreenOn));
    await tester.pumpAndSettle();
    expect(container.read(settingsProvider).keepScreenOnLyrics, !awake);
    expect(tester.takeException(), isNull);
  });

  testWidgets('language has the romanization and opens translation settings', (
    tester,
  ) async {
    final container = await _pump(
      tester,
      const SettingsPartPage(SettingsPart.language),
    );
    AppSettings settings() => container.read(settingsProvider);
    expect(settings().lyricsRomanize, isTrue);
    expect(settings().lyricsRomanizedMainLine, isFalse);
    await tester.tap(_switch(_l10n.lyricsRomanizedMainLine));
    await tester.pumpAndSettle();
    expect(settings().lyricsRomanizedMainLine, isTrue);
    await tester.tap(_switch(_l10n.lyricsRomanize));
    await tester.pumpAndSettle();
    expect(settings().lyricsRomanize, isFalse);
    // The main line works without the switch above it, from files or edits.
    expect(
      tester
          .widget<SettingsSwitchItem>(_switch(_l10n.lyricsRomanizedMainLine))
          .enabled,
      isTrue,
    );

    expect(find.text(_l10n.lyricsTranslation), findsOneWidget);
    await tester.tap(find.text(_l10n.lyricsTranslation));
    await tester.pumpAndSettle();
    expect(find.byType(LyricsTranslationSettingsPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('the lyric line and lock screen show their rows when on '
        '(${platform.name})', (tester) async {
      final container = await _pump(
        tester,
        const SettingsPartPage(SettingsPart.reading),
      );
      AppSettings settings() => container.read(settingsProvider);
      final android = platform == TargetPlatform.android;
      final translation = find.byKey(
        const ValueKey('lyric-snippet-translation'),
      );
      expect(translation, findsNothing);
      expect(settings().playerShowLyricSnippet, isFalse);
      await tester.tap(_switch(_l10n.lyricsPlayerPreview));
      await tester.pumpAndSettle();
      expect(translation, findsOneWidget);
      expect(settings().playerShowLyricSnippet, isTrue);
      expect(settings().playerLyricSnippetTranslation, isFalse);
      await tester.tap(translation);
      await tester.pumpAndSettle();
      expect(settings().playerLyricSnippetTranslation, isTrue);

      final options = [
        _l10n.lyricsLockScreenPreference,
        _l10n.lyricsLockScreenKeepTitle,
        _l10n.lyricsLockScreenNotification,
        _l10n.lyricsLockScreenWidget,
      ];
      for (final option in options) {
        expect(find.text(option), findsNothing);
      }
      expect(settings().lockScreenLyrics, isFalse);
      await tester.tap(_switch(_l10n.lyricsLockScreen));
      await tester.pumpAndSettle();
      expect(settings().lockScreenLyrics, isTrue);
      for (final option in options) {
        // iOS shows the line wherever the app is in the background.
        expect(
          find.text(option),
          option == _l10n.lyricsLockScreenNotification && !android
              ? findsNothing
              : findsOneWidget,
        );
      }
      await tester.tap(find.text(_l10n.lyricsLockScreenKeepTitle));
      await tester.pumpAndSettle();
      expect(settings().lockScreenLyricsKeepTitle, isTrue);
      await tester.tap(find.text(_l10n.lyricsLockScreenWidget));
      await tester.pumpAndSettle();
      expect(settings().lockScreenLyricsInWidget, isTrue);
      await tester.tap(find.text(_l10n.lyricsLockScreenPreference));
      await tester.pumpAndSettle();
      await tester.tap(find.text(_l10n.lyricsRomanization).last);
      await tester.pumpAndSettle();
      expect(
        settings().lockScreenLyricsPreference,
        LockScreenLyricsPreference.romanization,
      );
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant.only(platform));
  }

  testWidgets('sources say what holds the saved lyrics back', (tester) async {
    final container = await _pump(
      tester,
      const SettingsPartPage(SettingsPart.sources),
    );
    expect(find.text(_l10n.lyricsMode), findsOneWidget);
    expect(find.text(_l10n.lyricsProvidersTitle), findsOneWidget);
    expect(find.text(_l10n.lyricsPreferBestTiming), findsOneWidget);
    // Each provider's options are ordinary rows in a group of their own.
    expect(
      find.widgetWithText(
        SettingsSectionHeader,
        _l10n.lyricsSectionFromProviders,
      ),
      findsOneWidget,
    );
    for (final option in [
      _l10n.downloadAppleQqMultiPerson,
      _l10n.downloadAppleElrcWordSync,
    ]) {
      expect(find.text(option).hitTestable(), findsOneWidget, reason: option);
    }

    // The switch among the tags gates every row here.
    container.read(settingsProvider.notifier).setEmbedMetadata(false);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<SettingsSwitchItem>(_switch(_l10n.optionsEmbedLyrics))
          .enabled,
      isFalse,
    );
    expect(
      find.text(
        _l10n.lyricsEmbedNeedsMetadata(
          _l10n.optionsEmbedMetadata,
          _l10n.settingsPartTags,
        ),
      ),
      findsOneWidget,
    );
    expect(find.text(_l10n.lyricsMode), findsNothing);
    expect(find.text(_l10n.lyricsProvidersTitle), findsNothing);
    expect(find.text(_l10n.lyricsSectionFromProviders), findsNothing);
    expect(find.text(_l10n.downloadAppleElrcWordSync), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a search shows a provider option while downloads save none', (
    tester,
  ) async {
    await _pump(
      tester,
      SettingsPartPage(
        SettingsPart.sources,
        target: _l10n.downloadAppleElrcWordSync,
      ),
      settings: const AppSettings(embedMetadata: false),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(
      find.byKey(
        ValueKey('settings-highlight:${_l10n.downloadAppleElrcWordSync}'),
      ),
      findsOneWidget,
    );
    expect(find.text(_l10n.lyricsSectionFromProviders), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('translation settings pick the target language and save rows', (
    tester,
  ) async {
    final container = await _pump(
      tester,
      const LyricsTranslationSettingsPage(),
    );
    expect(find.text(_l10n.lyricsTranslation), findsOneWidget);
    expect(find.text(_l10n.lyricsTranslationTargetLanguage), findsOneWidget);
    LyricsTranslationPreview preview() =>
        _preview<LyricsTranslationPreview>(tester);
    expect(preview().translated, isTrue);
    container.read(settingsProvider.notifier).setPlayerShowTranslation(false);
    await tester.pumpAndSettle();
    expect(preview().translated, isFalse);
    container.read(settingsProvider.notifier).setPlayerShowTranslation(true);
    await tester.pumpAndSettle();
    expect(preview().translated, isTrue);
    expect(
      preview().romanized,
      container.read(settingsProvider).lyricsRomanize,
    );
    container.read(settingsProvider.notifier).setLyricsRomanize(false);
    await tester.pumpAndSettle();
    expect(preview().romanized, isFalse);
    container.read(settingsProvider.notifier).setLyricsRomanize(true);
    await tester.pumpAndSettle();
    expect(preview().romanized, isTrue);

    // Every row shows without an expander; clearing comes last, with the
    // files.
    final rows = [
      _l10n.lyricsTranslationTargetLanguage,
      _l10n.lyricsTranslationSectionFiles,
      _l10n.lyricsTranslationSaveTo,
      _l10n.lyricsTranslationAutoSave,
      _l10n.lyricsTranslationClearCache,
    ];
    for (final row in rows) {
      expect(find.text(row).hitTestable(), findsOneWidget, reason: row);
    }
    double top(String row) => tester.getTopLeft(find.text(row)).dy;
    for (final (index, row) in rows.indexed.skip(1)) {
      expect(top(row), greaterThan(top(rows[index - 1])), reason: row);
    }

    await tester.tap(find.text(_l10n.lyricsTranslationTargetLanguage));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('lyrics-language-de')));
    await tester.pumpAndSettle();
    expect(container.read(settingsProvider).lyricsTranslationLanguage, 'de');
    expect(tester.takeException(), isNull);
  });

  testWidgets('Mornye keeps one page', (tester) async {
    await _pump(
      tester,
      const LyricsSettingsPage(section: LyricsSettingsSection.reading),
      mornye: true,
      tablet: true,
    );
    expect(find.byType(SettingsPreviewRow), findsNothing);
    expect(
      find.widgetWithText(SettingsSectionHeader, _l10n.sectionLyrics),
      findsOneWidget,
    );
    expect(find.text(_l10n.optionsEmbedLyrics), findsOneWidget);
    expect(find.text(_l10n.downloadEmbedLyricsDisabled), findsNothing);

    await _pump(
      tester,
      const LyricsTranslationSettingsPage(),
      mornye: true,
      tablet: true,
    );
    expect(find.byType(SettingsPreviewRow), findsNothing);
    expect(find.text(_l10n.lyricsTranslation), findsOneWidget);
    expect(find.text(_l10n.lyricsTranslationClearCache), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a Material tablet has the rows of a phone, and the translation '
      'drawing above its rows', (tester) async {
    for (final (part, rows) in [
      (
        SettingsPart.reading,
        [
          _l10n.lyricsTextSize,
          _l10n.lyricsKeepScreenOn,
          _l10n.lyricsOffset,
          _l10n.lyricsPlayerPreview,
          _l10n.lyricsLockScreen,
        ],
      ),
      (
        SettingsPart.language,
        [
          _l10n.lyricsRomanize,
          _l10n.lyricsRomanizedMainLine,
          _l10n.lyricsTranslation,
        ],
      ),
      (
        SettingsPart.sources,
        [_l10n.optionsEmbedLyrics, _l10n.lyricsProvidersTitle],
      ),
    ]) {
      await _pump(
        tester,
        SettingsPartPage(part, key: UniqueKey()),
        tablet: true,
      );
      for (final row in rows) {
        expect(find.text(row), findsWidgets, reason: row);
      }
    }

    await _pump(tester, const LyricsTranslationSettingsPage(), tablet: true);
    final translation = find.byType(LyricsTranslationPreview);
    expect(translation, findsOneWidget);
    final first = find.byKey(
      const ValueKey('lyrics-translation-target-language'),
    );
    expect(
      tester.getRect(translation).bottom,
      lessThanOrEqualTo(tester.getRect(first).top),
    );
    final autoSave = _switch(_l10n.lyricsTranslationAutoSave);
    expect(
      tester.getRect(translation).bottom,
      lessThanOrEqualTo(tester.getRect(autoSave).top),
    );
    expect(tester.takeException(), isNull);
  });

  for (final mornye in [false, true]) {
    final style = mornye ? 'Mornye' : 'Material';
    testWidgets('a $style computer leaves out the phone player line', (
      tester,
    ) async {
      debugDesktopPlatformOverride = true;
      addTearDown(() => debugDesktopPlatformOverride = null);
      for (final page in <Widget>[
        if (mornye)
          const LyricsSettingsPage()
        else
          for (final part in SettingsPlace.lyrics.parts)
            SettingsPartPage(part, key: UniqueKey()),
      ]) {
        await _pump(tester, page, tablet: true, mornye: mornye);
        // Tall enough to build every row.
        tester.view.physicalSize = const Size(900, 8000);
        await tester.pumpAndSettle();
        if (mornye ||
            page is SettingsPartPage && page.part == SettingsPart.language) {
          expect(find.text(_l10n.lyricsRomanize), findsOneWidget);
        }
        for (final label in [
          _l10n.lyricsPlayerPreview,
          _l10n.lyricsPlayerPreviewTranslation,
          if (!mornye) _l10n.lyricsLockScreen,
        ]) {
          expect(find.text(label, skipOffstage: false), findsNothing);
        }
        expect(tester.takeException(), isNull);
      }
      // Search has nothing to land on.
      final titles = SettingsSearchCatalog(
        _l10n,
      ).lyrics.map((entry) => entry.title);
      expect(titles, isNot(contains(_l10n.lyricsPlayerPreview)));
    });
  }

  for (final dark in [false, true]) {
    testWidgets('phone parts meet tap target, label and contrast guidelines '
        '(${dark ? 'dark' : 'light'})', (tester) async {
      final handle = tester.ensureSemantics();
      for (final page in <Widget>[
        for (final part in SettingsPlace.lyrics.parts)
          SettingsPartPage(part, key: UniqueKey()),
        const LyricsTranslationSettingsPage(),
      ]) {
        await _pump(
          tester,
          page,
          dark: dark,
          settings: const AppSettings(
            lockScreenLyrics: true,
            playerShowLyricSnippet: true,
          ),
        );
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        await expectLater(tester, meetsGuideline(textContrastGuideline));
      }
      handle.dispose();
    });
  }
}

import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/controllers/player_metadata_controller.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/models/theme_settings.dart';
import 'package:mornye/providers/lyrics_translation_provider.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/screens/settings/lyrics_translation_settings_page.dart';
import 'package:mornye/services/lyrics_sidecar.dart';
import 'package:mornye/services/lyrics_translation.dart';
import 'package:mornye/services/lyrics_translation_sharing.dart';
import 'package:mornye/services/source_metadata_events.dart';
import 'package:mornye/theme/app_theme.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/utils/desktop_platform.dart';
import 'package:mornye/utils/lyrics_parser.dart';
import 'package:mornye/utils/playback_seek_preview.dart';
import 'package:mornye/widgets/lyrics_options_button.dart';
import 'package:mornye/widgets/lyrics_options_activity.dart';
import 'package:mornye/widgets/player_lyrics.dart' show SyncedLyricsView;
import 'package:mornye/widgets/player_lyrics_section.dart';
import 'package:mornye/widgets/settings_form.dart';
import 'package:mornye/widgets/settings_group.dart';
import 'package:mornye/widgets/settings_previews.dart';
import 'package:mornye/widgets/settings_previews_lyrics.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/pump_frames.dart';

class _Lyrics extends PlayerMetadataController {
  _Lyrics(this._value, {this.canSave = true});

  final ParsedLyrics _value;
  final bool canSave;

  @override
  ParsedLyrics get lyrics => _value;

  @override
  bool get loading => false;

  @override
  bool get canSaveTranslations => canSave;
}

class _MemoryCache extends LyricsTranslationCache {
  final entries = <String, LyricsTranslationResult>{};

  @override
  Future<LyricsTranslationResult?> read(String key) async => entries[key];

  @override
  Future<void> write(String key, LyricsTranslationResult result) async =>
      entries[key] = result;

  @override
  Future<int> count() async => entries.length;

  @override
  Future<void> clear() async => entries.clear();
}

class _Events extends SourceMetadataEvents {
  final published = <String>[];

  @override
  Future<void> publish(String source) async => published.add(source);
}

class _MemorySidecar extends LyricsSidecarStore {
  final files = <String, String>{};

  @override
  bool canWrite(String source) => true;

  @override
  Future<String?> read(String source) async => files[source];

  @override
  Future<void> write(String source, String content) async =>
      files[source] = content;
}

class _MediaItems extends CurrentMediaItemNotifier {
  @override
  Stream<MediaItem?> build() =>
      Stream.value(const MediaItem(id: 'song', title: 'Song'));
}

final _lyrics = ParsedLyrics(
  synced: true,
  wordSynced: false,
  lines: const [
    LyricLine(
      time: Duration.zero,
      end: Duration(seconds: 3),
      text: 'Hello there',
    ),
    LyricLine(
      time: Duration(seconds: 3),
      end: Duration(seconds: 6),
      text: 'Second line',
    ),
  ],
  plainText: 'Hello there\nSecond line',
);

Widget _app({
  required bool mornye,
  required List<Override> overrides,
  required Widget home,
}) => ProviderScope(
  overrides: overrides,
  child: MaterialApp(
    theme: mornye
        ? MornyeTheme.build(Brightness.dark, accent: MornyeAccent.blue)
        : AppTheme.dark(),
    locale: const Locale('en'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: home,
  ),
);

/// Scrolls the settings page until [row] is built, then to its middle, clear
/// of the pinned top bar.
Future<void> _reveal(
  WidgetTester tester,
  Finder row, {
  double step = 200,
}) async {
  await tester.scrollUntilVisible(
    row,
    step,
    scrollable: find
        .descendant(
          of: find.byType(CustomScrollView),
          matching: find.byType(Scrollable),
        )
        .first,
  );
  await Scrollable.ensureVisible(tester.element(row), alignment: 0.5);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  for (final desktop in [false, true]) {
    for (final mornye in [false, true]) {
      testWidgets('translation save settings apply on tap '
          '(desktop=$desktop, mornye=$mornye)', (tester) async {
        debugDesktopPlatformOverride = desktop;
        addTearDown(() => debugDesktopPlatformOverride = null);
        tester.view.physicalSize = Size(desktop ? 1200 : 390, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final cache = _MemoryCache();
        await tester.pumpWidget(
          _app(
            mornye: mornye,
            overrides: [
              initialSettingsProvider.overrideWithValue(const AppSettings()),
              lyricsTranslationCacheProvider.overrideWithValue(cache),
            ],
            home: const LyricsTranslationSettingsPage(),
          ),
        );
        await tester.pumpAndSettle();
        final autoSave = find.text('Save Automatically');
        await _reveal(tester, autoSave);
        final container = ProviderScope.containerOf(
          tester.element(find.byType(LyricsTranslationSettingsPage)),
        );
        expect(
          container.read(settingsProvider).lyricsTranslationAutoSave,
          isFalse,
        );
        await tester.tap(autoSave);
        await tester.pumpAndSettle();
        expect(
          container.read(settingsProvider).lyricsTranslationAutoSave,
          isTrue,
        );
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('a linked translation leaves an open lyrics menu open', (
    tester,
  ) async {
    final metadata = _Lyrics(_lyrics);
    addTearDown(metadata.dispose);
    final reports = <bool>[];
    await tester.pumpWidget(
      _app(
        mornye: true,
        overrides: [
          initialSettingsProvider.overrideWithValue(const AppSettings()),
          lyricsTranslationCacheProvider.overrideWithValue(_MemoryCache()),
        ],
        home: Scaffold(
          body: Center(
            child: LyricsOptionsButton(
              metadata: metadata,
              colorScheme: const ColorScheme.dark(),
              onOpenChanged: reports.add,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final options = find.byKey(const ValueKey('lyrics-language-options'));
    await tester.tap(options);
    await tester.pumpAndSettle();
    expect(reports.last, isTrue);
    expect(find.text('Add translation'), findsOneWidget);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(LyricsOptionsButton)),
    );
    container
        .read(lyricsTranslationSharingProvider)
        .receive(
          SharedLyricsTranslation(
            sourceHash: LyricsTranslationSource.of(_lyrics).hash,
            language: 'en',
            updatedMs: 1,
            result: const LyricsTranslationResult(['Hola', 'Mundo']),
          ),
        );
    await pumpFrames(tester);
    expect(reports.last, isTrue);
    expect(find.text('Add translation'), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(reports.last, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('the lyrics options button eases into its open fill', (
    tester,
  ) async {
    final metadata = _Lyrics(_lyrics);
    addTearDown(metadata.dispose);
    await tester.pumpWidget(
      _app(
        mornye: false,
        overrides: [
          initialSettingsProvider.overrideWithValue(const AppSettings()),
          lyricsTranslationCacheProvider.overrideWithValue(_MemoryCache()),
        ],
        home: Scaffold(
          body: Center(
            child: LyricsOptionsButton(
              metadata: metadata,
              colorScheme: const ColorScheme.dark(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final options = find.byKey(const ValueKey('lyrics-language-options'));
    double fill() => tester
        .widget<IconButton>(
          find.descendant(of: options, matching: find.byType(IconButton)),
        )
        .style!
        .backgroundColor!
        .resolve({})!
        .a;
    expect(fill(), moreOrLessEquals(0.16, epsilon: 0.01));

    await tester.tap(options);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    // Midway between the resting veil and the open fill.
    expect(fill(), allOf(greaterThan(0.17), lessThan(0.84)));
    await tester.pumpAndSettle();
    expect(fill(), moreOrLessEquals(0.85, epsilon: 0.01));
    expect(tester.takeException(), isNull);
  });

  for (final mornye in [false, true]) {
    testWidgets('lyrics options honor accessible navigation opt-in ($mornye)', (
      tester,
    ) async {
      final metadata = _Lyrics(_lyrics);
      addTearDown(metadata.dispose);
      await tester.pumpWidget(
        _app(
          mornye: mornye,
          overrides: [
            initialSettingsProvider.overrideWithValue(const AppSettings()),
            lyricsTranslationCacheProvider.overrideWithValue(_MemoryCache()),
          ],
          home: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(accessibleNavigation: true),
              child: LyricsOptionsActivity(
                child: Scaffold(
                  body: Center(
                    child: LyricsOptionsButton(
                      metadata: metadata,
                      colorScheme: const ColorScheme.dark(),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final options = find.byKey(const ValueKey('lyrics-language-options'));
      await tester.pump(const Duration(seconds: 6));
      expect(options.hitTestable(), findsOneWidget);
      final settings = ProviderScope.containerOf(
        tester.element(find.byType(LyricsOptionsButton)),
      ).read(settingsProvider.notifier);
      settings.setAutoHideLyricsControls(true);
      await tester.pump();
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(options.hitTestable(), findsNothing);
      settings.setAutoHideLyricsControls(false);
      await tester.pumpAndSettle();
      expect(options.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('lyrics options sit at the end and fade with fullscreen lyrics '
        'off ($mornye)', (tester) async {
      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final metadata = _Lyrics(_lyrics);
      final preview = PlaybackSeekPreview();
      addTearDown(metadata.dispose);
      addTearDown(preview.dispose);
      await tester.pumpWidget(
        _app(
          mornye: mornye,
          overrides: [
            initialSettingsProvider.overrideWithValue(
              const AppSettings(autoHideLyricsControls: false),
            ),
            playbackStateProvider.overrideWith(
              (ref) => const Stream<PlaybackState>.empty(),
            ),
            musicPlayerControllerProvider.overrideWith(
              (ref) => throw StateError('Unexpected audio access'),
            ),
            currentMediaItemProvider.overrideWith(_MediaItems.new),
            lyricsTranslationCacheProvider.overrideWithValue(_MemoryCache()),
          ],
          home: Scaffold(
            body: PlayerLyricsSection(
              metadata: metadata,
              seekPreview: preview,
              colorScheme: const ColorScheme.dark(),
              isActive: true,
              options: LyricsOptionsButton(
                metadata: metadata,
                colorScheme: const ColorScheme.dark(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final options = find.byKey(const ValueKey('lyrics-language-options'));
      final pane = tester.getRect(find.byType(PlayerLyricsSection));
      expect(tester.getCenter(options).dx, greaterThan(pane.center.dx));
      expect(options.hitTestable(), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(options.hitTestable(), findsNothing);
      await tester.tapAt(Offset(pane.left + 4, pane.top + 8));
      await tester.pumpAndSettle();
      expect(options.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    for (final (height, desktop) in [
      (900.0, true),
      (320.0, true),
      (320.0, false),
    ]) {
      testWidgets('synced lines in a $height dp pane and the options '
          '(desktop: $desktop, $mornye)', (tester) async {
        debugDesktopPlatformOverride = desktop;
        addTearDown(() => debugDesktopPlatformOverride = null);
        tester.view.physicalSize = Size(420, height);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final metadata = _Lyrics(_lyrics);
        final preview = PlaybackSeekPreview();
        addTearDown(metadata.dispose);
        addTearDown(preview.dispose);
        await tester.pumpWidget(
          _app(
            mornye: mornye,
            overrides: [
              initialSettingsProvider.overrideWithValue(const AppSettings()),
              playbackStateProvider.overrideWith(
                (ref) => const Stream<PlaybackState>.empty(),
              ),
              currentMediaItemProvider.overrideWith(_MediaItems.new),
              lyricsTranslationCacheProvider.overrideWithValue(_MemoryCache()),
            ],
            home: Scaffold(
              body: PlayerLyricsSection(
                metadata: metadata,
                seekPreview: preview,
                colorScheme: const ColorScheme.dark(),
                isActive: true,
                options: LyricsOptionsButton(
                  metadata: metadata,
                  colorScheme: const ColorScheme.dark(),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final pane = tester.getRect(find.byType(PlayerLyricsSection));
        final lines = tester.getRect(find.byType(SyncedLyricsView));
        final options = tester.getRect(
          find.byKey(const ValueKey('lyrics-language-options')),
        );
        // A short Material pane on a computer ends its lines above the
        // button; a phone's player keeps its own layout.
        if (height < 360 && desktop && !mornye) {
          expect(lines.bottom, lessThanOrEqualTo(options.top));
        } else {
          expect(lines.bottom, pane.bottom);
        }
        expect(tester.takeException(), isNull);
      });
    }

    for (final desktop in [false, true]) {
      testWidgets('lyrics options fade and reveal without interrupting a menu '
          '(desktop=$desktop, mornye=$mornye)', (tester) async {
        debugDesktopPlatformOverride = desktop;
        addTearDown(() => debugDesktopPlatformOverride = null);
        tester.view.physicalSize = Size(desktop ? 1200 : 420, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final metadata = _Lyrics(_lyrics);
        final preview = PlaybackSeekPreview();
        addTearDown(metadata.dispose);
        addTearDown(preview.dispose);
        await tester.pumpWidget(
          _app(
            mornye: mornye,
            overrides: [
              initialSettingsProvider.overrideWithValue(const AppSettings()),
              playbackStateProvider.overrideWith(
                (ref) => const Stream<PlaybackState>.empty(),
              ),
              musicPlayerControllerProvider.overrideWith(
                (ref) => throw StateError('Unexpected audio access'),
              ),
              currentMediaItemProvider.overrideWith(_MediaItems.new),
              lyricsTranslationCacheProvider.overrideWithValue(_MemoryCache()),
            ],
            home: Scaffold(
              body: PlayerLyricsSection(
                metadata: metadata,
                seekPreview: preview,
                colorScheme: const ColorScheme.dark(),
                isActive: true,
                options: LyricsOptionsButton(
                  metadata: metadata,
                  colorScheme: const ColorScheme.dark(),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final options = find.byKey(const ValueKey('lyrics-language-options'));
        final pane = tester.getRect(find.byType(PlayerLyricsSection));
        final blank = Offset(pane.right - 4, pane.top + 8);
        expect(options.hitTestable(), findsOneWidget);
        await tester.pump(const Duration(seconds: 6));
        await tester.pumpAndSettle();
        expect(options.hitTestable(), findsNothing);

        final touch = await tester.startGesture(blank);
        await tester.pump(const Duration(seconds: 6));
        await tester.pumpAndSettle();
        expect(options.hitTestable(), findsOneWidget);
        await touch.up();
        await tester.pumpAndSettle();
        await tester.tap(options);
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 6));
        expect(find.text('Add translation').hitTestable(), findsOneWidget);
        await tester.tapAt(blank);
        await tester.pumpAndSettle();
        expect(find.text('Add translation'), findsNothing);
        await tester.pump(const Duration(seconds: 6));
        await tester.pumpAndSettle();
        expect(options.hitTestable(), findsNothing);
        await tester.tapAt(blank);
        await tester.pumpAndSettle();
        expect(options.hitTestable(), findsOneWidget);
        if (desktop) {
          final mouse = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
          );
          await mouse.addPointer(location: blank);
          await tester.pumpAndSettle();
          await mouse.moveTo(tester.getCenter(options));
          await tester.pumpAndSettle();
          await tester.pump(const Duration(seconds: 6));
          expect(options.hitTestable(), findsOneWidget);
          await mouse.moveTo(blank);
          await tester.pumpAndSettle();
          await tester.pump(const Duration(seconds: 6));
          await tester.pumpAndSettle();
          expect(options.hitTestable(), findsNothing);
          await mouse.moveTo(blank + const Offset(0, 2));
          await tester.pumpAndSettle();
          expect(options.hitTestable(), findsOneWidget);
          await mouse.removePointer();
        }
        final focus = Focus.of(tester.element(options));
        focus.requestFocus();
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 6));
        expect(options.hitTestable(), findsOneWidget);
        focus.unfocus();
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 6));
        await tester.pumpAndSettle();
        expect(options.hitTestable(), findsNothing);

        final container = ProviderScope.containerOf(
          tester.element(find.byType(PlayerLyricsSection)),
        );
        container
            .read(settingsProvider.notifier)
            .setAutoHideLyricsControls(false);
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 6));
        // The switch is about the player's controls; this button still fades.
        expect(options.hitTestable(), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }

    testWidgets('linked translation refreshes open lyrics ($mornye)', (
      tester,
    ) async {
      final metadata = _Lyrics(_lyrics);
      final preview = PlaybackSeekPreview();
      addTearDown(metadata.dispose);
      addTearDown(preview.dispose);
      await tester.pumpWidget(
        _app(
          mornye: mornye,
          overrides: [
            initialSettingsProvider.overrideWithValue(const AppSettings()),
            lyricsTranslationCacheProvider.overrideWithValue(_MemoryCache()),
          ],
          home: Scaffold(
            body: PlayerLyricsSection(
              metadata: metadata,
              seekPreview: preview,
              colorScheme: const ColorScheme.dark(),
              isActive: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(PlayerLyricsSection)),
      );
      container
          .read(lyricsTranslationSharingProvider)
          .receive(
            SharedLyricsTranslation(
              sourceHash: LyricsTranslationSource.of(_lyrics).hash,
              language: 'es',
              updatedMs: 1,
              result: const LyricsTranslationResult([
                'Hola a todos',
                'Un mundo hermoso',
              ]),
            ),
          );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Hola a todos', findRichText: true),
        findsWidgets,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('the lyrics menu opens the editor for a song ($mornye)', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final playback = StreamController<PlaybackState>.broadcast();
      addTearDown(playback.close);
      final metadata = PlayerMetadataController(
        readMetadata: (path) async => {
          'lyrics': '[00:00.00]Hello there\n[00:03.00]Second line',
        },
        parseLyrics: (raw) async => LyricsParser.parse(raw),
        saveOnlineLyrics: (source, raw) async {},
        metadataEvents: _Events(),
      );
      final preview = PlaybackSeekPreview();
      addTearDown(metadata.dispose);
      addTearDown(preview.dispose);
      await metadata.load(
        const MediaItem(
          id: '/music/Album/song.flac',
          title: 'Song',
          artist: 'Artist',
          extras: {'source': '/music/Album/song.flac'},
        ),
      );
      await tester.pumpWidget(
        _app(
          mornye: mornye,
          overrides: [
            initialSettingsProvider.overrideWithValue(
              const AppSettings(lyricsTranslationLanguage: 'de'),
            ),
            playbackStateProvider.overrideWith((ref) => playback.stream),
            musicPlayerControllerProvider.overrideWith(
              (ref) => throw StateError('Unexpected audio access'),
            ),
            currentMediaItemProvider.overrideWith(_MediaItems.new),
            lyricsTranslationCacheProvider.overrideWithValue(_MemoryCache()),
          ],
          home: Scaffold(
            body: PlayerLyricsSection(
              metadata: metadata,
              seekPreview: preview,
              colorScheme: const ColorScheme.dark(),
              isActive: true,
              options: LyricsOptionsButton(
                metadata: metadata,
                colorScheme: const ColorScheme.dark(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final options = find.byKey(const ValueKey('lyrics-language-options'));
      expect(options, findsOneWidget);
      await tester.tap(options);
      await tester.pumpAndSettle();
      expect(find.text('Show Translation'), findsNothing);
      expect(find.text('Hide Translation'), findsNothing);
      expect(find.textContaining('Translate to'), findsNothing);
      expect(find.textContaining('Other Language'), findsNothing);
      await tester.tap(find.text('Add translation'));
      await tester.pumpAndSettle();
      expect(find.text('Add translation'), findsOneWidget);
      expect(find.text('Hello there'), findsWidgets);
      expect(find.textContaining('Translation into'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final mornye in [false, true]) {
    testWidgets('the lyrics menu swaps the original and its romanization '
        '($mornye)', (tester) async {
      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final playback = StreamController<PlaybackState>.broadcast();
      addTearDown(playback.close);
      // Timed word by word, with a romanization that is only there as text.
      final metadata = _Lyrics(
        ParsedLyrics(
          synced: true,
          wordSynced: true,
          lines: const [
            LyricLine(
              time: Duration.zero,
              end: Duration(seconds: 3),
              text: '君の名前',
              words: [
                LyricWord(time: Duration.zero, text: '君の'),
                LyricWord(time: Duration(seconds: 1), text: '名前'),
              ],
              romanization: 'kimi no namae',
            ),
          ],
          plainText: '君の名前',
        ),
      );
      final preview = PlaybackSeekPreview();
      addTearDown(metadata.dispose);
      addTearDown(preview.dispose);
      await tester.pumpWidget(
        _app(
          mornye: mornye,
          overrides: [
            initialSettingsProvider.overrideWithValue(
              const AppSettings(playerShowPronunciation: false),
            ),
            playbackStateProvider.overrideWith((ref) => playback.stream),
            musicPlayerControllerProvider.overrideWith(
              (ref) => throw StateError('Unexpected audio access'),
            ),
            currentMediaItemProvider.overrideWith(_MediaItems.new),
            lyricsTranslationCacheProvider.overrideWithValue(_MemoryCache()),
          ],
          home: Scaffold(
            body: PlayerLyricsSection(
              metadata: metadata,
              seekPreview: preview,
              colorScheme: const ColorScheme.dark(),
              isActive: true,
              options: LyricsOptionsButton(
                metadata: metadata,
                colorScheme: const ColorScheme.dark(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(PlayerLyricsSection)),
      );
      AppSettings settings() => container.read(settingsProvider);
      LyricLine line() => tester
          .widget<SyncedLyricsView>(find.byType(SyncedLyricsView))
          .lyrics
          .lines
          .single;
      Future<void> choose(String label) async {
        await tester.tap(find.byKey(const ValueKey('lyrics-language-options')));
        await tester.pumpAndSettle();
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      expect(line().text, '君の名前');
      await choose('Romanization as main line');
      expect(line().text, 'kimi no namae');
      expect(line().hasWordTiming, isTrue);
      expect(line().romanization, '君の名前');
      // The original is there to be read, though the pronunciation was hidden.
      expect(settings().playerShowPronunciation, isTrue);

      await choose('Hide Original');
      expect(settings().playerShowPronunciation, isFalse);
      expect(line().text, 'kimi no namae');
      await choose('Show Original');
      expect(settings().playerShowPronunciation, isTrue);

      await choose('Original as main line');
      expect(line().text, '君の名前');
      expect(line().romanization, 'kimi no namae');
      expect(settings().lyricsRomanizedMainLine, isFalse);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final mornye in [false, true]) {
    testWidgets('the lyrics menu saves a translation to the file ($mornye)', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final playback = StreamController<PlaybackState>.broadcast();
      addTearDown(playback.close);
      final saved = <(String, String)>[];
      final events = _Events();
      final cache = _MemoryCache();
      const raw = '[00:00.00]Hello there\n[00:03.00]Second line';
      final parsed = LyricsParser.parse(raw);
      final metadata = PlayerMetadataController(
        readMetadata: (path) async => {'lyrics': raw},
        parseLyrics: (raw) async => LyricsParser.parse(raw),
        saveOnlineLyrics: (source, raw) async => saved.add((source, raw)),
        metadataEvents: events,
      );
      final preview = PlaybackSeekPreview();
      addTearDown(metadata.dispose);
      addTearDown(preview.dispose);
      await metadata.load(
        const MediaItem(
          id: '/music/Album/song.flac',
          title: 'Song',
          artist: 'Artist',
          extras: {'source': '/music/Album/song.flac'},
        ),
      );
      await tester.pumpWidget(
        _app(
          mornye: mornye,
          overrides: [
            initialSettingsProvider.overrideWithValue(
              const AppSettings(lyricsTranslationLanguage: 'de'),
            ),
            playbackStateProvider.overrideWith((ref) => playback.stream),
            musicPlayerControllerProvider.overrideWith(
              (ref) => throw StateError('Unexpected audio access'),
            ),
            currentMediaItemProvider.overrideWith(_MediaItems.new),
            lyricsTranslationCacheProvider.overrideWithValue(cache),
          ],
          home: Scaffold(
            body: PlayerLyricsSection(
              metadata: metadata,
              seekPreview: preview,
              colorScheme: const ColorScheme.dark(),
              isActive: true,
              options: LyricsOptionsButton(
                metadata: metadata,
                colorScheme: const ColorScheme.dark(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final options = find.byKey(const ValueKey('lyrics-language-options'));
      expect(options, findsOneWidget);
      await tester.tap(options);
      await tester.pumpAndSettle();
      // Nothing is translated yet, so nothing can be saved.
      expect(find.text('Save Translation to File'), findsNothing);
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(
        tester.element(find.byType(PlayerLyricsSection)),
      );
      container
          .read(lyricsTranslationSharingProvider)
          .receive(
            SharedLyricsTranslation(
              sourceHash: LyricsTranslationSource.of(parsed).hash,
              language: 'de',
              updatedMs: 1,
              result: const LyricsTranslationResult([
                'de:Hello there',
                'de:Second line',
              ]),
            ),
          );
      await pumpFrames(tester);
      await tester.pumpAndSettle();
      expect(
        find.textContaining('de:Hello there', findRichText: true),
        findsWidgets,
      );
      expect(
        find.textContaining('de:Second line', findRichText: true),
        findsWidgets,
      );

      await tester.tap(options);
      await tester.pumpAndSettle();
      expect(find.text('Save Translation to File'), findsOneWidget);
      await tester.tap(find.text('Save Translation to File'));
      await tester.pumpAndSettle();

      String tag(int ms, String text) => '[x-translated:$ms:$text]';
      expect(saved, [
        (
          '/music/Album/song.flac',
          '[00:00.00]Hello there\n'
              '${tag(0, 'de:Hello there')}\n'
              '[00:03.00]Second line\n'
              '${tag(3000, 'de:Second line')}',
        ),
      ]);
      expect(find.text("Translation saved to the song's file"), findsOneWidget);
      expect(events.published, ['/music/Album/song.flac']);
      expect(metadata.lyrics.lines.map((line) => line.translation), [
        'de:Hello there',
        'de:Second line',
      ]);
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      await tester.tap(options);
      await tester.pumpAndSettle();
      expect(find.text('Hide Translation'), findsOneWidget);
      expect(find.text('Save Translation to File'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  String tag(int key, String text) => '[x-translated:$key:$text]';

  Future<
    ({
      PlayerMetadataController metadata,
      _MemorySidecar sidecar,
      Finder options,
    })
  >
  pumpSavedLyrics(
    WidgetTester tester, {
    required bool mornye,
    required String lyrics,
    required AppSettings settings,
    required List<String> saved,
    required LyricsTranslationCache cache,
  }) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final playback = StreamController<PlaybackState>.broadcast();
    addTearDown(playback.close);
    final sidecar = _MemorySidecar();
    final metadata = PlayerMetadataController(
      readMetadata: (path) async => {'lyrics': lyrics},
      parseLyrics: (raw) async => LyricsParser.parse(raw),
      saveOnlineLyrics: (source, raw) async => saved.add(raw),
      metadataEvents: _Events(),
      sidecar: sidecar,
    );
    final preview = PlaybackSeekPreview();
    addTearDown(metadata.dispose);
    addTearDown(preview.dispose);
    await metadata.load(
      const MediaItem(
        id: '/music/Album/song.flac',
        title: 'Song',
        artist: 'Artist',
        extras: {'source': '/music/Album/song.flac'},
      ),
    );
    await tester.pumpWidget(
      _app(
        mornye: mornye,
        overrides: [
          initialSettingsProvider.overrideWithValue(settings),
          playbackStateProvider.overrideWith((ref) => playback.stream),
          musicPlayerControllerProvider.overrideWith(
            (ref) => throw StateError('Unexpected audio access'),
          ),
          currentMediaItemProvider.overrideWith(_MediaItems.new),
          lyricsTranslationCacheProvider.overrideWithValue(cache),
        ],
        home: Scaffold(
          body: PlayerLyricsSection(
            metadata: metadata,
            seekPreview: preview,
            colorScheme: const ColorScheme.dark(),
            isActive: true,
            options: LyricsOptionsButton(
              metadata: metadata,
              colorScheme: const ColorScheme.dark(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (
      metadata: metadata,
      sidecar: sidecar,
      options: find.byKey(const ValueKey('lyrics-language-options')),
    );
  }

  for (final mornye in [false, true]) {
    testWidgets('plain lyrics save to a .mlrc file ($mornye)', (tester) async {
      final saved = <String>[];
      const lyrics = 'Hello there\nSecond line';
      final parsed = LyricsParser.parse(lyrics);
      final (:metadata, :sidecar, :options) = await pumpSavedLyrics(
        tester,
        mornye: mornye,
        lyrics: lyrics,
        settings: const AppSettings(
          lyricsTranslationLanguage: 'de',
          lyricsTranslationAutoSave: false,
        ),
        saved: saved,
        cache: _MemoryCache(),
      );
      // No translation yet: the original plain lyrics are what is shown.
      expect(find.text('Hello there\nSecond line'), findsOneWidget);
      await tester.tap(options);
      await tester.pumpAndSettle();
      expect(find.text('Save Translation to File'), findsNothing);
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();

      final linkContainer = ProviderScope.containerOf(
        tester.element(find.byType(LyricsOptionsButton)),
      );
      linkContainer
          .read(lyricsTranslationSharingProvider)
          .receive(
            SharedLyricsTranslation(
              sourceHash: LyricsTranslationSource.of(parsed).hash,
              language: 'de',
              updatedMs: 1,
              result: const LyricsTranslationResult([
                'de:Hello there',
                'de:Second line',
              ]),
            ),
          );
      await pumpFrames(tester);
      await tester.pumpAndSettle();
      expect(find.text('Hello there'), findsOneWidget);
      expect(find.text('de:Hello there'), findsOneWidget);
      expect(find.text('de:Second line'), findsOneWidget);

      await tester.tap(options);
      await tester.pumpAndSettle();
      expect(find.text('Save Translation to File'), findsOneWidget);
      await tester.tap(find.text('Save Translation to File'));
      await tester.pumpAndSettle();
      expect(find.text('Translation saved to a .mlrc file'), findsOneWidget);
      // The song's own plain lyrics stay as they are.
      expect(saved, isEmpty);
      expect(sidecar.files, {
        '/music/Album/song.flac':
            '[x-mlrc:2]\n'
            'Hello there\n'
            '${tag(0, 'de:Hello there')}\n'
            'Second line\n'
            '${tag(1, 'de:Second line')}\n',
      });
      expect(metadata.lyrics.lines.map((line) => line.translation), [
        'de:Hello there',
        'de:Second line',
      ]);

      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      await tester.tap(options);
      await tester.pumpAndSettle();
      expect(find.text('Save Translation to File'), findsNothing);
      expect(find.text('Hide Translation'), findsOneWidget);
      await tester.tap(find.text('Hide Translation'));
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(PlayerLyricsSection)),
      );
      expect(container.read(settingsProvider).playerShowTranslation, isFalse);
      expect(find.text('de:Hello there'), findsNothing);
      expect(find.text('Hello there\nSecond line'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('translations save by themselves when asked', (tester) async {
    final saved = <String>[];
    final cache = _MemoryCache();
    const lyrics = '[00:00.00]Hello there\n[00:03.00]Second line';
    final (:metadata, :sidecar, :options) = await pumpSavedLyrics(
      tester,
      mornye: false,
      lyrics: lyrics,
      settings: const AppSettings(
        lyricsTranslationLanguage: 'de',
        lyricsTranslationSaveTo: lyricsTranslationSaveToMlrc,
        lyricsTranslationAutoSave: true,
      ),
      saved: saved,
      cache: cache,
    );
    expect(sidecar.files, isEmpty);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(LyricsOptionsButton)),
    );
    container
        .read(lyricsTranslationSharingProvider)
        .receive(
          SharedLyricsTranslation(
            sourceHash: LyricsTranslationSource.of(
              LyricsParser.parse(lyrics),
            ).hash,
            language: 'de',
            updatedMs: 1,
            result: const LyricsTranslationResult([
              'de:Hello there',
              'de:Second line',
            ]),
          ),
        );
    await pumpFrames(tester);
    await tester.pumpAndSettle();

    expect(sidecar.files, {
      '/music/Album/song.flac':
          '[x-mlrc:2]\n'
          '[00:00.00]Hello there\n'
          '${tag(0, 'de:Hello there')}\n'
          '[00:03.00]Second line\n'
          '${tag(3000, 'de:Second line')}\n',
    });
    expect(saved, isEmpty);
    // An automatic save stays quiet.
    expect(find.text('Translation saved to a .mlrc file'), findsNothing);
    expect(metadata.rawLyrics, lyrics);
    expect(metadata.lyrics.lines.map((line) => line.translation), [
      'de:Hello there',
      'de:Second line',
    ]);
    await tester.tap(options);
    await tester.pumpAndSettle();
    expect(find.text('Save Translation to File'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final language in ['en', 'de']) {
    testWidgets('English lyrics offer manual translation ($language)', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final playback = StreamController<PlaybackState>.broadcast();
      addTearDown(playback.close);
      final english = [
        'I know you never like the way it was',
        'But we can be all that you want now',
      ];
      final metadata = _Lyrics(
        ParsedLyrics(
          synced: true,
          wordSynced: false,
          lines: [
            for (final (index, text) in english.indexed)
              LyricLine(
                time: Duration(seconds: index * 3),
                end: Duration(seconds: index * 3 + 3),
                text: text,
              ),
          ],
          plainText: english.join('\n'),
        ),
      );
      final preview = PlaybackSeekPreview();
      addTearDown(metadata.dispose);
      addTearDown(preview.dispose);
      await tester.pumpWidget(
        _app(
          mornye: false,
          overrides: [
            initialSettingsProvider.overrideWithValue(
              AppSettings(lyricsTranslationLanguage: language),
            ),
            playbackStateProvider.overrideWith((ref) => playback.stream),
            musicPlayerControllerProvider.overrideWith(
              (ref) => throw StateError('Unexpected audio access'),
            ),
            currentMediaItemProvider.overrideWith(_MediaItems.new),
            lyricsTranslationCacheProvider.overrideWithValue(_MemoryCache()),
          ],
          home: Scaffold(
            body: PlayerLyricsSection(
              metadata: metadata,
              seekPreview: preview,
              colorScheme: const ColorScheme.dark(),
              isActive: true,
              options: LyricsOptionsButton(
                metadata: metadata,
                colorScheme: const ColorScheme.dark(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('lyrics-language-options')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Translate to'), findsNothing);
      expect(find.textContaining('Translate Into'), findsNothing);
      expect(find.text('Add translation'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('the translation shortcut stays hidden for read-only lyrics', (
    tester,
  ) async {
    final playback = StreamController<PlaybackState>.broadcast();
    addTearDown(playback.close);
    final metadata = _Lyrics(_lyrics, canSave: false);
    final preview = PlaybackSeekPreview();
    addTearDown(metadata.dispose);
    addTearDown(preview.dispose);
    await tester.pumpWidget(
      _app(
        mornye: false,
        overrides: [
          playbackStateProvider.overrideWith((ref) => playback.stream),
          musicPlayerControllerProvider.overrideWith(
            (ref) => throw StateError('Unexpected audio access'),
          ),
          lyricsTranslationCacheProvider.overrideWithValue(_MemoryCache()),
        ],
        home: Scaffold(
          body: PlayerLyricsSection(
            metadata: metadata,
            seekPreview: preview,
            colorScheme: const ColorScheme.dark(),
            isActive: true,
            options: LyricsOptionsButton(
              metadata: metadata,
              colorScheme: const ColorScheme.dark(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('lyrics-language-options')), findsNothing);
    // Synced lyrics still offer their timing.
    expect(find.byKey(const ValueKey('lyrics-options')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('the desktop form keeps unavailable actions as buttons', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1100, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _app(
        mornye: true,
        overrides: [
          initialSettingsProvider.overrideWithValue(const AppSettings()),
          lyricsTranslationCacheProvider.overrideWithValue(_MemoryCache()),
        ],
        home: const MornyeSettingsForm(child: LyricsTranslationSettingsPage()),
      ),
    );
    await tester.pumpAndSettle();
    final clear = find.byKey(const ValueKey('lyrics-translation-clear'));
    await _reveal(tester, clear);
    SettingsFormPushButton button(String title) =>
        tester.widget<SettingsFormPushButton>(
          find.widgetWithText(SettingsFormPushButton, title),
        );
    expect(button('Clear Saved Translations').onPressed, isNull);
    expect(tester.widget<SettingsItem>(clear).onTap, isNull);
    expect(find.text('No saved translations'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a Material phone shows every translation setting row', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _app(
        mornye: false,
        overrides: [
          initialSettingsProvider.overrideWithValue(const AppSettings()),
          lyricsTranslationCacheProvider.overrideWithValue(_MemoryCache()),
        ],
        home: const LyricsTranslationSettingsPage(),
      ),
    );
    await tester.pumpAndSettle();

    for (final row in [
      find.text('Translate Into'),
      find.text('Files'),
      find.byKey(const ValueKey('lyrics-translation-save-to')),
      find.text('Save Automatically'),
      find.byKey(const ValueKey('lyrics-translation-clear')),
    ]) {
      await _reveal(tester, row);
      expect(row.hitTestable(), findsOneWidget);
    }
    // Clearing saved translations is the page's last row.
    expect(
      tester
          .getTopLeft(find.byKey(const ValueKey('lyrics-translation-clear')))
          .dy,
      greaterThan(tester.getTopLeft(find.text('Save Automatically')).dy),
    );
    expect(tester.takeException(), isNull);
  });

  for (final mornye in [false, true]) {
    testWidgets('settings save the target language and clear cache ($mornye)', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(420, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final cache = _MemoryCache()
        ..entries['song'] = const LyricsTranslationResult(['Hola']);
      await tester.pumpWidget(
        _app(
          mornye: mornye,
          overrides: [
            initialSettingsProvider.overrideWithValue(const AppSettings()),
            lyricsTranslationCacheProvider.overrideWithValue(cache),
          ],
          home: const LyricsTranslationSettingsPage(),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('lyrics-translation-target-language')),
      );
      await tester.pumpAndSettle();
      final german = find.byKey(const ValueKey('lyrics-language-de'));
      await tester.scrollUntilVisible(
        german,
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.ensureVisible(german);
      await tester.pumpAndSettle();
      await tester.tap(german);
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(LyricsTranslationSettingsPage)),
      );
      expect(container.read(settingsProvider).lyricsTranslationLanguage, 'de');

      final clear = find.byKey(const ValueKey('lyrics-translation-clear'));
      await _reveal(tester, clear);
      expect(find.text('1 song'), findsOneWidget);
      await tester.tap(clear);
      await tester.pumpAndSettle();
      expect(find.text('Clear saved translations?'), findsOneWidget);
      await tester.tap(find.text('Clear'));
      await tester.pumpAndSettle();
      expect(cache.entries, isEmpty);
      expect(find.text('Saved translations cleared'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('empty saved translation list explains the disabled clear '
        '($mornye)', (tester) async {
      tester.view.physicalSize = const Size(420, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _app(
          mornye: mornye,
          overrides: [
            initialSettingsProvider.overrideWithValue(const AppSettings()),
            lyricsTranslationCacheProvider.overrideWithValue(_MemoryCache()),
          ],
          home: const LyricsTranslationSettingsPage(),
        ),
      );
      await tester.pumpAndSettle();
      final clear = find.byKey(const ValueKey('lyrics-translation-clear'));
      await _reveal(tester, clear);
      expect(find.text('No saved translations'), findsOneWidget);
      expect(tester.widget<SettingsItem>(clear).onTap, isNull);
      final opacity = tester
          .widget<Opacity>(
            find.ancestor(of: clear, matching: find.byType(Opacity)).first,
          )
          .opacity;
      expect(opacity, 0.5);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the target language picker lists and selects languages '
        '($mornye)', (tester) async {
      tester.view.physicalSize = const Size(420, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _app(
          mornye: mornye,
          overrides: [
            initialSettingsProvider.overrideWithValue(const AppSettings()),
            lyricsTranslationCacheProvider.overrideWithValue(_MemoryCache()),
          ],
          home: const LyricsTranslationSettingsPage(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('lyrics-translation-target-language')),
      );
      await tester.pumpAndSettle();
      final french = find.byKey(const ValueKey('lyrics-language-fr'));
      await tester.scrollUntilVisible(
        french,
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.ensureVisible(french);
      await tester.pumpAndSettle();
      await tester.tap(french);
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(LyricsTranslationSettingsPage)),
      );
      expect(container.read(settingsProvider).lyricsTranslationLanguage, 'fr');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('the target language picker offers the app language default', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _app(
        mornye: false,
        overrides: [
          initialSettingsProvider.overrideWithValue(const AppSettings()),
          lyricsTranslationCacheProvider.overrideWithValue(_MemoryCache()),
        ],
        home: const LyricsTranslationSettingsPage(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('lyrics-translation-target-language')),
    );
    await tester.pumpAndSettle();
    final appDefault = find.text('App language (English)');
    expect(appDefault, findsWidgets);
    await tester.tap(appDefault.last);
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(LyricsTranslationSettingsPage)),
    );
    expect(container.read(settingsProvider).lyricsTranslationLanguage, '');
    expect(tester.takeException(), isNull);
  });

  for (final mornye in [false, true]) {
    testWidgets(
      'translation preview follows the romanization setting ($mornye)',
      (tester) async {
        tester.view.physicalSize = const Size(420, 1400);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          _app(
            mornye: mornye,
            overrides: [
              initialSettingsProvider.overrideWithValue(const AppSettings()),
              lyricsTranslationCacheProvider.overrideWithValue(_MemoryCache()),
            ],
            home: const LyricsTranslationSettingsPage(),
          ),
        );
        await tester.pumpAndSettle();
        final preview = find.byType(SettingsPreviewRow);
        expect(preview, mornye ? findsNothing : findsOneWidget);
        final container = ProviderScope.containerOf(
          tester.element(find.byType(LyricsTranslationSettingsPage)),
        );
        container.read(settingsProvider.notifier).setLyricsRomanize(false);
        await tester.pumpAndSettle();
        if (!mornye) {
          final drawing = tester.widget<LyricsTranslationPreview>(
            find.byType(LyricsTranslationPreview),
          );
          expect(drawing.romanized, isFalse);
        } else {
          expect(container.read(settingsProvider).lyricsRomanize, isFalse);
        }
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('settings pick where translations are saved ($mornye)', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(420, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _app(
          mornye: mornye,
          overrides: [
            initialSettingsProvider.overrideWithValue(const AppSettings()),
            lyricsTranslationCacheProvider.overrideWithValue(_MemoryCache()),
          ],
          home: const LyricsTranslationSettingsPage(),
        ),
      );
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(LyricsTranslationSettingsPage)),
      );
      final saveTo = find.byKey(const ValueKey('lyrics-translation-save-to'));
      await _reveal(tester, saveTo);
      expect(
        find.descendant(of: saveTo, matching: find.text('Song File')),
        findsOneWidget,
      );
      await tester.tap(saveTo);
      await tester.pumpAndSettle();
      await tester.tap(find.text('.mlrc File'));
      await tester.pumpAndSettle();
      expect(
        container.read(settingsProvider).lyricsTranslationSaveTo,
        lyricsTranslationSaveToMlrc,
      );
      expect(
        find.descendant(of: saveTo, matching: find.text('.mlrc File')),
        findsOneWidget,
      );

      final autoSave = find.text('Save Automatically');
      await tester.ensureVisible(autoSave);
      await tester.pumpAndSettle();
      await tester.tap(autoSave);
      await tester.pumpAndSettle();
      expect(
        container.read(settingsProvider).lyricsTranslationAutoSave,
        isTrue,
      );
      expect(tester.takeException(), isNull);
    });
  }
}

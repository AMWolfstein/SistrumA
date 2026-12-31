import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/providers/lock_screen_lyrics_provider.dart';
import 'package:mornye/providers/lyrics_translation_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/services/lock_screen_lyrics.dart';
import 'package:mornye/services/lyrics_romanization.dart';
import 'package:mornye/services/lyrics_translation.dart';
import 'package:mornye/services/lyrics_translation_alignment.dart';
import 'package:mornye/services/lyrics_translation_languages.dart';
import 'package:mornye/services/lyrics_translation_sharing.dart';
import 'package:mornye/utils/lyrics_parser.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

class _DelayedCache extends _MemoryCache {
  final readGate = Completer<LyricsTranslationResult?>();

  @override
  Future<LyricsTranslationResult?> read(String key) => readGate.future;
}

const _settings = AppSettings(lyricsTranslationLanguage: 'es');

final _lyrics = ParsedLyrics(
  synced: true,
  wordSynced: false,
  lines: const [
    LyricLine(time: Duration.zero, text: 'Hello'),
    LyricLine(time: Duration(seconds: 1), text: 'World'),
    LyricLine(time: Duration(seconds: 2), text: 'Hello'),
  ],
  plainText: 'Hello\nWorld\nHello',
);

const _timedLyrics = ParsedLyrics(
  synced: true,
  wordSynced: true,
  plainText: '君を',
  lines: [
    LyricLine(
      time: Duration(seconds: 10),
      end: Duration(seconds: 14),
      text: '君を',
      words: [
        LyricWord(
          time: Duration(seconds: 10),
          end: Duration(seconds: 12),
          text: '君',
        ),
        LyricWord(
          time: Duration(seconds: 12),
          end: Duration(seconds: 14),
          text: 'を',
        ),
      ],
    ),
  ],
);

String _key(ParsedLyrics lyrics, {String language = 'es'}) =>
    lyricsTranslationCacheKey(
      sourceHash: LyricsTranslationSource.of(lyrics).hash,
      language: language,
    );

Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 300 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void _mockDeviceLocale(Locale locale) {
  final dispatcher = TestWidgetsFlutterBinding.instance.platformDispatcher;
  dispatcher
    ..localeTestValue = locale
    ..localesTestValue = [locale];
  addTearDown(() {
    dispatcher
      ..clearLocaleTestValue()
      ..clearLocalesTestValue();
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory directory;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    directory = await Directory.systemTemp.createTemp('lyrics_translation');
  });

  tearDown(() async {
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  ProviderContainer containerFor({
    AppSettings settings = _settings,
    LyricsTranslationCache? cache,
    PinyinDataLoader? pinyin,
  }) {
    final container = ProviderContainer(
      overrides: [
        initialSettingsProvider.overrideWithValue(settings),
        if (pinyin != null) pinyinDataLoaderProvider.overrideWithValue(pinyin),
        lyricsTranslationCacheProvider.overrideWithValue(
          cache ?? LyricsTranslationCache(directory: () async => directory),
        ),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  test(
    'cached translation is looked up once and shown on repeated lines',
    () async {
      final cache = _MemoryCache();
      await cache.write(
        _key(_lyrics),
        const LyricsTranslationResult(['Hola', 'Mundo']),
      );
      final container = containerFor(cache: cache);
      final controller = container.read(lyricsTranslationProvider.notifier);
      expect(controller.display(_lyrics), same(_lyrics));
      await _until(
        () => container.read(lyricsTranslationProvider).results.isNotEmpty,
      );
      final shown = controller.display(_lyrics);
      expect(shown.lines.map((line) => line.translation), [
        'Hola',
        'Mundo',
        'Hola',
      ]);
      expect(identical(controller.display(_lyrics), shown), isTrue);
      expect(_lyrics.lines.first.translation, isNull);
    },
  );

  test('a new session reads the saved translation from disk', () async {
    final cache = LyricsTranslationCache(directory: () async => directory);
    await cache.write(
      _key(_lyrics),
      const LyricsTranslationResult(['Hola', 'Mundo']),
    );
    final restarted = containerFor(
      cache: LyricsTranslationCache(directory: () async => directory),
    );
    final later = restarted.read(lyricsTranslationProvider.notifier);
    expect(later.display(_lyrics).lines.first.translation, isNull);
    await _until(
      () => restarted.read(lyricsTranslationProvider).results.isNotEmpty,
    );
    expect(later.display(_lyrics).lines.first.translation, 'Hola');
  });

  test(
    'changing the target language picks another saved translation',
    () async {
      final cache = _MemoryCache();
      await cache.write(
        _key(_lyrics, language: 'es'),
        const LyricsTranslationResult(['Hola', 'Mundo']),
      );
      await cache.write(
        _key(_lyrics, language: 'ja'),
        const LyricsTranslationResult(['こんにちは', '世界']),
      );
      final container = containerFor(cache: cache);
      final controller = container.read(lyricsTranslationProvider.notifier);
      controller.display(_lyrics);
      await _until(
        () => container.read(lyricsTranslationProvider).results.isNotEmpty,
      );
      expect(controller.display(_lyrics).lines.first.translation, 'Hola');
      container
          .read(settingsProvider.notifier)
          .setLyricsTranslationLanguage('ja');
      expect(controller.display(_lyrics).lines.first.translation, isNull);
      await _until(
        () => container.read(lyricsTranslationProvider).results.length == 2,
      );
      expect(controller.display(_lyrics).lines.first.translation, 'こんにちは');
    },
  );

  test('linked translation refreshes lyrics and updates open views', () async {
    final container = containerFor(cache: _MemoryCache());
    final controller = container.read(lyricsTranslationProvider.notifier);
    final sharing = container.read(lyricsTranslationSharingProvider);
    final initial = container.read(lyricsTranslationProvider).results;
    expect(controller.display(_lyrics), same(_lyrics));
    sharing.receive(
      SharedLyricsTranslation(
        sourceHash: LyricsTranslationSource.of(_lyrics).hash,
        language: 'es',
        updatedMs: 100,
        result: const LyricsTranslationResult(['Hola', 'Mundo']),
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(
      container.read(lyricsTranslationProvider).results,
      isNot(same(initial)),
    );
    expect(controller.display(_lyrics).lines.map((line) => line.translation), [
      'Hola',
      'Mundo',
      'Hola',
    ]);
    final different = ParsedLyrics(
      synced: true,
      wordSynced: false,
      lines: const [LyricLine(time: Duration.zero, text: 'Another song')],
      plainText: 'Another song',
    );
    expect(controller.display(different), same(different));
    expect(_lyrics.lines.first.translation, isNull);

    // A peer receives the shared timing and keeps its own word positions.
    final peer = containerFor(cache: _MemoryCache());
    peer
        .read(lyricsTranslationSharingProvider)
        .receive(
          SharedLyricsTranslation(
            sourceHash: LyricsTranslationSource.of(_timedLyrics).hash,
            language: 'es',
            updatedMs: 101,
            result: const LyricsTranslationResult(
              ['You are'],
              romanizations: ['kimi o'],
              alignments: [
                [
                  LyricsTranslationChunk('You ', 0),
                  LyricsTranslationChunk('are', 1),
                ],
              ],
              romanizationAlignments: [
                [
                  LyricsTranslationChunk('kimi ', 0),
                  LyricsTranslationChunk('o', 1),
                ],
              ],
            ),
          ),
        );
    final peerLine = peer
        .read(lyricsTranslationProvider.notifier)
        .display(_timedLyrics)
        .lines
        .single;
    expect(peerLine.translation, 'You are');
    expect(peerLine.translationWords.last.time, const Duration(seconds: 12));
    expect(peerLine.romanizationWords.last.time, const Duration(seconds: 12));
    expect(peerLine.translationWords.last.end, const Duration(seconds: 14));
    expect(peerLine.romanizationWords.last.end, const Duration(seconds: 14));
    expect(_timedLyrics.lines.single.translation, isNull);

    const shiftedTimedLyrics = ParsedLyrics(
      synced: true,
      wordSynced: true,
      plainText: '君を',
      lines: [
        LyricLine(
          time: Duration(seconds: 20),
          end: Duration(seconds: 24),
          text: '君を',
          words: [
            LyricWord(
              time: Duration(seconds: 20),
              end: Duration(seconds: 22),
              text: '君',
            ),
            LyricWord(
              time: Duration(seconds: 22),
              end: Duration(seconds: 24),
              text: 'を',
            ),
          ],
        ),
      ],
    );
    final shiftedPeer = containerFor(cache: _MemoryCache());
    shiftedPeer
        .read(lyricsTranslationSharingProvider)
        .receive(
          SharedLyricsTranslation(
            sourceHash: LyricsTranslationSource.of(_timedLyrics).hash,
            language: 'es',
            updatedMs: 102,
            result: const LyricsTranslationResult(
              ['You are'],
              romanizations: ['kimi o'],
              alignments: [
                [
                  LyricsTranslationChunk('You ', 0),
                  LyricsTranslationChunk('are', 1),
                ],
              ],
              romanizationAlignments: [
                [
                  LyricsTranslationChunk('kimi ', 0),
                  LyricsTranslationChunk('o', 1),
                ],
              ],
            ),
          ),
        );
    final shiftedLine = shiftedPeer
        .read(lyricsTranslationProvider.notifier)
        .display(shiftedTimedLyrics)
        .lines
        .single;
    expect(shiftedLine.translationWords.last.time, const Duration(seconds: 22));
    expect(
      shiftedLine.romanizationWords.last.time,
      const Duration(seconds: 22),
    );
    expect(shiftedLine.translationWords.last.end, const Duration(seconds: 24));
    expect(shiftedLine.romanizationWords.last.end, const Duration(seconds: 24));
  });

  test('a late local cache read cannot replace a linked translation', () async {
    final cache = _DelayedCache();
    final container = containerFor(cache: cache);
    final controller = container.read(lyricsTranslationProvider.notifier);
    final sharing = container.read(lyricsTranslationSharingProvider);
    final published = <SharedLyricsTranslation>[];
    final subscription = sharing.outgoing.listen(published.add);
    addTearDown(subscription.cancel);
    controller.display(_lyrics);
    await pumpEventQueue();
    sharing.receive(
      SharedLyricsTranslation(
        sourceHash: LyricsTranslationSource.of(_lyrics).hash,
        language: 'es',
        updatedMs: 100,
        result: const LyricsTranslationResult(['Hola', 'Mundo']),
      ),
    );
    await pumpEventQueue();
    cache.readGate.complete(const LyricsTranslationResult(['Old', 'Cache']));
    await pumpEventQueue();
    expect(controller.display(_lyrics).lines.first.translation, 'Hola');
    expect(published, isEmpty);
  });

  test(
    'saved translation for the lock screen reads the cache without lookup',
    () async {
      final cache = _MemoryCache();
      await cache.write(
        _key(_lyrics),
        const LyricsTranslationResult(['Hola', 'Mundo']),
      );
      final container = containerFor(cache: cache);
      final controller = container.read(lyricsTranslationProvider.notifier);
      final known = await controller.saved(_lyrics);
      expect(known.lines.first.translation, 'Hola');
      expect(container.read(lyricsTranslationProvider).results, isEmpty);
      final unknown = ParsedLyrics(
        synced: true,
        wordSynced: false,
        lines: const [LyricLine(time: Duration.zero, text: 'Other')],
        plainText: 'Other',
      );
      expect(await controller.saved(unknown), same(unknown));
    },
  );

  test(
    'fresh install manual translation is found by saved, counted and cleared',
    () async {
      final cache = LyricsTranslationCache(directory: () async => directory);
      final container = containerFor(cache: cache);
      final controller = container.read(lyricsTranslationProvider.notifier);
      final edited = ParsedLyrics(
        synced: true,
        wordSynced: false,
        lines: [
          _lyrics.lines[0].withTranslation('Hola'),
          _lyrics.lines[1].withTranslation('Mundo'),
          _lyrics.lines[2].withTranslation('Hola'),
        ],
        plainText: _lyrics.plainText,
      );
      expect(await controller.cachedCount(), 0);
      expect((await controller.saved(_lyrics)).lines.first.translation, isNull);

      await controller.saveManualTranslation(_lyrics, edited);
      expect(await controller.cachedCount(), 1);
      final saved = await controller.saved(_lyrics);
      expect(saved.lines.map((line) => line.translation), [
        'Hola',
        'Mundo',
        'Hola',
      ]);

      final restarted = containerFor(
        cache: LyricsTranslationCache(directory: () async => directory),
      );
      final later = restarted.read(lyricsTranslationProvider.notifier);
      expect(await later.cachedCount(), 1);
      expect((await later.saved(_lyrics)).lines.first.translation, 'Hola');

      await later.clearCache();
      expect(await later.cachedCount(), 0);
      expect((await later.saved(_lyrics)).lines.first.translation, isNull);
      final cleared = containerFor(
        cache: LyricsTranslationCache(directory: () async => directory),
      );
      final reopened = cleared.read(lyricsTranslationProvider.notifier);
      expect(await reopened.cachedCount(), 0);
      expect((await reopened.saved(_lyrics)).lines.first.translation, isNull);
    },
  );

  test('manual translation save writes cache, display and sharing', () async {
    final cache = _MemoryCache();
    final container = containerFor(cache: cache);
    final controller = container.read(lyricsTranslationProvider.notifier);
    final sharing = container.read(lyricsTranslationSharingProvider);
    final published = sharing.outgoing.first;
    final edited = ParsedLyrics(
      synced: true,
      wordSynced: false,
      lines: [
        _lyrics.lines[0].withTranslation('Hola'),
        _lyrics.lines[1].withTranslation('Mundo'),
        _lyrics.lines[2].withTranslation('Hola'),
      ],
      plainText: _lyrics.plainText,
    );
    await controller.saveManualTranslation(_lyrics, edited);
    expect(controller.display(_lyrics).lines.map((line) => line.translation), [
      'Hola',
      'Mundo',
      'Hola',
    ]);
    expect(await cache.read(_key(_lyrics)), isNotNull);
    final update = await published;
    expect(update.sourceHash, LyricsTranslationSource.of(_lyrics).hash);
    expect(update.language, 'es');
    expect(update.result.translations, ['Hola', 'Mundo']);
    expect(
      update.toJson().keys,
      unorderedEquals([
        'sourceHash',
        'language',
        'translations',
        'romanizations',
        'updatedMs',
      ]),
    );
    expect(jsonEncode(update.toJson()), isNot(contains('sk-')));
  });

  test('manual edit replaces the cached translation line by line', () async {
    final cache = _MemoryCache();
    await cache.write(
      _key(_lyrics),
      const LyricsTranslationResult(['Old', 'World']),
    );
    final container = containerFor(cache: cache);
    final controller = container.read(lyricsTranslationProvider.notifier);
    final edited = ParsedLyrics(
      synced: true,
      wordSynced: false,
      lines: [
        _lyrics.lines[0].withTranslation('Nuevo'),
        _lyrics.lines[1].withTranslation('World'),
        _lyrics.lines[2].withTranslation('Nuevo'),
      ],
      plainText: _lyrics.plainText,
    );
    await controller.saveManualTranslation(_lyrics, edited);
    expect((await cache.read(_key(_lyrics)))!.translations, ['Nuevo', 'World']);
    expect(controller.display(_lyrics).lines.first.translation, 'Nuevo');
  });

  test(
    'manual edit preserves previous alignment on an unchanged line',
    () async {
      final cache = _MemoryCache();
      final previous = const LyricsTranslationResult(
        ['Hola', 'Mundo'],
        alignments: [
          [LyricsTranslationChunk('Hola', 0)],
          [LyricsTranslationChunk('Mundo', 0)],
        ],
      );
      await cache.write(_key(_lyrics), previous);
      final container = containerFor(cache: cache);
      final controller = container.read(lyricsTranslationProvider.notifier);
      final edited = ParsedLyrics(
        synced: true,
        wordSynced: false,
        lines: [
          _lyrics.lines[0].withTranslation('Hola'),
          _lyrics.lines[1].withTranslation('Mundo'),
          _lyrics.lines[2].withTranslation('Hola'),
        ],
        plainText: _lyrics.plainText,
      );
      await controller.saveManualTranslation(_lyrics, edited);
      final result = (await cache.read(_key(_lyrics)))!;
      expect(result.alignments.first, previous.alignments.first);
    },
  );

  test('romanization can be turned off and on in the player', () async {
    final container = containerFor(
      cache: _MemoryCache(),
      settings: _settings.copyWith(lyricsRomanize: false),
    );
    const lyrics = ParsedLyrics(
      synced: true,
      wordSynced: false,
      lines: [LyricLine(time: Duration.zero, text: '사랑해')],
      plainText: '사랑해',
    );
    final controller = container.read(lyricsTranslationProvider.notifier);
    expect(controller.shown(lyrics).lines.single.romanization, isNull);
    container.read(settingsProvider.notifier).setLyricsRomanize(true);
    expect(controller.shown(lyrics).lines.single.romanization, 'saranghae');
  });

  test('shows Chinese once its data loads, and never saves it', () async {
    final loader = PinyinDataLoader(
      read: () async => File(pinyinDataAsset).readAsBytes(),
    );
    final container = containerFor(cache: _MemoryCache(), pinyin: loader);
    final controller = container.read(lyricsTranslationProvider.notifier);
    const lyrics = ParsedLyrics(
      synced: true,
      wordSynced: false,
      lines: [
        LyricLine(time: Duration.zero, text: '我爱你'),
        LyricLine(time: Duration(seconds: 1), text: '사랑해'),
      ],
      plainText: '我爱你\n사랑해',
    );
    expect(controller.shown(lyrics).lines.map((line) => line.romanization), [
      null,
      'saranghae',
    ]);
    await loader.load();
    await Future<void>.delayed(Duration.zero);
    expect(controller.shown(lyrics).lines.first.romanization, 'wǒ ài nǐ');
    expect(controller.display(lyrics), same(lyrics));
    expect(
      lyricsTranslationUnsaved(lyrics, controller.display(lyrics)),
      isFalse,
    );
  });

  test('puts the romanization in the main line when asked', () async {
    final container = containerFor(
      cache: _MemoryCache(),
      settings: _settings.copyWith(lyricsRomanizedMainLine: true),
    );
    const lyrics = ParsedLyrics(
      synced: true,
      wordSynced: false,
      lines: [LyricLine(time: Duration.zero, text: '사랑해')],
      plainText: '사랑해',
    );
    final controller = container.read(lyricsTranslationProvider.notifier);
    final line = controller.shown(lyrics).lines.single;
    expect(line.text, 'saranghae');
    expect(line.romanization, '사랑해');
  });

  test(
    'shown replaces a translated romanization in the reader script',
    () async {
      _mockDeviceLocale(const Locale('ja'));
      final cache = _MemoryCache();
      const lyrics = ParsedLyrics(
        synced: true,
        wordSynced: false,
        lines: [LyricLine(time: Duration.zero, text: '君の名前')],
        plainText: '君の名前',
      );
      await cache.write(
        _key(lyrics),
        const LyricsTranslationResult(
          ['your name'],
          romanizations: ['namaemu'],
        ),
      );
      final container = containerFor(
        cache: cache,
        settings: _settings.copyWith(
          locale: 'system',
          lyricsTranslationLanguage: 'es',
        ),
      );
      final controller = container.read(lyricsTranslationProvider.notifier);
      controller.display(lyrics);
      await _until(
        () => container.read(lyricsTranslationProvider).results.isNotEmpty,
      );
      final line = controller.shown(lyrics).lines.single;
      expect(line.translation, 'your name');
      expect(line.romanization, isNull);
    },
  );

  test('clear cache removes saved entries and linked overlays', () async {
    final cache = _MemoryCache();
    await cache.write(
      _key(_lyrics),
      const LyricsTranslationResult(['Hola', 'Mundo']),
    );
    final container = containerFor(cache: cache);
    final controller = container.read(lyricsTranslationProvider.notifier);
    final sharing = container.read(lyricsTranslationSharingProvider);
    sharing.receive(
      SharedLyricsTranslation(
        sourceHash: LyricsTranslationSource.of(_lyrics).hash,
        language: 'es',
        updatedMs: 1,
        result: const LyricsTranslationResult(['Hola', 'Mundo']),
      ),
    );
    await controller.clearCache();
    expect(await controller.cachedCount(), 0);
    expect(sharing.lookup(LyricsTranslationSource.of(_lyrics).hash), isNull);
    expect(controller.display(_lyrics), same(_lyrics));
    expect(container.read(lyricsTranslationProvider).results, isEmpty);
  });

  test('cached count reports entries in the translation cache', () async {
    final cache = _MemoryCache();
    await cache.write('a', const LyricsTranslationResult(['Uno']));
    await cache.write('b', const LyricsTranslationResult(['Dos']));
    final container = containerFor(cache: cache);
    expect(
      await container.read(lyricsTranslationProvider.notifier).cachedCount(),
      2,
    );
  });

  test('display returns empty and instrumental lyrics unchanged', () async {
    final container = containerFor(cache: _MemoryCache());
    final controller = container.read(lyricsTranslationProvider.notifier);
    expect(controller.display(ParsedLyrics.empty), same(ParsedLyrics.empty));
    const instrumental = ParsedLyrics(
      synced: true,
      wordSynced: false,
      lines: [LyricLine(time: Duration.zero, text: '(Instrumental)')],
      plainText: '(Instrumental)',
    );
    expect(controller.display(instrumental).lines.single.translation, isNull);
  });

  test('unreadable cache starts empty and does not break display', () async {
    await File(
      '${directory.path}/lyrics_translations.json',
    ).writeAsString('{broken');
    final container = containerFor(
      cache: LyricsTranslationCache(directory: () async => directory),
    );
    final controller = container.read(lyricsTranslationProvider.notifier);
    expect(await controller.cachedCount(), 0);
    expect(controller.display(_lyrics), same(_lyrics));
  });

  test('saved translation sticks to the current target language', () async {
    final cache = _MemoryCache();
    await cache.write(
      _key(_lyrics, language: 'es'),
      const LyricsTranslationResult(['Hola']),
    );
    final container = containerFor(cache: cache);
    final controller = container.read(lyricsTranslationProvider.notifier);
    expect((await controller.saved(_lyrics)).lines.first.translation, 'Hola');
    container
        .read(settingsProvider.notifier)
        .setLyricsTranslationLanguage('ja');
    expect(await controller.saved(_lyrics), same(_lyrics));
  });

  test('local language choice takes over a received translation', () async {
    final container = containerFor(cache: _MemoryCache());
    final controller = container.read(lyricsTranslationProvider.notifier);
    container
        .read(lyricsTranslationSharingProvider)
        .receive(
          SharedLyricsTranslation(
            sourceHash: LyricsTranslationSource.of(_lyrics).hash,
            language: 'es',
            updatedMs: 100,
            result: const LyricsTranslationResult(['Hola', 'Mundo']),
          ),
        );
    await Future<void>.delayed(Duration.zero);
    expect(controller.display(_lyrics).lines.first.translation, 'Hola');
    container
        .read(settingsProvider.notifier)
        .setLyricsTranslationLanguage('ja');
    expect(controller.display(_lyrics), same(_lyrics));
  });

  test('state does not retain every linked overlay', () async {
    final container = containerFor(cache: _MemoryCache());
    final sharing = container.read(lyricsTranslationSharingProvider);
    final controller = container.read(lyricsTranslationProvider.notifier);
    for (final line in ['Uno', 'Dos', 'Tres']) {
      sharing.receive(
        SharedLyricsTranslation(
          sourceHash: LyricsTranslationSource.of(_lyrics).hash,
          language: 'es',
          updatedMs: 1,
          result: LyricsTranslationResult([line]),
        ),
      );
      await Future<void>.delayed(Duration.zero);
    }
    expect(container.read(lyricsTranslationProvider).results.keys, [
      'link:latest',
    ]);
    expect(controller.display(_lyrics).lines.first.translation, 'Tres');
  });

  test('the target follows the app language by default', () {
    expect(
      lyricsTranslationTargetFor(const AppSettings(locale: 'fr')).code,
      'fr',
    );
    expect(
      lyricsTranslationTargetFor(const AppSettings(locale: 'ar')).code,
      'ar',
    );
    expect(
      lyricsTranslationTargetFor(const AppSettings(locale: 'en')).code,
      'en',
    );
    expect(
      lyricsTranslationTargetFor(
        const AppSettings(locale: 'fr', lyricsTranslationLanguage: 'ko'),
      ).code,
      'ko',
    );
  });

  test('target language names resolve locale aliases', () {
    expect(
      lyricsTranslationLanguageForLocale(const Locale('pt', 'BR')).code,
      'pt-BR',
    );
    expect(
      lyricsTranslationLanguageForLocale(const Locale('zh', 'HK')).code,
      'zh-Hant',
    );
    expect(lyricsTranslationLanguageForLocale(const Locale('tl')).code, 'fil');
    expect(lyricsTranslationLanguageForLocale(const Locale('iw')).code, 'he');
    expect(lyricsTranslationLanguageForLocale(const Locale('xx')).code, 'en');
  });

  test(
    'changing target language clears a received translation and reloads',
    () async {
      final cache = _MemoryCache();
      await cache.write(
        _key(_lyrics, language: 'en'),
        const LyricsTranslationResult(['Greeting']),
      );
      final container = containerFor(
        cache: cache,
        settings: const AppSettings(lyricsTranslationLanguage: 'es'),
      );
      final controller = container.read(lyricsTranslationProvider.notifier);
      container
          .read(lyricsTranslationSharingProvider)
          .receive(
            SharedLyricsTranslation(
              sourceHash: LyricsTranslationSource.of(_lyrics).hash,
              language: 'es',
              updatedMs: 1,
              result: const LyricsTranslationResult(['Hola']),
            ),
          );
      await Future<void>.delayed(Duration.zero);
      expect(controller.display(_lyrics).lines.first.translation, 'Hola');
      container
          .read(settingsProvider.notifier)
          .setLyricsTranslationLanguage('en');
      expect(controller.display(_lyrics).lines.first.translation, isNull);
      await _until(
        () => controller.display(_lyrics).lines.first.translation == 'Greeting',
      );
      expect(controller.display(_lyrics).lines.first.translation, 'Greeting');
    },
  );

  test('manual save with nothing to translate is a no-op', () async {
    final cache = _MemoryCache();
    final container = containerFor(cache: cache);
    final controller = container.read(lyricsTranslationProvider.notifier);
    final published = <SharedLyricsTranslation>[];
    final sub = container
        .read(lyricsTranslationSharingProvider)
        .outgoing
        .listen(published.add);
    addTearDown(sub.cancel);
    await controller.saveManualTranslation(
      ParsedLyrics.empty,
      ParsedLyrics.empty,
    );
    expect(await cache.count(), 0);
    expect(published, isEmpty);
  });

  test('manual save publishes the newest translation', () async {
    final cache = _MemoryCache();
    await cache.write(_key(_lyrics), const LyricsTranslationResult(['Old']));
    final container = containerFor(cache: cache);
    final controller = container.read(lyricsTranslationProvider.notifier);
    final published = <SharedLyricsTranslation>[];
    final sub = container
        .read(lyricsTranslationSharingProvider)
        .outgoing
        .listen(published.add);
    addTearDown(sub.cancel);
    final edited = ParsedLyrics(
      synced: true,
      wordSynced: false,
      lines: [
        _lyrics.lines[0].withTranslation('New'),
        _lyrics.lines[1].withTranslation('World'),
        _lyrics.lines[2].withTranslation('New'),
      ],
      plainText: _lyrics.plainText,
    );
    await controller.saveManualTranslation(_lyrics, edited);
    await pumpEventQueue();
    expect(published.last.result.translations, ['New', 'World']);
    expect(controller.display(_lyrics).lines.first.translation, 'New');
  });

  test(
    'saved translation applies cached word timing to the player and shares it',
    () async {
      const result = LyricsTranslationResult(
        ['You are'],
        romanizations: ['kimi o'],
        alignments: [
          [LyricsTranslationChunk('You ', 0), LyricsTranslationChunk('are', 1)],
        ],
        romanizationAlignments: [
          [LyricsTranslationChunk('kimi ', 0), LyricsTranslationChunk('o', 1)],
        ],
      );
      final cache = _MemoryCache();
      await cache.write(_key(_timedLyrics), result);
      final container = containerFor(cache: cache);
      final controller = container.read(lyricsTranslationProvider.notifier);
      final sharing = container.read(lyricsTranslationSharingProvider);
      final published = <SharedLyricsTranslation>[];
      final subscription = sharing.outgoing.listen(published.add);
      addTearDown(subscription.cancel);

      expect(controller.display(_timedLyrics), same(_timedLyrics));
      await _until(
        () => container.read(lyricsTranslationProvider).results.isNotEmpty,
      );
      final line = controller.display(_timedLyrics).lines.single;
      expect(line.words, same(_timedLyrics.lines.single.words));
      expect(line.time, _timedLyrics.lines.single.time);
      expect(line.translation, 'You are');
      expect(line.romanization, 'kimi o');
      expect(line.translationWords.first.time, const Duration(seconds: 10));
      expect(line.translationWords[1].time, const Duration(seconds: 12));
      expect(line.translationWords.last.end, const Duration(seconds: 14));
      expect(line.romanizationWords.first.time, const Duration(seconds: 10));
      expect(line.romanizationWords[1].time, const Duration(seconds: 12));
      expect(line.romanizationWords.last.end, const Duration(seconds: 14));

      final viaSaved = await controller.saved(_timedLyrics);
      final savedLine = viaSaved.lines.single;
      expect(savedLine.words, same(_timedLyrics.lines.single.words));
      expect(savedLine.time, _timedLyrics.lines.single.time);
      expect(savedLine.translation, 'You are');
      expect(savedLine.romanization, 'kimi o');
      expect(
        savedLine.translationWords.first.time,
        const Duration(seconds: 10),
      );
      expect(savedLine.translationWords[1].time, const Duration(seconds: 12));
      expect(savedLine.translationWords.last.end, const Duration(seconds: 14));
      expect(
        savedLine.romanizationWords.first.time,
        const Duration(seconds: 10),
      );
      expect(savedLine.romanizationWords[1].time, const Duration(seconds: 12));
      expect(savedLine.romanizationWords.last.end, const Duration(seconds: 14));

      await pumpEventQueue();
      expect(published, hasLength(1));
      final update = published.single;
      expect(update.sourceHash, LyricsTranslationSource.of(_timedLyrics).hash);
      expect(update.language, 'es');
      expect(update.result.translations, ['You are']);
      expect(update.result.romanizations, ['kimi o']);
      expect(update.result.alignments, [
        [
          const LyricsTranslationChunk('You ', 0),
          const LyricsTranslationChunk('are', 1),
        ],
      ]);
      expect(update.result.romanizationAlignments, [
        [
          const LyricsTranslationChunk('kimi ', 0),
          const LyricsTranslationChunk('o', 1),
        ],
      ]);
      expect(update.result.alignments.single.map((chunk) => chunk.source), [
        0,
        1,
      ]);
      expect(
        update.result.romanizationAlignments.single.map(
          (chunk) => chunk.source,
        ),
        [0, 1],
      );
      expect(_timedLyrics.lines.single.translation, isNull);
    },
  );

  test('offline romanization handles Korean and Cyrillic lyrics', () async {
    const lyrics = ParsedLyrics(
      synced: true,
      wordSynced: false,
      lines: [
        LyricLine(time: Duration.zero, text: '사랑해'),
        LyricLine(time: Duration(seconds: 1), text: 'Привет'),
      ],
      plainText: '사랑해\nПривет',
    );
    final container = containerFor(cache: _MemoryCache());
    final shown = container
        .read(lyricsTranslationProvider.notifier)
        .shown(lyrics);
    expect(shown.lines.map((line) => line.romanization), [
      'saranghae',
      'Privet',
    ]);
  });

  test('System Default keeps the device language script unromanized', () async {
    _mockDeviceLocale(const Locale('ja'));
    final container = containerFor(
      cache: _MemoryCache(),
      settings: _settings.copyWith(locale: 'system'),
    );
    final controller = container.read(lyricsTranslationProvider.notifier);
    const lyrics = ParsedLyrics(
      synced: true,
      wordSynced: false,
      lines: [
        LyricLine(time: Duration.zero, text: '사랑해'),
        LyricLine(time: Duration(seconds: 1), text: 'きみの'),
      ],
      plainText: '사랑해\nきみの',
    );
    expect(controller.shown(lyrics).lines.map((line) => line.romanization), [
      'saranghae',
      null,
    ]);
    TestWidgetsFlutterBinding.instance.platformDispatcher
      ..localeTestValue = const Locale('ko')
      ..localesTestValue = const [Locale('ko')];
    expect(controller.shown(lyrics).lines.map((line) => line.romanization), [
      null,
      'kimino',
    ]);
  });

  test('romanization off leaves lyrics as written', () async {
    final container = containerFor(
      cache: _MemoryCache(),
      settings: _settings.copyWith(lyricsRomanize: false),
    );
    final controller = container.read(lyricsTranslationProvider.notifier);
    const lyrics = ParsedLyrics(
      synced: true,
      wordSynced: false,
      lines: [LyricLine(time: Duration.zero, text: 'きみの')],
      plainText: 'きみの',
    );
    expect(controller.shown(lyrics).lines.single.romanization, isNull);
  });

  test(
    'offline romanization works for timed lines and preserves timing',
    () async {
      final container = containerFor(cache: _MemoryCache());
      const lyrics = ParsedLyrics(
        synced: true,
        wordSynced: true,
        lines: [
          LyricLine(
            time: Duration(seconds: 2),
            text: '사랑해',
            words: [
              LyricWord(
                time: Duration(seconds: 2),
                end: Duration(seconds: 4),
                text: '사랑',
              ),
              LyricWord(
                time: Duration(seconds: 4),
                end: Duration(seconds: 5),
                text: '해',
              ),
            ],
          ),
        ],
        plainText: '사랑해',
      );
      final line = container
          .read(lyricsTranslationProvider.notifier)
          .shown(lyrics)
          .lines
          .single;
      expect(line.romanization, 'saranghae');
      expect(line.romanizationWords.first.time, const Duration(seconds: 2));
      expect(line.time, const Duration(seconds: 2));
    },
  );

  test(
    'lock screen reads a saved translation and never starts a lookup',
    () async {
      final cache = _MemoryCache();
      await cache.write(
        _key(_lyrics),
        const LyricsTranslationResult(['Hola', 'Mundo']),
      );
      final container = containerFor(cache: cache);
      final controller = container.read(lyricsTranslationProvider.notifier);
      final sharing = container.read(lyricsTranslationSharingProvider);
      final known = await controller.saved(_lyrics);
      expect(known.lines.first.translation, 'Hola');
      expect(container.read(lyricsTranslationProvider).results, isEmpty);
      final unknown = ParsedLyrics(
        synced: true,
        wordSynced: false,
        lines: const [LyricLine(time: Duration.zero, text: 'Other')],
        plainText: 'Other',
      );
      expect(await controller.saved(unknown), same(unknown));
      expect(sharing.requestedSourceHash, isNull);
    },
  );

  test(
    'lock screen gets translations only while it shows that version',
    () async {
      final cache = _MemoryCache();
      final container = containerFor(
        cache: cache,
        settings: _settings.copyWith(
          lockScreenLyrics: true,
          lockScreenLyricsPreference: LockScreenLyricsPreference.translation,
        ),
      );
      final controller = container.read(lyricsTranslationProvider.notifier);
      final sub = container.listen(
        lockScreenLyricsTranslationsProvider,
        (_, _) {},
      );
      Future<String?> shown() async => (await fillLyricVersions(
        _lyrics,
        LockScreenLyricsPreference.translation,
      )).lines.first.translation;
      expect(await shown(), isNull);
      var refreshes = 0;
      void onVersionChange() => refreshes++;
      lyricVersionChanges.addListener(onVersionChange);
      addTearDown(() => lyricVersionChanges.removeListener(onVersionChange));
      final edited = ParsedLyrics(
        synced: true,
        wordSynced: false,
        lines: [
          _lyrics.lines[0].withTranslation('Hola'),
          _lyrics.lines[1].withTranslation('Mundo'),
          _lyrics.lines[2].withTranslation('Hola'),
        ],
        plainText: _lyrics.plainText,
      );
      await controller.saveManualTranslation(_lyrics, edited);
      await container.pump();
      expect(refreshes, greaterThan(0));
      expect(await shown(), 'Hola');
      container
          .read(settingsProvider.notifier)
          .setLockScreenLyricsPreference(LockScreenLyricsPreference.original);
      await container.pump();
      expect(await shown(), isNull);
      sub.close();
    },
  );

  test('display memoizes a merged translation for the same result', () async {
    final cache = _MemoryCache();
    await cache.write(
      _key(_lyrics),
      const LyricsTranslationResult(['Hola', 'Mundo']),
    );
    final container = containerFor(cache: cache);
    final controller = container.read(lyricsTranslationProvider.notifier);
    controller.display(_lyrics);
    await _until(
      () => container.read(lyricsTranslationProvider).results.isNotEmpty,
    );
    final first = controller.display(_lyrics);
    final second = controller.display(_lyrics);
    expect(identical(first, second), isTrue);
    expect(first.lines.first.translation, 'Hola');
  });
}

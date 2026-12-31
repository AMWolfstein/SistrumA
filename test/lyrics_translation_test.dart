import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/services/lyrics_translation.dart';
import 'package:mornye/services/lyrics_translation_alignment.dart';
import 'package:mornye/utils/lyric_supplement_tags.dart';
import 'package:mornye/utils/lyrics_parser.dart';

ParsedLyrics _lyrics(List<String> texts, {int offsetMs = 0}) => ParsedLyrics(
  synced: true,
  wordSynced: false,
  lines: [
    for (var i = 0; i < texts.length; i++)
      LyricLine(
        time: Duration(milliseconds: offsetMs + i * 1000),
        text: texts[i],
      ),
  ],
  plainText: texts.join('\n'),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('source', () {
    test('strips timing tags and skips instrumental lines', () {
      expect(
        translatableLyricText('<00:01.00>Hello <00:01.50>world '),
        'Hello world',
      );
      expect(translatableLyricText('[00:12.30]Hi'), 'Hi');
      for (final text in ['', '   ', '♪', '...', '(Instrumental)', '[Music]']) {
        expect(translatableLyricText(text), isEmpty, reason: text);
      }
    });

    test('sends a repeated line once and maps it back', () {
      final source = LyricsTranslationSource.of(
        _lyrics(['Chorus', '', 'Verse', 'Chorus', '♪']),
      );
      expect(source.texts, ['Chorus', 'Verse']);
      expect(source.lineSegments, [0, null, 1, 0, null]);
    });

    test('the hash ignores timing but follows the text', () {
      final a = LyricsTranslationSource.of(_lyrics(['One', 'Two']));
      final shifted = LyricsTranslationSource.of(
        _lyrics(['One', 'Two'], offsetMs: 500),
      );
      final other = LyricsTranslationSource.of(_lyrics(['One', 'Three']));
      expect(shifted.hash, a.hash);
      expect(other.hash, isNot(a.hash));
    });

    test('cache keys separate source and language', () {
      String key({String source = 'hash', String language = 'ja'}) =>
          lyricsTranslationCacheKey(sourceHash: source, language: language);
      final base = key();
      expect(key(), base);
      expect(key(language: 'ko'), isNot(base));
      expect(key(source: 'other'), isNot(base));
      expect(key(source: 'hash', language: 'ja'), base);
    });
  });

  group('merge', () {
    test('fills every line of a repeated text and keeps the original', () {
      final lyrics = _lyrics(['Chorus', 'Verse', 'Chorus']);
      final source = LyricsTranslationSource.of(lyrics);
      final merged = applyLyricsTranslation(lyrics, source, ['Coro', null]);
      expect(merged.lines.map((line) => line.translation), [
        'Coro',
        null,
        'Coro',
      ]);
      expect(merged.lines.map((line) => line.text), [
        'Chorus',
        'Verse',
        'Chorus',
      ]);
      expect(lyrics.lines.first.translation, isNull);
    });

    test(
      'a saved translation replaces a provider one only where it exists',
      () {
        final lyrics = ParsedLyrics(
          synced: true,
          wordSynced: false,
          lines: const [
            LyricLine(
              time: Duration.zero,
              text: 'A',
              translation: 'provider a',
            ),
            LyricLine(
              time: Duration(seconds: 1),
              text: 'B',
              translation: 'provider b',
            ),
          ],
          plainText: 'A\nB',
        );
        final source = LyricsTranslationSource.of(lyrics);
        final merged = applyLyricsTranslation(lyrics, source, [
          'saved a',
          null,
        ]);
        expect(merged.lines.map((line) => line.translation), [
          'saved a',
          'provider b',
        ]);
        expect(applyLyricsTranslation(lyrics, source, [null, null]), lyrics);
      },
    );

    test('a line returned as it was shows no translation', () {
      final lyrics = _lyrics(['Hello there', 'Hola amigo']);
      final source = LyricsTranslationSource.of(lyrics);
      final merged = applyLyricsTranslation(lyrics, source, [
        'hello, there!',
        'Hello friend',
      ]);
      expect(merged.lines.map((line) => line.translation), [
        null,
        'Hello friend',
      ]);
      final unchanged = applyLyricsTranslation(lyrics, source, [
        'Hello there',
        'Hola amigo',
      ]);
      expect(unchanged.lines.map((line) => line.translation), [null, null]);
    });

    test('romanizes only lines outside the Latin alphabet without one', () {
      final lyrics = ParsedLyrics(
        synced: true,
        wordSynced: false,
        lines: const [
          LyricLine(time: Duration.zero, text: '愛してる'),
          LyricLine(time: Duration(seconds: 1), text: 'Baby'),
          LyricLine(
            time: Duration(seconds: 2),
            text: '사랑해',
            romanization: 'saranghae',
          ),
          LyricLine(time: Duration(seconds: 3), text: '愛してる'),
        ],
        plainText: '',
      );
      final source = LyricsTranslationSource.of(lyrics);
      final merged = applyLyricsTranslation(
        lyrics,
        source,
        [null, null, 'I love you'],
        romanizations: ['aishiteru', 'beibii', 'salanghae'],
      );
      expect(merged.lines.map((line) => line.romanization), [
        'aishiteru',
        null,
        'saranghae',
        'aishiteru',
      ]);
      expect(merged.lines.map((line) => line.translation), [
        null,
        null,
        'I love you',
        null,
      ]);
    });
  });

  group('save to file', () {
    String encoded(String text) => base64.encode(utf8.encode(text));

    ParsedLyrics translated(ParsedLyrics lyrics, List<String?> translations) =>
        applyLyricsTranslation(
          lyrics,
          LyricsTranslationSource.of(lyrics),
          translations,
        );

    test('writes shown translations that the parser reads back', () {
      const raw =
          '[ti:Song]\n'
          '[00:01.00]Hola\n'
          '[00:02.50]<00:02.50>Mundo <00:03.00>bello\n'
          '[00:04.00]Hola';
      final lyrics = LyricsParser.parse(raw);
      final shown = translated(lyrics, ['Hello', 'Beautiful world']);
      expect(lyricsTranslationUnsaved(lyrics, shown), isTrue);

      final updated = lyricsWithTranslations(raw, shown)!;
      expect(updated, startsWith('[ti:Song]\n'));
      expect(updated, contains('[00:02.50]<00:02.50>Mundo <00:03.00>bello'));
      expect(updated, contains('[x-translated:1000:Hello]'));
      expect(updated, contains('[x-translated:2500:Beautiful world]'));
      expect(updated, contains('[x-translated:4000:Hello]'));

      final reread = LyricsParser.parse(updated);
      expect(reread.lines.map((line) => line.text), [
        'Hola',
        'Mundo bello',
        'Hola',
      ]);
      expect(reread.lines.map((line) => line.translation), [
        'Hello',
        'Beautiful world',
        'Hello',
      ]);
      // Saved once, the same translation offers nothing more to save.
      final shownAgain = translated(reread, ['Hello', 'Beautiful world']);
      expect(lyricsTranslationUnsaved(reread, shownAgain), isFalse);
      expect(lyricsWithTranslations(updated, shownAgain), isNull);
    });

    test('replaces an older translation in place and keeps the rest', () {
      // Base64 tags of earlier versions, written back readable.
      final raw =
          '[00:01.00]Bonjour\n'
          '[x-romaji:1000:${encoded('bonjour')}]\n'
          '[x-translation:1000:${encoded('Old')}]\n'
          '[00:02.00]Merci';
      final lyrics = LyricsParser.parse(raw);
      final updated = lyricsWithTranslations(
        raw,
        translated(lyrics, ['Hello', null]),
      )!;
      expect(
        updated,
        '[00:01.00]Bonjour\n'
        '[x-romanized:1000:bonjour]\n'
        '[x-translated:1000:Hello]\n'
        '[00:02.00]Merci',
      );
    });

    test('writes translated pronunciation with its word timing', () {
      const raw = '[00:01.00]こんにちは\n[00:02.00]Hello';
      final lyrics = LyricsParser.parse(raw);
      final source = LyricsTranslationSource.of(lyrics);
      final shown = applyLyricsTranslation(
        lyrics,
        source,
        ['Hi', null],
        romanizations: ['konnichiwa', null],
      );
      expect(lyricsTranslationUnsaved(lyrics, shown), isTrue);
      final updated = lyricsWithTranslations(raw, shown)!;
      expect(
        updated,
        '[00:01.00]こんにちは\n'
        '[x-romanized:1000:konnichiwa]\n'
        '[x-translated:1000:Hi]\n'
        '[00:02.00]Hello',
      );
      final reread = LyricsParser.parse(updated);
      expect(reread.lines.first.romanization, 'konnichiwa');
      expect(reread.lines.first.translation, 'Hi');

      // A new reading replaces the old one and its stale word timing.
      final timed = LyricLine(
        time: const Duration(seconds: 1),
        text: 'こんにちは',
        romanization: 'konnichi wa',
        romanizationWords: const [
          LyricWord(
            time: Duration(seconds: 1),
            end: Duration(milliseconds: 1400),
            text: 'konnichi ',
          ),
          LyricWord(
            time: Duration(milliseconds: 1400),
            end: Duration(milliseconds: 1800),
            text: 'wa',
          ),
        ],
      );
      final words = encodeLyricWordsTag(timed.romanizationWords);
      expect(words, '<00:01.00>konnichi <00:01.40>wa<00:01.80>');
      final withWords = lyricsWithTranslations(
        updated,
        ParsedLyrics(
          synced: true,
          wordSynced: false,
          lines: [timed],
          plainText: 'こんにちは',
        ),
      )!;
      expect(withWords, contains('[x-romanized-words:1000:$words]'));
      expect(withWords, contains('[x-romanized:1000:konnichi wa]'));
      expect(withWords, isNot(contains('konnichiwa')));
      final reworded = lyricsWithTranslations(
        withWords,
        ParsedLyrics(
          synced: true,
          wordSynced: false,
          lines: [
            const LyricLine(
              time: Duration(seconds: 1),
              text: 'こんにちは',
              romanization: 'konnichiwa',
            ),
          ],
          plainText: 'こんにちは',
        ),
      )!;
      expect(reworded, isNot(contains('x-romanized-words')));
    });

    test('keeps translation word timing through a save', () {
      const raw =
          '[offset:-500]\n'
          '[00:01.00]<00:01.00>Hola <00:01.50>mundo<00:02.00>\n'
          '[00:03.00]Otra';
      final lyrics = LyricsParser.parse(raw);
      final source = LyricsTranslationSource.of(lyrics);
      ParsedLyrics display(ParsedLyrics lyrics) => applyLyricsTranslation(
        lyrics,
        LyricsTranslationSource.of(lyrics),
        ['Hello world', 'Another'],
        alignments: [
          const [
            LyricsTranslationChunk('Hello ', 0),
            LyricsTranslationChunk('world', 1),
          ],
          const [],
        ],
      );
      expect(source.words.first, ['Hola', 'mundo']);
      final shown = display(lyrics);
      final timing = shown.lines.first.translationWords;
      expect(timing.map((word) => word.text), ['Hello ', 'world']);
      // The offset moved the line and its words to 1.5s.
      expect(timing.first.time, const Duration(milliseconds: 1500));
      expect(lyricsTranslationUnsaved(lyrics, shown), isTrue);

      final updated = lyricsWithTranslations(raw, shown)!;
      final words = encodeLyricWordsTag(timing);
      expect(updated, contains('[x-translated-words:1500:$words]'));
      final reread = LyricsParser.parse(updated);
      expect(encodeLyricWordsTag(reread.lines.first.translationWords), words);
      expect(reread.lines.last.translationWords, isEmpty);
      // Shown again over the saved file, nothing is left to save.
      expect(lyricsTranslationUnsaved(reread, display(reread)), isFalse);
      expect(lyricsWithTranslations(updated, display(reread)), isNull);

      // The file without the timing still needs it saved.
      final untimed = LyricsParser.parse(
        updated.replaceFirst(RegExp(r'\[x-translated-words:[^\]]*\]\n'), ''),
      );
      expect(untimed.lines.first.translation, 'Hello world');
      expect(lyricsTranslationUnsaved(untimed, display(untimed)), isTrue);

      // A new translation drops the timing written for the old one.
      final retranslated = lyricsWithTranslations(
        updated,
        ParsedLyrics(
          synced: true,
          wordSynced: true,
          lines: [reread.lines.first.withTranslation('Hi world')],
          plainText: 'Hola mundo',
        ),
      )!;
      expect(retranslated, isNot(contains('x-translated-words')));
      expect(retranslated, contains(':Hi world]'));
    });

    test('translates lyrics without timing line by line', () {
      const lyrics = ParsedLyrics(
        synced: false,
        wordSynced: false,
        lines: [],
        plainText: 'Hola\n\nMundo\nHola',
      );
      final source = LyricsTranslationSource.of(lyrics);
      expect(source.texts, ['Hola', 'Mundo']);
      final shown = translated(lyrics, ['Hello', 'World']);
      expect(shown.synced, isFalse);
      expect(shown.plainText, lyrics.plainText);
      expect(shown.lines.map((line) => line.text), ['Hola', 'Mundo', 'Hola']);
      expect(shown.lines.map((line) => line.translation), [
        'Hello',
        'World',
        'Hello',
      ]);
      expect(lyricsTranslationUnsaved(lyrics, shown), isTrue);
      // Song files keep plain lyrics as they are; a .mlrc file takes these.
      expect(lyricsWithTranslations(lyrics.plainText, shown), isNull);
    });

    test('leaves plain, TTML and untranslated lyrics alone', () {
      const synced = '[00:01.00]Hola';
      final lyrics = LyricsParser.parse(synced);
      final shown = translated(lyrics, ['Hello']);
      expect(lyricsWithTranslations('Hola', shown), isNull);
      expect(
        lyricsWithTranslations(
          '<tt xmlns="http://www.w3.org/ns/ttml"><body/></tt>',
          shown,
        ),
        isNull,
      );
      expect(lyricsWithTranslations(synced, lyrics), isNull);
      expect(lyricsTranslationUnsaved(lyrics, lyrics), isFalse);
    });

    test('removes a translation a hand edit cleared', () {
      final raw =
          '[00:01.00]Bonjour\n'
          '[x-translation:1000:${encoded('Hello')}]\n'
          '[00:02.00]Merci\n'
          '[x-translation:2000:${encoded('Thanks')}]';
      final lyrics = LyricsParser.parse(raw);
      expect(lyrics.lines.map((line) => line.translation), ['Hello', 'Thanks']);
      final edited = ParsedLyrics(
        synced: true,
        wordSynced: false,
        lines: [lyrics.lines.first.withTranslation(null), lyrics.lines.last],
        plainText: lyrics.plainText,
      );
      final updated = lyricsWithTranslations(
        raw,
        edited,
        clearMissingTranslations: true,
      )!;
      expect(updated, isNot(contains('Hello')));
      expect(updated, contains('[x-translated:2000:Thanks]'));
      final reread = LyricsParser.parse(updated);
      expect(reread.lines.map((line) => line.translation), [null, 'Thanks']);
    });

    test('keeps a saved translation a partial shown does not mention', () {
      final raw =
          '[00:01.00]Bonjour\n'
          '[x-translation:1000:${encoded('Hello')}]\n'
          '[00:02.00]Merci';
      final lyrics = LyricsParser.parse(raw);
      final partial = ParsedLyrics(
        synced: true,
        wordSynced: false,
        lines: [lyrics.lines.first.withTranslation(null)],
        plainText: lyrics.plainText,
      );
      expect(lyricsWithTranslations(raw, partial), isNull);
    });
  });

  group('manual translation', () {
    test('edits one line and keeps the rest, with their timing', () {
      final lyrics = _lyrics(['Hola', 'Mundo', 'Hola']);
      final source = LyricsTranslationSource.of(lyrics);
      expect(source.texts, ['Hola', 'Mundo']);
      final previous = LyricsTranslationResult(
        ['Hello', 'World'],
        alignments: [
          const [LyricsTranslationChunk('Hello', 0)],
          const [LyricsTranslationChunk('World', 0)],
        ],
      );
      final edited = ParsedLyrics(
        synced: true,
        wordSynced: false,
        lines: [
          lyrics.lines[0].withTranslation('Hi there'),
          lyrics.lines[1].withTranslation('World'),
          lyrics.lines[2].withTranslation('Hi there'),
        ],
        plainText: lyrics.plainText,
      );
      final result = manualLyricsTranslationResult(
        source: source,
        edited: edited,
        previous: previous,
      );
      expect(result.translations, ['Hi there', 'World']);
      // The edited line loses its word timing; the untouched one keeps it.
      expect(result.alignments, [
        isEmpty,
        [const LyricsTranslationChunk('World', 0)],
      ]);
    });

    test('adds a translation where there was none', () {
      final lyrics = _lyrics(['Hola', 'Mundo']);
      final source = LyricsTranslationSource.of(lyrics);
      final edited = ParsedLyrics(
        synced: true,
        wordSynced: false,
        lines: [lyrics.lines[0].withTranslation('Hello'), lyrics.lines[1]],
        plainText: lyrics.plainText,
      );
      final result = manualLyricsTranslationResult(
        source: source,
        edited: edited,
      );
      expect(result.translations, ['Hello', null]);
      expect(result.alignments, isEmpty);
    });

    test('clearing a line leaves it untranslated', () {
      final lyrics = _lyrics(['Hola', 'Mundo']);
      final source = LyricsTranslationSource.of(lyrics);
      final previous = const LyricsTranslationResult(['Hello', 'World']);
      final edited = ParsedLyrics(
        synced: true,
        wordSynced: false,
        lines: [
          lyrics.lines[0].withTranslation(null),
          lyrics.lines[1].withTranslation('World'),
        ],
        plainText: lyrics.plainText,
      );
      final result = manualLyricsTranslationResult(
        source: source,
        edited: edited,
        previous: previous,
      );
      expect(result.translations, [null, 'World']);
    });
  });

  group('source cache', () {
    test('cached source reuses the same instance', () {
      final lyrics = _lyrics(['One', 'Two']);
      final first = LyricsTranslationSource.cached(lyrics);
      expect(LyricsTranslationSource.cached(lyrics), same(first));
      expect(LyricsTranslationSource.of(lyrics).hash, first.hash);
    });
  });

  group('display and manual results', () {
    final timed = ParsedLyrics(
      synced: true,
      wordSynced: true,
      plainText: '君を',
      lines: const [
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

    test('source records word units for timed lines', () {
      final source = LyricsTranslationSource.of(timed);
      expect(source.words, [
        ['君', 'を'],
      ]);
    });

    test('apply times translation and pronunciation chunks on the line', () {
      final source = LyricsTranslationSource.of(timed);
      final shown = applyLyricsTranslation(
        timed,
        source,
        ['You'],
        romanizations: ['kimi o'],
        alignments: [
          const [LyricsTranslationChunk('You', 0)],
        ],
        romanizationAlignments: [
          const [
            LyricsTranslationChunk('kimi ', 0),
            LyricsTranslationChunk('o', 1),
          ],
        ],
      );
      final line = shown.lines.single;
      expect(line.translation, 'You');
      expect(line.romanization, 'kimi o');
      expect(line.translationWords.single.time, const Duration(seconds: 10));
      expect(line.romanizationWords.last.time, const Duration(seconds: 12));
    });

    test('result reports romanized lines and word timing', () {
      const result = LyricsTranslationResult(
        ['One', null, 'Three'],
        romanizations: ['Eins', null, null],
      );
      expect(result.romanized, isTrue);
      expect(const LyricsTranslationResult(['One']).romanized, isFalse);
      expect(
        const LyricsTranslationResult(
          ['One'],
          alignments: [
            [LyricsTranslationChunk('One', 0)],
          ],
        ).wordSynced,
        isTrue,
      );
    });

    test(
      'manual edit keeps previous romanization alignment for an unchanged line',
      () {
        final lyrics = _lyrics(['Hola']);
        final source = LyricsTranslationSource.of(lyrics);
        final previous = const LyricsTranslationResult(
          ['Hello'],
          romanizations: ['hola'],
          romanizationAlignments: [
            [LyricsTranslationChunk('hola', 0)],
          ],
        );
        final edited = ParsedLyrics(
          synced: true,
          wordSynced: false,
          lines: [lyrics.lines.single.withTranslation('Hello')],
          plainText: lyrics.plainText,
        );
        final result = manualLyricsTranslationResult(
          source: source,
          edited: edited,
          previous: previous,
        );
        expect(result.translations, ['Hello']);
        expect(result.romanizations, ['hola']);
        expect(result.romanizationAlignments.single, hasLength(1));
      },
    );

    test('manual edit drops alignment when its translation changes', () {
      final lyrics = _lyrics(['Hola']);
      final source = LyricsTranslationSource.of(lyrics);
      final previous = const LyricsTranslationResult(
        ['Hello'],
        alignments: [
          [LyricsTranslationChunk('Hello', 0)],
        ],
      );
      final edited = ParsedLyrics(
        synced: true,
        wordSynced: false,
        lines: [lyrics.lines.single.withTranslation('Hi')],
        plainText: lyrics.plainText,
      );
      final result = manualLyricsTranslationResult(
        source: source,
        edited: edited,
        previous: previous,
      );
      expect(result.translations, ['Hi']);
      expect(result.alignments, isEmpty);
    });

    test(
      'manual result keeps romanization when the translation is cleared',
      () {
        final lyrics = _lyrics(['Hola']);
        final source = LyricsTranslationSource.of(lyrics);
        final previous = const LyricsTranslationResult(
          ['Hello'],
          romanizations: ['hola'],
        );
        final edited = ParsedLyrics(
          synced: true,
          wordSynced: false,
          lines: [
            lyrics.lines.single.withTranslation(null, romanization: 'hola'),
          ],
          plainText: lyrics.plainText,
        );
        final result = manualLyricsTranslationResult(
          source: source,
          edited: edited,
          previous: previous,
        );
        expect(result.translations, [null]);
        expect(result.romanizations, ['hola']);
      },
    );

    test('clearing a translation removes its old word timing from the file', () {
      const raw =
          '[00:01.00]Hola\n'
          '[x-translated-words:1000:<00:01.00>Hello<00:01.50>\n]\n'
          '[x-translated:1000:Hello]';
      final lyrics = LyricsParser.parse(
        '[00:01.00]Hola\n[x-translation:1000:${base64.encode(utf8.encode('Hello'))}]',
      );
      final edited = ParsedLyrics(
        synced: true,
        wordSynced: false,
        lines: [lyrics.lines.single.withTranslation(null)],
        plainText: lyrics.plainText,
      );
      final updated = lyricsWithTranslations(
        '[00:01.00]Hola\n[x-translation:1000:${base64.encode(utf8.encode('Hello'))}]',
        edited,
        clearMissingTranslations: true,
      )!;
      expect(updated, isNot(contains('Hello')));
      expect(updated, isNot(contains('x-translated')));
      expect(raw, isNotEmpty);
    });

    test('alignment units stay stable and reject invalid chunk payloads', () {
      final units = lyricsTranslationUnits('君を 歌う');
      expect(units, ['君', 'を', '歌', 'う']);
      expect(readLyricsTranslationChunks([0, 'wrong'], 'Hello'), isNull);
      expect(readLyricsTranslationChunks(null, 'Hello'), isEmpty);
    });
  });

  group('cache', () {
    late Directory directory;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('lyrics_cache_test');
    });

    tearDown(() async {
      if (await directory.exists()) await directory.delete(recursive: true);
    });

    test('persists across instances and clears', () async {
      final cache = LyricsTranslationCache(directory: () async => directory);
      await cache.write('a', const LyricsTranslationResult(['Uno', null]));
      await cache.write(
        'ja',
        const LyricsTranslationResult(
          ['Love', 'Hi'],
          romanizations: ['ai', null],
        ),
      );
      final reopened = LyricsTranslationCache(directory: () async => directory);
      final plain = await reopened.read('a');
      expect(plain!.translations, ['Uno', null]);
      expect(plain.romanized, isFalse);
      final romanized = await reopened.read('ja');
      expect(romanized!.translations, ['Love', 'Hi']);
      expect(romanized.romanizations, ['ai', null]);
      expect(await reopened.read('b'), isNull);
      expect(await reopened.count(), 2);
      await reopened.clear();
      expect(
        await LyricsTranslationCache(directory: () async => directory).count(),
        0,
      );
    });

    test('evicts the least recently used entry', () async {
      final cache = LyricsTranslationCache(
        directory: () async => directory,
        maxEntries: 2,
      );
      await cache.write('a', const LyricsTranslationResult(['a']));
      await Future<void>.delayed(const Duration(milliseconds: 2));
      await cache.write('b', const LyricsTranslationResult(['b']));
      await Future<void>.delayed(const Duration(milliseconds: 2));
      await cache.read('a');
      await Future<void>.delayed(const Duration(milliseconds: 2));
      await cache.write('c', const LyricsTranslationResult(['c']));
      expect(await cache.read('b'), isNull);
      expect((await cache.read('a'))!.translations, ['a']);
      expect((await cache.read('c'))!.translations, ['c']);
    });

    test('a large cache is saved and read back whole', () async {
      // Enough songs and text for the save and the read to leave the main
      // isolate (16 songs, 64 KB).
      final line = 'translated line ' * 40;
      final cache = LyricsTranslationCache(directory: () async => directory);
      for (var song = 0; song < 24; song++) {
        await cache.write(
          'song$song',
          LyricsTranslationResult([for (var i = 0; i < 8; i++) '$song $line']),
        );
      }
      final file = File('${directory.path}/lyrics_translations.json');
      expect(await file.length(), greaterThan(64 * 1024));
      final reopened = LyricsTranslationCache(directory: () async => directory);
      expect(await reopened.count(), 24);
      expect((await reopened.read('song23'))!.translations.first, '23 $line');
      // A later save keeps what was read.
      await reopened.write('more', const LyricsTranslationResult(['x']));
      expect(
        await LyricsTranslationCache(directory: () async => directory).count(),
        25,
      );
    });

    test(
      'each cache version holds only entries the current code wrote',
      () async {
        await File('${directory.path}/lyrics_translations.json').writeAsString(
          jsonEncode({
            'version': 1,
            'entries': {
              'old-key': {
                't': ['Old translation'],
                'at': 1,
              },
            },
          }),
        );
        final cache = LyricsTranslationCache(directory: () async => directory);
        expect(await cache.count(), 0);
        expect(await cache.read('old-key'), isNull);
        await cache.write('new-key', const LyricsTranslationResult(['New']));
        expect(await cache.count(), 1);
        expect((await cache.read('new-key'))!.translations, ['New']);
      },
    );

    test('an unreadable file starts empty', () async {
      await File(
        '${directory.path}/lyrics_translations.json',
      ).writeAsString('{broken');
      final cache = LyricsTranslationCache(directory: () async => directory);
      expect(await cache.count(), 0);
      await cache.write('a', const LyricsTranslationResult(['a']));
      expect((await cache.read('a'))!.translations, ['a']);
    });
  });
}

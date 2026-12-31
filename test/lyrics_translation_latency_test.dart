import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/services/lyrics_romanization.dart';
import 'package:mornye/services/lyrics_translation.dart';
import 'package:mornye/services/lyrics_translation_alignment.dart';
import 'package:mornye/services/lyrics_translation_sharing.dart';
import 'package:mornye/services/romanization/text_romanizer.dart';
import 'package:mornye/utils/lyrics_parser.dart';

ParsedLyrics _timed({int offset = 0}) => ParsedLyrics(
  synced: true,
  wordSynced: true,
  lines: [
    LyricLine(
      time: Duration(seconds: offset),
      end: Duration(seconds: offset + 4),
      text: 'Hello world',
      words: [
        LyricWord(
          time: Duration(seconds: offset),
          end: Duration(seconds: offset + 2),
          text: 'Hello ',
        ),
        LyricWord(
          time: Duration(seconds: offset + 2),
          end: Duration(seconds: offset + 4),
          text: 'world',
        ),
      ],
    ),
  ],
  plainText: 'Hello world',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('compact alignment preserves timing and rejects invalid pairs', () {
    final compact = readLyricsTranslationChunks(
      [
        [0, 'Hello '],
        [1, 'world'],
      ],
      'Hello world',
      sourceCount: 2,
    )!;
    expect(compact.map((chunk) => chunk.toJson()), [
      {'text': 'Hello ', 'source': 0},
      {'text': 'world', 'source': 1},
    ]);
    for (final invalid in [
      [
        [0],
      ],
      [
        ['0', 'Hello world'],
      ],
      [
        [-1, 'Hello world'],
      ],
      [
        [2, 'Hello world'],
      ],
      [
        [1, 'Hello '],
        [0, 'world'],
      ],
      [
        [0, 'Different'],
      ],
    ]) {
      expect(
        readLyricsTranslationChunks(invalid, 'Hello world', sourceCount: 2),
        isNull,
      );
    }
  });

  test('manual edits keep timing of untouched lines and drop changed ones', () {
    final lyrics = _timed();
    final source = LyricsTranslationSource.of(lyrics);
    final previous = const LyricsTranslationResult(
      ['Hola mundo'],
      alignments: [
        [
          LyricsTranslationChunk('Hola ', 0),
          LyricsTranslationChunk('mundo', 1),
        ],
      ],
    );
    final untouched = manualLyricsTranslationResult(
      source: source,
      edited: ParsedLyrics(
        synced: true,
        wordSynced: true,
        lines: [lyrics.lines.single.withTranslation('Hola mundo')],
        plainText: lyrics.plainText,
      ),
      previous: previous,
    );
    expect(untouched.alignments.single, hasLength(2));
    final edited = ParsedLyrics(
      synced: true,
      wordSynced: true,
      lines: [lyrics.lines.single.withTranslation('Buenos días')],
      plainText: lyrics.plainText,
    );
    final changed = manualLyricsTranslationResult(
      source: source,
      edited: edited,
      previous: previous,
    );
    expect(changed.translations, ['Buenos días']);
    expect(changed.alignments, isEmpty);
  });

  test(
    'shared translation rejects mismatched alignment and deduplicates updates',
    () {
      final sharing = LyricsTranslationSharing();
      addTearDown(sharing.dispose);
      final hash = 'a' * 64;
      final update = SharedLyricsTranslation(
        sourceHash: hash,
        language: 'es',
        updatedMs: 10,
        result: const LyricsTranslationResult(
          ['Hola mundo'],
          alignments: [
            [
              LyricsTranslationChunk('Hola ', 0),
              LyricsTranslationChunk('mundo', 1),
            ],
          ],
        ),
      );
      expect(SharedLyricsTranslation.fromJson(update.toJson()), isNotNull);
      expect(
        SharedLyricsTranslation.fromJson({
          ...update.toJson(),
          'alignments': [
            [
              {'text': 'wrong', 'source': 0},
            ],
          ],
        }),
        isNull,
      );
      expect(sharing.receive(update), isTrue);
      expect(sharing.receive(update), isFalse);
    },
  );

  test(
    'cache round-trips timings and romanizations without timestamps',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'alignment-cache-',
      );
      addTearDown(() => directory.delete(recursive: true));
      const result = LyricsTranslationResult(
        ['Hola mundo'],
        romanizations: ['hola mundo'],
        alignments: [
          [
            LyricsTranslationChunk('Hola ', 0),
            LyricsTranslationChunk('mundo', 1),
          ],
        ],
        romanizationAlignments: [
          [
            LyricsTranslationChunk('hola ', 0),
            LyricsTranslationChunk('mundo', 1),
          ],
        ],
      );
      final cache = LyricsTranslationCache(directory: () async => directory);
      await cache.write('fixture', result);
      final restored = (await LyricsTranslationCache(
        directory: () async => directory,
      ).read('fixture'))!;
      expect(restored.alignments.single, hasLength(2));
      expect(restored.romanizationAlignments.single, hasLength(2));
      expect(restored.translations, ['Hola mundo']);
      expect(restored.romanizations, ['hola mundo']);
    },
  );

  test('projected alignment follows peer-local word timings', () {
    final peer = _timed(offset: 20);
    final source = LyricsTranslationSource.of(peer);
    final displayed = applyLyricsTranslation(
      peer,
      source,
      ['Hola mundo'],
      alignments: [
        const [
          LyricsTranslationChunk('Hola ', 0),
          LyricsTranslationChunk('mundo', 1),
        ],
      ],
    );
    final words = displayed.lines.single.translationWords;
    expect(words.map((word) => word.time.inSeconds), [20, 22]);
    expect(words.map((word) => word.text).join(), 'Hola mundo');
  });

  test('reader script drops only a translated romanization', () {
    const original = ParsedLyrics(
      synced: true,
      wordSynced: false,
      lines: [
        LyricLine(time: Duration.zero, text: '君の名前'),
        LyricLine(time: Duration(seconds: 1), text: 'きみ', romanization: 'kimi'),
      ],
      plainText: '君の名前\nきみ',
    );
    final translated = ParsedLyrics(
      synced: true,
      wordSynced: false,
      lines: [
        original.lines[0].withTranslation('your name', romanization: 'namaemu'),
        original.lines[1].withTranslation('you', romanization: 'kimi'),
      ],
      plainText: original.plainText,
    );
    final shown = lyricsWithoutReaderRomanization(
      original,
      translated,
      scriptsReadIn('ja'),
    );
    expect(shown.lines.map((line) => line.romanization), [null, 'kimi']);
    expect(shown.lines.map((line) => line.translation), ['your name', 'you']);
  });

  test('source deduplicates repeated lines and maps supplements back', () {
    const lyrics = ParsedLyrics(
      synced: true,
      wordSynced: false,
      lines: [
        LyricLine(time: Duration.zero, text: 'Hola'),
        LyricLine(time: Duration(seconds: 1), text: 'Mundo'),
        LyricLine(time: Duration(seconds: 2), text: 'Hola'),
      ],
      plainText: 'Hola\nMundo\nHola',
    );
    final source = LyricsTranslationSource.of(lyrics);
    expect(source.texts, ['Hola', 'Mundo']);
    final shown = applyLyricsTranslation(lyrics, source, ['Hello', 'World']);
    expect(shown.lines.map((line) => line.translation), [
      'Hello',
      'World',
      'Hello',
    ]);
    expect(shown.lines.first.text, 'Hola');
  });

  test(
    'timed lyrics translation ignores words that do not spell the source',
    () {
      final line = _timed().lines.single;
      final chunks = const [
        LyricsTranslationChunk('Hola ', 0),
        LyricsTranslationChunk('mundo', 1),
      ];
      expect(
        timedLyricsTranslation(line, ['Hello', 'world'], chunks),
        hasLength(2),
      );
      expect(timedLyricsTranslation(line, ['Other'], chunks), isEmpty);
      expect(
        timedLyricsTranslation(line, ['Hello', 'world'], const []),
        isEmpty,
      );
    },
  );

  test('saving and rereading a translation leaves nothing to save again', () {
    const raw = '[00:01.00]Hello world';
    final lyrics = LyricsParser.parse(raw);
    final shown = applyLyricsTranslation(
      lyrics,
      LyricsTranslationSource.of(lyrics),
      ['Hola mundo'],
    );
    expect(lyricsTranslationUnsaved(lyrics, shown), isTrue);
    final updated = lyricsWithTranslations(raw, shown)!;
    expect(updated, contains('[x-translated:1000:Hola mundo]'));
    final reread = LyricsParser.parse(updated);
    expect(reread.lines.single.translation, 'Hola mundo');
    expect(
      lyricsTranslationUnsaved(reread, translated(lyrics, 'Hola mundo')),
      isFalse,
    );
  });
}

ParsedLyrics translated(ParsedLyrics lyrics, String text) =>
    applyLyricsTranslation(lyrics, LyricsTranslationSource.of(lyrics), [text]);

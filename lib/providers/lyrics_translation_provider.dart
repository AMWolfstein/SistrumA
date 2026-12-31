import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/services/lyrics_romanization.dart';
import 'package:mornye/services/lyrics_translation.dart';
import 'package:mornye/services/lyrics_translation_languages.dart';
import 'package:mornye/services/lyrics_translation_sharing.dart';
import 'package:mornye/services/romanization/pinyin.dart';
import 'package:mornye/services/romanization/text_romanizer.dart';
import 'package:mornye/utils/lyrics_parser.dart';

final lyricsTranslationCacheProvider = Provider<LyricsTranslationCache>(
  (ref) => LyricsTranslationCache(),
);

final pinyinDataLoaderProvider = Provider<PinyinDataLoader>(
  (ref) => PinyinDataLoader.shared,
);

/// The chosen target language, else the app's language.
LyricsTranslationLanguage lyricsTranslationTargetFor(AppSettings settings) =>
    lyricsTranslationLanguageFor(settings.lyricsTranslationLanguage) ??
    lyricsTranslationLanguageForLocale(
      localeFromAppSetting(settings.locale) ??
          PlatformDispatcher.instance.locale,
    );

class LyricsTranslationState {
  const LyricsTranslationState({this.results = const {}});

  /// Translations read or written this session, by cache key.
  final Map<String, LyricsTranslationResult> results;
}

final lyricsTranslationProvider =
    NotifierProvider<LyricsTranslationController, LyricsTranslationState>(
      LyricsTranslationController.new,
    );

/// Owns translations of the playing lyrics: the persistent cache, linked
/// device results and the hand-written translation editor. Lyrics themselves
/// are never changed; [display] overlays a translation when one exists, and
/// [shown] adds the offline romanization.
class LyricsTranslationController extends Notifier<LyricsTranslationState> {
  final _lookedUp = <String>{};
  final _merged =
      Expando<(LyricsTranslationResult, ParsedLyrics, Set<LyricsScript>)>();
  late LyricsTranslationSharing _sharing;
  late PinyinDataLoader _pinyin;
  final _shown =
      Expando<(bool, bool, PinyinData?, Set<LyricsScript>, ParsedLyrics)>();
  bool _pinyinRequested = false;

  @override
  LyricsTranslationState build() {
    _pinyin = ref.watch(pinyinDataLoaderProvider);
    _sharing = ref.watch(lyricsTranslationSharingProvider);
    final incoming = _sharing.incoming.listen((update) {
      if (!ref.mounted) return;
      state = LyricsTranslationState(
        // The sharing store owns the bounded overlays. This entry only
        // invalidates views that watch results, without retaining every song.
        results: {...state.results, 'link:latest': update.result},
      );
    });
    ref.onDispose(incoming.cancel);
    ref.listen(
      settingsProvider.select(
        (settings) => (settings.lyricsTranslationLanguage, settings.locale),
      ),
      (_, _) {
        _sharing.clearReceived();
        _lookedUp.clear();
        if (ref.mounted) {
          state = LyricsTranslationState(results: state.results);
        }
      },
    );
    return const LyricsTranslationState();
  }

  String? _cacheKey(LyricsTranslationSource source, AppSettings settings) {
    if (source.isEmpty) return null;
    return lyricsTranslationCacheKey(
      sourceHash: source.hash,
      language: lyricsTranslationTargetFor(settings).code,
    );
  }

  /// [lyrics] with the saved or linked translation for the current target,
  /// when one exists. Looks the cache up once per song and reports back
  /// through the state.
  ParsedLyrics display(ParsedLyrics lyrics) {
    if (lyrics.isEmpty) return lyrics;
    final settings = ref.read(settingsProvider);
    final source = LyricsTranslationSource.cached(lyrics);
    if (source.isEmpty) return lyrics;
    _sharing.request(source.hash);
    final shared = _sharing.receivedFor(source.hash);
    if (shared != null) return _apply(lyrics, source, shared.result);
    final key = _cacheKey(source, settings);
    if (key == null) return lyrics;
    final result = state.results[key];
    if (result == null) {
      if (_lookedUp.add(key)) {
        scheduleMicrotask(() => _lookUp(key, lyrics, settings));
      }
      return lyrics;
    }
    return _apply(lyrics, source, result);
  }

  /// Looks up a saved translation for the lock screen without requesting one from linked devices.
  Future<ParsedLyrics> saved(ParsedLyrics lyrics) async {
    final source = LyricsTranslationSource.cached(lyrics);
    if (source.isEmpty) return lyrics;
    var result = _sharing.receivedFor(source.hash)?.result;
    if (result == null) {
      final key = _cacheKey(source, ref.read(settingsProvider));
      if (key == null) return lyrics;
      result =
          state.results[key] ??
          await ref.read(lyricsTranslationCacheProvider).read(key);
    }
    if (result == null || !ref.mounted) return lyrics;
    return _apply(lyrics, source, result);
  }

  /// [lyrics] as the player shows them: [display], with the offline
  /// romanization and the main line the settings choose. Saving uses
  /// [display]: offline romanization is worked out again, never saved.
  ParsedLyrics shown(ParsedLyrics lyrics) {
    final translated = display(lyrics);
    final settings = ref.read(settingsProvider);
    final romanize = settings.lyricsRomanize;
    final mainLine = settings.lyricsRomanizedMainLine;
    if (!romanize && !mainLine) return translated;
    final pinyin = _pinyin.data;
    final readers = lyricsReaderScriptsFor(settings);
    final memo = _shown[translated];
    if (memo != null &&
        memo.$1 == romanize &&
        memo.$2 == mainLine &&
        identical(memo.$3, pinyin) &&
        setEquals(memo.$4, readers)) {
      return memo.$5;
    }
    var result = translated;
    if (romanize) {
      if (pinyin == null &&
          lyricsNeedPinyin(translated, readerScripts: readers)) {
        _loadPinyin();
      }
      result = lyricsWithOfflineRomanization(
        result,
        pinyin: pinyin,
        readerScripts: readers,
      );
    }
    if (mainLine) result = lyricsWithRomanizedMainLines(result);
    _shown[translated] = (romanize, mainLine, pinyin, readers, result);
    return result;
  }

  /// Loads the Chinese readings, then has the views show them.
  void _loadPinyin() {
    if (_pinyinRequested) return;
    _pinyinRequested = true;
    unawaited(
      _pinyin.load().then((data) {
        if (data == null || !ref.mounted) return;
        state = LyricsTranslationState(results: {...state.results});
      }),
    );
  }

  /// [lyrics] with [result], timed word by word wherever [result] has the
  /// timing, and without a linked translation's romanization in the reader
  /// script. Romanization the original has of its own stays.
  ParsedLyrics _apply(
    ParsedLyrics lyrics,
    LyricsTranslationSource source,
    LyricsTranslationResult result,
  ) {
    final readers = lyricsReaderScriptsFor(ref.read(settingsProvider));
    final memo = _merged[lyrics];
    if (memo != null &&
        identical(memo.$1, result) &&
        setEquals(memo.$3, readers)) {
      return memo.$2;
    }
    final merged = lyricsWithoutReaderRomanization(
      lyrics,
      applyLyricsTranslation(
        lyrics,
        source,
        result.translations,
        romanizations: result.romanizations,
        alignments: result.alignments,
        romanizationAlignments: result.romanizationAlignments,
      ),
      readers,
    );
    _merged[lyrics] = (result, merged, readers);
    return merged;
  }

  void _publish(
    String sourceHash,
    String language,
    LyricsTranslationResult result,
  ) {
    _sharing.publish(
      SharedLyricsTranslation(
        sourceHash: sourceHash,
        language: language,
        result: result,
        updatedMs: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  Future<void> _lookUp(
    String key,
    ParsedLyrics lyrics,
    AppSettings settings,
  ) async {
    if (!ref.mounted) return;
    final cached = await ref.read(lyricsTranslationCacheProvider).read(key);
    if (!ref.mounted) return;
    final source = LyricsTranslationSource.cached(lyrics);
    // A peer can finish while the local disk lookup is still pending.
    if (_sharing.receivedFor(source.hash) != null) return;
    if (cached == null) return;
    state = LyricsTranslationState(results: {...state.results, key: cached});
    if (_cacheKey(source, ref.read(settingsProvider)) == key) {
      _publish(source.hash, lyricsTranslationTargetFor(settings).code, cached);
    }
  }

  /// Stores a hand-written or hand-edited translation of [original] in the
  /// cache and in memory, so the player shows it and shares it with linked
  /// devices. The file save itself is done by the caller through
  /// `PlayerMetadataController.saveShownLyrics`.
  Future<void> saveManualTranslation(
    ParsedLyrics original,
    ParsedLyrics edited,
  ) async {
    final source = LyricsTranslationSource.cached(original);
    if (source.isEmpty) return;
    final settings = ref.read(settingsProvider);
    final target = lyricsTranslationTargetFor(settings);
    final key = _cacheKey(source, settings);
    if (key == null) return;
    final cache = ref.read(lyricsTranslationCacheProvider);
    final previous = state.results[key] ?? await cache.read(key);
    final result = manualLyricsTranslationResult(
      source: source,
      edited: edited,
      previous: previous,
    );
    await cache.write(key, result);
    if (!ref.mounted) return;
    state = LyricsTranslationState(results: {...state.results, key: result});
    _publish(source.hash, target.code, result);
  }

  Future<int> cachedCount() => ref.read(lyricsTranslationCacheProvider).count();

  Future<void> clearCache() async {
    await ref.read(lyricsTranslationCacheProvider).clear();
    _sharing.clear();
    _lookedUp.clear();
    if (ref.mounted) state = const LyricsTranslationState();
  }
}

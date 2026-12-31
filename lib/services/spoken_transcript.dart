import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:html/parser.dart' as html;
import 'package:http/http.dart' as http;
import 'package:mornye/services/lyrics_sidecar.dart';
import 'package:mornye/services/lyrics_translation.dart';
import 'package:mornye/utils/lyrics_parser.dart';
import 'package:path_provider/path_provider.dart';

const maxTranscriptBytes = 8 * 1024 * 1024;
const _publisherBudget = Duration(seconds: 30);
const _publisherInactivityLimit = Duration(seconds: 15);

Future<T?> _beforeStop<T>(Future<void> stop, Future<T> action) {
  final result = Completer<T?>();
  action.then(
    (value) {
      if (!result.isCompleted) result.complete(value);
    },
    onError: (Object error, StackTrace stack) {
      if (!result.isCompleted) result.completeError(error, stack);
    },
  );
  stop.then((_) {
    if (!result.isCompleted) result.complete(null);
  });
  return result.future;
}

/// One shared deadline and cancellation signal for every publisher attempt,
/// body read, decode and cache write.
class _PublisherAttempt {
  _PublisherAttempt({Future<void>? cancelled}) {
    cancelled?.then(
      (_) => _stop(),
      onError: (Object _, StackTrace _) => _stop(),
    );
  }

  final Completer<void> stop = Completer<void>();
  final Set<void Function()> _stopListeners = {};
  Timer? _timer;
  void Function()? onStop;

  bool get stopped => stop.isCompleted;

  void start() {
    if (stopped || _timer != null) return;
    _timer = Timer(_publisherBudget, _stop);
  }

  void addStopListener(void Function() listener) {
    if (stopped) {
      listener();
    } else {
      _stopListeners.add(listener);
    }
  }

  void removeStopListener(void Function() listener) {
    _stopListeners.remove(listener);
  }

  void _stop() {
    if (stopped) return;
    stop.complete();
    for (final listener in _stopListeners.toList()) {
      listener();
    }
    _stopListeners.clear();
    onStop?.call();
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
  }

  Future<T?> beforeStop<T>(Future<T> action) =>
      _beforeStop(stop.future, action);
}

/// Per-feed header and body-inactivity cutoff. It stops only this attempt when
/// a feed stalls and also follows the parent load's shared deadline/disposal.
class _PublisherFeedAttempt {
  _PublisherFeedAttempt(_PublisherAttempt parent) : _parent = parent {
    parent.addStopListener(_stop);
  }

  final _PublisherAttempt _parent;
  final Completer<void> stop = Completer<void>();
  Timer? _timer;

  bool get stopped => stop.isCompleted;

  void resetTimeout() {
    _timer?.cancel();
    if (stopped) return;
    _timer = Timer(_publisherInactivityLimit, _stop);
  }

  void cancelTimeout() {
    _timer?.cancel();
    _timer = null;
  }

  void _stop() {
    cancelTimeout();
    if (!stop.isCompleted) stop.complete();
  }

  void dispose() {
    _parent.removeStopListener(_stop);
    cancelTimeout();
  }

  Future<T?> beforeStop<T>(Future<T> action) =>
      _beforeStop(stop.future, action);
}

void _cancelSubscription(StreamSubscription<List<int>>? subscription) {
  if (subscription == null) return;
  subscription.cancel().ignore();
}

void _discardResponse(http.StreamedResponse response) {
  response.stream
      .listen(null, onError: (Object _, StackTrace _) {})
      .cancel()
      .ignore();
}

Future<Uint8List?> _readTranscriptBody(
  http.StreamedResponse response,
  _PublisherFeedAttempt feed,
) {
  final bytes = BytesBuilder(copy: false);
  final result = Completer<Uint8List?>();
  StreamSubscription<List<int>>? subscription;
  feed.resetTimeout();
  subscription = response.stream.listen(
    (chunk) {
      if (result.isCompleted) return;
      if (bytes.length + chunk.length > maxTranscriptBytes) {
        feed.cancelTimeout();
        _cancelSubscription(subscription);
        result.completeError(const FormatException());
        return;
      }
      feed.resetTimeout();
      bytes.add(chunk);
    },
    onError: (Object error, StackTrace stack) {
      feed.cancelTimeout();
      if (!result.isCompleted) result.completeError(error, stack);
    },
    onDone: () {
      feed.cancelTimeout();
      if (!result.isCompleted) result.complete(bytes.takeBytes());
    },
    cancelOnError: true,
  );
  feed.stop.future.then((_) {
    if (result.isCompleted) return;
    feed.cancelTimeout();
    _cancelSubscription(subscription);
    result.complete(null);
  });
  return result.future;
}

final _cue = RegExp(
  r'^(?:(\d+):)?(\d{1,2}):(\d{2})[.,](\d{1,3})\s+-->\s+'
  r'(?:(\d+):)?(\d{1,2}):(\d{2})[.,](\d{1,3})(?:\s.*)?$',
);

Duration _clock(RegExpMatch match, int start) => Duration(
  hours: int.parse(match[start] ?? '0'),
  minutes: int.parse(match[start + 1]!),
  seconds: int.parse(match[start + 2]!),
  milliseconds: int.parse(match[start + 3]!.padRight(3, '0')),
);

ParsedLyrics timedTranscript(List<LyricLine> lines) =>
    ParsedLyrics(synced: true, wordSynced: false, lines: lines, plainText: '');

/// SRT, WebVTT, Podcast Index JSON and local LRC. Untimed publisher text
/// stays readable without inventing positions to seek to.
ParsedLyrics parseTranscript(String raw, {String type = ''}) {
  final text = raw
      .replaceFirst('\uFEFF', '')
      .replaceAll(RegExp(r'\r\n?'), '\n')
      .trim();
  if (text.isEmpty) return ParsedLyrics.empty;
  final lines = <LyricLine>[];
  void add(Duration start, Duration? end, String body) {
    if (body.trim().isEmpty ||
        start.isNegative ||
        (end != null && end <= start)) {
      return;
    }
    lines.add(LyricLine(time: start, end: end, text: body.trim()));
  }

  if (type.contains('json') || text.startsWith('{')) {
    final data = jsonDecode(text);
    if (data case {'segments': final List<Object?> segments}) {
      for (final entry in segments) {
        if (entry is! Map<String, dynamic>) continue;
        final start = entry['startTime'] ?? entry['start'];
        final end = entry['endTime'] ?? entry['end'];
        final body = entry['body'] ?? entry['text'];
        if (start is! num || body is! String) continue;
        add(
          Duration(milliseconds: (1000 * start).round()),
          end is num ? Duration(milliseconds: (1000 * end).round()) : null,
          body,
        );
      }
    }
  } else if (text.contains('-->') ||
      text.startsWith('WEBVTT') ||
      type.contains('vtt') ||
      type.contains('srt') ||
      type.contains('subrip')) {
    for (final block in text.split(RegExp(r'\n[ \t]*\n+'))) {
      final rows = block.trim().split('\n');
      if (rows.first.startsWith('NOTE') || rows.first == 'STYLE') continue;
      final index = rows.first.contains('-->') ? 0 : 1;
      if (rows.length <= index + 1) continue;
      final match = _cue.firstMatch(rows[index].trim());
      if (match == null) continue;
      final body = rows.skip(index + 1).join('\n');
      add(
        _clock(match, 1),
        _clock(match, 5),
        body.contains(RegExp('[<&]'))
            ? html.parseFragment(body).text ?? ''
            : body,
      );
    }
  } else if (type.contains('html')) {
    final document = html.parse(text);
    for (final element in document.querySelectorAll(
      'script,style,nav,header,footer',
    )) {
      element.remove();
    }
    final paragraphs = document.querySelectorAll('p');
    final body = paragraphs.isEmpty
        ? document.body?.text ?? ''
        : paragraphs.map((p) => p.text).join('\n');
    return lyricsWithPlainLines(
      ParsedLyrics(
        synced: false,
        wordSynced: false,
        lines: const [],
        plainText: body.trim(),
      ),
    );
  } else {
    if (text.startsWith('<') && !text.startsWith('<tt')) {
      return ParsedLyrics.empty;
    }
    final parsed = LyricsParser.parse(text);
    if (type == 'lrc' && !parsed.synced) return ParsedLyrics.empty;
    return lyricsWithPlainLines(parsed);
  }
  lines.sort((a, b) => a.time.compareTo(b.time));
  return timedTranscript(lines);
}

Future<ParsedLyrics> decodeTranscript(String text, String type) =>
    compute(_decode, (text, type));

ParsedLyrics _decode((String, String) input) =>
    parseTranscript(input.$1, type: input.$2);

/// A manual import wins over automatic discovery. Keep each episode or book
/// part independent of its file path.
class TranscriptStore {
  TranscriptStore({
    Future<Directory> Function()? root,
    http.Client Function()? clientFactory,
  }) : _root = root ?? getApplicationSupportDirectory,
       _clientFactory = clientFactory ?? http.Client.new;

  final Future<Directory> Function() _root;

  /// Creates the single-use client owned by one publisher load.
  final http.Client Function() _clientFactory;
  final _latestGeneration = <String, int>{};
  int _loadSequence = 0;
  int _publisherStageSequence = 0;
  static const selectedSuffix = 'selected';
  static const selectedProvider = 'mornye:spoken:selected';

  Future<File> file(String id, String suffix) async {
    final key = sha256.convert(utf8.encode(id));
    final dir = Directory('${(await _root()).path}/transcripts');
    await dir.create(recursive: true);
    return File('${dir.path}/$key.$suffix');
  }

  Future<void> save(
    String id,
    ParsedLyrics data, {
    String suffix = selectedSuffix,
  }) async {
    final target = await file(id, suffix);
    final tmp = File('${target.path}.tmp');
    final rows = [
      for (final line in data.lines)
        [
          line.time.inMilliseconds,
          line.end?.inMilliseconds,
          line.text,
          line.translation,
        ],
    ];
    await tmp.writeAsString(
      jsonEncode({'synced': data.synced, 'rows': rows}),
      flush: true,
    );
    await tmp.rename(target.path);
  }

  Future<ParsedLyrics?> read(String id, String suffix) async {
    final saved = await file(id, suffix);
    if (!await saved.exists()) return null;
    try {
      final json =
          jsonDecode(await saved.readAsString()) as Map<String, dynamic>;
      final lines = [
        for (final row in json['rows'] as List<Object?>)
          if (row case [
            final int start,
            final int? end,
            final String text,
            final String? translation,
          ])
            LyricLine(
              time: Duration(milliseconds: start),
              end: end == null ? null : Duration(milliseconds: end),
              text: text,
              translation: translation,
            ),
      ];
      if (lines.isEmpty) return null;
      return ParsedLyrics(
        synced: json['synced'] == true,
        provider: suffix == selectedSuffix ? selectedProvider : null,
        wordSynced: false,
        lines: lines,
        plainText: '',
      );
    } on Object {
      return null;
    }
  }

  Future<void> removeSelected(String id) async {
    final target = await file(id, selectedSuffix);
    if (await target.exists()) await target.delete();
  }

  @protected
  Future<ParsedLyrics> decodeTranscriptText(String text, String type) =>
      decodeTranscript(text, type);

  @protected
  Future<void> writePublisherCache(File staging, String contents) =>
      staging.writeAsString(contents, flush: true);

  void _discardStaging(File staging) {
    try {
      if (staging.existsSync()) staging.deleteSync();
    } on Object {
      // A stale or failed staging file cannot affect the published cache.
    }
  }

  Future<bool> _publishPublisherCache(
    String id,
    ParsedLyrics data,
    _PublisherAttempt attempt,
    int generation,
  ) async {
    bool valid() => !attempt.stopped && _latestGeneration[id] == generation;
    if (!valid()) return false;
    final target = await file(id, 'publisher');
    if (!valid()) return false;
    final staging = File(
      '${target.path}.$generation.${++_publisherStageSequence}.tmp',
    );
    final rows = [
      for (final line in data.lines)
        [
          line.time.inMilliseconds,
          line.end?.inMilliseconds,
          line.text,
          line.translation,
        ],
    ];
    final contents = jsonEncode({'synced': data.synced, 'rows': rows});
    try {
      final writing = writePublisherCache(staging, contents);
      final written = await attempt.beforeStop(writing.then((_) => true));
      if (written == null || !valid()) {
        if (written == null) {
          unawaited(
            writing.then(
              (_) => _discardStaging(staging),
              onError: (Object _, StackTrace _) => _discardStaging(staging),
            ),
          );
        }
        return false;
      }
      // The check above and this synchronous rename cannot interleave with a
      // deadline, cancellation or a newer load in the event loop.
      staging.renameSync(target.path);
      return true;
    } finally {
      _discardStaging(staging);
    }
  }

  /// Loads the selected import, local sidecar, cached or publisher transcript.
  /// [cancelled] stops the load and closes the client; a supplied [client] is
  /// single-use for this load and closed with it.
  Future<ParsedLyrics?> load(
    String id,
    String source, {
    Map<String, String> feeds = const {},
    http.Client? client,
    Future<void>? cancelled,
  }) async {
    final generation = ++_loadSequence;
    _latestGeneration[id] = generation;
    final attempt = _PublisherAttempt(cancelled: cancelled);
    http.Client? activeClient = client;
    var clientClosed = false;
    void closeClient() {
      final currentClient = activeClient;
      if (currentClient == null || clientClosed) return;
      clientClosed = true;
      currentClient.close();
    }

    bool current() => !attempt.stopped && _latestGeneration[id] == generation;
    try {
      if (!current()) return null;
      final selected = await read(id, selectedSuffix);
      if (!current()) return null;
      if (selected != null) return selected;
      for (final ext in ['srt', 'vtt', 'lrc']) {
        try {
          if (!current()) return null;
          final text = await LyricsSidecarStore(extension: ext).read(source);
          if (!current()) return null;
          if (text == null) continue;
          final decoded = await attempt.beforeStop(
            decodeTranscriptText(text, ext),
          );
          if (!current() || decoded == null) return null;
          if (!decoded.isEmpty) return decoded;
        } on Object {
          if (!current()) return null;
          // Another format or a publisher transcript may still be available.
        }
      }
      if (!current()) return null;
      final cached = await read(id, 'publisher');
      if (!current()) return null;
      if (cached != null) return cached;
      final candidates = feeds.entries.toList();
      int priority(MapEntry<String, String> entry) =>
          RegExp('vtt|srt|subrip|lrc|json').hasMatch(entry.value) ? 0 : 1;
      candidates.sort((a, b) => priority(a).compareTo(priority(b)));
      final requests = <(Uri, String)>[];
      for (final entry in candidates.take(5)) {
        final uri = Uri.tryParse(entry.key);
        if (uri == null ||
            !['https', 'http'].contains(uri.scheme) ||
            uri.host.isEmpty) {
          continue;
        }
        requests.add((uri, entry.value));
      }
      if (requests.isEmpty || !current()) return null;
      final publisherClient = activeClient ?? _clientFactory();
      activeClient = publisherClient;
      attempt.onStop = closeClient;
      attempt.start();
      for (final (uri, type) in requests) {
        if (!current()) return null;
        try {
          final feed = _PublisherFeedAttempt(attempt);
          Uint8List? bytes;
          try {
            feed.resetTimeout();
            final request = http.AbortableRequest(
              'GET',
              uri,
              abortTrigger: feed.stop.future,
            );
            final sending = publisherClient.send(request);
            unawaited(
              sending.then((response) {
                if (feed.stopped || attempt.stopped) {
                  _discardResponse(response);
                }
              }, onError: (Object _, StackTrace _) {}),
            );
            final response = await feed.beforeStop(sending);
            if (!current()) return null;
            if (response == null) continue;
            feed.cancelTimeout();
            if (response.statusCode != 200 ||
                (response.contentLength ?? 0) > maxTranscriptBytes) {
              _discardResponse(response);
              continue;
            }
            bytes = await _readTranscriptBody(response, feed);
          } finally {
            feed.dispose();
          }
          if (!current()) return null;
          if (bytes == null) continue;
          final decoded = await attempt.beforeStop(
            decodeTranscriptText(
              utf8.decode(bytes, allowMalformed: true),
              type,
            ),
          );
          if (!current() || decoded == null) return null;
          if (decoded.isEmpty) continue;
          final published = await _publishPublisherCache(
            id,
            decoded,
            attempt,
            generation,
          );
          if (!current() || !published) return null;
          return decoded;
        } on Exception {
          if (!current()) return null;
          continue;
        }
      }
      return null;
    } finally {
      attempt.onStop = null;
      attempt.dispose();
      closeClient();
      activeClient = null;
      if (_latestGeneration[id] == generation) {
        _latestGeneration.remove(id);
      }
    }
  }
}

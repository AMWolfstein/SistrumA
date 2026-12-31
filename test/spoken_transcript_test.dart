import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/providers/podcast_provider.dart';
import 'package:mornye/providers/transcript_provider.dart';
import 'package:mornye/services/lyrics_translation.dart';
import 'package:mornye/services/podcasts/podcast_repository.dart';
import 'package:mornye/services/spoken_transcript.dart';
import 'package:mornye/utils/lyrics_parser.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _vtt =
    'WEBVTT\n\ncue 1\n00:06.250 --> 00:09.000 align:start\n<i>The train</i> &amp; bus\narrived.';
const _srt = '1\r\n01:03:02,003 --> 01:03:05,077\r\nWelcome home';
const _oldVtt = 'WEBVTT\n\n00:01.000 --> 00:02.000\nOld subtitle';
const _newVtt = 'WEBVTT\n\n00:01.000 --> 00:02.000\nNew subtitle';

class _TestStore extends TranscriptStore {
  _TestStore({
    required this.root,
    super.clientFactory,
    this.decode,
    this.writeCache,
  }) : super(root: () async => root);

  final Directory root;
  final Future<ParsedLyrics> Function(String text, String type)? decode;
  final Future<void> Function(File staging, String contents)? writeCache;

  @override
  Future<File> file(String id, String suffix) async =>
      File('${root.path}/$id.$suffix');

  @override
  Future<ParsedLyrics?> read(String id, String suffix) async {
    final saved = File('${root.path}/$id.$suffix');
    if (!saved.existsSync()) return null;
    try {
      final json = jsonDecode(saved.readAsStringSync()) as Map<String, dynamic>;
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
        provider: suffix == TranscriptStore.selectedSuffix
            ? TranscriptStore.selectedProvider
            : null,
        wordSynced: false,
        lines: lines,
        plainText: '',
      );
    } on Object {
      return null;
    }
  }

  @override
  Future<ParsedLyrics> decodeTranscriptText(String text, String type) =>
      decode?.call(text, type) ??
      Future.value(parseTranscript(text, type: type));

  @override
  Future<void> writePublisherCache(File staging, String contents) {
    final custom = writeCache;
    if (custom != null) return custom(staging, contents);
    staging.writeAsStringSync(contents, flush: true);
    return Future.value();
  }
}

class _RecordingStore extends _TestStore {
  _RecordingStore({required super.root, super.clientFactory, super.writeCache});

  final loads = <Future<ParsedLyrics?>>[];

  @override
  Future<ParsedLyrics?> load(
    String id,
    String source, {
    Map<String, String> feeds = const {},
    http.Client? client,
    Future<void>? cancelled,
  }) {
    final future = super.load(
      id,
      source,
      feeds: feeds,
      client: client,
      cancelled: cancelled,
    );
    loads.add(future);
    return future;
  }
}

class _CloseStopsClient extends http.BaseClient {
  final _response = Completer<http.StreamedResponse>();
  int requests = 0;
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    requests++;
    return _response.future;
  }

  @override
  void close() {
    if (closed) return;
    closed = true;
    if (!_response.isCompleted) {
      _response.completeError(const SocketException('publisher client closed'));
    }
  }
}

PodcastEpisode _episode(String id, String feedUrl, {String? backupUrl}) =>
    PodcastEpisode(
      id: id,
      showId: 'show',
      guid: id,
      title: 'Episode',
      audioUrl: 'https://example.org/audio',
      transcripts: {feedUrl: 'text/vtt', ?backupUrl: 'text/vtt'},
    );

class _MemoryTranscriptStore extends TranscriptStore {
  final saved = <String, ParsedLyrics>{};

  @override
  Future<ParsedLyrics?> read(String id, String suffix) async =>
      saved['$id:$suffix'];

  @override
  Future<void> save(
    String id,
    ParsedLyrics data, {
    String suffix = TranscriptStore.selectedSuffix,
  }) async {
    saved['$id:$suffix'] = data;
  }
}

class _ScriptedClient extends http.BaseClient {
  _ScriptedClient(this.handler);

  final Future<http.StreamedResponse> Function(
    http.BaseRequest request,
    int index,
  )
  handler;
  final requested = <String>[];
  final aborted = <String>[];
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final index = requested.length;
    requested.add(request.url.path);
    if (request is http.Abortable) {
      final trigger = request.abortTrigger;
      if (trigger != null) {
        unawaited(trigger.then((_) => aborted.add(request.url.path)));
      }
    }
    return handler(request, index);
  }

  @override
  void close() => closed = true;
}

class _EpisodeRepository extends PodcastRepository {
  _EpisodeRepository(this.episode);

  final PodcastEpisode episode;

  @override
  Future<PodcastEpisode?> findEpisode(String episodeId) async =>
      episodeId == episode.id ? episode : null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  late Directory root;
  late TranscriptStore store;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('spoken_test_');
    store = TranscriptStore(root: () async => root);
  });
  tearDown(() => root.delete(recursive: true));

  test('SRT, WebVTT and LRC retain media times, tags and line breaks', () {
    final subtitle = parseTranscript('\uFEFF$_srt').lines.single;
    expect(
      subtitle.time,
      const Duration(hours: 1, minutes: 3, seconds: 2, milliseconds: 3),
    );
    expect(
      subtitle.end,
      const Duration(hours: 1, minutes: 3, seconds: 5, milliseconds: 77),
    );
    final caption = parseTranscript(_vtt).lines.single;
    expect(caption.text, 'The train & bus\narrived.');
    expect(caption.time.inMilliseconds, 6250);
    expect(caption.end?.inSeconds, 9);
    expect(
      parseTranscript(
        '[02:00.50]Title',
        type: 'lrc',
      ).lines.single.time.inMilliseconds,
      120500,
    );
    expect(parseTranscript('00:02.000 --> 00:01.000\nBad').lines, isEmpty);
    expect(parseTranscript('invalid', type: 'srt').isEmpty, isTrue);
  });

  test('publisher JSON and untimed text remain distinct', () {
    final transcript = parseTranscript(
      '{"segments":[{"startTime":1.5,"endTime":4,"body":"Hello"}]}',
    );
    expect(transcript.lines.single.time.inMilliseconds, 1500);
    expect(transcript.lines.single.end?.inSeconds, 4);
    final plain = parseTranscript('<p>One</p><p>Two</p>', type: 'text/html');
    expect(plain.synced, isFalse);
    expect(plain.lines.map((line) => line.text), ['One', 'Two']);
  });

  test(
    'matching sidecars, explicit imports and book parts stay separate',
    () async {
      final source = '${root.path}/chapter.m4b';
      await File('${root.path}/chapter.srt').writeAsString(_srt);
      final client = MockClient(
        (_) async => fail('Unexpected network request'),
      );
      var result = await store.load('one', source, client: client);
      expect(result?.lines.single.text, 'Welcome home');
      await store.save('one', parseTranscript(_vtt));
      result = await store.load('one', source, client: client);
      expect(result?.lines.single.time.inMilliseconds, 6250);
      expect(
        await store.load('two', '${root.path}/two.mp3', client: client),
        isNull,
      );
    },
  );

  test('books fetch no publisher URL and load their local subtitle', () async {
    final source = '${root.path}/book-part.m4b';
    await File('${root.path}/book-part.srt').writeAsString(_srt);
    var requests = 0;
    final client = MockClient((_) async {
      requests++;
      return http.Response('unexpected', 200);
    });
    final result = await store.load('book-part', source, client: client);
    expect(result?.lines.single.text, 'Welcome home');
    expect(requests, 0);
  });

  test('prefers timed feed entries and reads the cache offline', () async {
    const feeds = {
      'https://example.org/text': 'text/plain',
      'https://example.org/timed': 'text/vtt',
    };
    var requests = 0;
    final client = MockClient((request) async {
      requests++;
      expect(request.url.path, '/timed');
      return http.Response(_vtt, 200);
    });
    for (var i = 0; i < 2; i++) {
      final transcript = await store.load(
        'episode',
        'https://example.org/audio',
        feeds: feeds,
        client: client,
      );
      expect(transcript?.lines.single.time.inMilliseconds, 6250);
    }
    expect(requests, 1);
  });

  test(
    'publisher transcripts fall back after fetch failure and fail closed',
    () async {
      final requested = <String>[];
      final client = MockClient((request) async {
        requested.add(request.url.path);
        return request.url.path == '/broken'
            ? http.Response('missing', 404)
            : http.Response(_vtt, 200);
      });
      const feeds = {
        'https://example.org/broken': 'text/vtt',
        'https://example.org/timed': 'text/vtt',
      };
      final transcript = await store.load(
        'episode',
        'https://example.org/audio',
        feeds: feeds,
        client: client,
      );
      expect(transcript?.lines.single.text, 'The train & bus\narrived.');
      expect(requested, ['/broken', '/timed']);

      final cached = await store.load(
        'episode',
        'https://example.org/audio',
        feeds: feeds,
        client: MockClient((_) async => fail('cache should avoid network')),
      );
      expect(cached?.lines.single.time.inMilliseconds, 6250);

      final failed = await store.load(
        'empty',
        'https://example.org/audio',
        feeds: {'https://example.org/fail': 'text/vtt'},
        client: MockClient((_) async => throw const SocketException('offline')),
      );
      expect(failed, isNull);
    },
  );

  test(
    'publisher tries each feed in order after bad bodies and transport errors',
    () async {
      final requested = <String>[];
      final client = MockClient((request) async {
        requested.add(request.url.path);
        return switch (request.url.path) {
          '/error' => throw const SocketException('offline'),
          '/empty' => http.Response('', 200),
          '/unparsable' => http.Response('{not json', 200),
          '/oversize' => http.Response.bytes(
            Uint8List(maxTranscriptBytes + 1),
            200,
          ),
          _ => http.Response(_vtt, 200),
        };
      });
      final result = await store.load(
        'episode',
        'https://example.org/audio',
        feeds: {
          'https://example.org/error': 'text/vtt',
          'https://example.org/empty': 'text/vtt',
          'https://example.org/unparsable': 'application/json',
          'https://example.org/oversize': 'text/vtt',
          'https://example.org/healthy': 'text/vtt',
        },
        client: client,
      );
      expect(result?.lines.single.text, 'The train & bus\narrived.');
      expect(requested, [
        '/error',
        '/empty',
        '/unparsable',
        '/oversize',
        '/healthy',
      ]);
    },
  );

  test(
    'publisher falls back after a header stall and discards the late response',
    () {
      late Completer<http.StreamedResponse> pending;
      late StreamController<List<int>> lateBody;
      var lateCancelled = false;
      ParsedLyrics? result;
      var done = false;
      late _TestStore recordingStore;
      late _ScriptedClient client;
      fakeAsync((async) {
        pending = Completer<http.StreamedResponse>();
        lateBody = StreamController<List<int>>();
        lateBody.onCancel = () {
          lateCancelled = true;
        };
        recordingStore = _TestStore(root: root);
        client = _ScriptedClient((request, index) {
          if (index == 0) return pending.future;
          return Future.value(
            http.StreamedResponse(Stream.value(utf8.encode(_vtt)), 200),
          );
        });
        recordingStore
            .load(
              'header-stall',
              'https://example.org/audio',
              feeds: {
                'https://example.org/stalled': 'text/vtt',
                'https://example.org/healthy': 'text/vtt',
              },
              client: client,
            )
            .then((value) {
              result = value;
              done = true;
            });
        async.flushMicrotasks();
        expect(client.requested, ['/stalled']);
        async.elapse(const Duration(seconds: 14, milliseconds: 999));
        expect(done, isFalse);
        expect(client.requested, ['/stalled']);
        async.elapse(const Duration(milliseconds: 1));
        async.flushMicrotasks();
        expect(done, isTrue);
        expect(result?.lines.single.text, 'The train & bus\narrived.');
        expect(client.requested, ['/stalled', '/healthy']);
        expect(client.aborted, ['/stalled']);
        expect(client.closed, isTrue);
        expect(
          File('${root.path}/header-stall.publisher').existsSync(),
          isTrue,
        );
        pending.complete(http.StreamedResponse(lateBody.stream, 200));
        async.flushMicrotasks();
        expect(lateCancelled, isTrue);
        async.elapse(const Duration(seconds: 10));
        async.flushMicrotasks();
      });
      expect(done, isTrue);
      expect(result?.lines.single.text, 'The train & bus\narrived.');
      expect(
        File('${root.path}/header-stall.publisher').readAsStringSync(),
        contains('The train'),
      );
      expect(lateCancelled, isTrue);
      lateBody.close().ignore();
    },
  );

  test(
    'publisher falls back after a body stall and keeps the healthy cache',
    () {
      final stalledBody = StreamController<List<int>>();
      var stalledCancelled = false;
      stalledBody.onCancel = () {
        stalledCancelled = true;
      };
      ParsedLyrics? result;
      var done = false;
      late _TestStore recordingStore;
      late _ScriptedClient client;
      fakeAsync((async) {
        recordingStore = _TestStore(root: root);
        client = _ScriptedClient((request, index) {
          if (index == 0) {
            Timer(const Duration(seconds: 5), () {
              if (!stalledBody.isClosed) {
                stalledBody.add(utf8.encode('partial'));
              }
            });
            return Future.value(http.StreamedResponse(stalledBody.stream, 200));
          }
          return Future.value(
            http.StreamedResponse(Stream.value(utf8.encode(_vtt)), 200),
          );
        });
        recordingStore
            .load(
              'body-stall',
              'https://example.org/audio',
              feeds: {
                'https://example.org/stalled': 'text/vtt',
                'https://example.org/healthy': 'text/vtt',
              },
              client: client,
            )
            .then((value) {
              result = value;
              done = true;
            });
        async.flushMicrotasks();
        expect(client.requested, ['/stalled']);
        async.elapse(const Duration(seconds: 5));
        async.flushMicrotasks();
        expect(stalledCancelled, isFalse);
        async.elapse(const Duration(seconds: 10));
        expect(done, isFalse);
        expect(client.requested, ['/stalled']);
        async.elapse(const Duration(seconds: 4, milliseconds: 999));
        expect(done, isFalse);
        async.elapse(const Duration(milliseconds: 1));
        async.flushMicrotasks();
        expect(done, isTrue);
        expect(result?.lines.single.text, 'The train & bus\narrived.');
        expect(client.requested, ['/stalled', '/healthy']);
        expect(client.aborted, ['/stalled']);
        expect(client.closed, isTrue);
        expect(File('${root.path}/body-stall.publisher').existsSync(), isTrue);
      });
      expect(done, isTrue);
      expect(result?.lines.single.text, 'The train & bus\narrived.');
      final cache = File(
        '${root.path}/body-stall.publisher',
      ).readAsStringSync();
      expect(cache, contains('The train'));
      expect(cache, isNot(contains('partial')));
      expect(stalledCancelled, isTrue);
      stalledBody.close().ignore();
    },
  );

  test('publisher gives up across hanging feeds at the 30 second deadline', () {
    ParsedLyrics? result;
    var done = false;
    final cancelled = <String>[];
    final bodies = <StreamController<List<int>>>[];
    late _MemoryTranscriptStore memory;
    late _ScriptedClient client;
    fakeAsync((async) {
      memory = _MemoryTranscriptStore();
      client = _ScriptedClient((request, index) {
        final body = StreamController<List<int>>();
        bodies.add(body);
        body.onCancel = () => cancelled.add(request.url.path);
        return Future.value(http.StreamedResponse(body.stream, 200));
      });
      memory
          .load(
            'episode',
            'https://example.org/audio',
            feeds: {
              'https://example.org/one': 'text/vtt',
              'https://example.org/two': 'text/vtt',
              'https://example.org/three': 'text/vtt',
            },
            client: client,
          )
          .then((value) {
            result = value;
            done = true;
          });
      async.flushMicrotasks();
      async.elapse(const Duration(seconds: 29, milliseconds: 999));
      expect(done, isFalse);
      async.elapse(const Duration(milliseconds: 1));
      async.flushMicrotasks();
    });
    expect(done, isTrue);
    expect(result, isNull);
    expect(client.requested, ['/one', '/two']);
    expect(client.aborted, ['/one', '/two']);
    expect(cancelled, ['/one', '/two']);
    expect(memory.saved, isEmpty);
    for (final body in bodies) {
      body.close().ignore();
    }
  });

  test('publisher deadline spans slow failures before a hanging feed', () {
    ParsedLyrics? result;
    var done = false;
    late _MemoryTranscriptStore memory;
    late _ScriptedClient client;
    fakeAsync((async) {
      memory = _MemoryTranscriptStore();
      client = _ScriptedClient((request, index) async {
        if (index < 2) {
          await Future<void>.delayed(const Duration(seconds: 10));
          return http.StreamedResponse(const Stream<List<int>>.empty(), 500);
        }
        return Completer<http.StreamedResponse>().future;
      });
      memory
          .load(
            'episode',
            'https://example.org/audio',
            feeds: {
              'https://example.org/one': 'text/vtt',
              'https://example.org/two': 'text/vtt',
              'https://example.org/three': 'text/vtt',
            },
            client: client,
          )
          .then((value) {
            result = value;
            done = true;
          });
      async.flushMicrotasks();
      async.elapse(const Duration(seconds: 20));
      async.flushMicrotasks();
      expect(client.requested, ['/one', '/two', '/three']);
      expect(done, isFalse);
      async.elapse(const Duration(seconds: 9, milliseconds: 999));
      expect(done, isFalse);
      async.elapse(const Duration(milliseconds: 1));
      async.flushMicrotasks();
    });
    expect(done, isTrue);
    expect(result, isNull);
    expect(client.requested, ['/one', '/two', '/three']);
    expect(client.aborted.last, '/three');
    expect(memory.saved, isEmpty);
  });

  test('publisher body trickling past the budget times out without cache', () {
    ParsedLyrics? result;
    var done = false;
    var cancelled = false;
    late _MemoryTranscriptStore memory;
    late _ScriptedClient client;
    late StreamController<List<int>> body;
    fakeAsync((async) {
      memory = _MemoryTranscriptStore();
      client = _ScriptedClient((request, index) {
        body = StreamController<List<int>>();
        Timer? ticker;
        body.onListen = () {
          ticker = Timer.periodic(const Duration(seconds: 5), (_) {
            if (!body.isClosed) body.add(utf8.encode('x'));
          });
        };
        body.onCancel = () {
          cancelled = true;
          ticker?.cancel();
        };
        return Future.value(http.StreamedResponse(body.stream, 200));
      });
      memory
          .load(
            'episode',
            'https://example.org/audio',
            feeds: {'https://example.org/timed': 'text/vtt'},
            client: client,
          )
          .then((value) {
            result = value;
            done = true;
          });
      async.flushMicrotasks();
      async.elapse(const Duration(seconds: 29, milliseconds: 999));
      expect(done, isFalse);
      async.elapse(const Duration(milliseconds: 1));
      async.flushMicrotasks();
      expect(done, isTrue);
      expect(result, isNull);
      expect(cancelled, isTrue);
      expect(client.aborted, ['/timed']);
      async.elapse(const Duration(seconds: 10));
      async.flushMicrotasks();
    });
    expect(done, isTrue);
    expect(result, isNull);
    expect(memory.saved, isEmpty);
    expect(cancelled, isTrue);
    body.close().ignore();
  });

  test('publisher response arriving after the deadline is discarded', () {
    ParsedLyrics? result;
    var done = false;
    late Completer<http.StreamedResponse> pending;
    late StreamController<List<int>> lateBody;
    var lateCancelled = false;
    late _TestStore recordingStore;
    late _ScriptedClient client;
    late StreamController<List<int>> slowBody;
    fakeAsync((async) {
      pending = Completer<http.StreamedResponse>();
      lateBody = StreamController<List<int>>();
      lateBody.onCancel = () {
        lateCancelled = true;
      };
      slowBody = StreamController<List<int>>();
      recordingStore = _TestStore(root: root);
      client = _ScriptedClient((request, index) {
        if (index == 0) {
          for (final seconds in [5, 10, 15, 20, 25]) {
            Timer(Duration(seconds: seconds), () {
              if (!slowBody.isClosed) slowBody.add(utf8.encode('\n'));
            });
          }
          Timer(const Duration(seconds: 29), () {
            if (!slowBody.isClosed) slowBody.close();
          });
          return Future.value(http.StreamedResponse(slowBody.stream, 200));
        }
        return pending.future;
      });
      recordingStore
          .load(
            'late-deadline',
            'https://example.org/audio',
            feeds: {
              'https://example.org/one': 'text/vtt',
              'https://example.org/late': 'text/vtt',
            },
            client: client,
          )
          .then((value) {
            result = value;
            done = true;
          });
      async.flushMicrotasks();
      expect(client.requested, ['/one']);
      async.elapse(const Duration(seconds: 29));
      async.flushMicrotasks();
      expect(client.requested, ['/one', '/late']);
      expect(done, isFalse);
      async.elapse(const Duration(milliseconds: 999));
      expect(done, isFalse);
      async.elapse(const Duration(milliseconds: 1));
      async.flushMicrotasks();
      expect(done, isTrue);
      expect(result, isNull);
      expect(client.aborted, ['/late']);
      expect(client.closed, isTrue);
      pending.complete(http.StreamedResponse(lateBody.stream, 200));
      async.flushMicrotasks();
      expect(lateCancelled, isTrue);
      async.elapse(const Duration(seconds: 10));
      async.flushMicrotasks();
    });
    expect(done, isTrue);
    expect(result, isNull);
    expect(lateCancelled, isTrue);
    expect(File('${root.path}/late-deadline.publisher').existsSync(), isFalse);
    lateBody.close().ignore();
  });

  test('provider closes a pending publisher client at the deadline', () {
    final client = _CloseStopsClient();
    late _RecordingStore store;
    ParsedLyrics? providerValue;
    var providerDone = false;
    fakeAsync((async) {
      store = _RecordingStore(root: root, clientFactory: () => client);
      final episode = _episode(
        'deadline-episode',
        'https://example.org/one',
        backupUrl: 'https://example.org/two',
      );
      final container = ProviderContainer(
        overrides: [
          transcriptStoreProvider.overrideWithValue(store),
          podcastRepositoryProvider.overrideWithValue(
            _EpisodeRepository(episode),
          ),
        ],
      );
      final item = (id: episode.id, source: episode.audioUrl, episode: true);
      final subscription = container.listen(
        transcriptProvider(item),
        (_, _) {},
      );
      unawaited(
        container.read(transcriptProvider(item).future).then((value) {
          providerValue = value;
          providerDone = true;
        }),
      );
      async.flushMicrotasks();
      expect(store.loads, hasLength(1));
      expect(client.requests, 1);
      expect(client.closed, isFalse);
      async.elapse(const Duration(seconds: 14, milliseconds: 999));
      expect(providerDone, isFalse);
      expect(client.requests, 1);
      expect(client.closed, isFalse);
      async.elapse(const Duration(milliseconds: 1));
      async.flushMicrotasks();
      expect(providerDone, isFalse);
      expect(client.requests, 2);
      expect(client.closed, isFalse);
      expect(container.read(transcriptProvider(item)).isLoading, isTrue);
      async.elapse(const Duration(seconds: 14, milliseconds: 999));
      expect(providerDone, isFalse);
      expect(client.closed, isFalse);
      expect(container.read(transcriptProvider(item)).isLoading, isTrue);
      async.elapse(const Duration(milliseconds: 1));
      async.flushMicrotasks();
      expect(providerDone, isTrue);
      expect(providerValue, isNull);
      expect(client.closed, isTrue);
      expect(container.read(transcriptProvider(item)).hasValue, isTrue);
      expect(container.read(transcriptProvider(item)).value, isNull);
      expect(
        File('${root.path}/${episode.id}.publisher').existsSync(),
        isFalse,
      );
      subscription.close();
      container.dispose();
    });
  });

  test('disposing the provider closes its pending publisher client', () {
    final client = _CloseStopsClient();
    late _RecordingStore store;
    ParsedLyrics? result;
    var done = false;
    fakeAsync((async) {
      store = _RecordingStore(root: root, clientFactory: () => client);
      final episode = _episode('disposed-episode', 'https://example.org/timed');
      final container = ProviderContainer(
        overrides: [
          transcriptStoreProvider.overrideWithValue(store),
          podcastRepositoryProvider.overrideWithValue(
            _EpisodeRepository(episode),
          ),
        ],
      );
      final item = (id: episode.id, source: episode.audioUrl, episode: true);
      final subscription = container.listen(
        transcriptProvider(item),
        (_, _) {},
      );
      async.flushMicrotasks();
      expect(store.loads, hasLength(1));
      unawaited(
        store.loads.single.then((value) {
          result = value;
          done = true;
        }),
      );
      expect(client.requests, 1);
      expect(client.closed, isFalse);
      subscription.close();
      async.elapse(Duration.zero);
      async.flushMicrotasks();
      expect(done, isTrue);
      expect(result, isNull);
      expect(client.closed, isTrue);
      expect(
        File('${root.path}/${episode.id}.publisher').existsSync(),
        isFalse,
      );
      container.dispose();
    });
  });

  test(
    'reopening an episode discards its pending cache write and keeps the newer cache',
    () {
      final oldWriteGate = Completer<void>();
      final clients = [
        _ScriptedClient(
          (request, index) => Future.value(
            http.StreamedResponse(Stream.value(utf8.encode(_oldVtt)), 200),
          ),
        ),
        _ScriptedClient(
          (request, index) => Future.value(
            http.StreamedResponse(Stream.value(utf8.encode(_newVtt)), 200),
          ),
        ),
      ];
      var clientIndex = 0;
      var cacheWrites = 0;
      File? oldStaging;
      late _RecordingStore store;
      ParsedLyrics? oldResult;
      var oldDone = false;
      fakeAsync((async) {
        store = _RecordingStore(
          root: root,
          clientFactory: () => clients[clientIndex++],
          writeCache: (staging, contents) {
            cacheWrites++;
            if (cacheWrites == 1) {
              oldStaging = staging;
              return oldWriteGate.future.then((_) {
                staging.writeAsStringSync(contents, flush: true);
              });
            }
            staging.writeAsStringSync(contents, flush: true);
            return Future.value();
          },
        );
        final episode = _episode(
          'reopened-episode',
          'https://example.org/timed',
        );
        final item = (id: episode.id, source: episode.audioUrl, episode: true);
        final oldContainer = ProviderContainer(
          overrides: [
            transcriptStoreProvider.overrideWithValue(store),
            podcastRepositoryProvider.overrideWithValue(
              _EpisodeRepository(episode),
            ),
          ],
        );
        final oldSubscription = oldContainer.listen(
          transcriptProvider(item),
          (_, _) {},
        );
        async.flushMicrotasks();
        expect(store.loads, hasLength(1));
        unawaited(
          store.loads.first.then((value) {
            oldResult = value;
            oldDone = true;
          }),
        );
        expect(clients[0].requested, ['/timed']);
        expect(cacheWrites, 1);
        expect(oldDone, isFalse);
        oldSubscription.close();
        async.elapse(Duration.zero);
        async.flushMicrotasks();
        expect(oldDone, isTrue);
        expect(oldResult, isNull);
        expect(clients[0].closed, isTrue);
        oldContainer.dispose();

        final newContainer = ProviderContainer(
          overrides: [
            transcriptStoreProvider.overrideWithValue(store),
            podcastRepositoryProvider.overrideWithValue(
              _EpisodeRepository(episode),
            ),
          ],
        );
        final newSubscription = newContainer.listen(
          transcriptProvider(item),
          (_, _) {},
        );
        async.flushMicrotasks();
        expect(store.loads, hasLength(2));
        expect(clients[1].requested, ['/timed']);
        expect(clients[1].closed, isTrue);
        expect(
          newContainer.read(transcriptProvider(item)).value?.lines.single.text,
          'New subtitle',
        );

        oldWriteGate.complete();
        async.flushMicrotasks();
        expect(oldStaging, isNotNull);
        expect(oldStaging!.existsSync(), isFalse);
        final cachedFile = File('${root.path}/${episode.id}.publisher');
        expect(cachedFile.existsSync(), isTrue);
        final contents = cachedFile.readAsStringSync();
        expect(contents, contains('New subtitle'));
        expect(contents, isNot(contains('Old subtitle')));
        expect(
          newContainer.read(transcriptProvider(item)).value?.lines.single.text,
          'New subtitle',
        );
        expect(oldResult, isNull);
        expect(
          root.listSync().whereType<File>().where(
            (file) => file.path.endsWith('.tmp'),
          ),
          isEmpty,
        );
        newSubscription.close();
        newContainer.dispose();
      });
    },
  );

  test('publisher decode is bounded by the same deadline and discarded', () {
    final decodeGate = Completer<ParsedLyrics>();
    var decodeStarted = false;
    ParsedLyrics? result;
    var done = false;
    late _TestStore store;
    late _ScriptedClient client;
    late StreamController<List<int>> body;
    fakeAsync((async) {
      store = _TestStore(
        root: root,
        decode: (text, type) {
          decodeStarted = true;
          return decodeGate.future;
        },
      );
      client = _ScriptedClient((request, index) {
        body = StreamController<List<int>>();
        Timer(const Duration(seconds: 10), () {
          if (!body.isClosed) body.add(utf8.encode('\n'));
        });
        Timer(const Duration(seconds: 20), () {
          if (!body.isClosed) body.add(utf8.encode('\n'));
        });
        Timer(const Duration(seconds: 29), () {
          if (!body.isClosed) {
            body.add(utf8.encode(_vtt));
            body.close();
          }
        });
        return Future.value(http.StreamedResponse(body.stream, 200));
      });
      store
          .load(
            'late-decode',
            'https://example.org/audio',
            feeds: {'https://example.org/timed': 'text/vtt'},
            client: client,
          )
          .then((value) {
            result = value;
            done = true;
          });
      async.flushMicrotasks();
      async.elapse(const Duration(seconds: 29));
      async.flushMicrotasks();
      expect(decodeStarted, isTrue);
      expect(done, isFalse);
      async.elapse(const Duration(seconds: 1));
      async.flushMicrotasks();
      expect(done, isTrue);
      expect(result, isNull);
      expect(client.closed, isTrue);
      decodeGate.complete(parseTranscript(_vtt));
      async.flushMicrotasks();
      async.elapse(const Duration(seconds: 5));
      async.flushMicrotasks();
    });
    expect(done, isTrue);
    expect(result, isNull);
    expect(File('${root.path}/late-decode.publisher').existsSync(), isFalse);
    expect(decodeStarted, isTrue);
    if (!body.isClosed) body.close().ignore();
  });

  test('publisher cache write is bounded and its staging is discarded', () {
    final writeGate = Completer<void>();
    File? stagingFile;
    ParsedLyrics? result;
    var done = false;
    late _TestStore store;
    late _ScriptedClient client;
    fakeAsync((async) {
      store = _TestStore(
        root: root,
        writeCache: (staging, contents) {
          stagingFile = staging;
          return writeGate.future.then((_) {
            staging.writeAsStringSync(contents, flush: true);
          });
        },
      );
      client = _ScriptedClient(
        (request, index) => Future.value(
          http.StreamedResponse(Stream.value(utf8.encode(_vtt)), 200),
        ),
      );
      store
          .load(
            'late-cache',
            'https://example.org/audio',
            feeds: {'https://example.org/timed': 'text/vtt'},
            client: client,
          )
          .then((value) {
            result = value;
            done = true;
          });
      async.flushMicrotasks();
      expect(stagingFile, isNotNull);
      expect(done, isFalse);
      expect(File('${root.path}/late-cache.publisher').existsSync(), isFalse);
      async.elapse(const Duration(seconds: 29, milliseconds: 999));
      expect(done, isFalse);
      async.elapse(const Duration(milliseconds: 1));
      async.flushMicrotasks();
      expect(done, isTrue);
      expect(result, isNull);
      expect(client.closed, isTrue);
      expect(stagingFile!.existsSync(), isFalse);
      expect(File('${root.path}/late-cache.publisher').existsSync(), isFalse);
      writeGate.complete();
      async.flushMicrotasks();
      expect(stagingFile!.existsSync(), isFalse);
      expect(File('${root.path}/late-cache.publisher').existsSync(), isFalse);
      async.elapse(const Duration(seconds: 5));
      async.flushMicrotasks();
    });
    expect(result, isNull);
    expect(File('${root.path}/late-cache.publisher').existsSync(), isFalse);
    expect(stagingFile!.existsSync(), isFalse);
    expect(
      root.listSync().whereType<File>().where(
        (file) => file.path.endsWith('.tmp'),
      ),
      isEmpty,
    );
  });

  test('publisher timeout ignores a failing async body cancel', () {
    final errors = <Object>[];
    runZonedGuarded(() {
      fakeAsync((async) {
        ParsedLyrics? result;
        var done = false;
        var cancelCalled = false;
        late StreamController<List<int>> body;
        final store = _TestStore(root: root);
        final client = _ScriptedClient((request, index) {
          body = StreamController<List<int>>(
            onCancel: () async {
              cancelCalled = true;
              throw StateError('cancel failed');
            },
          );
          return Future.value(http.StreamedResponse(body.stream, 200));
        });
        store
            .load(
              'cancel-timeout',
              'https://example.org/audio',
              feeds: {'https://example.org/timed': 'text/vtt'},
              client: client,
            )
            .then((value) {
              result = value;
              done = true;
            });
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 14, milliseconds: 999));
        expect(done, isFalse);
        async.elapse(const Duration(milliseconds: 1));
        async.flushMicrotasks();
        expect(done, isTrue);
        expect(result, isNull);
        expect(cancelCalled, isTrue);
        expect(client.closed, isTrue);
        body.close().ignore();
      });
    }, (error, stack) => errors.add(error));
    expect(errors, isEmpty);
    expect(File('${root.path}/cancel-timeout.publisher').existsSync(), isFalse);
  });

  test('publisher oversize ignores a failing async body cancel', () {
    final errors = <Object>[];
    runZonedGuarded(() {
      fakeAsync((async) {
        ParsedLyrics? result;
        var done = false;
        var cancelCalled = false;
        late StreamController<List<int>> body;
        final store = _TestStore(root: root);
        final client = _ScriptedClient((request, index) {
          body = StreamController<List<int>>(
            onListen: () {
              body.add(Uint8List(maxTranscriptBytes + 1));
            },
            onCancel: () async {
              cancelCalled = true;
              throw StateError('cancel failed');
            },
          );
          return Future.value(http.StreamedResponse(body.stream, 200));
        });
        store
            .load(
              'cancel-oversize',
              'https://example.org/audio',
              feeds: {'https://example.org/timed': 'text/vtt'},
              client: client,
            )
            .then((value) {
              result = value;
              done = true;
            });
        async.flushMicrotasks();
        expect(done, isTrue);
        expect(result, isNull);
        expect(cancelCalled, isTrue);
        expect(client.closed, isTrue);
        body.close().ignore();
      });
    }, (error, stack) => errors.add(error));
    expect(errors, isEmpty);
    expect(
      File('${root.path}/cancel-oversize.publisher').existsSync(),
      isFalse,
    );
  });

  test('podcast publisher transcript is fetched for an episode', () async {
    final requests = <String>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      requests.add(request.uri.path);
      request.response.headers.contentType = ContentType('text', 'vtt');
      request.response.write(_vtt);
      await request.response.close();
    });
    final episode = PodcastEpisode(
      id: 'episode:show:one',
      showId: 'show',
      guid: 'one',
      title: 'Episode',
      audioUrl: 'https://example.org/audio',
      transcripts: {'http://127.0.0.1:${server.port}/timed.vtt': 'text/vtt'},
    );
    final container = ProviderContainer(
      overrides: [
        transcriptStoreProvider.overrideWithValue(store),
        podcastRepositoryProvider.overrideWithValue(
          _EpisodeRepository(episode),
        ),
      ],
    );
    addTearDown(container.dispose);
    final item = (id: episode.id, source: episode.audioUrl, episode: true);
    final subscription = container.listen(transcriptProvider(item), (_, _) {});
    addTearDown(subscription.close);
    final transcript = await container
        .read(transcriptProvider(item).future)
        .timeout(const Duration(seconds: 10));
    expect(transcript?.lines.single.text, 'The train & bus\narrived.');
    expect(transcript?.lines.single.time.inMilliseconds, 6250);
    expect(requests, ['/timed.vtt']);
  });

  test('imported LRC keeps both languages after reopening', () async {
    final data = parseTranscript(
      '[00:01.00]Good morning\n[00:01.00]Selamat pagi\n'
      '[00:04.00]Welcome\n[00:04.00]Selamat datang',
      type: 'lrc',
    );
    await store.save('book', data);
    final saved = await store.read('book', TranscriptStore.selectedSuffix);
    expect(saved?.provider, TranscriptStore.selectedProvider);
    expect(saved?.lines.first.text, 'Good morning');
    expect(saved?.lines.first.translation, 'Selamat pagi');
    expect(saved?.lines.last.translation, 'Selamat datang');
  });

  test(
    'reset removes the selected import and falls back to the sidecar',
    () async {
      final source = '${root.path}/book.m4b';
      await File('${root.path}/book.srt').writeAsString(_srt);
      await store.save('book', parseTranscript(_vtt));
      final client = MockClient((_) async => fail('unexpected network'));
      expect(
        (await store.load(
          'book',
          source,
          client: client,
        ))?.lines.single.time.inMilliseconds,
        6250,
      );
      await store.removeSelected('book');
      expect(await store.read('book', TranscriptStore.selectedSuffix), isNull);
      expect(
        (await store.load('book', source, client: client))?.lines.single.text,
        'Welcome home',
      );
    },
  );

  test('English transcript strings describe only retained sources', () {
    final l10n = lookupAppLocalizations(const Locale('en'));
    expect(l10n.transcriptEmpty, 'Open an SRT, VTT or LRC file.');
    expect(
      l10n.transcriptResetInfo,
      'Remove the imported copy for this item and look for local or publisher subtitles again.',
    );
  });

  test(
    'bilingual transcript keeps original timings and cache round-trips',
    () async {
      final cache = LyricsTranslationCache(directory: () async => root);
      final data = parseTranscript(_srt);
      const result = LyricsTranslationResult(['Selamat datang']);
      await cache.write('book', result);
      final saved = (await cache.read('book'))!;
      final bilingual = applyLyricsTranslation(
        data,
        LyricsTranslationSource.of(data),
        saved.translations,
      );
      expect(bilingual.lines.single.text, 'Welcome home');
      expect(bilingual.lines.single.translation, 'Selamat datang');
      expect(bilingual.lines.single.time, data.lines.single.time);
    },
  );
}

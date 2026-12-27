import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/controllers/local_track_batch_actions.dart';
import 'package:mornye/models/settings.dart';
import 'package:mornye/services/batch_metadata_re_enrich.dart';
import 'package:mornye/services/ffmpeg_models.dart';
import 'package:mornye/services/ffmpeg_reenrich.dart';
import 'package:mornye/services/library_database.dart';
import 'package:mornye/services/re_enrich_undo.dart';
import 'package:mornye/services/re_enrich_undo_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  const backend = MethodChannel('com.zarz.mornye/backend');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  var toolsAvailable = false;
  late Directory directory;
  late Directory cache;

  /// What each document holds, by URI.
  late Map<String, File> documents;

  setUpAll(() async {
    try {
      final ffmpeg = await Process.run('ffmpeg', ['-version']);
      final ffprobe = await Process.run('ffprobe', ['-version']);
      toolsAvailable = ffmpeg.exitCode == 0 && ffprobe.exitCode == 0;
    } on ProcessException {
      // The media tests run when FFmpeg tools are on PATH.
    }
  });

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('ffmpeg-reenrich-');
    cache = await Directory('${directory.path}/cache').create();
    documents = {};
    messenger.setMockMethodCallHandler(paths, (_) async => cache.path);
    messenger.setMockMethodCallHandler(backend, (call) async {
      final arguments = call.arguments as Map?;
      switch (call.method) {
        case 'extractCoverToFile':
          return jsonEncode({'error': 'No cover'});
        case 'writeTempToSaf':
          await File(
            arguments!['temp_path'] as String,
          ).copy(documents[arguments['saf_uri']]!.path);
          return jsonEncode({'success': true});
      }
      return null;
    });
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(paths, null);
    messenger.setMockMethodCallHandler(backend, null);
    await directory.delete(recursive: true);
  });

  Future<FFmpegResult> execute(List<String> arguments) async {
    final result = await Process.run('ffmpeg', arguments);
    return FFmpegResult(
      success: result.exitCode == 0,
      returnCode: result.exitCode,
      output: '${result.stdout}${result.stderr}',
    );
  }

  Future<File> song(String name, String muxer) async {
    final file = File('${directory.path}/$name');
    final result = await execute([
      '-v', 'error', '-f', 'lavfi', '-i', 'sine=duration=0.1', //
      '-c:a', 'libopus', '-metadata', 'title=Before', //
      '-metadata', 'comment=Keep this', '-strict', 'experimental', //
      '-f', muxer, file.path,
    ]);
    expect(result.success, isTrue, reason: result.output);
    return file;
  }

  /// The container and the tags of the file or of its first stream.
  Future<({String container, Map<String, String> tags})> probe(
    File file,
  ) async {
    final result = await Process.run('ffprobe', [
      '-v', 'error', '-show_format', '-show_streams', '-of', 'json', //
      file.path,
    ]);
    final json = jsonDecode(result.stdout as String) as Map<String, dynamic>;
    final format = json['format'] as Map<String, dynamic>;
    final stream = (json['streams'] as List).first as Map<String, dynamic>;
    return (
      container: format['format_name'] as String,
      tags: {
        for (final tags in [format['tags'], stream['tags']])
          for (final tag in (tags as Map? ?? const {}).entries)
            tag.key.toString().toLowerCase(): tag.value.toString(),
      },
    );
  }

  /// A batch over [files] the way the library scan stored them: a row holds
  /// the codec of an MP4, so Opus inside one is `opus`.
  Future<({List<String> written, Map<String, Object?> failed})> reEnrich(
    List<File> files, {
    required bool saf,
    String format = 'opus',
  }) async {
    String name(File file) => file.uri.pathSegments.last;
    final items = <LocalLibraryItem>[];
    for (final (index, file) in files.indexed) {
      final uri = 'content://library/document/$index';
      documents[uri] = file;
      items.add(
        LocalLibraryItem(
          id: name(file),
          trackName: 'Before',
          artistName: 'Artist',
          albumName: 'Album',
          filePath: saf ? uri : file.path,
          scannedAt: DateTime(2026),
          format: format,
        ),
      );
    }
    final written = <String>[];
    final failed = <String, Object?>{};
    final runner = BatchReEnrichRunner(
      beginPhase: () async => const AppSettings(),
      undo: ReEnrichUndo(
        store: ReEnrichUndoStore(
          directory: () async => throw const FileSystemException('No storage'),
        ),
        readTags: (_) async => {},
        extractCover: (_, _) async => false,
      ),
      // The backend's plan: a document comes with its temporary copy.
      reEnrich: (request) async {
        final path = request['file_path'] as String;
        final source = documents[path];
        String? copy;
        if (source != null) {
          final suffix = name(source).substring(name(source).lastIndexOf('.'));
          copy = '${cache.path}/saf_${path.hashCode}${suffix.toLowerCase()}';
          await source.copy(copy);
        }
        return {
          'method': 'ffmpeg',
          'metadata': <String, dynamic>{'TITLE': 'After'},
          if (copy != null) ...{'temp_path': copy, 'saf_uri': path},
        };
      },
      applyFfmpeg: ({required item, required result, required artistTagMode}) =>
          applyFfmpegReEnrichResult(
            item: item,
            result: result,
            artistTagMode: artistTagMode,
            execute: execute,
          ),
    );
    await runner.apply(
      [
        for (final item in items)
          BatchReEnrichPreview(
            item: item,
            updateFields: const ['basic_tags'],
            enrichedMetadata: const {'track_name': 'After'},
            changes: const [],
          ),
      ],
      shouldStop: () => false,
      onProgress: (_, _) {},
      onWritten: (item) => written.add(item.id),
      onFailed: (item, error) => failed[item.id] = error,
    );
    expect(await cache.list().length, 0, reason: 'no temporary file is left');
    return (written: written, failed: failed);
  }

  for (final saf in [false, true]) {
    final place = saf ? 'document' : 'local';
    test('a $place batch leaves Opus under Dolby names as it is', () async {
      if (!toolsAvailable) {
        markTestSkipped('Requires ffmpeg and ffprobe on PATH');
        return;
      }
      final dolby = [
        for (final suffix in ['ac3', 'ec3', 'eac3', 'ac4', 'EC3'])
          await song('Song${suffix == 'EC3' ? ' 2' : ''}.$suffix', 'mp4'),
      ];
      final before = [for (final file in dolby) await file.readAsBytes()];
      final control = await song('Control.opus', 'opus');

      for (final format in ['opus', 'mp3']) {
        // The control comes last, so the batch has to go on past the refusals.
        final outcome = await reEnrich(
          [...dolby, if (format == 'opus') control],
          saf: saf,
          format: format,
        );
        expect(outcome.written, [if (format == 'opus') 'Control.opus']);
        expect(outcome.failed, hasLength(dolby.length));
        for (final error in outcome.failed.values) {
          expect(error.toString(), contains('read-only: '));
          expect(error.toString(), contains('were not changed'));
        }
        for (final (index, file) in dolby.indexed) {
          expect(await file.readAsBytes(), before[index], reason: file.path);
        }
      }

      final kept = await probe(dolby.first);
      expect(kept.container, contains('mp4'));
      expect(kept.tags['title'], 'Before');
      expect(kept.tags['comment'], 'Keep this');
      final edited = await probe(control);
      expect(edited.container, 'ogg');
      expect(edited.tags['title'], 'After');
      expect(edited.tags['comment'], 'Keep this');
    });

    test('a $place M4A that holds Opus stays an MP4', () async {
      if (!toolsAvailable) {
        markTestSkipped('Requires ffmpeg and ffprobe on PATH');
        return;
      }
      final file = await song('Song.m4a', 'mp4');
      final outcome = await reEnrich([file], saf: saf);
      expect(outcome.written, ['Song.m4a'], reason: '${outcome.failed}');
      final edited = await probe(file);
      expect(edited.container, contains('mp4'));
      expect(edited.tags['title'], 'After');
      expect(edited.tags['comment'], 'Keep this');
    });

    test('a $place MP4 under a Dolby name is still written', () async {
      if (!toolsAvailable) {
        markTestSkipped('Requires ffmpeg and ffprobe on PATH');
        return;
      }
      final file = await song('Song.ec3', 'mp4');
      final outcome = await reEnrich([file], saf: saf, format: 'm4a');
      expect(outcome.written, ['Song.ec3'], reason: '${outcome.failed}');
      final edited = await probe(file);
      expect(edited.container, contains('mp4'));
      expect(edited.tags['title'], 'After');
      expect(edited.tags['comment'], 'Keep this');
    });
  }
}

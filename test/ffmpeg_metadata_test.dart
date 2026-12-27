import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/services/ffmpeg_metadata.dart';
import 'package:mornye/services/ffmpeg_models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  const kit = MethodChannel('flutter.arthenica.com/ffmpeg_kit');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory directory;
  var temporaryPaths = 0;
  var kitCalls = 0;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('ffmpeg-metadata-');
    temporaryPaths = kitCalls = 0;
    messenger.setMockMethodCallHandler(paths, (_) async {
      temporaryPaths++;
      return directory.path;
    });
    messenger.setMockMethodCallHandler(kit, (_) async {
      kitCalls++;
      return null;
    });
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(paths, null);
    messenger.setMockMethodCallHandler(kit, null);
    await directory.delete(recursive: true);
  });

  const metadata = {'title': 'Edited', 'lyrics': 'Line'};
  final writers = <String, Future<String?> Function(String path)>{
    'FLAC': (path) =>
        FFmpegMetadata.embedMetadata(flacPath: path, metadata: metadata),
    'MP3': (path) =>
        FFmpegMetadata.embedMetadataToMp3(mp3Path: path, metadata: metadata),
    'Opus': (path) =>
        FFmpegMetadata.embedMetadataToOpus(opusPath: path, metadata: metadata),
  };
  const suffixes = ['.ac3', '.ec3', '.eac3', '.ac4', '.EC3'];

  for (final MapEntry(key: format, value: write) in writers.entries) {
    test('the $format writer refuses a Dolby name before it starts', () async {
      for (final suffix in suffixes) {
        final source = File('${directory.path}/Song$suffix');
        await source.writeAsBytes([1, 2, 3, 4]);
        await expectLater(
          write(source.path),
          throwsA(
            isA<Exception>().having(
              (error) => error.toString(),
              'message',
              allOf(
                contains('read-only: a file named $suffix can only'),
                contains('not $format'),
              ),
            ),
          ),
        );
        expect(await source.readAsBytes(), [1, 2, 3, 4]);
        await source.delete();
      }
      expect(temporaryPaths, 0);
      expect(kitCalls, 0);
      expect(await directory.list().length, 0);
    });
  }

  test('the MP4 writer keeps a Dolby name an MP4', () async {
    for (final suffix in suffixes) {
      final source = File('${directory.path}/Song$suffix');
      await source.writeAsBytes([1, 2, 3, 4]);
      final muxers = <String>[];
      Future<String?> write({required bool accepted}) =>
          FFmpegMetadata.embedMetadataToM4a(
            m4aPath: source.path,
            execute: (arguments) async {
              muxers.add(arguments[arguments.lastIndexOf('-f') + 1]);
              if (accepted) {
                await File(arguments[arguments.length - 2]).writeAsBytes([5]);
              }
              return FFmpegResult(
                success: accepted,
                returnCode: accepted ? 0 : 1,
                output: 'codec not currently supported in container',
              );
            },
          );

      expect(await write(accepted: false), isNull);
      expect(muxers, ['mp4'], reason: 'no second try as MOV');
      expect(await source.readAsBytes(), [1, 2, 3, 4]);

      expect(await write(accepted: true), source.path);
      expect(muxers, ['mp4', 'mp4']);
      expect(await source.readAsBytes(), [5]);
      await source.delete();
      expect(await directory.list().length, 0);
    }
  });
}
